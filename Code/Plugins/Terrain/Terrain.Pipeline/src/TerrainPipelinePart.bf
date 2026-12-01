using System;
using Sedulous.Runtime;
using Sedulous.Pipeline.Importer;
using Sedulous.Vegetation.Pipeline;

namespace Sedulous.Terrain.Pipeline;

/// Terrain.Pipeline: the Pipeline part of the engine's official terrain package, the part the
/// editor and the command-line tools load. Its load registers the terrain's, splatmap's and
/// vegetation mask's asset types and, where the host offers its pipeline registries, adds their
/// builders, the splatmap and mask importers and File > New's creators, each recorded and taken
/// out again when the plugin unloads.
[AlwaysInclude]
class TerrainPipelinePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	static this()
	{
		PluginRegistry.Register(new TerrainPipelinePart());
	}

	public override StringView PluginId => "terrain";
	public override PluginPartKind Kind => .Pipeline;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		TerrainPipeline.RegisterAll();
		VegetationPipeline.RegisterAll();
		let pipeline = context.Find<PipelinePluginServices>();
		if (pipeline == null)
			return;
		pipeline.AddBuilder(new TerrainAssetBuilder());
		pipeline.AddBuilder(new SplatmapAssetBuilder());
		pipeline.AddBuilder(new VegetationMaskAssetBuilder());
		pipeline.AddImporter(new SplatmapFileImporter());
		pipeline.AddImporter(new VegetationMaskFileImporter());
		TerrainCreators.AddCreators(pipeline);
		VegetationCreators.AddCreators(pipeline);
	}
}
