using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Physics.Resource;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;

namespace Sedulous.Engine.Physics;

/// Physics.Engine: the Engine part of the engine's official physics package, loaded by every host
/// whose project enables it. Its load registers the cooked collision shape's and physical
/// material's types in every host (a cook reads them as a player does) and, where the engine offers
/// its service, adds the body, collider, joint, character and physics managers to every scene, live
/// ones included, the physics domain (the shape's and the material's factories) and `scene.Physics`
/// with the components on the script surfaces. Every host gets the PhysicsSubsystem. A scene's
/// world comes from the active backend, which the physics.backend slot's provider registers and
/// loads first. What it adds through the service is recorded and taken out when the plugin
/// unloads; Unload takes the subsystem back, which the recording does not hold.
[AlwaysInclude]
class PhysicsEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");
	public const String cPluginId = "physics";

	static this()
	{
		PluginRegistry.Register(new PhysicsEnginePart());
	}

	public override StringView PluginId => cPluginId;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	// The managers PhysicsScene.AddPhysicsSceneManagers installs, one contribution each and in its
	// order, so each is taken out of the scenes by its own type.
	private static void InstallBodies(Scene scene) => scene.AddSystem<RigidBodyComponentManager>();
	private static void InstallColliders(Scene scene) => scene.AddSystem<ColliderComponentManager>();
	private static void InstallJoints(Scene scene) => scene.AddSystem<JointComponentManager>();
	private static void InstallCharacters(Scene scene) => scene.AddSystem<CharacterComponentManager>();
	private static void InstallScene(Scene scene) => scene.AddSystem<PhysicsSceneSystem>();

	private static void AddManager<T>(EnginePluginServices engine, StringView id, SceneModule.InstallFunction install)
	{
		var contribution = SceneModuleContribution();
		contribution.Id = id;
		contribution.Install = install;
		contribution.SystemType = TypeIdOf(typeof(T).GetFullName(.. scope .()));
		engine.AddSceneManager(contribution);
	}

	public override void Load(PluginContext context)
	{
		PhysicsResources.RegisterAll();
		if (let engine = context.Find<EnginePluginServices>())
		{
			AddManager<RigidBodyComponentManager>(engine, "physics.bodies", => InstallBodies);
			AddManager<ColliderComponentManager>(engine, "physics.colliders", => InstallColliders);
			AddManager<JointComponentManager>(engine, "physics.joints", => InstallJoints);
			AddManager<CharacterComponentManager>(engine, "physics.characters", => InstallCharacters);
			AddManager<PhysicsSceneSystem>(engine, "physics.scene", => InstallScene);
			engine.AddDomain(PhysicsDomain.Module);
			engine.AddScriptTypes(cPluginId, => PhysicsScriptSurface.Populate);
		}
		if (context.Subsystems != null)
			context.Subsystems.AddSubsystem<PhysicsSubsystem>();
	}

	public override void Unload(PluginContext context)
	{
		if (context.Subsystems != null)
			context.Subsystems.RemoveSubsystem<PhysicsSubsystem>();
	}
}

/// Physics' script types (`scene.Physics`, the components and the values they speak), which the
/// Engine part puts on the process's script surfaces while the plugin is enabled. Walked as the
/// engine's runtime surface is, from the facade and the components, so a type marked for the
/// editor (the scene's settings block) is not a script contract by being linked.
static class PhysicsScriptSurface
{
	[OnCompile(.TypeInit), Comptime]
	private static void Generate()
	{
		ScriptSurfaceWalker.Emit(typeof(Self), scope StringView[]("Sedulous.Engine.Physics.", "Sedulous.Physics."),
			scope StringView[](ScriptDomains.Runtime), .Runtime);
	}
}
