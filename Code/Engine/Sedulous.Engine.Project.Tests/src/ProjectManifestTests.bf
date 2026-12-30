using System;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Runtime;
using Sedulous.VFS;
using Sedulous.Engine.Project;

namespace Sedulous.Engine.Project.Tests;

/// The manifest a project and a distribution are both described by.
///
/// The [Serializable] generator walks the declaration, so what is on the wire follows from
/// the field ORDER and NAMES. These pin both, because a rename or a reorder would change
/// the document silently.
class ProjectManifestTests
{
	private const String kScratch = "scratch_engine_project";

	private static void FreshScratch()
	{
		RemoveDirectoryRecursive(kScratch);
		Test.Assert(CreateDirectory(kScratch));
	}

	/// Sorted last, so the manifests these cases write do not survive the run. A suite that
	/// leaves them behind is a suite whose output gets committed by accident.
	[Test]
	public static void ZzCleanup()
	{
		RemoveDirectoryRecursive(kScratch);
	}

	/// A version 9 manifest, which carried the old UI's theme and loading document, still opens:
	/// the two are passed by, every other setting reads (its MSAA count into the count the
	/// editor's upgrade takes), and it saves as the current version without them.
	[Test]
	public static void AVersion9ManifestStillReadsItsOldUiSettingsDropped()
	{
		FreshScratch();
		const String cVersion9 = """
			<root>
				<array name="dataVersions" count="1">
					<u64 name="type">15697994609334965484</u64>
					<u32 name="version">9</u32>
				</array>
				<object>
					<string name="name">Old</string>
					<string name="engineVersion">0.1.0</string>
					<string name="defaultSceneId">abf41c6a-3a62-4a4f-830f-47fb88f610ff</string>
					<string name="defaultScene">Scenes/Start</string>
					<string name="startupScript"/>
					<string name="nativeModule"/>
					<string name="defaultInputMapId">00000000-0000-0000-0000-000000000000</string>
					<string name="defaultBusLayoutId">00000000-0000-0000-0000-000000000000</string>
					<string name="defaultUiThemeId">11111111-1111-1111-1111-111111111111</string>
					<string name="startupScriptId">00000000-0000-0000-0000-000000000000</string>
					<string name="defaultUiFontId">23da25e1-47fe-2044-a727-d7fbcde40a8f</string>
					<string name="loadingDocumentId">22222222-2222-2222-2222-222222222222</string>
					<u32 name="renderMsaaSamples">4</u32>
				</object>
			</root>
			""";
		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(fs.Save("Project.xml", .((uint8*)cVersion9.Ptr, cVersion9.Length)) case .Ok);
		let settings = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, settings, "Project.xml") case .Ok);
		Test.Assert(settings.Name == "Old");
		Test.Assert(settings.DefaultSceneId == Guid.Parse("abf41c6a-3a62-4a4f-830f-47fb88f610ff").Get());
		Test.Assert(settings.DefaultUiFontId == Guid.Parse("23da25e1-47fe-2044-a727-d7fbcde40a8f").Get(), "after the dropped theme");
		Test.Assert(settings.MsaaSamplesBeforeLevels == 4, "after the dropped loading document");
		Test.Assert(!settings.GuiLoadingDocumentId.IsSet, "the old UI's document is not the GUI's");

		Test.Assert(ProjectManifest.Save(fs, settings, "Project.xml") case .Ok);
		let saved = scope String();
		Test.Assert(System.IO.File.ReadAllText(PathJoin(kScratch, "Project.xml", .. scope .()), saved) case .Ok);
		Test.Assert(saved.Contains("<u32 name=\"version\">19</u32>"));
		Test.Assert(!saved.Contains("defaultUiThemeId") && !saved.Contains("name=\"loadingDocumentId\""));
		Test.Assert(!saved.Contains("renderMsaaSamples"), "the count is a quality level's now");
	}

	/// A version 10 manifest naming a native module (a library path, before a game's native code
	/// was a package) still opens: the path is passed by and lost, every setting after it reads,
	/// no plugin entry stands in for it, and a save writes the manifest without it.
	[Test]
	public static void AVersion10ManifestsNativeModuleIsPassedByAndDropped()
	{
		FreshScratch();
		const String cVersion10 = """
			<root>
				<array name="dataVersions" count="1">
					<u64 name="type">15697994609334965484</u64>
					<u32 name="version">10</u32>
				</array>
				<object>
					<string name="name">Old</string>
					<string name="engineVersion">0.1.0</string>
					<string name="defaultSceneId">abf41c6a-3a62-4a4f-830f-47fb88f610ff</string>
					<string name="defaultScene">Scenes/Start</string>
					<string name="startupScript"/>
					<string name="nativeModule">Native/libOldGame.so</string>
					<string name="defaultInputMapId">7c0d2a51-0f6e-4b8e-9a3d-5e2f1c4b6a70</string>
					<string name="defaultBusLayoutId">00000000-0000-0000-0000-000000000000</string>
					<string name="startupScriptId">00000000-0000-0000-0000-000000000000</string>
					<string name="defaultUiFontId">00000000-0000-0000-0000-000000000000</string>
					<u32 name="renderMsaaSamples">2</u32>
				</object>
			</root>
			""";
		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(fs.Save("Project.xml", .((uint8*)cVersion10.Ptr, cVersion10.Length)) case .Ok);
		let settings = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, settings, "Project.xml") case .Ok);
		Test.Assert(settings.Name == "Old");
		Test.Assert(settings.DefaultInputMapId == Guid.Parse("7c0d2a51-0f6e-4b8e-9a3d-5e2f1c4b6a70").Get(), "after the dropped path");
		Test.Assert(settings.MsaaSamplesBeforeLevels == 2);
		// The path is lost, not migrated into a plugin entry; particles, terrain, navigation,
		// physics with its Jolt backend and audio with miniaudio, built in at version 10, are the
		// plugins it enables.
		Test.Assert((settings.Plugins.Count == 7) && (settings.Plugins[0].Id == "particles") && settings.Plugins[0].Path.IsEmpty,
			"the path is lost, not migrated");
		Test.Assert((settings.Plugins[1].Id == "terrain") && settings.Plugins[1].Path.IsEmpty);
		Test.Assert((settings.Plugins[2].Id == "navigation") && settings.Plugins[2].Path.IsEmpty);
		Test.Assert((settings.Plugins[3].Id == "physics_jolt") && (settings.Plugins[4].Id == "physics"));
		Test.Assert((settings.Plugins[5].Id == "audio_miniaudio") && (settings.Plugins[6].Id == "audio"));

		Test.Assert(ProjectManifest.Save(fs, settings, "Project.xml") case .Ok);
		let saved = scope String();
		Test.Assert(System.IO.File.ReadAllText(PathJoin(kScratch, "Project.xml", .. scope .()), saved) case .Ok);
		Test.Assert(saved.Contains("<u32 name=\"version\">19</u32>"));
		Test.Assert(!saved.Contains("nativeModule") && !saved.Contains("renderMsaaSamples"));
	}

	/// A manifest of version 11 or before names the run behavior startupScript and
	/// startupScriptId: it still opens with them read aside, and a save writes the run behavior by
	/// its key alone.
	[Test]
	public static void AVersion11ManifestsStartupScriptIsItsRunBehavior()
	{
		FreshScratch();
		const String cVersion11 = """
			<root>
				<array name="dataVersions" count="1">
					<u64 name="type">15697994609334965484</u64>
					<u32 name="version">11</u32>
				</array>
				<object>
					<string name="name">Old</string>
					<string name="engineVersion">0.1.0</string>
					<string name="defaultSceneId">abf41c6a-3a62-4a4f-830f-47fb88f610ff</string>
					<string name="defaultScene">Scenes/Start</string>
					<string name="startupScript">Scripts/Game</string>
					<string name="defaultInputMapId">7c0d2a51-0f6e-4b8e-9a3d-5e2f1c4b6a70</string>
					<string name="defaultBusLayoutId">00000000-0000-0000-0000-000000000000</string>
					<string name="startupScriptId">5d3e1a2b-8c4f-4e6a-9b7d-0f1e2d3c4b5a</string>
					<string name="defaultUiFontId">23da25e1-47fe-2044-a727-d7fbcde40a8f</string>
				</object>
			</root>
			""";
		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(fs.Save("Project.xml", .((uint8*)cVersion11.Ptr, cVersion11.Length)) case .Ok);
		let settings = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, settings, "Project.xml") case .Ok);
		Test.Assert(settings.RunBehaviorPathBeforeKeys == "Scripts/Game");
		Test.Assert(settings.RunBehaviorIdBeforeKeys == Guid.Parse("5d3e1a2b-8c4f-4e6a-9b7d-0f1e2d3c4b5a").Get(), "read aside, for the editor to name by its key");
		Test.Assert(settings.RunBehaviorClass.IsEmpty);
		Test.Assert(settings.DefaultUiFontId == Guid.Parse("23da25e1-47fe-2044-a727-d7fbcde40a8f").Get(), "after it");

		// Saved, it names the run behavior by its key: neither the old keys nor the asset's are written.
		settings.RunBehaviorLanguage.Set("angelscript");
		settings.RunBehaviorClass.Set("Scripts/Game.as");
		Test.Assert(ProjectManifest.Save(fs, settings, "Project.xml") case .Ok);
		let saved = scope String();
		Test.Assert(System.IO.File.ReadAllText(PathJoin(kScratch, "Project.xml", .. scope .()), saved) case .Ok);
		Test.Assert(saved.Contains("<u32 name=\"version\">19</u32>"));
		Test.Assert(!saved.Contains("startupScript"), "the old keys are not written");
		Test.Assert(!saved.Contains("runBehaviorId") && !saved.Contains("\"runBehavior\""), saved);

		let reread = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, reread, "Project.xml") case .Ok);
		Test.Assert((reread.RunBehaviorLanguage == "angelscript") && (reread.RunBehaviorClass == "Scripts/Game.as"));
		Test.Assert(reread.RunBehaviorIdBeforeKeys.IsNil);
	}

	/// A manifest of 12 to 18 names the run behavior by its asset's id (runBehaviorId) and path:
	/// the id is read aside for the editor to name by its key, the path read past.
	[Test]
	public static void AVersion18ManifestsRunBehaviorIdIsReadAside()
	{
		FreshScratch();
		const String cVersion18 = """
			<root>
				<array name="dataVersions" count="1">
					<u64 name="type">15697994609334965484</u64>
					<u32 name="version">18</u32>
				</array>
				<object>
					<string name="name">Old</string>
					<string name="engineVersion">0.1.0</string>
					<string name="defaultSceneId">abf41c6a-3a62-4a4f-830f-47fb88f610ff</string>
					<string name="defaultScene">Scenes/Start</string>
					<string name="runBehavior">Scripts/Game</string>
					<string name="defaultInputMapId">7c0d2a51-0f6e-4b8e-9a3d-5e2f1c4b6a70</string>
					<string name="runBehaviorId">5d3e1a2b-8c4f-4e6a-9b7d-0f1e2d3c4b5a</string>
					<string name="defaultUiFontId">23da25e1-47fe-2044-a727-d7fbcde40a8f</string>
				</object>
			</root>
			""";
		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(fs.Save("Project.xml", .((uint8*)cVersion18.Ptr, cVersion18.Length)) case .Ok);
		let settings = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, settings, "Project.xml") case .Ok);
		Test.Assert(settings.RunBehaviorIdBeforeKeys == Guid.Parse("5d3e1a2b-8c4f-4e6a-9b7d-0f1e2d3c4b5a").Get());
		Test.Assert(settings.RunBehaviorPathBeforeKeys == "Scripts/Game");
		Test.Assert(settings.RunBehaviorClass.IsEmpty && settings.RunBehaviorLanguage.IsEmpty);
		Test.Assert(settings.DefaultUiFontId == Guid.Parse("23da25e1-47fe-2044-a727-d7fbcde40a8f").Get(), "after it");
	}

	/// Systems left the engine for official plugins: particles at version 13, terrain (its
	/// vegetation with it) at 14, navigation at 15. A manifest written before one left had it built in and reads with
	/// its plugin enabled, once; one written since without it keeps it off, as its author chose.
	/// A plugin turned off keeps its entry, settings and platforms, saved with the manifest, and
	/// turning it on again brings them back; turning off one the project does not enable is
	/// refused, and turning one off twice keeps one entry.
	[Test]
	public static void APluginTurnedOffKeepsItsSettingsThroughASaveAndBack()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);
		let settings = scope ProjectSettings();
		let entry = settings.EnablePlugin("dialogue");
		entry.Platforms.Add(new .("Linux64"));
		let configured = "<b name=\"strict\">true</b>";
		entry.Settings.AddRange(Span<uint8>((uint8*)configured.Ptr, configured.Length));
		Test.Assert(settings.EnablePlugin("dialogue") == entry, "enabled already: the same entry");
		Test.Assert(!settings.DisablePlugin("absent"));
		Test.Assert(settings.DisablePlugin("dialogue"));
		Test.Assert(settings.FindPlugin("dialogue") == null);
		Test.Assert(ProjectManifest.Save(fs, settings, "Project.xml") case .Ok);

		let reread = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, reread, "Project.xml") case .Ok);
		Test.Assert(reread.FindPlugin("dialogue") == null, "nothing loads it");
		let kept = reread.FindDisabledPlugin("dialogue");
		Test.Assert((kept != null) && (kept.Platforms.Count == 1) && (kept.Platforms[0] == "Linux64"));
		Test.Assert(StringView((char8*)kept.Settings.Ptr, kept.Settings.Count) == configured);

		let back = reread.EnablePlugin("dialogue");
		Test.Assert(back == kept, "the kept entry, settings and all");
		Test.Assert(reread.FindDisabledPlugin("dialogue") == null);
		Test.Assert(reread.DisablePlugin("dialogue"));
		reread.EnablePlugin("dialogue");
		Test.Assert(reread.DisablePlugin("dialogue"));
		Test.Assert(reread.DisabledPlugins.Count == 1, "turned off twice: one entry kept");

		let fresh = reread.EnablePlugin("terrain");
		Test.Assert(fresh.Settings.IsEmpty && (reread.FindPlugin("terrain") == fresh), "never on before: defaults");
	}

	[Test]
	public static void AManifestFromBeforeASystemLeftTheEngineEnablesItsPlugin()
	{
		FreshScratch();
		// A manifest as version 12 wrote it: versions 13 to 16 changed no field, so the current
		// one with its version set back.
		let fs = scope NativeFileSystem(kScratch);
		{
			let fresh = scope ProjectSettings();
			fresh.Name.Set("Old");
			Test.Assert(ProjectManifest.Save(fs, fresh, "Project.xml") case .Ok);
		}
		let current = scope String();
		Test.Assert(System.IO.File.ReadAllText(PathJoin(kScratch, "Project.xml", .. scope .()), current) case .Ok);
		Test.Assert(current.Contains("<u32 name=\"version\">19</u32>"));
		let text = scope String(current);
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">12</u32>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);
		let settings = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, settings, "Project.xml") case .Ok);
		Test.Assert(settings.FindPlugin("particles") != null, "enabled: it had them built in");
		Test.Assert(settings.FindPlugin("terrain") != null, "and terrain");
		Test.Assert(settings.FindPlugin("navigation") != null, "and navigation");
		Test.Assert((settings.FindPlugin("physics") != null) && (settings.FindPlugin("physics_jolt") != null), "and physics with its backend");
		Test.Assert((settings.FindPlugin("audio") != null) && (settings.FindPlugin("audio_miniaudio") != null), "and audio with its backend");
		Test.Assert(settings.Plugins.Count == 7);

		// Saved at the current version, and read again: still once each.
		Test.Assert(ProjectManifest.Save(fs, settings, "Project.xml") case .Ok);
		let reread = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, reread, "Project.xml") case .Ok);
		Test.Assert(reread.Plugins.Count == 7);

		// A version 12 manifest that already lists them (written by a build that had the plugins)
		// keeps the one entry each.
		text.Clear();
		Test.Assert(System.IO.File.ReadAllText(PathJoin(kScratch, "Project.xml", .. scope .()), text) case .Ok);
		Test.Assert(text.Contains("<u32 name=\"version\">19</u32>") && text.Contains("particles"));
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">12</u32>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);
		let listed = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, listed, "Project.xml") case .Ok);
		Test.Assert(listed.Plugins.Count == 7, "listed already: not added twice");

		// Version 13, written after particles left and before terrain did: terrain, navigation,
		// physics and audio.
		text.Set(current);
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">13</u32>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);
		let between = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, between, "Project.xml") case .Ok);
		Test.Assert((between.Plugins.Count == 6) && (between.FindPlugin("terrain") != null) && (between.FindPlugin("navigation") != null),
			"particles were a plugin by then");

		// Version 14, written after terrain left and before navigation did: navigation, physics and
		// audio.
		text.Set(current);
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">14</u32>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);
		let later = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, later, "Project.xml") case .Ok);
		Test.Assert((later.Plugins.Count == 5) && (later.FindPlugin("navigation") != null), "terrain was a plugin by then");

		// A language is not enabled by the read: AngelScript, which left at 16, is enabled as the
		// editor opens a project whose scripts use it. The read only records its version.
		text.Set(current);
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">15</u32>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);
		let fifteen = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, fifteen, "Project.xml") case .Ok);
		Test.Assert((fifteen.Plugins.Count == 4) && (fifteen.FindPlugin("angelscript") == null), "physics and audio, still built in then");
		Test.Assert((fifteen.ReadDataVersion == 15) && fifteen.ReadBefore(16) && !fifteen.ReadBefore(15));
		Test.Assert(later.ReadDataVersion == 14);

		// Version 16, written after AngelScript left and before physics did: physics and its Jolt
		// backend, which left at 17, and audio with miniaudio.
		text.Set(current);
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">16</u32>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);
		let sixteen = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, sixteen, "Project.xml") case .Ok);
		Test.Assert((sixteen.Plugins.Count == 4) && (sixteen.FindPlugin("physics_jolt") != null) && (sixteen.FindPlugin("physics") != null));

		// Version 17, written after physics left and before audio did: audio and its miniaudio
		// backend, which left at 18.
		text.Set(current);
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">17</u32>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);
		let seventeen = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, seventeen, "Project.xml") case .Ok);
		Test.Assert((seventeen.Plugins.Count == 2) && (seventeen.FindPlugin("audio_miniaudio") != null) && (seventeen.FindPlugin("audio") != null));
		Test.Assert(fs.Save("Project.xml", .((uint8*)current.Ptr, current.Length)) case .Ok);
		let currentRead = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, currentRead, "Project.xml") case .Ok);
		Test.Assert((currentRead.ReadDataVersion == 19) && !currentRead.ReadBefore(19), "a current manifest enables no language");
		Test.Assert(currentRead.Plugins.IsEmpty, "nor physics, nor audio");

		// Turned off at the current version: they stay off.
		DeleteContainerAndItems!(reread.Plugins);
		reread.Plugins = new .();
		Test.Assert(ProjectManifest.Save(fs, reread, "Project.xml") case .Ok);
		let off = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, off, "Project.xml") case .Ok);
		Test.Assert(off.Plugins.IsEmpty, "a project written since keeps them off");
	}

	/// The plugin settings a test reads the moved bus layout into, shaped as the audio plugin's.
	class BusLayoutProbe : ISerializable
	{
		public Guid DefaultBusLayoutId = .();

		public void Serialize(ISerializer ar)
		{
			Sedulous.Core.Serialization.SerializeValue(ar, "defaultBusLayoutId", ref DefaultBusLayoutId);
		}
	}

	/// A project written before audio was a plugin kept its bus layout in the manifest: it reads
	/// into the audio plugin's settings, and is not written back. An audio entry with settings of
	/// its own keeps them.
	[Test]
	public static void AnOlderManifestsBusLayoutMovesIntoTheAudioPluginsSettings()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);
		{
			let fresh = scope ProjectSettings();
			fresh.Name.Set("Mixed");
			Test.Assert(ProjectManifest.Save(fs, fresh, "Project.xml") case .Ok);
		}
		let current = scope String();
		Test.Assert(System.IO.File.ReadAllText(PathJoin(kScratch, "Project.xml", .. scope .()), current) case .Ok);
		let layout = "6b1e9c3d-2f4a-4c5b-8d7e-1a2b3c4d5e6f";
		let text = scope String(current);
		text.Replace("<u32 name=\"version\">19</u32>", "<u32 name=\"version\">17</u32>");
		Test.Assert(text.Contains("<string name=\"defaultInputMapId\">"));
		let inputAt = text.IndexOf("<string name=\"defaultInputMapId\">");
		let after = text.IndexOf("</string>", inputAt) + "</string>".Length;
		text.Insert(after, scope $"\n\t\t<string name=\"defaultBusLayoutId\">{layout}</string>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)text.Ptr, text.Length)) case .Ok);

		let settings = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, settings, "Project.xml") case .Ok);
		let audio = settings.FindPlugin("audio");
		Test.Assert(audio != null, "enabled: it had audio built in");
		let probe = scope BusLayoutProbe();
		Test.Assert(EnabledPlugin.ReadSettings((Span<uint8>)audio.Settings, probe) case .Ok);
		Test.Assert(probe.DefaultBusLayoutId == Guid.Parse(layout).Get(), "the layout is the plugin's setting");

		// Saved: in the plugin's entry, and gone from the manifest's own settings.
		Test.Assert(ProjectManifest.Save(fs, settings, "Project.xml") case .Ok);
		let saved = scope String();
		Test.Assert(System.IO.File.ReadAllText(PathJoin(kScratch, "Project.xml", .. scope .()), saved) case .Ok);
		Test.Assert(saved.Contains("<u32 name=\"version\">19</u32>"));
		let reread = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, reread, "Project.xml") case .Ok);
		Test.Assert(!reread.BusLayoutBeforeAudioPlugin.IsSet, "not written back");
		let kept = scope BusLayoutProbe();
		Test.Assert(EnabledPlugin.ReadSettings((Span<uint8>)reread.FindPlugin("audio").Settings, kept) case .Ok);
		Test.Assert(kept.DefaultBusLayoutId == Guid.Parse(layout).Get());

		// An audio entry already holding settings (written by a build with the plugin) keeps them.
		let own = "<string name=\"defaultBusLayoutId\">00000000-0000-0000-0000-0000000000aa</string>";
		let listed = scope String(text);
		let pluginsAt = listed.IndexOf("<array name=\"plugins\" count=\"0\"/>");
		Test.Assert(pluginsAt >= 0);
		listed.Remove(pluginsAt, "<array name=\"plugins\" count=\"0\"/>".Length);
		listed.Insert(pluginsAt, scope $"<array name=\"plugins\" count=\"1\"><object><string name=\"id\">audio</string><string name=\"path\"></string><array name=\"platforms\" count=\"0\"/><object name=\"settings\">{own}</object></object></array>");
		Test.Assert(fs.Save("Project.xml", .((uint8*)listed.Ptr, listed.Length)) case .Ok);
		let withOwn = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, withOwn, "Project.xml") case .Ok);
		let ownProbe = scope BusLayoutProbe();
		Test.Assert(EnabledPlugin.ReadSettings((Span<uint8>)withOwn.FindPlugin("audio").Settings, ownProbe) case .Ok);
		Test.Assert(ownProbe.DefaultBusLayoutId == Guid.Parse("00000000-0000-0000-0000-0000000000aa").Get(), "its own, not the manifest's");
	}

	/// A copy goes through the settings' own serialization, so it carries every field, the
	/// ones added after it was written too: the two manifests are the same document. An older
	/// manifest's MSAA count is never written, so a copy carries none.
	[Test]
	public static void ACopyCarriesEverySetting()
	{
		FreshScratch();

		let from = scope ProjectSettings();
		from.Name.Set("Demo");
		from.DefaultSceneId = .(0x11223344, 0x5566, 0x7788, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x00);
		from.DefaultScene.Set("Scenes/Main");
		from.GuiLoadingDocumentId = .(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11);
		from.MsaaSamplesBeforeLevels = 4;
		from.UiFontIds.Add(.(9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9));
		from.RenderWidth = 1280;
		from.RenderHeight = 800;
		from.RenderFit = .Crop;
		from.WindowMode = .Fullscreen;
		from.WindowResizable = false;
		from.Orientation = .Landscape;
		from.PresentMode = .Immediate;

		let to = scope ProjectSettings();
		Test.Assert(ProjectManifest.Copy(from, to) case .Ok);
		Test.Assert((to.GuiLoadingDocumentId == from.GuiLoadingDocumentId) && (to.MsaaSamplesBeforeLevels == 0));
		Test.Assert((to.UiFontIds.Count == 1) && (to.RenderFit == .Crop) && (to.WindowMode == .Fullscreen) && !to.WindowResizable);
		Test.Assert(to.Orientation == .Landscape);
		Test.Assert(to.PresentMode == .Immediate);

		// Field by field, whatever fields there are: both saved, the documents the same.
		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(ProjectManifest.Save(fs, from, "from.xml") case .Ok);
		Test.Assert(ProjectManifest.Save(fs, to, "to.xml") case .Ok);
		let fromText = File.ReadAllText(scope $"{kScratch}/from.xml", .. scope .());
		let toText = File.ReadAllText(scope $"{kScratch}/to.xml", .. scope .());
		Test.Assert(!fromText.IsEmpty && (fromText == toText), "the copy is the same document");
	}

	[Test]
	public static void AManifestRoundTripsThroughTheDefaultFileName()
	{
		FreshScratch();

		let written = scope ProjectSettings();
		written.Name.Set("Demo");
		written.DefaultSceneId = .(0x11223344, 0x5566, 0x7788, 0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x00);
		written.DefaultScene.Set("Scenes/Main");
		written.RunBehaviorLanguage.Set("angelscript");
		written.RunBehaviorClass.Set("Scripts/Game.as");
		written.RenderWidth = 640;

		{
			let fs = scope NativeFileSystem(kScratch);
			Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		}

		let read = scope ProjectSettings();
		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(ProjectManifest.Load(fs, read) case .Ok);

		Test.Assert(read.Name == "Demo");
		Test.Assert(read.DefaultSceneId == written.DefaultSceneId);
		Test.Assert(read.DefaultScene == "Scenes/Main");
		Test.Assert((read.RunBehaviorLanguage == "angelscript") && (read.RunBehaviorClass == "Scripts/Game.as"));
		Test.Assert(read.RenderWidth == 640);
	}

	/// The other UI fonts round trip, and a manifest saved before they existed (no
	/// uiFontIds key) still loads, with none: every project saved until now is one.
	[Test]
	public static void TheUiFontsRoundTripAndAnOlderManifestStillLoads()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);

		let written = scope ProjectSettings();
		written.Name.Set("Fonts");
		let title = Guid.Create();
		let mono = Guid.Create();
		written.UiFontIds.Add(title);
		written.UiFontIds.Add(mono);
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
			Test.Assert((read.UiFontIds.Count == 2) && (read.UiFontIds[0] == title) && (read.UiFontIds[1] == mono));
		}

		// The same manifest as an older engine wrote it: no uiFontIds element at all.
		let path = scope $"{kScratch}/{ProjectLayout.ManifestFile}";
		let text = scope String();
		Test.Assert(File.ReadAllText(path, text) case .Ok);
		let start = text.IndexOf("<array name=\"uiFontIds\"");
		Test.Assert(start >= 0, text);
		let end = text.IndexOf("</array>", start) + "</array>".Length;
		text.Remove(start, end - start);
		Test.Assert(File.WriteAllText(path, text) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok, "an older manifest loads");
			Test.Assert((read.Name == "Fonts") && read.UiFontIds.IsEmpty);
		}
	}

	/// A project names the folders outside it that its MCP tools work in (a game's sources beside
	/// it). Set, they round trip; a manifest saved before them (no mcpFolders element) reads none.
	[Test]
	public static void TheMcpFoldersRoundTripAndAnOlderManifestReadsNone()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);

		let written = scope ProjectSettings();
		written.Name.Set("Folders");
		written.McpFolders.Add(new .("../Game"));
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
			Test.Assert((read.McpFolders.Count == 1) && (read.McpFolders[0] == "../Game"));
		}

		let path = scope $"{kScratch}/{ProjectLayout.ManifestFile}";
		let text = scope String();
		Test.Assert(File.ReadAllText(path, text) case .Ok);
		let start = text.IndexOf("<array name=\"mcpFolders\"");
		Test.Assert(start >= 0, text);
		let end = text.IndexOf("</array>", start) + "</array>".Length;
		text.Remove(start, end - start);
		Test.Assert(File.WriteAllText(path, text) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok, "an older manifest loads");
			Test.Assert((read.Name == "Folders") && read.McpFolders.IsEmpty);
		}
	}

	/// The engine GUI's sheets round trip in their order (the game's over the shared) with its
	/// loading screen, and a manifest saved before either existed still loads, with none.
	[Test]
	public static void TheGuiSheetsKeepTheirOrderWithTheGuiLoadingScreenAndAnOlderManifestStillLoads()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);

		let written = scope ProjectSettings();
		written.Name.Set("Sheets");
		let shared = Guid.Create();
		let game = Guid.Create();
		let splash = Guid.Create();
		written.GuiStyleSheetIds.Add(shared);
		written.GuiStyleSheetIds.Add(game);
		written.GuiLoadingDocumentId = splash;
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
			Test.Assert((read.GuiStyleSheetIds.Count == 2) && (read.GuiStyleSheetIds[0] == shared) && (read.GuiStyleSheetIds[1] == game));
			Test.Assert(read.GuiLoadingDocumentId == splash);
		}

		// The same manifest as an older engine wrote it: neither element.
		let path = scope $"{kScratch}/{ProjectLayout.ManifestFile}";
		let text = scope String();
		Test.Assert(File.ReadAllText(path, text) case .Ok);
		void Cut(StringView open, StringView close)
		{
			let start = text.IndexOf(open);
			Test.Assert(start >= 0, text);
			let end = text.IndexOf(close, start) + close.Length;
			text.Remove(start, end - start);
		}
		Cut("<array name=\"guiStyleSheetIds\"", "</array>");
		Cut("<string name=\"guiLoadingDocumentId\"", "</string>");
		Test.Assert(File.WriteAllText(path, text) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok, "an older manifest loads");
			Test.Assert((read.Name == "Sheets") && read.GuiStyleSheetIds.IsEmpty && !read.GuiLoadingDocumentId.IsSet);
		}
	}

	/// The quality levels and the default among them are appended: a manifest saved before them
	/// reads none (the engine's own level). Once set they keep their order, the dist copy carries
	/// them, and only a listed level is one the game may start at.
	[Test]
	public static void TheQualityLevelsKeepTheirOrderWithTheDefaultAndAnOlderManifestStillLoads()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);

		let written = scope ProjectSettings();
		written.Name.Set("Quality");
		let low = Guid.Create();
		let high = Guid.Create();
		written.QualityLevelIds.Add(low);
		written.QualityLevelIds.Add(high);
		written.DefaultQualityId = high;
		Test.Assert(written.IsQualityLevel(low) && written.IsQualityLevel(high));
		Test.Assert(!written.IsQualityLevel(Guid.Create()));
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
			Test.Assert((read.QualityLevelIds.Count == 2) && (read.QualityLevelIds[0] == low) && (read.QualityLevelIds[1] == high), "an options menu's order");
			Test.Assert(read.DefaultQualityId == high);

			let dist = scope ProjectSettings();
			Test.Assert(ProjectManifest.Copy(read, dist) case .Ok);
			Test.Assert((dist.QualityLevelIds.Count == 2) && (dist.DefaultQualityId == high), "the dist copy carries them");
		}

		// The same manifest as an older engine wrote it: neither element.
		let path = scope $"{kScratch}/{ProjectLayout.ManifestFile}";
		let text = scope String();
		Test.Assert(File.ReadAllText(path, text) case .Ok);
		void Cut(StringView open, StringView close)
		{
			let start = text.IndexOf(open);
			Test.Assert(start >= 0, text);
			let end = text.IndexOf(close, start) + close.Length;
			text.Remove(start, end - start);
		}
		Cut("<array name=\"qualityLevelIds\"", "</array>");
		Cut("<string name=\"defaultQualityId\"", "</string>");
		Test.Assert(File.WriteAllText(path, text) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok, "an older manifest loads");
			Test.Assert((read.Name == "Quality") && read.QualityLevelIds.IsEmpty && !read.DefaultQualityId.IsSet);
		}
	}

	/// The orientation is appended: a manifest an older engine wrote, without it, reads Any (the
	/// game takes the window's shape, as before), and one that says Landscape keeps it.
	[Test]
	public static void AnOlderManifestReadsAnyOrientation()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);
		let written = scope ProjectSettings();
		written.Name.Set("Turned");
		written.Orientation = .Landscape;
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
			Test.Assert(read.Orientation == .Landscape);
		}

		// The same manifest without its orientation element.
		let path = scope $"{kScratch}/{ProjectLayout.ManifestFile}";
		let text = scope String();
		Test.Assert(File.ReadAllText(path, text) case .Ok);
		let start = text.IndexOf("name=\"orientation\"");
		Test.Assert(start >= 0, text);
		let open = text.LastIndexOf('<', start);
		let end = text.IndexOf('>', text.IndexOf("</", start)) + 1;
		text.Remove(open, end - open);
		Test.Assert(!text.Contains("orientation"), text);
		Test.Assert(File.WriteAllText(path, text) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok, "an older manifest loads");
			Test.Assert((read.Name == "Turned") && (read.Orientation == .Any));
		}
	}

	/// The screen reference is appended: a manifest an older engine wrote, without it, reads none
	/// (screens in the window's own pixels), and one that names a size keeps it.
	[Test]
	public static void AnOlderManifestReadsNoScreenReference()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);
		let written = scope ProjectSettings();
		written.Name.Set("Reference");
		written.GuiReferenceWidth = 1920;
		written.GuiReferenceHeight = 1080;
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
			Test.Assert((read.GuiReferenceWidth == 1920) && (read.GuiReferenceHeight == 1080));
		}

		// The same manifest without either element.
		let path = scope $"{kScratch}/{ProjectLayout.ManifestFile}";
		let text = scope String();
		Test.Assert(File.ReadAllText(path, text) case .Ok);
		for (let key in StringView[2]("guiReferenceWidth", "guiReferenceHeight"))
		{
			let start = text.IndexOf(scope $"name=\"{key}\"");
			Test.Assert(start >= 0, text);
			let open = text.LastIndexOf('<', start);
			let end = text.IndexOf('>', text.IndexOf("</", start)) + 1;
			text.Remove(open, end - open);
		}
		Test.Assert(!text.Contains("guiReference"), text);
		Test.Assert(File.WriteAllText(path, text) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok, "an older manifest loads");
			Test.Assert((read.Name == "Reference") && (read.GuiReferenceWidth == 0) && (read.GuiReferenceHeight == 0));
		}
	}

	/// A manifest saved before the present mode reads vsync, and one that says otherwise keeps it.
	[Test]
	public static void AnOlderManifestReadsVsync()
	{
		FreshScratch();
		let fs = scope NativeFileSystem(kScratch);
		let written = scope ProjectSettings();
		Test.Assert(written.PresentMode == .Vsync, "the default");
		written.Name.Set("Uncapped");
		written.PresentMode = .Mailbox;
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
			Test.Assert(read.PresentMode == .Mailbox);
		}

		// The same manifest without its present mode element.
		let path = scope $"{kScratch}/{ProjectLayout.ManifestFile}";
		let text = scope String();
		Test.Assert(File.ReadAllText(path, text) case .Ok);
		let start = text.IndexOf("name=\"presentMode\"");
		Test.Assert(start >= 0, text);
		let open = text.LastIndexOf('<', start);
		let end = text.IndexOf('>', text.IndexOf("</", start)) + 1;
		text.Remove(open, end - open);
		Test.Assert(!text.Contains("presentMode"), text);
		Test.Assert(File.WriteAllText(path, text) case .Ok);
		{
			let read = scope ProjectSettings();
			Test.Assert(ProjectManifest.Load(fs, read) case .Ok, "an older manifest loads");
			Test.Assert((read.Name == "Uncapped") && (read.PresentMode == .Vsync));
		}
	}

	/// Every save re-stamps the engine that wrote it, so a launcher can route on it.
	[Test]
	public static void SavingStampsTheEngineVersion()
	{
		FreshScratch();

		let written = scope ProjectSettings();
		written.EngineVersion.Set("0.0.0-stale");

		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(ProjectManifest.Save(fs, written) case .Ok);
		Test.Assert(written.EngineVersion == EngineVersion.String, "re-stamped in place");

		let read = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, read) case .Ok);
		Test.Assert(read.EngineVersion == EngineVersion.String);
	}

	/// This engine's release downloads come from its own version's release, tagged with the
	/// version and its label.
	[Test]
	public static void ThisEnginesReleaseDownloadsComeFromItsOwnVersionsRelease()
	{
		Test.Assert(EngineVersion.ReleaseRepository.Contains('/')); // owner/name
		let url = EngineVersion.ReleaseDownloadUrl("samples.json", .. scope String());
		let expected = scope String()..AppendF("https://github.com/{}/releases/download/v{}/samples.json",
			EngineVersion.ReleaseRepository, EngineVersion.Display);
		Test.Assert(url == expected);
		Test.Assert(url.StartsWith("https://github.com/"));
	}

	/// The version a person reads is the compared one with the release's label, if any; the
	/// compared one stays numbers (its parts the three constants); a build names itself by it,
	/// its build number or as a local build, and its stamp.
	[Test]
	public static void TheDisplayVersionCarriesTheLabelAndABuildsIdentityItsNumberOrLocal()
	{
		let display = scope String(EngineVersion.String);
		if (!StringView(EngineVersion.Label).IsEmpty)
			display.AppendF("-{}", EngineVersion.Label);
		Test.Assert(EngineVersion.Display == display, EngineVersion.Display);
		Test.Assert(EngineVersion.String == scope String()..AppendF("{}.{}.{}", EngineVersion.Major, EngineVersion.Minor, EngineVersion.Patch));
		for (let c in EngineVersion.String.RawChars)
			Test.Assert(c.IsDigit || (c == '.'), "the compared version is numbers alone");

		Test.Assert(EngineVersion.BuildIdentity("2026-11-05T15:03:00Z", 3, .. scope .()) == scope String()..AppendF("{} (build 3, 2026-11-05T15:03:00Z)", display));
		Test.Assert(EngineVersion.BuildIdentity("2026-11-05T15:03:00Z", 0, .. scope .()) == scope String()..AppendF("{} (local build, 2026-11-05T15:03:00Z)", display));
		// This build's: its number's form, and the test executable's stamp.
		let stamp = EngineVersion.ExecutableStamp(.. scope .());
		Test.Assert(!stamp.IsEmpty && (stamp != "unknown"), "a desktop test reads its executable's time");
		Test.Assert(stamp.EndsWith('Z'));
		let identity = EngineVersion.BuildIdentity(.. scope .());
		Test.Assert(identity.StartsWith(scope String()..AppendF("{} (", display)));
		Test.Assert(identity.EndsWith(scope String()..AppendF(", {})", stamp)));
		Test.Assert(identity.Contains((EngineVersion.BuildNumber == 0) ? "(local build, " : "(build "));
		// The configuration it was compiled in: a test run's library is built checked, as Test or
		// Debug (the test project alone has TEST defined), never as a Release.
		let configuration = EngineVersion.ConfigurationName;
		Test.Assert((configuration == "Test") || (configuration == "Debug"), scope String(configuration));
	}

	/// A distribution manifest is the same payload under another name, which is the whole
	/// reason the file name is a parameter.
	[Test]
	public static void TheDistributionManifestIsTheSamePayload()
	{
		FreshScratch();

		let written = scope ProjectSettings();
		written.Name.Set("Shipped");
		written.RenderHeight = 360;

		let fs = scope NativeFileSystem(kScratch);
		Test.Assert(ProjectManifest.Save(fs, written, ProjectLayout.DistManifestFile) case .Ok);
		Test.Assert(fs.Exists(ProjectLayout.DistManifestFile));
		Test.Assert(!fs.Exists(ProjectLayout.ManifestFile), "the default name was not used");

		let read = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, read, ProjectLayout.DistManifestFile) case .Ok);
		Test.Assert(read.Name == "Shipped");
		Test.Assert(read.RenderHeight == 360);
	}

	/// An absent manifest is NotFound rather than a blank one, so a caller can tell the
	/// difference between a project with defaults and no project at all.
	[Test]
	public static void AMissingManifestIsNotFound()
	{
		FreshScratch();

		let fs = scope NativeFileSystem(kScratch);
		let read = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(fs, read) case .Err(.NotFound));
	}
}
