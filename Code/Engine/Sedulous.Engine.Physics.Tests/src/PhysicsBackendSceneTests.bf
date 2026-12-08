using System;
using Sedulous.Core;
using Sedulous.Engine.Physics;
using Sedulous.Physics;

namespace Sedulous.Engine.Physics.Tests;

/// A scene's world comes from the active backend.
class PhysicsBackendSceneTests
{
	/// A backend of its own id that runs Jolt's worlds, counting the worlds it makes.
	class CountingBackend : IPhysicsBackend
	{
		public int Made = 0;
		public StringView Id => "counting";
		public PhysicsFeatures Features => .();

		public IPhysicsWorld CreateWorld(PhysicsWorldSettings settings)
		{
			Made++;
			return new PhysicsWorld(settings);
		}
	}

	[Test]
	public static void AScenesWorldComesFromTheActiveBackend()
	{
		Test.Assert(PhysicsScene.ActiveBackend() != null, "the engine's own when none is");
		let before = scope String(PhysicsBackends.Active.Id);
		let counting = new CountingBackend();
		PhysicsBackends.Register(counting);
		Test.Assert(PhysicsBackends.SetActive("counting"));
		{
			let play = scope PhysicsPlayScene();
			play.AddFloor();
			play.AddBox(3.0f);
			play.Start();
			Test.Assert(counting.Made == 1);
			Test.Assert(play.Physics.World != null);
			Test.Assert(play.Physics.World.BodyCount == 2);
		}
		Test.Assert(PhysicsBackends.SetActive(before));
		Test.Assert(PhysicsBackends.Unregister("counting"));
	}
}
