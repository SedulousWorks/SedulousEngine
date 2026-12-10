using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using Sedulous.Physics;
using static Sedulous.Physics.Tests.PhysicsFixture;

namespace Sedulous.Physics.Tests;

/// Cooked geometry: hulls and triangle meshes built offline, and the plane, which needs no
/// cooking at all.
class PhysicsCookedShapeTests
{
	/// The corners of a cube, which is the smallest cloud worth hulling.
	private static void CubeCorners(float half, List<Float3> outPoints)
	{
		let ends = scope float[2](-half, half);
		for (let x in ends)
			for (let y in ends)
				for (let z in ends)
					outPoints.Add(.(x, y, z));
	}

	/// A cooked shape as a body carries it: the geometry, and the cache unless `withCache` is
	/// false.
	private static ShapeDesc CookedDesc(CookedShape cooked, bool withCache = true)
	{
		var shape = ShapeDesc();
		shape.Kind = .Cooked;
		shape.Geometry = cooked.Geometry.View;
		if (withCache)
			shape.Cache = cooked.Cache;
		return shape;
	}

	/// A hull cooks to its corners and its faces as triangles, with the backend's shape as the
	/// cache, and simulates as the box it was made from whether the world loads the cache or
	/// builds from the geometry.
	[Test]
	public static void ACookedHullSimulatesLikeTheBoxItWasMadeFromItsCacheOrItsGeometry()
	{
		let corners = scope List<Float3>();
		CubeCorners(0.5f, corners);

		let cooked = scope CookedShape();
		Test.Assert(ShapeCooking.CookConvexHull(corners, cooked));
		Test.Assert(cooked.Geometry.Convex);
		Test.Assert(cooked.Geometry.Points.Count == 8, "the cube's corners");
		Test.Assert(cooked.Geometry.Indices.Count == 36, "six square faces, two triangles each");
		Test.Assert(cooked.Geometry.TriangleSlots.IsEmpty);
		Test.Assert(cooked.CacheBackend == JoltPhysics.BackendId);
		Test.Assert(!cooked.Cache.IsEmpty);

		for (let withCache in bool[2](true, false))
		{
			let world = FlatWorld!();
			let drop = scope BodyDesc();
			drop.Position = .(0.0f, 5.0f, 0.0f);
			drop.Shapes.Add(CookedDesc(cooked, withCache));
			let body = world.CreateBody(drop);
			Test.Assert(body.IsValid);
			Test.Assert(Near(world.BodyMass(body), 1000.0f, 20.0f), "a 1 m cube of 1000 kg per cubic metre");

			Simulate(world, 300);
			world.GetBodyTransform(body, let position, ?);
			// Its half extent above the floor, give or take the convex radius.
			Test.Assert(Near(position.Y, 0.5f, 0.05f));
		}
	}

	/// The material slot each triangle was cooked with reaches a ray hit as its surface,
	/// which is what lets a footstep sound know what it landed on.
	[Test]
	public static void ACookedMeshCarriesItsPerFaceSlotsToARayHit()
	{
		// A ground quad of two triangles, the far one slot seven and the near one slot three.
		let positions = scope Float3[4](
			.(-2.0f, 0.0f, -2.0f),
			.(-2.0f, 0.0f, 2.0f),
			.(2.0f, 0.0f, 2.0f),
			.(2.0f, 0.0f, -2.0f));
		let indices = scope uint32[6](0, 1, 3, 1, 2, 3);
		let slots = scope uint32[2](7, 3);

		let cooked = scope CookedShape();
		Test.Assert(ShapeCooking.CookTriangleMesh(positions, indices, slots, cooked));

		let world = scope PhysicsWorld();
		let ground = scope BodyDesc();
		ground.Motion = .Static;
		ground.Layer = .Static;
		ground.Shapes.Add(CookedDesc(cooked));
		Test.Assert(world.CreateBody(ground).IsValid);

		Test.Assert(world.RayCast(.(-1.5f, 1.0f, -1.5f), .(0.0f, -1.0f, 0.0f), 5.0f, let first));
		Test.Assert(first.Surface == 7);
		Test.Assert(Near(first.Normal.Y, 1.0f, 0.01f));

		Test.Assert(world.RayCast(.(1.5f, 1.0f, 1.5f), .(0.0f, -1.0f, 0.0f), 5.0f, let second));
		Test.Assert(second.Surface == 3);

		// The mesh COLLIDES as well as answering queries.
		let body = world.CreateBody(BoxAt!(3.0f));
		Simulate(world, 300);
		world.GetBodyTransform(body, let position, ?);
		Test.Assert(Near(position.Y, 0.5f, 0.05f));

		// Built from the geometry alone, the mesh gives the same slots.
		let bare = scope PhysicsWorld();
		ground.Shapes.Clear();
		ground.Shapes.Add(CookedDesc(cooked, false));
		Test.Assert(bare.CreateBody(ground).IsValid);
		Test.Assert(bare.RayCast(.(-1.5f, 1.0f, -1.5f), .(0.0f, -1.0f, 0.0f), 5.0f, let farHit));
		Test.Assert(farHit.Surface == 7);
		Test.Assert(bare.RayCast(.(1.5f, 1.0f, 1.5f), .(0.0f, -1.0f, 0.0f), 5.0f, let nearHit));
		Test.Assert(nearHit.Surface == 3);
	}

