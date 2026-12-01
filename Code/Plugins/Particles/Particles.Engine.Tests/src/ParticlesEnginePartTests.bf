using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Particles;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;

namespace Sedulous.Engine.Particles.Tests;

/// The particles plugin's Engine part: what a project that enables it gets, and what leaves with
/// it.
static class ParticlesEnginePartTests
{
	private static bool HasModule(StringView id)
	{
		for (let module in EngineComposition.Modules)
		{
			if (module.Id == id)
				return true;
		}
		return false;
	}

	private static uint64 ManagerType => TypeIdOf(typeof(ParticleEffectComponentManager).GetFullName(.. scope .()));

	/// Loaded, it adds the particle manager to scenes and the particles domain (the effect's
	/// factory); a host without a renderer gets no ParticleSubsystem. Unloaded, all of it goes.
	[Test]
	public static void ItsSceneManagerAndDomainArriveAndLeaveWithThePlugin()
	{
		let subsystems = scope SubsystemManager();
		let services = scope EnginePluginServices();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert(!SceneModuleContributions.Global.Contains(ManagerType), "the engine adds none of its own");
		Test.Assert(!HasModule("particles"));

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("particles"), report);
		Test.Assert(report.Loaded.Count == 1);
		Test.Assert(SceneModuleContributions.Global.Contains(ManagerType));
		Test.Assert(HasModule("particles"));
		Test.Assert(!subsystems.HasSubsystem<ParticleSubsystem>(), "no renderer to draw with");
		let scene = scope Sedulous.Scene.Scene("particles-plugin");
		SceneModuleContributions.Global.InstallAll(scene);
		Test.Assert(scene.HasSystem<ParticleEffectComponentManager>());

		host.Unload();
		Test.Assert(!SceneModuleContributions.Global.Contains(ManagerType));
		Test.Assert(!HasModule("particles"));
	}

	/// What the plugin puts on the script surfaces: `scene.Particles` and the component, whose
	/// effect a script sets by asset, never the runtime object behind it.
	[Test]
	public static void ItsScriptTypesAreTheFacadeAndTheComponent()
	{
		let surface = scope ScriptSurface();
		ParticlesScriptSurface.Populate(surface);
		let facade = surface.Find("Sedulous.Engine.Particles.ParticlesFacade");
		Test.Assert((facade != null) && (facade.Role == .SceneFacade) && (facade.DisplayName == "Particles"));
		let component = surface.Find("Sedulous.Engine.Particles.ParticleEffectComponent");
		Test.Assert((component != null) && (component.Role == .Component));
		var effect = false;
		for (let field in component.Fields)
			effect = effect || (field.Name == "Effect");
		Test.Assert(!effect, "the asset, not the runtime effect");
	}
}
