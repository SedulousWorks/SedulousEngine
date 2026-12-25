using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Physics;

/// The triangles of shapes, in no backend's terms: a primitive tessellated, a cooked shape's
/// geometry, a heightfield's grid without its holes. The navigation bake reads level geometry
/// this way. Nothing here builds a backend's shape, so it reads the same whichever backend runs
/// the worlds.
static class PhysicsTriangles
{
	/// Around a sphere or a capsule.
	const int cRoundSlices = 16;
	/// Pole to pole (a capsule's two halves share them).
	const int cRoundStacks = 8;

	/// The world space triangles of bodies' collision shapes that touch `bounds`, appended to
	/// `outTriangles` (three positions per triangle, counter clockwise seen from outside). Each
	/// shape is placed as CreateBody places it (compounds, scale, cooked geometry, a plane as wide
	/// as its half extent, heightfields without their holes; spheres and capsules tessellated),
	/// so a consumer such as the navigation bake sees what the bodies collide with whichever
	/// backend runs them. Triangles are not cut at `bounds`: one that touches it comes whole
	/// (Recast clips to its own bounds as it rasterizes). Needs no world.
	///
	/// Returns the number of bodies whose shape did not build.
	public static int AppendBodyTriangles(Span<BodyDesc> bodies, AABB bounds, List<Float3> outTriangles)
	{
		int failed = 0;
		let local = scope List<Float3>();
		let world = scope List<Float3>();
		for (let body in bodies)
		{
			world.Clear();
			var built = !body.Shapes.IsEmpty;
			for (int s = 0; built && (s < body.Shapes.Count); s++)
			{
				let shape = body.Shapes[s];
				local.Clear();
				built = LocalTriangles(shape, local);
				// A mirroring scale turns the triangles inside out: their winding swaps back.
				let mirrored = (shape.Scale.X * shape.Scale.Y * shape.Scale.Z) < 0.0f;
				for (int i = 0; built && (i + 2 < local.Count); i += 3)
				{
					Float3[3] corner = ?;
					for (int v < 3)
					{
						let scaled = local[i + v] * shape.Scale;
						let placed = shape.LocalPosition + RotateVector(shape.LocalRotation, scaled);
						corner[v] = body.Position + RotateVector(body.Rotation, placed);
					}
					if (mirrored)
					{
						let first = corner[1];
						corner[1] = corner[2];
						corner[2] = first;
					}
					world.Add(corner[0]);
					world.Add(corner[1]);
					world.Add(corner[2]);
				}
			}
			if (!built)
			{
				failed++;
				continue;
			}
			// Whole triangles that touch the bounds; the bake clips to its own as it rasterizes.
			for (int i = 0; i + 2 < world.Count; i += 3)
			{
				var extent = AABB.Empty();
				extent.Expand(world[i]);
				extent.Expand(world[i + 1]);
				extent.Expand(world[i + 2]);
				if (!extent.Intersects(bounds))
					continue;
				outTriangles.Add(world[i]);
				outTriangles.Add(world[i + 1]);
				outTriangles.Add(world[i + 2]);
			}
		}
		return failed;
	}

	/// One shape's triangles in its own space, before its scale and placement; false when it
	/// builds nothing (a box with a side of no length, a cooked shape with no geometry).
	static bool LocalTriangles(ShapeDesc desc, List<Float3> outTriangles)
	{
		switch (desc.Kind)
		{
		case .Box:
			if (!(Math.Min(desc.HalfExtents.X, Math.Min(desc.HalfExtents.Y, desc.HalfExtents.Z)) > 0.0f))
				return false;
			BoxTriangles(desc.HalfExtents, outTriangles);
			return true;
		case .Sphere:
			if (!(desc.Radius > 0.0f))
				return false;
			RoundTriangles(desc.Radius, 0.0f, outTriangles);
			return true;
		case .Capsule:
			if (!(desc.Radius > 0.0f) || (desc.HalfHeight < 0.0f))
				return false;
			RoundTriangles(desc.Radius, desc.HalfHeight, outTriangles);
			return true;
		case .Cooked:
			let geometry = desc.Geometry;
			if (geometry.Indices.Length < 3)
				return false;
			for (int i = 0; i + 2 < geometry.Indices.Length; i += 3)
			{
				for (int v < 3)
				{
					let index = geometry.Indices[i + v];
					if (index >= (uint32)geometry.Points.Length)
						return false;
					outTriangles.Add(geometry.Points[(int)index]);
				}
			}
			return true;
		case .Plane:
			return PlaneTriangles(desc, outTriangles);
		case .Heightfield:
			return HeightfieldTriangles(desc, outTriangles);
		}
	}

	/// A triangle added facing away from `inside` (a point inside a convex shape).
	static void AddOutward(List<Float3> outTriangles, Float3 a, Float3 b, Float3 c, Float3 inside)
	{
		let normal = Cross(b - a, c - a);
		if (Dot(normal, normal) <= 1.0e-20f)
			return; // no area (a pole's sliver)
		let centre = (a + b + c) * (1.0f / 3.0f);
		outTriangles.Add(a);
		if (Dot(normal, centre - inside) < 0.0f)
		{
			outTriangles.Add(c);
			outTriangles.Add(b);
		}
		else
		{
			outTriangles.Add(b);
			outTriangles.Add(c);
		}
	}

