using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Physics;
using Sedulous.Physics;
using Sedulous.Physics.Resource;
using Sedulous.Resource;
using Sedulous.Scene;
using Sedulous.VFS;
using static Sedulous.Engine.Physics.Tests.PhysicsPlayScene;

namespace Sedulous.Engine.Physics.Tests;

/// Bodies whose colliders name one collision shape resource share the world's one shape for it,
/// which the scene system lets go when nothing in the scene names the resource any more (a body
/// made with it keeps it: the world's own tests show that).
class SharedCookedShapeTests
{
	/// A scratch database holding one cooked unit-cube hull, and a manager to bind it through.
	private class Fixture
	{
		public NativeFileSystem Mount ~ delete _;
		public SerializerFactory Serializers ~ delete _;
		public SerializableRegistry Serializables = new .() ~ delete _;
		public ContentDatabase Database ~ delete _;
		public ResourceManager Manager ~ delete _;
		public CollisionShapeFactory Shapes = new .() ~ delete _;
		public PhysicalMaterialFactory Materials = new .() ~ delete _;
		public Guid Hull;
		/// A second resource: a cube twice the size.
		public Guid BigHull;
		private String mRoot = new .() ~ delete _;

		public this(StringView root)
		{
			mRoot.Set(root);
			RemoveDirectoryRecursive(mRoot);
			CreateDirectory(mRoot);
			PhysicsResources.RegisterAll(Serializables);
			Mount = new NativeFileSystem(mRoot);
			Serializers = new (stream, mode) => new BinarySerializerContext(stream, mode);
			Database = new ContentDatabase(Mount, Serializers, "asset", Serializables);
			Manager = new ResourceManager(Database, null);
			PhysicsResources.AddFactories(Manager, Shapes, Materials);

			Hull = CookCube("crate", 0.5f);
			BigHull = CookCube("slab", 1.0f);
		}

		private Guid CookCube(StringView name, float half)
		{
			let corners = scope List<Float3>();
			let ends = float[2](-half, half);
			for (let x in ends)
				for (let y in ends)
					for (let z in ends)
						corners.Add(.(x, y, z));
			let cooked = scope CookedShape();
			Test.Assert(ShapeCooking.CookConvexHull(corners, cooked));
			let record = scope CollisionShapeSource();
			record.Assign(cooked);
			let instance = Database.RootGroup.CreateInstance(name, "Sedulous.Physics.Resource.CollisionShapeSource");
			Test.Assert(instance.WriteObject(record) case .Ok);
			return instance.Id;
		}

		public ~this()
		{
			RemoveDirectoryRecursive(mRoot);
		}
	}

	[Test]
	public static void BodiesNamingOneCollisionShapeShareTheWorldsShapeLetGoWithTheResource()
	{
		let fixture = scope Fixture("scratch_shared_cooked_shape");

		// Two crates over the one resource, the second twice the size.
		let play = scope PhysicsPlayScene();
		play.AddFloor();
		let small = play.AddBox(3.0f);
		let large = play.AddBox(6.0f);
		play.Scene.SetLocalPosition(large, .(4.0f, 6.0f, 0.0f));
		var transform = play.Scene.GetLocalTransform(large);
		transform.Scale = .(2.0f, 2.0f, 2.0f);
		play.Scene.SetLocalTransform(large, transform);
		// And a third over another resource.
		let slab = play.AddBox(3.0f);
		play.Scene.SetLocalPosition(slab, .(-4.0f, 3.0f, 0.0f));
		for (let crate in EntityHandle[3](small, large, slab))
		{
			let body = play.Bodies.Get(crate);
			body.Shape = .Cooked;
			body.CollisionShape.SetId((crate == slab) ? fixture.BigHull : fixture.Hull);
		}
		play.Bodies.ResolveResources(fixture.Manager);
		play.Start();

		Test.Assert(play.Physics.SharedShapeCount == 2, "one per resource");
		Test.Assert(play.Physics.World.ShapeCount == 2);
		// Each body's mass is its own: the large crate holds eight times the volume.
		let smallBody = play.Bodies.Get(small).Body;
		let largeBody = play.Bodies.Get(large).Body;
		let smallMass = play.Physics.World.BodyMass(smallBody);
		Test.Assert(Near(play.Physics.World.BodyMass(largeBody), 8.0f * smallMass, 0.02f * 8.0f * smallMass));
		play.Step(300);
		play.Settle();
		Test.Assert(Near(play.Scene.GetWorldPosition(small).Y, 0.5f, 0.08f));
		Test.Assert(Near(play.Scene.GetWorldPosition(large).Y, 1.0f, 0.08f));
		Test.Assert(Near(play.Scene.GetWorldPosition(slab).Y, 1.0f, 0.08f), "its own shape, twice the size");

		// Still named by one crate: kept.
		play.Bodies.Remove(small);
		play.Step(2);
		Test.Assert(play.Physics.SharedShapeCount == 2);
		Test.Assert(play.Physics.World.ShapeCount == 2);
		// Named by none: let go; the other resource's stays.
		play.Bodies.Remove(large);
		play.Step(2);
		Test.Assert(play.Physics.SharedShapeCount == 1);
		Test.Assert(play.Physics.World.ShapeCount == 1);
		play.Bodies.Remove(slab);
		play.Step(2);
		Test.Assert(play.Physics.SharedShapeCount == 0);
		Test.Assert(play.Physics.World.ShapeCount == 0);
	}
}
