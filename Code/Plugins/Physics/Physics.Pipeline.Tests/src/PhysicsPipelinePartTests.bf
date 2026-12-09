using System;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Runtime;

namespace Sedulous.Physics.Pipeline.Tests;

/// The physics plugin's Pipeline part: what a tool that loads it can cook and create, and what
/// leaves with it.
static class PhysicsPipelinePartTests
{
	/// Loaded by a cook (which takes the Engine parts beside it, the Jolt backend's first), the
	/// host's registries gain the collision shape's and the physical material's builders and File >
	/// New's two creators, and a model's import gains physics' part; unloaded, all of them go.
	[Test]
	public static void ItsBuildersCreatorsAndModelImportPartArriveAndLeaveWithThePlugin()
	{
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		let services = scope PipelinePluginServices(.(builders, importers, creators));
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Cook, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert((builders.Count == 0) && (creators.Count == 0));
		Test.Assert(Sedulous.ModelImporter.ModelImportContributors.Find(PhysicsModelContributors.cId) == null);

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("physics", "physics_jolt"), report);
		Test.Assert(report.Loaded.Count == 2);
		Test.Assert(builders.Find(typeof(CollisionShapeAsset)) != null, "the collision shape cooks");
		Test.Assert(builders.Find(typeof(PhysicalMaterialAsset)) != null);
		Test.Assert(builders.Count == 2);
		Test.Assert(importers.Count == 0, "physics imports no file of its own");
		Test.Assert(creators.FindByLabel("Collision Shape") != null, "File > New offers a collision shape");
		Test.Assert(creators.FindByLabel("Physical Material") != null);
		Test.Assert(Sedulous.ModelImporter.ModelImportContributors.Find(PhysicsModelContributors.cId) != null, "a model's collision");

		host.Unload();
		Test.Assert((builders.Count == 0) && (creators.Count == 0));
		Test.Assert(Sedulous.ModelImporter.ModelImportContributors.Find(PhysicsModelContributors.cId) == null);
		JoltPhysics.Register(); // the cook tests here stand in for a host with the backend
	}
}