	static void BoxTriangles(Float3 half, List<Float3> outTriangles)
	{
		Float3[8] corner = ?;
		for (int i < 8)
		{
			corner[i] = .(((i & 1) != 0) ? half.X : -half.X, ((i & 2) != 0) ? half.Y : -half.Y,
				((i & 4) != 0) ? half.Z : -half.Z);
		}
		// Each face as a quad of corner indices, split in two.
		int[6][4] faces = .(.(0, 2, 3, 1), .(4, 5, 7, 6), .(0, 1, 5, 4), .(2, 6, 7, 3), .(0, 4, 6, 2), .(1, 3, 7, 5));
		let centre = Float3(0, 0, 0);
		for (let face in faces)
		{
			AddOutward(outTriangles, corner[face[0]], corner[face[1]], corner[face[2]], centre);
			AddOutward(outTriangles, corner[face[0]], corner[face[2]], corner[face[3]], centre);
		}
	}

	/// A sphere (half height nought) or a capsule along Y: rings from the bottom pole to the top.
	static void RoundTriangles(float radius, float halfHeight, List<Float3> outTriangles)
	{
		// Each ring's height and radius.
		let rings = scope List<(float y, float r)>();
		for (int i = 0; i <= cRoundStacks; i++)
		{
			let phi = -0.5f * Pi + Pi * (float)i / (float)cRoundStacks;
			let y = radius * Sin(phi);
			let r = radius * Cos(phi);
			if ((halfHeight > 0.0f) && (i == cRoundStacks / 2))
			{
				// The capsule's cylinder: the equator twice, a half height below and above.
				rings.Add((y - halfHeight, r));
				rings.Add((y + halfHeight, r));
				continue;
			}
			rings.Add(((phi < 0.0f) ? (y - halfHeight) : (y + halfHeight), r));
		}
		for (int i = 0; i + 1 < rings.Count; i++)
		{
			for (int j < cRoundSlices)
			{
				let a = RingPoint(rings[i], j);
				let b = RingPoint(rings[i], j + 1);
				let c = RingPoint(rings[i + 1], j + 1);
				let d = RingPoint(rings[i + 1], j);
				// Outward from the axis point level with the quad (a capsule is convex about it).
				let level = Clamp((a.Y + c.Y) * 0.5f, -halfHeight, halfHeight);
				let axis = Float3(0, level, 0);
				AddOutward(outTriangles, a, b, c, axis);
				AddOutward(outTriangles, a, c, d, axis);
			}
		}
	}

	static Float3 RingPoint((float y, float r) ring, int slice)
	{
		let theta = 2.0f * Pi * (float)(slice % cRoundSlices) / (float)cRoundSlices;
		return .(ring.r * Cos(theta), ring.y, ring.r * Sin(theta));
	}

	/// A plane as a square `PlaneHalfExtent` across, about its point nearest the shape origin.
	static bool PlaneTriangles(ShapeDesc desc, List<Float3> outTriangles)
	{
		let length = Length(desc.PlaneNormal);
		if (!(length > 0.0f) || !(desc.PlaneHalfExtent > 0.0f))
			return false;
		let normal = desc.PlaneNormal * (1.0f / length);
		let origin = normal * -desc.PlaneDistance;
		let helper = (Abs(normal.Y) < 0.9f) ? Float3(0, 1, 0) : Float3(1, 0, 0);
		let u = Normalized(Cross(helper, normal)) * desc.PlaneHalfExtent;
		let v = Cross(normal, u);
		let a = origin - u - v;
		let b = origin + u - v;
		let c = origin + u + v;
		let d = origin - u + v;
		let below = origin - normal; // the solid side
		AddOutward(outTriangles, a, b, c, below);
		AddOutward(outTriangles, a, c, d, below);
		return true;
	}

	/// A heightfield's cells, two triangles each, facing up; a triangle touching a sample with
	/// no surface is left out (a hole).
	static bool HeightfieldTriangles(ShapeDesc desc, List<Float3> outTriangles)
	{
		let n = (int)desc.HeightSampleCount;
		if ((n < 2) || (desc.HeightSamples.Length < n * n))
			return false;
		let sx = desc.HeightWorldSize.X / (float)(n - 1);
		let sz = desc.HeightWorldSize.Y / (float)(n - 1);
		for (int z = 0; z + 1 < n; z++)
		{
			for (int x = 0; x + 1 < n; x++)
			{
				let ha = Sample(desc, n, sx, sz, x, z, let a);
				let hb = Sample(desc, n, sx, sz, x, z + 1, let b);
				let hc = Sample(desc, n, sx, sz, x + 1, z + 1, let c);
				let hd = Sample(desc, n, sx, sz, x + 1, z, let d);
				if (ha && hb && hc)
				{
					outTriangles.Add(a);
					outTriangles.Add(b);
					outTriangles.Add(c);
				}
				if (ha && hc && hd)
				{
					outTriangles.Add(a);
					outTriangles.Add(c);
					outTriangles.Add(d);
				}
			}
		}
		return true;
	}

	/// The sample at (x, z) placed over the grid; false when it has no surface.
	static bool Sample(ShapeDesc desc, int n, float sx, float sz, int x, int z, out Float3 at)
	{
		let h = desc.HeightSamples[z * n + x];
		at = .(-desc.HeightWorldSize.X * 0.5f + sx * (float)x, h, -desc.HeightWorldSize.Y * 0.5f + sz * (float)z);
		return h != ShapeDesc.NoCollisionHeight;
	}
}