	/// A mesh cook leaves out triangles with no area, keeping each kept one's slot; nothing with
	/// area, or an index past the points, is no shape.
	[Test]
	public static void AMeshCookLeavesOutTrianglesWithNoAreaKeepingEachKeptOnesSlot()
	{
		let positions = scope Float3[4](.(0, 0, 0), .(0, 0, 1), .(1, 0, 0), .(2, 0, 0));
		// A real triangle (slot 4), one with a repeated corner (slot 5), three corners in a line
		// (slot 6), and another real one (slot 8).
		let indices = scope uint32[12](0, 1, 2, 0, 0, 1, 0, 2, 3, 2, 1, 3);
		let slots = scope uint32[4](4, 5, 6, 8);
		let cooked = scope CookedShape();
		Test.Assert(ShapeCooking.CookTriangleMesh(positions, indices, slots, cooked));
		Test.Assert(!cooked.Geometry.Convex);
		Test.Assert(cooked.Geometry.Points.Count == 4);
		Test.Assert(cooked.Geometry.Indices.Count == 6);
		Test.Assert(cooked.Geometry.TriangleSlots.Count == 2);
		Test.Assert(cooked.Geometry.TriangleSlots[0] == 4);
		Test.Assert(cooked.Geometry.TriangleSlots[1] == 8);
		Test.Assert(cooked.Geometry.Indices[3] == 2);

		Test.Assert(!ShapeCooking.CookTriangleMesh(positions, scope uint32[3](0, 2, 3), .(), cooked));
		Test.Assert(!ShapeCooking.CookTriangleMesh(positions, scope uint32[3](0, 1, 9), .(), cooked));
	}

	/// A cooked shape takes a scale; a cache that does not load is built from the geometry beside
	/// it, and with no geometry there is no body rather than a crash; the outline is the
	/// geometry's triangles.
	[Test]
	public static void ACookedShapeScalesAndACacheThatDoesNotLoadIsBuiltFromTheGeometry()
	{
		let corners = scope List<Float3>();
		CubeCorners(0.5f, corners);
		let cooked = scope CookedShape();
		Test.Assert(ShapeCooking.CookConvexHull(corners, cooked));

		let world = FlatWorld!();

		let drop = scope BodyDesc();
		drop.Position = .(0.0f, 5.0f, 0.0f);
		var shape = CookedDesc(cooked);
		shape.Scale = .(2.0f, 2.0f, 2.0f);
		drop.Shapes.Add(shape);

		let body = world.CreateBody(drop);
		Test.Assert(body.IsValid);
		Simulate(world, 300);
		world.GetBodyTransform(body, let position, ?);
		Test.Assert(Near(position.Y, 1.0f, 0.05f), "the doubled half extent");

		let garbage = scope uint8[4](0xDE, 0xAD, 0xBE, 0xEF);
		let bad = scope BodyDesc();
		var badShape = CookedDesc(cooked, false);
		badShape.Cache = garbage;
		bad.Shapes.Add(badShape);
		Test.Assert(world.CreateBody(bad).IsValid, "built from the geometry");
		bad.Shapes[0].Geometry = .();
		Test.Assert(!world.CreateBody(bad).IsValid);

		let triangles = scope List<Float3>();
		cooked.Geometry.Triangles(triangles);
		Test.Assert(triangles.Count == 36);
	}

