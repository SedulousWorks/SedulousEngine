using System;
using Sedulous.Audio;
using Sedulous.Audio.Resource;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;

namespace Sedulous.Engine.Audio;

/// Audio.Engine: the Engine part of the engine's official audio package, loaded by every host whose
/// project enables it. Its load registers the cooked clip's, cue's and bus layout's types in every
/// host (a cook reads them as a player does) and, where the engine offers its service, adds the
/// audio managers and scene system to every scene, live ones included, the audio domain (the
/// resources' factories and the sound sequence track) and `Audio` and `scene.Audio` with the
/// components on the script surfaces. Every host gets the AudioSubsystem, which plays through the
/// active backend, a backend plugin's, loaded first (audio depends on the audio.backend slot), and
/// applies the project's bus layout (the plugin's settings) when a run starts. What it adds through
/// the service is recorded and taken out when the plugin unloads; Unload takes the subsystem back,
/// which the recording does not hold.
[AlwaysInclude]
class AudioEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");
	public const String cPluginId = "audio";

	static this()
	{
		PluginRegistry.Register(new AudioEnginePart());
	}

	public override StringView PluginId => cPluginId;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	// The managers AudioScene.AddAudioSceneManagers installs, one contribution each and in its
	// order, so each is taken out of the scenes by its own type.
	private static void InstallSources(Scene scene) => scene.AddSystem<AudioSourceComponentManager>();
	private static void InstallListeners(Scene scene) => scene.AddSystem<AudioListenerComponentManager>();
	private static void InstallReverbZones(Scene scene) => scene.AddSystem<AudioReverbZoneComponentManager>();
	private static void InstallScene(Scene scene) => scene.AddSystem<AudioSceneSystem>();

	private static void AddManager<T>(EnginePluginServices engine, StringView id, SceneModule.InstallFunction install)
	{
		var contribution = SceneModuleContribution();
		contribution.Id = id;
		contribution.Install = install;
		contribution.SystemType = TypeIdOf(typeof(T).GetFullName(.. scope .()));
		engine.AddSceneManager(contribution);
	}

	public override void Load(PluginContext context)
	{
		AudioResources.RegisterAll();
		let settings = context.Settings<AudioSettings>();
		if (let engine = context.Find<EnginePluginServices>())
		{
			AddManager<AudioSourceComponentManager>(engine, "audio.sources", => InstallSources);
			AddManager<AudioListenerComponentManager>(engine, "audio.listeners", => InstallListeners);
			AddManager<AudioReverbZoneComponentManager>(engine, "audio.reverb_zones", => InstallReverbZones);
			AddManager<AudioSceneSystem>(engine, "audio.scene", => InstallScene);
			engine.AddDomain(AudioDomain.Module);
			engine.AddScriptTypes(cPluginId, => AudioScriptSurface.Populate);
		}
		if (context.Subsystems != null)
		{
			let audio = context.Subsystems.AddSubsystem<AudioSubsystem>();
			if ((audio != null) && (settings != null))
				audio.SetDefaultBusLayout(settings.DefaultBusLayoutId);
		}
	}

	public override void Unload(PluginContext context)
	{
		if (context.Subsystems != null)
			context.Subsystems.RemoveSubsystem<AudioSubsystem>();
	}
}

/// Audio's script types (`Audio`, `scene.Audio`, the components and the values they speak), which
/// the Engine part puts on the process's script surfaces while the plugin is enabled. Walked as the
/// engine's runtime surface is, from the facades and the components.
static class AudioScriptSurface
{
	[OnCompile(.TypeInit), Comptime]
	private static void Generate()
	{
		ScriptSurfaceWalker.Emit(typeof(Self), scope StringView[]("Sedulous.Engine.Audio.", "Sedulous.Audio."),
			scope StringView[](ScriptDomains.Runtime), .Runtime);
	}
}
