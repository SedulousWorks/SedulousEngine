using System;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Runtime;

namespace Terrain.Tests;

/// The terrain plugin's Pipeline part: what a tool that loads it can cook, import and create, and
/// what leaves with it.
static class TerrainPipelinePartTests
{
	/// Loaded by a cook (which takes the Engine part beside it), the host's registries gain the
	/// terrain's, splatmap's and mask's builders, the splatmap and mask importers and File > New's
	/// three; unloaded, all of them go.
	[Test]
	public static void ItsBuildersImportersAndCreatorsArriveAndLeaveWithThePlugin()
	{
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		let services = scope PipelinePluginServices(.(builders, importers, creators));
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Cook, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert((builders.Count == 0) && (importers.Count == 0) && (creators.Count == 0));

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("terrain", "physics", "physics_jolt"), report); // terrain depends on physics
		Test.Assert(report.Loaded.Count == 3);
		Test.Assert(builders.Find(typeof(TerrainAsset)) != null, "the terrain cooks");
		Test.Assert(builders.Find(typeof(SplatmapAsset)) != null);
		Test.Assert(builders.Find(typeof(VegetationMaskAsset)) != null);
		Test.Assert(importers.Count == 2, "the splatmap and mask importers");
		Test.Assert(creators.FindByLabel("Terrain") != null, "File > New offers a terrain");
		Test.Assert(creators.FindByLabel("Splatmap") != null);
		Test.Assert(creators.FindByLabel("Vegetation Mask") != null);

		host.Unload();
		Test.Assert((builders.Count == 0) && (importers.Count == 0) && (creators.Count == 0));
	}

	/// The plugin's authored assets register by name, the terrain, the splatmap and the mask: one
	/// left out reads back as nothing.
	[Test]
	public static void TheAuthoredAssetsAreRegistered()
	{
		let registry = scope Sedulous.Core.Serialization.SerializableRegistry();
		TerrainPipeline.RegisterAll(registry);
		VegetationPipeline.RegisterAll(registry);
		Test.Assert(registry.IsRegistered(TerrainAsset.TypeId));
		Test.Assert(registry.IsRegistered(SplatmapAsset.TypeId));
		Test.Assert(registry.IsRegistered(VegetationMaskAsset.TypeId));
	}
}