	/// A shape prepared once serves many bodies, each with its own density and scale; let go
	/// while bodies use it, they keep it and no new body may name it.
	[Test]
	public static void AShapePreparedOnceServesManyBodiesEachWithItsOwnDensityAndScale()
	{
		let corners = scope List<Float3>();
		CubeCorners(0.5f, corners);
		let cooked = scope CookedShape();
		Test.Assert(ShapeCooking.CookConvexHull(corners, cooked));

		let world = FlatWorld!();
		var plain = ShapeDesc();
		plain.Kind = .Box;
		Test.Assert(!world.CreateShape(plain).IsValid, "only cooked data is prepared");
		let hull = world.CreateShape(CookedDesc(cooked));
		Test.Assert(hull.IsValid);
		Test.Assert(world.ShapeCount == 1);

		var named = ShapeDesc();
		named.Kind = .Cooked;
		named.Shape = hull; // no geometry: the shape alone
		let light = scope BodyDesc();
		light.Position = .(-2.0f, 3.0f, 0.0f);
		light.Density = 500.0f;
		light.Shapes.Add(named);
		let heavy = scope BodyDesc();
		heavy.Position = .(2.0f, 3.0f, 0.0f);
		heavy.Density = 2000.0f;
		var doubled = named;
		doubled.Scale = .(2.0f, 2.0f, 2.0f);
		heavy.Shapes.Add(doubled);
		let lightBody = world.CreateBody(light);
		let heavyBody = world.CreateBody(heavy);
		Test.Assert(lightBody.IsValid && heavyBody.IsValid);
		Test.Assert(Near(world.BodyMass(lightBody), 500.0f, 10.0f));
		Test.Assert(Near(world.BodyMass(heavyBody), 16000.0f, 320.0f), "8 cubic metres at 2000");

		// Let go while the bodies use it: they keep it; a new body may not name it.
		world.DestroyShape(hull);
		Test.Assert(world.ShapeCount == 0);
		Test.Assert(!world.CreateBody(light).IsValid);
		Simulate(world, 300);
		world.GetBodyTransform(lightBody, let lightAt, ?);
		Test.Assert(Near(lightAt.Y, 0.5f, 0.05f));
		world.GetBodyTransform(heavyBody, let heavyAt, ?);
		Test.Assert(Near(heavyAt.Y, 1.0f, 0.05f));
	}

	/// Density sets a body's mass alone and in a compound, as it did before shapes were shared.
	[Test]
	public static void DensitySetsABodysMassAloneAndInACompound()
	{
		let world = scope PhysicsWorld();
		let cube = BoxAt!(5.0f);
		cube.Density = 250.0f;
		Test.Assert(Near(world.BodyMass(world.CreateBody(cube)), 250.0f, 2.5f));
		// A unit cube and a sphere of radius 0.5 beside it, both at 250 kg per cubic metre.
		let pair = BoxAt!(5.0f);
		pair.Density = 250.0f;
		pair.Shapes[0].LocalPosition = .(-1.0f, 0.0f, 0.0f);
		var ball = ShapeDesc();
		ball.Kind = .Sphere;
		ball.Radius = 0.5f;
		ball.LocalPosition = .(1.0f, 0.0f, 0.0f);
		pair.Shapes.Add(ball);
		let sphere = 4.0f / 3.0f * Math.PI_f * 0.125f;
		Test.Assert(Near(world.BodyMass(world.CreateBody(pair)), 250.0f * (1.0f + sphere), 3.0f));
	}

