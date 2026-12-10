using System;
using Sedulous.Audio.Pipeline;
using Sedulous.Audio.Resource;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Integration.Mcp;

/// What loading the audio plugin's Pipeline part adds, for the tests that build their own pipeline
/// registries with no plugin host: its asset and product types, its builders, the sound file
/// importer and its creators.
static class AudioPipelineAsLoaded
{
	public static void AddTo(BuilderRegistry builders, ImporterRegistry importers, AssetCreatorRegistry creators)
	{
		AudioPipeline.RegisterAll();
		AudioResources.RegisterAll();
		let services = scope PipelinePluginServices(.(builders, importers, creators));
		AudioPipelinePart.AddTo(services);
	}
}
