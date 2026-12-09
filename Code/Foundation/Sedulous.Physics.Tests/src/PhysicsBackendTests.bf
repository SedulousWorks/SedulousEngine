using System;
using Sedulous.Core;
using Sedulous.Physics;
using static Sedulous.Physics.Tests.PhysicsFixture;

namespace Sedulous.Physics.Tests;

/// Backends register by id and say what their worlds support; the first registered is active
/// until another is chosen.
class PhysicsBackendTests
{
	/// A backend of its own id that runs Jolt's worlds and claims fewer features.
	class TestBackend : IPhysicsBackend
	{
		public int Made = 0;

		public StringView Id => "test";

		public PhysicsFeatures Features
		{
			get
			{
				var features = PhysicsFeatures();
				features.JointKinds = (uint32)1 << (uint32)JointKind.Fixed;
				features.MaxHullPoints = 128;
				return features;
			}
		}

		public IPhysicsWorld CreateWorld(PhysicsWorldSettings settings)
		{
			Made++;
			return new PhysicsWorld(settings);
		}
		public bool CookConvexHull(Span<Float3> points, float tolerance, CookedShape outShape) => false;
		public bool CookTriangleMesh(Span<Float3> positions, Span<uint32> indices, Span<uint32> slots, CookedShape outShape) => false;
	}

	[Test]
	public static void BackendsRegisterByIdTheFirstIsActiveUntilAnotherIsChosen()
	{
		JoltPhysics.Register();
		JoltPhysics.Register(); // idempotent
		let jolt = PhysicsBackends.Find(JoltPhysics.BackendId);
		Test.Assert(jolt != null);
		let all = jolt.Features;
		Test.Assert(all.CharacterController && all.ContinuousCollision && all.Heightfields && all.Planes);
		Test.Assert(all.HasJoint(.Fixed) && all.HasJoint(.Distance));
		Test.Assert(all.MaxHullPoints == 0);
		let world = jolt.CreateWorld(scope PhysicsWorldSettings());
		Test.Assert(world != null);
		defer delete (Object)world;
		Test.Assert(world.BackendId == JoltPhysics.BackendId);
		Test.Assert(world.CreateBody(BoxAt!(1.0f)).IsValid);

		PhysicsBackends.Register(new TestBackend());
		Test.Assert(PhysicsBackends.Active === jolt, "still the first");
		Test.Assert(!PhysicsBackends.SetActive("missing"));
		Test.Assert(PhysicsBackends.SetActive("test"));
		let test = PhysicsBackends.Active;
		Test.Assert((test != null) && (test.Id == "test"));
		Test.Assert(test.Features.HasJoint(.Fixed));
		Test.Assert(!test.Features.HasJoint(.Hinge));
		Test.Assert(!test.Features.CharacterController);
		Test.Assert(PhysicsBackends.Unregister("test"));
		Test.Assert(PhysicsBackends.Active === jolt, "the active one gone, the first left is");
		Test.Assert(!PhysicsBackends.Unregister("test"));
	}
}
