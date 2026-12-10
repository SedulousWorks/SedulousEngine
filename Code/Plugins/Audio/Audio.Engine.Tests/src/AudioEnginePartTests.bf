using System;
using System.Collections;
using Sedulous.Audio;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Runtime;
using Sedulous.Scene;

namespace Sedulous.Engine.Audio.Tests;

/// The audio plugins' Engine parts: what a project that enables them gets, what audio refuses
/// without a backend, and what leaves with them.
static class AudioEnginePartTests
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

	private static uint64 TypeOf<T>() => TypeIdOf(typeof(T).GetFullName(.. scope .()));

	/// A backend registered before miniaudio's plugin loads, so the plugin's choosing miniaudio is
	/// seen.
	class EarlierBackend : IAudioBackend
	{
		public override StringView Id => "earlier";
		public override AudioFeatures Features => .();
		public override IAudioOutput CreateOutput(AudioOutputSettings settings) => null;
	}

	/// Audio needs a provider of audio.backend: alone, it is refused saying so and adds nothing.
	[Test]
	public static void AudioAloneIsRefusedForWantOfABackend()
	{
		MiniaudioAudioBackend.Unregister(); // as a host starts: no backend until a plugin brings one
		defer MiniaudioAudioBackend.Register();
		let subsystems = scope SubsystemManager();
		let services = scope EnginePluginServices();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("audio"), report);
		Test.Assert(report.Loaded.IsEmpty);
		let refusal = report.FindRefusal("audio");
		Test.Assert((refusal != null) && refusal.Reason.Contains("needs a provider of 'audio.backend', and none is enabled"));
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<AudioSourceComponentManager>()));
		Test.Assert(!subsystems.HasSubsystem<AudioSubsystem>());
		host.Unload();
	}

	/// Loaded, miniaudio first: the backend registered and active, the source, listener, reverb zone
	/// and scene managers added to scenes, the audio domain, the subsystem with the project's bus
	/// layout from the plugin's settings. Unloaded, all of it goes, the backend with it.
	[Test]
	public static void TheBackendLoadsFirstAndAudioAddsItsManagersDomainAndSubsystem()
	{
		MiniaudioAudioBackend.Unregister();
		defer MiniaudioAudioBackend.Register();
		AudioBackends.Register(new EarlierBackend());
		defer AudioBackends.Unregister("earlier");
		let subsystems = scope SubsystemManager();
		let services = scope EnginePluginServices();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<AudioSourceComponentManager>()), "the engine adds none of its own");
		Test.Assert(!HasModule("audio"));

		let layout = Guid.Parse("6b1e9c3d-2f4a-4c5b-8d7e-1a2b3c4d5e6f").Get();
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		let audio = new EnabledPlugin(); // listed dependent first
		audio.Id.Set("audio");
		let settings = scope AudioSettings();
		settings.DefaultBusLayoutId = layout;
		Test.Assert(EnabledPlugin.WriteSettings(settings, audio.Settings) case .Ok);
		entries.Add(audio);
		let backend = new EnabledPlugin();
		backend.Id.Set("audio_miniaudio");
		entries.Add(backend);

		let report = scope PluginLoadReport();
		host.Load((Span<EnabledPlugin>)entries, report);
		Test.Assert(report.Refused.IsEmpty);
		Test.Assert((report.Loaded.Count == 2) && (report.Loaded[0] == "audio_miniaudio") && (report.Loaded[1] == "audio"));
		Test.Assert((AudioBackends.Active != null) && (AudioBackends.Active.Id == MiniaudioAudioBackend.Id), "the plugin's backend is the active one");
		for (let type in scope uint64[](TypeOf<AudioSourceComponentManager>(), TypeOf<AudioListenerComponentManager>(),
			TypeOf<AudioReverbZoneComponentManager>(), TypeOf<AudioSceneSystem>()))
			Test.Assert(SceneModuleContributions.Global.Contains(type));
		Test.Assert(HasModule("audio"));
		let added = subsystems.GetSubsystem<AudioSubsystem>();
		Test.Assert(added != null);
		Test.Assert(added.DefaultBusLayout == layout, "the plugin's setting, applied as a run starts");
		let scene = scope Sedulous.Scene.Scene("audio-plugin");
		SceneModuleContributions.Global.InstallAll(scene);
		Test.Assert(scene.HasSystem<AudioSourceComponentManager>() && scene.HasSystem<AudioSceneSystem>());

		host.Unload();
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<AudioSourceComponentManager>()));
		Test.Assert(!SceneModuleContributions.Global.Contains(TypeOf<AudioSceneSystem>()));
		Test.Assert(!HasModule("audio"));
		Test.Assert(!subsystems.HasSubsystem<AudioSubsystem>());
		Test.Assert(AudioBackends.Find(MiniaudioAudioBackend.Id) == null, "the backend left with its plugin");
	}
}
