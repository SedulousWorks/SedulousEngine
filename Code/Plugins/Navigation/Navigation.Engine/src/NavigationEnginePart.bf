using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Navigation.Resource;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;

namespace Sedulous.Engine.Navigation;

/// Navigation.Engine: the Engine part of the engine's official navigation package, loaded by
/// every host whose project enables it. Its load registers the cooked navigation zone's type in
/// every host (a cook reads it as a player does) and, where the engine offers its service, adds
/// the zone, agent and navigation managers to every scene, live ones included, the navigation
/// domain (the zone's factory) and the navigation types on the script surfaces. Every host with a
/// run gets the NavigationSubsystem. What it adds through the service is recorded and taken out
/// when the plugin unloads; Unload takes the subsystem back, which the recording does not hold.
[AlwaysInclude]
class NavigationEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");
	public const String cPluginId = "navigation";

	static this()
	{
		PluginRegistry.Register(new NavigationEnginePart());
	}

	public override StringView PluginId => cPluginId;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	// The managers NavigationScene.AddNavigationSceneManagers installs, one contribution each and
	// in its order, so each is taken out of the scenes by its own type.
	private static void InstallZones(Scene scene) => scene.AddSystem<NavMeshZoneComponentManager>();
	private static void InstallAgents(Scene scene) => scene.AddSystem<NavAgentComponentManager>();
	private static void InstallScene(Scene scene) => scene.AddSystem<NavigationSceneSystem>();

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
		NavigationResources.RegisterAll();
		if (let engine = context.Find<EnginePluginServices>())
		{
			AddManager<NavMeshZoneComponentManager>(engine, "navigation.zones", => InstallZones);
			AddManager<NavAgentComponentManager>(engine, "navigation.agents", => InstallAgents);
			AddManager<NavigationSceneSystem>(engine, "navigation.scene", => InstallScene);
			engine.AddDomain(NavigationDomain.Module);
			engine.AddScriptTypes(cPluginId, => NavigationScriptSurface.Populate);
		}
		if (context.Subsystems != null)
			context.Subsystems.AddSubsystem<NavigationSubsystem>();
	}

	public override void Unload(PluginContext context)
	{
		if (context.Subsystems != null)
			context.Subsystems.RemoveSubsystem<NavigationSubsystem>();
	}
}

/// The navigation's script types (the agent component and the states it reports), which the
/// Engine part puts on the process's script surfaces while the plugin is enabled. Walked as the
/// engine's runtime surface is, from the component, so a type marked for the editor (the scene's
/// settings block) is not a script contract by being linked.
static class NavigationScriptSurface
{
	[OnCompile(.TypeInit), Comptime]
	private static void Generate()
	{
		ScriptSurfaceWalker.Emit(typeof(Self), scope StringView[]("Sedulous.Engine.Navigation.", "Sedulous.Navigation."),
			scope StringView[](ScriptDomains.Runtime), .Runtime);
	}
}
