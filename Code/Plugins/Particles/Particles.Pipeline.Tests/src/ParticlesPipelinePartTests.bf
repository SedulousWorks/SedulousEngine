using System;
using Sedulous.Particles.Pipeline;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Runtime;

namespace Sedulous.Particles.Pipeline.Tests;

/// The particles plugin's Pipeline part: what a tool that loads it can cook and create, and what
/// leaves with it.
static class ParticlesPipelinePartTests
{
	/// Loaded by a cook (which takes the Engine part beside it), the host's registries gain the effect's builder and File > New's effect; unloaded,
	/// both go.
	[Test]
	public static void ItsBuilderAndCreatorArriveAndLeaveWithThePlugin()
	{
		let builders = scope BuilderRegistry();
		let creators = scope AssetCreatorRegistry();
		let services = scope PipelinePluginServices(.(builders, null, creators));
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Cook, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert((builders.Count == 0) && (creators.Count == 0));

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("particles"), report);
		Test.Assert(report.Loaded.Count == 1);
		Test.Assert(builders.Find(typeof(ParticleEffectAsset)) != null, "the effect cooks");
		Test.Assert(creators.FindByLabel("Particle Effect") != null, "File > New offers an effect");

		host.Unload();
		Test.Assert(builders.Find(typeof(ParticleEffectAsset)) == null);
		Test.Assert(creators.Count == 0);
	}
}