	/// A plane is collidable anywhere within its half extent, which is what makes it the
	/// cheap ground for a scene with no authored floor.
	[Test]
	public static void APlaneCatchesBodiesAnywhereWithinItsHalfExtent()
	{
		let world = scope PhysicsWorld();

		let ground = scope BodyDesc();
		ground.Motion = .Static;
		ground.Layer = .Static;
		var plane = ShapeDesc();
		plane.Kind = .Plane;
		ground.Shapes.Add(plane);
		Test.Assert(world.CreateBody(ground).IsValid);

		// Far outside where any box shaped floor would reach, and still well inside the
		// plane's own extent.
		let drop = BoxAt!(5.0f);
		drop.Position = .(800.0f, 5.0f, -650.0f);
		let body = world.CreateBody(drop);

		Simulate(world, 300);
		world.GetBodyTransform(body, let position, ?);
		Test.Assert(Near(position.Y, 0.5f, 0.05f));

		Test.Assert(world.RayCast(.(-300.0f, 2.0f, 40.0f), .(0.0f, -1.0f, 0.0f), 5.0f, let hit));
		Test.Assert(Near(hit.Normal.Y, 1.0f, 0.01f));
	}

	/// The backend's process wide bring up is shared by every world and every cook. The cook
	/// driver cooks collision shapes on parallel job workers with no world alive: each cook
	/// acquires the backend, and none may use it before the first has finished bringing it up.
	[Test]
	public static void TriangleMeshesCookInParallelWithNoWorldKeepingTheBackendUp()
	{
		Float3[4] positions = .(.(-2, 0, -2), .(-2, 0, 2), .(2, 0, 2), .(2, 0, -2));
		uint32[6] indices = .(0, 1, 3, 1, 2, 3);
		int cooked = 0;
		bool go = false;

		let threads = scope List<Thread>();
		defer { for (let thread in threads) delete thread; }
		for (int t < 8)
		{
			let thread = new Thread(new [&]() =>
				{
					while (!Volatile.Read(ref go)) {} // all at once: the bring up is where they collide
					for (int i < 25)
					{
						let shape = scope CookedShape();
						if (ShapeCooking.CookTriangleMesh(positions, indices, .(), shape) && !shape.Cache.IsEmpty)
							Interlocked.Increment(ref cooked);
					}
				});
			thread.Start(false);
			threads.Add(thread);
		}
		Volatile.Write(ref go, true);
		for (let thread in threads)
			thread.Join();

		Test.Assert(cooked == 8 * 25, scope $"{cooked} of {8 * 25} cooked");
	}

	/// The y of the cross of a triangle's two edges: positive when it faces up.
	private static float NormalY(List<Float3> triangles, int i)
	{
		let a = triangles[i + 1] - triangles[i];
		let b = triangles[i + 2] - triangles[i];
		return a.Z * b.X - a.X * b.Z;
	}

