using System;
using Sedulous.Runtime;
using Sedulous.Physics.Resource;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Physics.Pipeline;

/// Physics.Pipeline: the Pipeline part of the engine's official physics package, the part the
/// editor and the command-line tools load. Its load registers the collision shape's and the
/// physical material's asset and product types and physics' part of a model import (its collision
/// shapes and their colliders) and, where the host offers its pipeline registries, adds their
/// builders and File > New's creators, each recorded and taken out again when the plugin unloads;
/// Unload takes the model import's contributors back, which the recording does not hold. The
/// collision cook asks the active physics backend, which a backend plugin registers.
[AlwaysInclude]
class PhysicsPipelinePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	static this()
	{
		PluginRegistry.Register(new PhysicsPipelinePart());
	}

	public override StringView PluginId => "physics";
	public override PluginPartKind Kind => .Pipeline;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		PhysicsPipeline.RegisterAll();
		PhysicsResources.RegisterAll();
		PhysicsModelContributors.Register();
		let pipeline = context.Find<PipelinePluginServices>();
		if (pipeline == null)
			return;
		pipeline.AddBuilder(new CollisionShapeAssetBuilder());
		pipeline.AddBuilder(new PhysicalMaterialAssetBuilder());
		PhysicsCreators.AddCreators(pipeline);
	}

	public override void Unload(PluginContext context)
	{
		PhysicsModelContributors.Unregister();
	}
}
