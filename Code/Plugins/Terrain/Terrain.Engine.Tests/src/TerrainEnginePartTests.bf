using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;

namespace Terrain.Tests;

/// The terrain plugin's Engine part: what a project that enables it gets, and what leaves with it.
static class TerrainEnginePartTests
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

	/// Loaded, it adds the terrain and vegetation managers to scenes and their domains (the
	/// factories); a host without a renderer gets neither subsystem. Unloaded, all of it goes. It
	/// depends on physics, which needs a backend: all three are enabled.
	[Test]
	public static void ItsSceneManagersAndDomainsArriveAndLeaveWithThePlugin()
	{
		let subsystems = scope SubsystemManager();
		let services = scope EnginePluginServices();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<TerrainComponentManager>()), "the engine adds none of its own");
		Test.Assert(!HasModule("terrain") && !HasModule("vegetation"));

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("terrain", "physics", "physics_jolt"), report);
		Test.Assert(report.Loaded.Count == 3);
		Test.Assert((report.Loaded[0] == "physics_jolt") && (report.Loaded[1] == "physics") && (report.Loaded[2] == "terrain"), "physics first");
		Test.Assert(SceneModuleContributions.Global.Contains(TypeOf<TerrainComponentManager>()));
		Test.Assert(SceneModuleContributions.Global.Contains(TypeOf<TerrainVegetationComponentManager>()));
		Test.Assert(HasModule("terrain") && HasModule("vegetation"));
		Test.Assert(!subsystems.HasSubsystem<TerrainSubsystem>() && !subsystems.HasSubsystem<VegetationSubsystem>(), "no renderer to draw with");
		let scene = scope Sedulous.Scene.Scene("terrain-plugin");
		SceneModuleContributions.Global.InstallAll(scene);
		Test.Assert(scene.HasSystem<TerrainComponentManager>());
		Test.Assert(scene.HasSystem<TerrainVegetationComponentManager>());

		host.Unload();
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<TerrainComponentManager>()));
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<TerrainVegetationComponentManager>()));
		Test.Assert(!HasModule("terrain") && !HasModule("vegetation"));
	}

	/// What the plugin puts on the script surfaces: the terrain component, its terrain set by asset.
	[Test]
	public static void ItsScriptTypesAreTheTerrainComponent()
	{
		let surface = scope ScriptSurface();
		TerrainScriptSurface.Populate(surface);
		let component = surface.Find("Terrain.TerrainComponent");
		Test.Assert((component != null) && (component.Role == .Component));
		var terrain = false;
		for (let field in component.Fields)
			terrain = terrain || (field.Name == "Terrain");
		Test.Assert(terrain);
	}
}