	/// The navigation bake reads level geometry from the bodies themselves: the triangles come
	/// out in world space, facing out, a compound's leaves each placed, only what touches the
	/// box asked for, and a body whose shape cannot build counted rather than dropped silently.
	/// No world.
	[Test]
	public static void BodiesGiveTheirWorldTrianglesTouchingABoxCompoundsAndPlanesIncluded()
	{
		let everywhere = AABB(.(-50, -50, -50), .(50, 50, 50));

		// A two unit cube raised one: twelve triangles between y nought and two, its top up.
		let cubeBody = scope BodyDesc();
		cubeBody.Motion = .Static;
		cubeBody.Layer = .Static;
		cubeBody.Position = .(3, 1, 0);
		var cube = ShapeDesc();
		cube.HalfExtents = .(1, 1, 1);
		cubeBody.Shapes.Add(cube);
		let triangles = scope List<Float3>();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](cubeBody), everywhere, triangles) == 0);
		Test.Assert(triangles.Count == 36, scope $"{triangles.Count}");
		int upward = 0;
		for (int i = 0; i < triangles.Count; i += 3)
		{
			for (int v < 3)
			{
				let p = triangles[i + v];
				Test.Assert((p.X >= 1.999f) && (p.X <= 4.001f) && (p.Y >= -0.001f) && (p.Y <= 2.001f));
			}
			if ((triangles[i].Y > 1.99f) && (triangles[i + 1].Y > 1.99f) && (triangles[i + 2].Y > 1.99f))
			{
				Test.Assert(NormalY(triangles, i) > 0.0f);
				upward++;
			}
		}
		Test.Assert(upward == 2);

		// Two boxes as one compound body, each placed: both leaves give their triangles, the
		// left one's spanning x from nought to two.
		let pair = scope BodyDesc();
		pair.Motion = .Static;
		pair.Position = .(3, 1, 0);
		var left = cube;
		left.LocalPosition = .(-2, 0, 0);
		var right = cube;
		right.LocalPosition = .(2, 0, 0);
		pair.Shapes.Add(left);
		pair.Shapes.Add(right);
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](pair), everywhere, triangles) == 0);
		Test.Assert(triangles.Count == 72);
		float leastX = float.MaxValue;
		for (let p in triangles)
			leastX = Math.Min(leastX, p.X);
		Test.Assert(Math.Abs(leastX) < 0.001f, scope $"{leastX}");

		// A ground plane as wide as a level allows: its triangles touch the box asked for and
		// face up.
		let ground = scope BodyDesc();
		ground.Motion = .Static;
		var plane = ShapeDesc();
		plane.Kind = .Plane;
		plane.PlaneHalfExtent = 1000.0f;
		ground.Shapes.Add(plane);
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](ground), AABB(.(-5, -1, -5), .(5, 1, 5)), triangles) == 0);
		Test.Assert(!triangles.IsEmpty);
		for (int i = 0; i < triangles.Count; i += 3)
			Test.Assert(NormalY(triangles, i) > 0.0f);
		for (let p in triangles)
			Test.Assert(Math.Abs(p.Y) < 0.001f);

		// A cooked hull whose centre of mass is off its origin (a cube from nought to two): its
		// triangles come back where the hull is, not about that centre.
		let hullCooked = scope CookedShape();
		Test.Assert(ShapeCooking.CookConvexHull(scope Float3[](.(0, 0, 0), .(2, 0, 0), .(0, 2, 0), .(0, 0, 2), .(2, 2, 0), .(2, 0, 2), .(0, 2, 2), .(2, 2, 2)), hullCooked));
		// Its geometry is in the points' own space too, not about that centre.
		var corners = AABB.Empty();
		for (let p in hullCooked.Geometry.Points)
			corners.Expand(p);
		Test.Assert((Math.Abs(corners.Min.X) < 0.001f) && (Math.Abs(corners.Max.Y - 2.0f) < 0.001f), scope $"{corners.Min} {corners.Max}");
		let hull = scope BodyDesc();
		hull.Motion = .Static;
		hull.Shapes.Add(CookedDesc(hullCooked));
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](hull), everywhere, triangles) == 0);
		Test.Assert(!triangles.IsEmpty);
		var hullExtent = AABB.Empty();
		for (let p in triangles)
			hullExtent.Expand(p);
		Test.Assert((Math.Abs(hullExtent.Min.X) < 0.05f) && (Math.Abs(hullExtent.Max.Y - 2.0f) < 0.05f), scope $"{hullExtent.Min} {hullExtent.Max}");

		// Nothing of a body outside the box; a shape that does not build is counted.
		let broken = scope BodyDesc();
		broken.Position = .(3, 1, 0);
		var flat = cube;
		flat.HalfExtents = .(0, 1, 1);
		broken.Shapes.Add(flat);
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](cubeBody, broken), AABB(.(-5, -1, 25), .(5, 1, 35)), triangles) == 1);
		Test.Assert(triangles.IsEmpty);
	}

	/// The triangle on `triangles` at `i` faces away from `inside`.
	private static bool Outward(List<Float3> triangles, int i, Float3 inside)
	{
		let normal = Cross(triangles[i + 1] - triangles[i], triangles[i + 2] - triangles[i]);
		return Dot(normal, (triangles[i] + triangles[i + 1] + triangles[i + 2]) * (1.0f / 3.0f) - inside) > 0.0f;
	}

	/// Round shapes, heightfields and cooked shapes give their triangles with no backend: each
	/// tessellated or read from its geometry, placed and facing out.
	[Test]
	public static void RoundShapesHeightfieldsAndCookedShapesGiveTheirTrianglesWithNoBackend()
	{
		let everywhere = AABB(.(-50, -50, -50), .(50, 50, 50));

		// A sphere of radius two at (0, 5, 0): every corner on it, every triangle facing out.
		let ball = scope BodyDesc();
		ball.Position = .(0, 5, 0);
		var sphere = ShapeDesc();
		sphere.Kind = .Sphere;
		sphere.Radius = 2.0f;
		ball.Shapes.Add(sphere);
		let triangles = scope List<Float3>();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](ball), everywhere, triangles) == 0);
		Test.Assert(triangles.Count >= 3 * 64, scope $"{triangles.Count}");
		for (int i = 0; i < triangles.Count; i += 3)
		{
			for (int v < 3)
				Test.Assert(Math.Abs(Length(triangles[i + v] - ball.Position) - 2.0f) < 0.002f);
			Test.Assert(Outward(triangles, i, ball.Position));
		}

		// A capsule along y, lying along x (a quarter turn about z): it reaches 1.5 out along x.
		let pill = scope BodyDesc();
		var capsule = ShapeDesc();
		capsule.Kind = .Capsule;
		capsule.Radius = 0.5f;
		capsule.HalfHeight = 1.0f;
		pill.Shapes.Add(capsule);
		pill.Rotation = Quaternion.FromAxisAngle(.(0, 0, 1), 0.5f * 3.14159265f);
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](pill), everywhere, triangles) == 0);
		float reach = 0.0f;
		for (let p in triangles)
		{
			reach = Math.Max(reach, Math.Abs(p.X));
			Test.Assert(Math.Abs(p.Y) <= 0.5001f);
		}
		Test.Assert(Math.Abs(reach - 1.5f) < 0.002f, scope $"{reach}");
		for (int i = 0; i < triangles.Count; i += 3)
		{
			// Outward from the axis point level with the triangle.
			let level = Math.Clamp((triangles[i].X + triangles[i + 1].X + triangles[i + 2].X) / 3.0f, -1.0f, 1.0f);
			Test.Assert(Outward(triangles, i, .(level, 0, 0)));
		}

		// A 3x3 heightfield, flat at one, its middle sample a hole: only the cells' triangles that
		// do not touch the middle are left, two of the eight.
		let hole = ShapeDesc.NoCollisionHeight;
		float[9] heights = .(1, 1, 1, 1, hole, 1, 1, 1, 1);
		let field = scope BodyDesc();
		field.Motion = .Static;
		var grid = ShapeDesc();
		grid.Kind = .Heightfield;
		grid.HeightSamples = heights;
		grid.HeightSampleCount = 3;
		grid.HeightWorldSize = .(4, 4);
		field.Shapes.Add(grid);
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](field), everywhere, triangles) == 0);
		Test.Assert(triangles.Count == 6, scope $"{triangles.Count}");
		for (int i = 0; i < triangles.Count; i += 3)
		{
			Test.Assert(NormalY(triangles, i) > 0.0f); // up
			for (int v < 3)
			{
				Test.Assert(Math.Abs(triangles[i + v].Y - 1.0f) < 0.001f);
				Test.Assert(Math.Abs(triangles[i + v].X) <= 2.0f);
			}
		}

		// A cooked cube scaled by -1 in x: the same cube, still facing out.
		let cooked = scope CookedShape();
		let corners = CubeCorners(0.5f, .. scope .());
		Test.Assert(ShapeCooking.CookConvexHull(corners, cooked));
		let mirrored = scope BodyDesc();
		var flipped = CookedDesc(cooked);
		flipped.Scale = .(-1, 1, 1);
		mirrored.Shapes.Add(flipped);
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](mirrored), everywhere, triangles) == 0);
		Test.Assert(triangles.Count == 36, scope $"{triangles.Count}");
		for (int i = 0; i < triangles.Count; i += 3)
			Test.Assert(Outward(triangles, i, .(0, 0, 0)));

		// With no geometry, nothing builds.
		let empty = scope BodyDesc();
		var none = ShapeDesc();
		none.Kind = .Cooked;
		empty.Shapes.Add(none);
		triangles.Clear();
		Test.Assert(PhysicsTriangles.AppendBodyTriangles(scope BodyDesc[](empty), everywhere, triangles) == 1);
	}
}
