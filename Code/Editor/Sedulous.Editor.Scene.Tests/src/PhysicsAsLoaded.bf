using System;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Physics;
using Sedulous.Editor.Physics;
using Sedulous.Physics;
using Sedulous.Physics.Resource;
using Sedulous.Scene;

namespace Sedulous.Editor.Scene.Tests;

/// What loading the physics plugins does to an editor, for the scene editor's tests: the Jolt backend registered (physics_jolt's Engine part), physics' types, its
/// domain and its managers added to every scene through the scene contributions (physics' Engine
/// part), and its gizmos and inspector extras (its Editor part). The tests build their own editor,
/// with no plugin host. Once per process, however often asked; a test that touches physics asks
/// first (static constructors run in an order nothing controls, so not from one).
static class PhysicsAsLoaded
{
	private static bool sEnabled = false;

	public static void Enable()
	{
		if (sEnabled)
			return;
		sEnabled = true;
		JoltPhysics.Register();
		PhysicsResources.RegisterAll();
		EngineComposition.AddPluginDomain(PhysicsDomain.Module);
		AddManager<RigidBodyComponentManager>("physics.bodies", => InstallBodies);
		AddManager<ColliderComponentManager>("physics.colliders", => InstallColliders);
		AddManager<JointComponentManager>("physics.joints", => InstallJoints);
		AddManager<CharacterComponentManager>("physics.characters", => InstallCharacters);
		AddManager<PhysicsSceneSystem>("physics.scene", => InstallScene);
		PhysicsSceneEditor.Register();
	}

	private static void InstallBodies(Sedulous.Scene.Scene scene) => scene.AddSystem<RigidBodyComponentManager>();
	private static void InstallColliders(Sedulous.Scene.Scene scene) => scene.AddSystem<ColliderComponentManager>();
	private static void InstallJoints(Sedulous.Scene.Scene scene) => scene.AddSystem<JointComponentManager>();
	private static void InstallCharacters(Sedulous.Scene.Scene scene) => scene.AddSystem<CharacterComponentManager>();
	private static void InstallScene(Sedulous.Scene.Scene scene) => scene.AddSystem<PhysicsSceneSystem>();

	private static void AddManager<T>(StringView id, SceneModule.InstallFunction install)
	{
		var contribution = SceneModuleContribution();
		contribution.Id = id;
		contribution.Install = install;
		contribution.SystemType = TypeIdOf(typeof(T).GetFullName(.. scope .()));
		SceneModuleContributions.Global.Add(contribution);
	}
}
