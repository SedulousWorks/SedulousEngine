using System;
using Sedulous.Audio.Resource;
using Sedulous.Runtime;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Audio.Pipeline;

/// Audio.Pipeline: the Pipeline part of the engine's official audio package, the part the editor
/// and the command-line tools load. Its load registers the audio assets' and the cooked records'
/// types and, where the host offers its pipeline registries, adds the clip, sound cue and bus
/// layout builders, the sound file importer and File > New's creators, each recorded and taken out
/// again when the plugin unloads.
[AlwaysInclude]
class AudioPipelinePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	static this()
	{
		PluginRegistry.Register(new AudioPipelinePart());
	}

	public override StringView PluginId => "audio";
	public override PluginPartKind Kind => .Pipeline;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		AudioPipeline.RegisterAll();
		AudioResources.RegisterAll();
		if (let pipeline = context.Find<PipelinePluginServices>())
			AddTo(pipeline);
	}

	/// What the part adds to a host's pipeline registries: the clip, sound cue and bus layout
	/// builders, the sound file importer and the creators. A test standing in for a host with the
	/// plugin enabled calls it with its own registries.
	public static void AddTo(PipelinePluginServices pipeline)
	{
		pipeline.AddBuilder(new AudioClipAssetBuilder());
		pipeline.AddBuilder(new AudioBusLayoutAssetBuilder());
		pipeline.AddBuilder(new SoundCueAssetBuilder());
		pipeline.AddImporter(new AudioFileImporter());
		AudioCreators.AddCreators(pipeline);
	}

	public override void Unload(PluginContext context)
	{
	}
}
