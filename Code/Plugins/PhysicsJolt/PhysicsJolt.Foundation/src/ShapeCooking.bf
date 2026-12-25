using System;
using System.Collections;
using Sedulous.Core;
using joltc_Beef;

namespace Sedulous.Physics;

/// Offline shape cooking, for the builder and the editor; what it makes feeds ShapeKind.Cooked.
///
/// The geometry is the cooked shape's truth. The cache beside it is the backend's own binary
/// shape state, versioned by the backend, so a cooked product is recooked when the backend is
/// upgraded; the asset pipeline's builder version is what handles that.
static class ShapeCooking
{
	/// A convex hull from a point cloud: its corners and faces, and the backend's shape as the
	/// cache.
	///
	/// The tolerance trades vertex count for fidelity: a point may sit that far outside the
	/// hull, and larger is a simpler hull. False on degenerate input, which is fewer than
	/// four points or four that share a plane.
	public static bool CookConvexHull(Span<Float3> points, CookedShape outShape,
		float hullTolerance = 1.0e-3f)
	{
		outShape.Clear();
		// The factory has to exist before a shape can be built, and a cooker has no world to
		// have brought it up.
		JoltRuntime.Acquire();
		defer JoltRuntime.Release();

		let shape = MakeHull(points, hullTolerance);
		if (shape == null)
			return false;
		defer JPH_Shape_Destroy(shape);

		// The backend keeps the corners about the centre of mass; the geometry is in the
		// points' own space. Each face is a counter-clockwise polygon, fanned into triangles.
		let hull = (JPH_ConvexHullShape*)shape;
		JPH_Vec3 centre = default;
		JPH_Shape_GetCenterOfMass(shape, &centre);
		let geometry = outShape.Geometry;
		geometry.Convex = true;
		let pointCount = JPH_ConvexHullShape_GetNumPoints(hull);
		for (uint32 i < pointCount)
		{
			JPH_Vec3 corner = default;
			JPH_ConvexHullShape_GetPoint(hull, i, &corner);
			geometry.Points.Add(.(centre.x + corner.x, centre.y + corner.y, centre.z + corner.z));
		}
		let face = scope List<uint32>();
		let faceCount = JPH_ConvexHullShape_GetNumFaces(hull);
		for (uint32 f < faceCount)
		{
			face.Count = (int)JPH_ConvexHullShape_GetNumVerticesInFace(hull, f);
			if (face.IsEmpty)
				continue;
			let count = JPH_ConvexHullShape_GetFaceVertices(hull, f, (uint32)face.Count, face.Ptr);
			for (uint32 v = 1; v + 1 < count; v++)
			{
				geometry.Indices.Add(face[0]);
				geometry.Indices.Add(face[(int)v]);
				geometry.Indices.Add(face[(int)v + 1]);
			}
		}
		outShape.CacheBackend.Set(JoltPhysics.BackendId);
		if (!Save(shape, outShape.Cache))
		{
			outShape.Clear();
			return false;
		}
		return true;
	}

	/// A static triangle mesh: its geometry, and the backend's shape as the cache.
	///
	/// The material slots carry one index per triangle and are surfaced on a ray hit as its
	/// surface; empty is all nought. The index count must be a multiple of three. Triangles with
	/// no area are left out: a repeated corner or three in a line collides with nothing, on any
	/// backend. False on empty or malformed input, or when no triangle has area.
	public static bool CookTriangleMesh(Span<Float3> positions, Span<uint32> indices,
		Span<uint32> triangleMaterialSlots, CookedShape outShape)
	{
		outShape.Clear();
		if (positions.IsEmpty || indices.IsEmpty || ((indices.Length % 3) != 0))
			return false;

		let triangleCount = indices.Length / 3;
		if (!triangleMaterialSlots.IsEmpty && (triangleMaterialSlots.Length != triangleCount))
			return false;

		let geometry = outShape.Geometry;
		geometry.Points.AddRange(positions);
		for (int t < triangleCount)
		{
			let a = indices[t * 3 + 0];
			let b = indices[t * 3 + 1];
			let c = indices[t * 3 + 2];
			if ((a >= (uint32)positions.Length) || (b >= (uint32)positions.Length) || (c >= (uint32)positions.Length))
			{
				outShape.Clear();
				return false;
			}
			let normal = Cross(positions[(int)b] - positions[(int)a], positions[(int)c] - positions[(int)a]);
			if ((a == b) || (b == c) || (a == c) || (Dot(normal, normal) <= 1.0e-20f))
				continue;
			geometry.Indices.Add(a);
			geometry.Indices.Add(b);
			geometry.Indices.Add(c);
			if (!triangleMaterialSlots.IsEmpty)
				geometry.TriangleSlots.Add(triangleMaterialSlots[t]);
		}
		if (geometry.Indices.IsEmpty)
		{
			outShape.Clear();
			return false;
		}

		JoltRuntime.Acquire();
		defer JoltRuntime.Release();
		let shape = MakeMesh(geometry.Points, geometry.Indices, geometry.TriangleSlots);
		if (shape == null)
		{
			outShape.Clear();
			return false;
		}
		defer JPH_Shape_Destroy(shape);
		outShape.CacheBackend.Set(JoltPhysics.BackendId);
		if (!Save(shape, outShape.Cache))
		{
			outShape.Clear();
			return false;
		}
		return true;
	}

