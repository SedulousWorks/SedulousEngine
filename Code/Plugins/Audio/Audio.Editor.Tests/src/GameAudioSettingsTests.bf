using System;
using Sedulous.Core.Serialization;
using Sedulous.Graphics;
using Sedulous.Runtime;
using Sedulous.Runtime.Client;
using Sedulous.Shell;
using Sedulous.Settings;
using Sedulous.Engine.Audio;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Audio.Tests;

/// The editor's game audio preference is audio's: registering the audio pages offers it, it reads
/// and writes the user's editor settings, and its value reaches the audio of the host the Game tabs
/// play in, when it registers and on each change.
static class GameAudioSettingsTests
{
	class HostOnly : IApplicationHost
	{
		public SubsystemManager Subsystems { get; } = new .() ~ delete _;

		public IShell Shell => null;
		public GraphicsDevice Graphics => null;
		public RenderWindow MainRenderWindow => null;

		public RenderWindow OpenWindow(WindowSettings windowSettings, RenderWindowDesc renderDesc) => null;
		public void CloseWindow(RenderWindow window) {}
		public void RequestExit(int code = 0) {}
	}

	static EditorSettingsContribution GameAudio(EditorContext context)
	{
		for (let contribution in context.EditorSettingsContributions)
		{
			if (contribution.Category == "Game audio")
				return contribution;
		}
		return null;
	}

	[Test]
	public static void TheAudioPagesBringThePreferenceKeptInTheUsersEditorSettings()
	{
		let none = scope AssetPageServicesSource();
		let context = scope EditorContext();
		Test.Assert(!GameAudioEditorSettings.HearAllRunsPreference(context), "no store: the default");

		let store = scope Settings();
		context.UserEditorSettings = store;
		defer { context.UserEditorSettings = null; }
		Test.Assert(!GameAudioEditorSettings.HearAllRunsPreference(context), "no section: the default");

		AudioEditor.Register(context, none);
		let gameAudio = GameAudio(context);
		Test.Assert(gameAudio != null);
		Test.Assert(gameAudio.Bools.Count == 1);
		Test.Assert(!gameAudio.Bools[0].Get());
		gameAudio.Bools[0].Set(true); // what the Preferences toggle does
		Test.Assert(gameAudio.Bools[0].Get());
		Test.Assert(GameAudioEditorSettings.HearAllRunsPreference(context));
		Test.Assert(store.Find<GameAudioEditorSettings>().HearAllInstances);

		// Saved before the preference moved here, it still loads as it.
		let current = scope String();
		Test.Assert(SerializableRenames.TryCurrentName("Sedulous.Editor.Core.GameAudioEditorSettings", current));
		Test.Assert(current == typeof(GameAudioEditorSettings).GetFullName(.. scope .()));
	}

	[Test]
	public static void ThePreferenceReachesTheAudioOfTheHostTheGameTabsPlayIn()
	{
		// Registered, so the test owns the audio: deleted after the host.
		let host = new HostOnly();
		let audio = new AudioSubsystem();
		host.Subsystems.RegisterSubsystem<AudioSubsystem>(audio);
		defer { delete host; delete audio; }
		let source = scope AssetPageServicesSource(new [=host] () =>
			{
				let services = new AssetPageServices();
				services.Host = host;
				return services;
			});

		// Saved on: given to the host's audio as the pages register.
		let context = scope EditorContext();
		let store = scope Settings();
		store.Section<GameAudioEditorSettings>().HearAllInstances = true;
		context.UserEditorSettings = store;
		defer { context.UserEditorSettings = null; }
		Test.Assert(!audio.HearAllRuns);
		AudioEditor.Register(context, source);
		Test.Assert(audio.HearAllRuns);

		// Turned off in Preferences: the audio hears it at once.
		GameAudio(context).Bools[0].Set(false);
		Test.Assert(!audio.HearAllRuns);
		GameAudio(context).Bools[0].Set(true);
		Test.Assert(audio.HearAllRuns);
	}
}
