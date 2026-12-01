using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Render;
using Sedulous.Engine.Vegetation;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;
using Sedulous.Terrain.Resource;
using Sedulous.Vegetation.Resource;

namespace Sedulous.Engine.Terrain;

/// Terrain.Engine: the Engine part of the engine's official terrain package, its vegetation with
/// it, loaded by every host whose project enables it. Its load registers the cooked terrain's,
/// splatmap's and vegetation mask's types in every host (a cook reads them as a player does) and,
/// where the engine offers its service, adds the terrain and vegetation managers to every scene,
/// live ones included, their domains (the factories) and the terrain component on the script
/// surfaces. A host that renders gets TerrainSubsystem and VegetationSubsystem, which register
/// the terrain renderer and each scene's providers. What it adds through the service is recorded
/// and taken out when the plugin unloads; Unload takes the subsystems back, which the recording
/// does not hold. The part registers itself when the program starts, so linking it is all a host
/// does; the project's entry enables it. The heightfield a terrain stands on stays the engine's.
[AlwaysInclude]
class TerrainEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");
	public const String cPluginId = "terrain";

	static this()
	{
		PluginRegistry.Register(new TerrainEnginePart());
	}

	public override StringView PluginId => cPluginId;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		TerrainResources.RegisterAll();
		VegetationResources.RegisterAll();
		if (let engine = context.Find<EnginePluginServices>())
		{
			var terrain = SceneModuleContribution();
			terrain.Id = "terrain";
			terrain.Install = => TerrainScene.AddTerrainSceneManagers;
			terrain.SystemType = TypeIdOf(typeof(TerrainComponentManager).GetFullName(.. scope .()));
			engine.AddSceneManager(terrain);
			var vegetation = SceneModuleContribution();
			vegetation.Id = "vegetation";
			vegetation.Install = => VegetationScene.AddVegetationSceneManagers;
			vegetation.SystemType = TypeIdOf(typeof(TerrainVegetationComponentManager).GetFullName(.. scope .()));
			engine.AddSceneManager(vegetation);
			engine.AddDomain(TerrainDomain.Module);
			engine.AddDomain(VegetationDomain.Module);
			engine.AddScriptTypes(cPluginId, => TerrainScriptSurface.Populate);
		}
		if ((context.Subsystems != null) && (context.Subsystems.GetSubsystem<RenderSubsystem>() != null))
		{
			context.Subsystems.AddSubsystem<TerrainSubsystem>();
			// Vegetation scatters onto that terrain and emits instanced sets through the mesh
			// renderer, so it follows terrain.
			context.Subsystems.AddSubsystem<VegetationSubsystem>();
		}
	}

	public override void Unload(PluginContext context)
	{
		if (context.Subsystems != null)
		{
			context.Subsystems.RemoveSubsystem<VegetationSubsystem>();
			context.Subsystems.RemoveSubsystem<TerrainSubsystem>();
		}
	}
}

/// The terrain's script types (the terrain component), which the Engine part puts on the process's
/// script surfaces while the plugin is enabled.
static class TerrainScriptSurface
{
	[OnCompile(.TypeInit), Comptime]
	private static void Generate()
	{
		ScriptSurfaceWalker.Emit(typeof(Self), scope StringView[]("Sedulous.Engine.Terrain.", "Sedulous.Engine.Vegetation."),
			scope StringView[](ScriptDomains.Runtime));
	}
}