	/// A cooked shape for a body: from the cache when there is one that loads, else built from
	/// the geometry. The geometry's hull points are already a hull's corners: the least tolerance
	/// keeps them. THE CALLER OWNS what comes back; null when neither builds.
	public static JPH_Shape* Build(ShapeGeometryView geometry, Span<uint8> cache)
	{
		if (!cache.IsEmpty)
		{
			let cached = Restore(cache);
			if (cached != null)
				return cached;
		}
		if (geometry.Convex)
			return MakeHull(geometry.Points, 1.0e-3f);
		return MakeMesh(geometry.Points, geometry.Indices, geometry.TriangleSlots);
	}

	// A convex hull over `points`; the backend reduces them to the hull's corners within
	// `tolerance`. The caller owns it; null when there is none.
	private static JPH_Shape* MakeHull(Span<Float3> points, float tolerance)
	{
		if (points.Length < 4)
			return null;
		let hull = scope List<JPH_Vec3>();
		for (let p in points)
			hull.Add(.() { x = p.X, y = p.Y, z = p.Z });
		let settings = JPH_ConvexHullShapeSettings_Create(hull.Ptr, (uint32)hull.Count,
			JPH_DEFAULT_CONVEX_RADIUS);
		if (settings == null)
			return null;
		defer JPH_ShapeSettings_Destroy((JPH_ShapeSettings*)settings);
		jcb_convex_hull_settings_set_hull_tolerance(settings, tolerance);
		return (JPH_Shape*)JPH_ConvexHullShapeSettings_CreateShape(settings);
	}

	// A triangle mesh. The material slot rides in the per triangle USER DATA rather than in the
	// backend's own material index, which stays nought: we use no backend materials, and the user
	// data is what a ray hit reads back. The caller owns it; null when there is none.
	private static JPH_Shape* MakeMesh(Span<Float3> points, Span<uint32> indices, Span<uint32> slots)
	{
		let triangleCount = indices.Length / 3;
		if (points.IsEmpty || (triangleCount == 0) || ((indices.Length % 3) != 0)
			|| (!slots.IsEmpty && (slots.Length != triangleCount)))
			return null;
		let vertices = scope List<JPH_Vec3>();
		for (let p in points)
			vertices.Add(.() { x = p.X, y = p.Y, z = p.Z });
		let triangles = scope List<JPH_IndexedTriangle>();
		for (int t < triangleCount)
		{
			triangles.Add(.()
				{
					i1 = indices[t * 3 + 0],
					i2 = indices[t * 3 + 1],
					i3 = indices[t * 3 + 2],
					materialIndex = 0,
					userData = slots.IsEmpty ? 0 : slots[t]
				});
		}
		let settings = JPH_MeshShapeSettings_Create2(vertices.Ptr, (uint32)vertices.Count,
			triangles.Ptr, (uint32)triangles.Count);
		if (settings == null)
			return null;
		defer JPH_ShapeSettings_Destroy((JPH_ShapeSettings*)settings);
		JPH_MeshShapeSettings_SetPerTriangleUserData(settings, true);
		return (JPH_Shape*)JPH_MeshShapeSettings_CreateShape(settings);
	}

	/// Restores a cache into a live shape. Null when the bytes are not a shape this build can
	/// restore. THE CALLER OWNS what comes back.
	public static JPH_Shape* Restore(Span<uint8> blob)
	{
		if (blob.IsEmpty)
			return null;
		return jcb_shape_restore(blob.Ptr, (uint)blob.Length);
	}

	private static bool Save(JPH_Shape* shape, List<uint8> outBlob)
	{
		let blob = jcb_shape_save(shape);
		if (blob == null)
			return false;
		defer jcb_blob_destroy(blob);

		let size = (int)jcb_blob_size(blob);
		let from = outBlob.Count;
		outBlob.Count = from + size;
		Internal.MemCpy(&outBlob[from], jcb_blob_data(blob), size);
		return true;
	}
}
