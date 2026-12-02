using System;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Runtime;

namespace Navigation.Tests;

/// The navigation plugin's Pipeline part: what a tool that loads it can cook and create, and what
/// leaves with it.
static class NavigationPipelinePartTests
{
	/// Loaded by a cook (which takes the Engine part beside it), the host's registries gain the
	/// zone's builder and File > New's zone; unloaded, both go.
	[Test]
	public static void ItsBuilderAndCreatorArriveAndLeaveWithThePlugin()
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

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("navigation"), report);
		Test.Assert(report.Loaded.Count == 1);
		Test.Assert(builders.Find(typeof(NavigationZoneAsset)) != null, "the zone cooks");
		Test.Assert(creators.FindByLabel("Navigation Zone") != null, "File > New offers a zone");
		Test.Assert(importers.Count == 0);

		host.Unload();
		Test.Assert((builders.Count == 0) && (creators.Count == 0));
	}

	/// The zone asset registers by name: left out, it reads back as nothing.
	[Test]
	public static void TheZoneAssetIsRegistered()
	{
		let registry = scope Sedulous.Core.Serialization.SerializableRegistry();
		NavigationPipeline.RegisterAll(registry);
		Test.Assert(registry.IsRegistered(NavigationZoneAsset.TypeId));
		Test.Assert(registry.Count == 1, "the plugin's other parts' types are theirs to register");
	}
}
