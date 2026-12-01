using System;
using Sedulous.Runtime;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Navigation.Pipeline;

/// Navigation.Pipeline: the Pipeline part of the engine's official navigation package, the part
/// the editor and the command-line tools load. Its load registers the navigation zone's asset type
/// and, where the host offers its pipeline registries, adds its builder and File > New's creator,
/// each recorded and taken out again when the plugin unloads.
[AlwaysInclude]
class NavigationPipelinePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	static this()
	{
		PluginRegistry.Register(new NavigationPipelinePart());
	}

	public override StringView PluginId => "navigation";
	public override PluginPartKind Kind => .Pipeline;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		NavigationPipeline.RegisterAll();
		let pipeline = context.Find<PipelinePluginServices>();
		if (pipeline == null)
			return;
		pipeline.AddBuilder(new NavigationZoneAssetBuilder());
		NavigationCreators.AddCreators(pipeline);
	}
}
