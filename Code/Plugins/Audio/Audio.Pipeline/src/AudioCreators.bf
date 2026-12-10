using System;
using Sedulous.Core;
using Sedulous.Content;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Audio.Pipeline;

/// The audio plugin's New Asset creators: a bus layout and a sound cue at their defaults.
static class AudioCreators
{
	public static void AddCreators(PipelinePluginServices services)
	{
		services.AddCreator(new AssetCreator("Audio Bus Layout", "Audio", typeof(AudioBusLayoutAsset), new (context) =>
			AssetCreator.CreateWritten(context.Target, context.NameOr("BusLayout"), typeof(AudioBusLayoutAsset), scope AudioBusLayoutAsset())));
		services.AddCreator(new AssetCreator("Sound Cue", "Audio", typeof(SoundCueAsset), new (context) =>
			AssetCreator.CreateWritten(context.Target, context.NameOr("SoundCue"), typeof(SoundCueAsset), scope SoundCueAsset())));
	}
}
