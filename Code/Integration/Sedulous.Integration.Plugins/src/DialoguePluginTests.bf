using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Runtime;
using Sedulous.Engine.Project;
using Sedulous.Engine.Domain;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Run;
using Sedulous.Sequence;
using Dialogue;

namespace Sedulous.Integration.Plugins;

/// The engine's official dialogue plugin, linked here as the engine's hosts link it: its manifest
/// reads and passes the host's checks, an editor links its four parts, and a project that enables
/// it loads it: the project's settings for it read into its settings type, its domain added to the
/// engine's composition (the factories for a cooked dialogue file and cast), a runner in every run
/// whose flags live in the run's save, and all of it taken out again when it unloads.
class DialoguePluginTests
{
	const String cId = "dialogue";

	/// Dialogue depends on audio, which plays through its backend: both are enabled beside it.
	public static void EnableAudio(List<EnabledPlugin> entries)
	{
		for (let id in StringView[?]("audio_miniaudio", "audio"))
		{
			let audio = new EnabledPlugin();
			audio.Id.Set(id);
			entries.Add(audio);
		}
	}

	[Test]
	public static void TheDialoguePluginIsLinkedWithItsFourPartsAndItsManifestPassesTheChecks()
	{
		bool[PluginPartKind.Count] seen = default;
		for (let part in PluginRegistry.Parts)
		{
			if (part.PluginId != cId)
				continue;
			Test.Assert(!seen[(int)part.Kind], "one part a kind");
			seen[(int)part.Kind] = true;
			let manifest = scope PluginManifest();
			Test.Assert(PluginManifest.Read(part.ManifestXml, manifest) case .Ok);
			for (int i < PluginPartKind.Count)
				Test.Assert(manifest.HasPart((PluginPartKind)i));
			let why = scope String();
			Test.Assert(manifest.Check(EngineVersion.String, why), why);
			Test.Assert(manifest.FindPlatform(PluginHost.HostPlatform) != null, "this platform among its platforms");
		}
		for (int i < PluginPartKind.Count)
			Test.Assert(seen[i], "every kind linked, as an editor links them");
	}

	static bool HasDomain(StringView id)
	{
		for (let module in EngineComposition.Modules)
		{
			if (module.Id == id)
				return true;
		}
		return false;
	}

	static bool SourceRegistered() => GlobalSerializableRegistry.IsRegistered(TypeIdOf(typeof(DialogueSource).GetFullName(.. scope .())));

	[Test]
	public static void AProjectThatEnablesDialogueLoadsItItsSettingsReadFromTheProjectsEntryItsDomainAddedAndARunnerInEveryRun()
	{
		let chosen = scope DialogueSettings();
		chosen.ProvidedFlags.Add(new .("seen_*"));
		chosen.StockBox = true;
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		EnableAudio(entries);
		let entry = new EnabledPlugin();
		entry.Id.Set(cId);
		Test.Assert(EnabledPlugin.WriteSettings(chosen, entry.Settings) case .Ok);
		entries.Add(entry);

		SequenceTracks.Unregister<DialogueLineTrack>(); // what another test registered by hand
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Player, EngineVersion.String);
		let engineServices = scope EnginePluginServices();
		Test.Assert(engineServices.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		host.Load((Span<EnabledPlugin>)entries, scope .());
		Test.Assert(host.IsLoaded(cId));
		let held = host.Settings(cId) as DialogueSettings;
		Test.Assert(held != null, "the plugin's settings, read into its type");
		Test.Assert(host.SettingsRead(cId));
		Test.Assert((held.ProvidedFlags.Count == 1) && (held.ProvidedFlags[0] == "seen_*"));
		Test.Assert(held.StockBox);
		Test.Assert(held.FlagPrefix == "flag.", "what the entry left out keeps its default");
		// The domain: its resource types, which the composition builds the factories from.
		Test.Assert(HasDomain(cId));
		Test.Assert(SourceRegistered());
		Test.Assert(SequenceTracks.IsRegistered(typeof(DialogueLineTrack)), "its track kind");

		// Every run gets a runner. Its flags go in the store the game gives it, under the settings'
		// prefix, and nowhere else: before it is given one they last the run only.
		{
			let run = scope ApplicationRun();
			let folder = "scratch_dialogue_saves";
			RemoveDirectoryRecursive(folder);
			defer RemoveDirectoryRecursive(folder);
			run.SetSavesFolder(folder);
			let saves = run.Saves;
			let runner = run.Get<DialogueRunService>();
			Test.Assert(runner != null);
			Test.Assert(!runner.IsPlaying);
			runner.SetFlag("before", true);
			Test.Assert(runner.Flag("before"), "kept for the run");
			Test.Assert(!saves.Global.Values.Has("flag.before"));

			let slot = saves.OpenSlot("1");
			Test.Assert(!runner.UseSave(saves.StoreOf(saves.ReadSlot("1"))), "a slot read is refused");
			Test.Assert(!runner.UseSave(scope RunSaves().StoreOf(.(1))), "another run's store is refused");
			Test.Assert(runner.UseSave(saves.StoreOf(slot)));
			Test.Assert(!runner.Flag("before"), "the run's scratch is no playthrough's");
			runner.SetFlag("met_keeper", true);
			Test.Assert(saves.Resolve(slot).Values.GetBool("flag.met_keeper", false));
			Test.Assert(!saves.Global.Values.Has("flag.met_keeper"));
			Test.Assert(runner.Flag("met_keeper"));

			// A slot closed leaves the runner with no store: scratch again, never the global store.
			saves.CloseSlot();
			Test.Assert(!runner.Flag("before"), "the scratch went when the store was given");
			runner.SetFlag("after", true);
			Test.Assert(!saves.Global.Values.Has("flag.after"));
			Test.Assert(runner.UseSave(saves.StoreOf(saves.GlobalHandle)), "a game with one save");
			runner.SetFlag("met_keeper", true);
			Test.Assert(saves.Global.Values.GetBool("flag.met_keeper", false));
			Test.Assert(saves.Global.HasChanges);
			Test.Assert(!runner.Resume(), "nothing saved to resume");
			Test.Assert(!runner.Play(.(), "gate"), "no such file: refused");
		}
		let live = scope ApplicationRun();
		Test.Assert(live.Get<DialogueRunService>() != null);

		host.Unload();
		Test.Assert(live.Get<DialogueRunService>() == null, "its code is going: out of the live run");
		Test.Assert(!host.IsLoaded(cId));
		Test.Assert(!HasDomain(cId), "taken out with the plugin");
		Test.Assert(!SequenceTracks.IsRegistered(typeof(DialogueLineTrack)), "its track kind too");
		Test.Assert(!SourceRegistered());
	}

	[Test]
	public static void AHostWithoutTheEnginesServiceStillRegistersTheCookedTypesAndAddsNoDomain()
	{
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		EnableAudio(entries);
		let entry = new EnabledPlugin();
		entry.Id.Set(cId);
		entries.Add(entry);

		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Player, EngineVersion.String);
		Test.Assert(host.AddRegistered() case .Ok);
		host.Load((Span<EnabledPlugin>)entries, scope .());
		Test.Assert(host.IsLoaded(cId));
		Test.Assert(!HasDomain(cId), "no engine service, no domain");
		Test.Assert(SourceRegistered(), "the cooked types all the same");
		host.Unload();
		Test.Assert(!SourceRegistered());
	}
}
