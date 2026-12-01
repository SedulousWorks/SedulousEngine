using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Navigation.Resource;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;

namespace Sedulous.Engine.Navigation.Tests;

/// The navigation plugin's Engine part: what a project that enables it gets, and what leaves with it.
static class NavigationEnginePartTests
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

	/// Loaded, it adds the zone, agent and navigation managers to scenes, its domain
	/// (the zone's factory), the cooked zone's type and the subsystem. Unloaded, all of it goes but
	/// the type, which a cooked file may still name.
	[Test]
	public static void ItsSceneManagersDomainAndSubsystemArriveAndLeaveWithThePlugin()
	{
		let subsystems = scope SubsystemManager();
		let services = scope EnginePluginServices();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<NavMeshZoneComponentManager>()), "the engine adds none of its own");
		Test.Assert(!HasModule("navigation"));

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("navigation"), report);
		Test.Assert(report.Loaded.Count == 1);
		Test.Assert(SceneModuleContributions.Global.Contains(TypeOf<NavMeshZoneComponentManager>()));
		Test.Assert(SceneModuleContributions.Global.Contains(TypeOf<NavAgentComponentManager>()));
		Test.Assert(SceneModuleContributions.Global.Contains(TypeOf<NavigationSceneSystem>()));
		Test.Assert(HasModule("navigation"));
		Test.Assert(GlobalSerializableRegistry.IsRegistered(NavigationZoneSource.TypeId), "a cook reads the zone");
		Test.Assert(subsystems.HasSubsystem<NavigationSubsystem>());
		let scene = scope Sedulous.Scene.Scene("navigation-plugin");
		SceneModuleContributions.Global.InstallAll(scene);
		let zones = scene.GetSystem<NavMeshZoneComponentManager>();
		let agents = scene.GetSystem<NavAgentComponentManager>();
		let navigation = scene.GetSystem<NavigationSceneSystem>();
		Test.Assert((zones != null) && (agents != null) && (navigation != null));

		host.Unload();
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<NavMeshZoneComponentManager>()));
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<NavAgentComponentManager>()));
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<NavigationSceneSystem>()));
		Test.Assert(!HasModule("navigation"));
		Test.Assert(!subsystems.HasSubsystem<NavigationSubsystem>());
	}
}
