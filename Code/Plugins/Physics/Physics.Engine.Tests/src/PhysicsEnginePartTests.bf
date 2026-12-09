using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Physics;
using Sedulous.Runtime;
using Sedulous.Scene;

namespace Sedulous.Engine.Physics.Tests;

/// The physics plugins' Engine parts: what a project that enables them gets, what physics refuses
/// without a backend, and what leaves with them.
static class PhysicsEnginePartTests
{
	private static bool HasModule(StringView id)
	{
		for (let module in EngineComposition.Modules)
		{
			if (module.Id == id)
				return true;
		}
		return false;
	}

	private static uint64 TypeOf<T>() => TypeIdOf(typeof(T).GetFullName(.. scope .()));

	/// A backend registered before Jolt's plugin loads, so the plugin's choosing Jolt is seen.
	class EarlierBackend : IPhysicsBackend
	{
		public StringView Id => "earlier";
		public PhysicsFeatures Features => .();
		public IPhysicsWorld CreateWorld(PhysicsWorldSettings settings) => null;
		public bool CookConvexHull(Span<Float3> points, float tolerance, CookedShape outShape) => false;
		public bool CookTriangleMesh(Span<Float3> positions, Span<uint32> indices, Span<uint32> slots, CookedShape outShape) => false;
	}

	/// Physics needs a provider of physics.backend: alone, it is refused saying so and adds nothing.
	[Test]
	public static void PhysicsAloneIsRefusedForWantOfABackend()
	{
		JoltPhysics.Unregister(); // as a host starts: no backend until a plugin brings one
		defer JoltPhysics.Register();
		let subsystems = scope SubsystemManager();
		let services = scope EnginePluginServices();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("physics"), report);
		Test.Assert(report.Loaded.IsEmpty);
		let refusal = report.FindRefusal("physics");
		Test.Assert((refusal != null) && refusal.Reason.Contains("needs a provider of 'physics.backend', and none is enabled"));
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<RigidBodyComponentManager>()));
		Test.Assert(!subsystems.HasSubsystem<PhysicsSubsystem>());
		host.Unload();
	}

	/// Loaded, Jolt first: the backend registered and active, the body, collider, joint, character
	/// and scene managers added to scenes, the physics domain, the subsystem. Unloaded, all of it
	/// goes, the backend with it.
	[Test]
	public static void TheBackendLoadsFirstAndPhysicsAddsItsManagersDomainAndSubsystem()
	{
		JoltPhysics.Unregister();
		defer JoltPhysics.Register();
		PhysicsBackends.Register(new EarlierBackend());
		defer PhysicsBackends.Unregister("earlier");
		let subsystems = scope SubsystemManager();
		let services = scope EnginePluginServices();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<RigidBodyComponentManager>()), "the engine adds none of its own");
		Test.Assert(!HasModule("physics"));

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("physics", "physics_jolt"), report); // listed dependent first
		Test.Assert(report.Refused.IsEmpty);
		Test.Assert((report.Loaded.Count == 2) && (report.Loaded[0] == "physics_jolt") && (report.Loaded[1] == "physics"));
		Test.Assert((PhysicsBackends.Active != null) && (PhysicsBackends.Active.Id == JoltPhysics.BackendId), "the plugin's backend is the active one");
		for (let type in scope uint64[](TypeOf<RigidBodyComponentManager>(), TypeOf<ColliderComponentManager>(),
			TypeOf<JointComponentManager>(), TypeOf<CharacterComponentManager>(), TypeOf<PhysicsSceneSystem>()))
			Test.Assert(SceneModuleContributions.Global.Contains(type));
		Test.Assert(HasModule("physics"));
		Test.Assert(subsystems.HasSubsystem<PhysicsSubsystem>());
		let scene = scope Sedulous.Scene.Scene("physics-plugin");
		SceneModuleContributions.Global.InstallAll(scene);
		Test.Assert(scene.HasSystem<RigidBodyComponentManager>() && scene.HasSystem<PhysicsSceneSystem>());

		host.Unload();
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<RigidBodyComponentManager>()));
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<PhysicsSceneSystem>()));
		Test.Assert(!HasModule("physics"));
		Test.Assert(!subsystems.HasSubsystem<PhysicsSubsystem>());
		Test.Assert(PhysicsBackends.Find(JoltPhysics.BackendId) == null, "the backend left with its plugin");
	}
}
