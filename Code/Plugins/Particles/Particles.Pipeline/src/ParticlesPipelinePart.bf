using System;
using Sedulous.Runtime;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Particles.Pipeline;

/// Particles.Pipeline: the Pipeline part of the engine's official particles package, the part the
/// editor and the command-line tools load. Its load registers the particle effect's asset type and,
/// where the host offers its pipeline registries, adds the effect's builder and File > New's
/// creator, each recorded and taken out again when the plugin unloads.
[AlwaysInclude]
class ParticlesPipelinePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	static this()
	{
		PluginRegistry.Register(new ParticlesPipelinePart());
	}

	public override StringView PluginId => "particles";
	public override PluginPartKind Kind => .Pipeline;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		ParticlesPipeline.RegisterAll();
		let pipeline = context.Find<PipelinePluginServices>();
		if (pipeline == null)
			return;
		pipeline.AddBuilder(new ParticleEffectAssetBuilder());
		ParticleCreators.AddCreators(pipeline);
	}
}
