using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Render;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;
using Sedulous.Sequence;

namespace Particles;

/// Particles.Engine: the Engine part of the engine's official particles package, loaded by every
/// host whose project enables it. Its load registers the cooked effect's types in every host (a
/// cook reads them as a player does) and, where the engine offers its service, adds the particle
/// manager to every scene, live ones included, the particles domain (the effect's factory) and the
/// `scene.Particles` facade and the component on the script surfaces. A host that renders gets the
/// ParticleSubsystem, which registers its renderer. What it adds through the service is recorded
/// and taken out when the plugin unloads; Unload takes the subsystem back, which the recording
/// does not hold. The part registers itself when the program starts, so linking it is all a host
/// does; the project's entry enables it.
[AlwaysInclude]
class ParticlesEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");
	public const String cPluginId = "particles";

	static this()
	{
		PluginRegistry.Register(new ParticlesEnginePart());
	}

	public override StringView PluginId => cPluginId;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		ParticleResources.RegisterAll();
		// The particle track joins the engine's track kinds, and leaves them on unload.
		SequenceTracks.Register<ParticleSequenceTrack>();
		if (let engine = context.Find<EnginePluginServices>())
		{
			var manager = SceneModuleContribution();
			manager.Id = cPluginId;
			manager.Install = => ParticleScene.AddParticleSceneManagers;
			manager.SystemType = TypeIdOf(typeof(ParticleEffectComponentManager).GetFullName(.. scope .()));
			engine.AddSceneManager(manager);
			engine.AddDomain(ParticlesDomain.Module);
			engine.AddScriptTypes(cPluginId, => ParticlesScriptSurface.Populate);
		}
		if ((context.Subsystems != null) && (context.Subsystems.GetSubsystem<RenderSubsystem>() != null))
			context.Subsystems.AddSubsystem<ParticleSubsystem>();
	}

	public override void Unload(PluginContext context)
	{
		SequenceTracks.Unregister<ParticleSequenceTrack>();
		if (context.Subsystems != null)
			context.Subsystems.RemoveSubsystem<ParticleSubsystem>();
	}
}

/// The particles' script types (the `scene.Particles` facade, the component and the effect's
/// authoring types), which the Engine part puts on the process's script surfaces while the plugin
/// is enabled.
static class ParticlesScriptSurface
{
	[OnCompile(.TypeInit), Comptime]
	private static void Generate()
	{
		ScriptSurfaceWalker.Emit(typeof(Self), scope StringView[]("Particles."),
			scope StringView[](ScriptDomains.Runtime));
	}
}
