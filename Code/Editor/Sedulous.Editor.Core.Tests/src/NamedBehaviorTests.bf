using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Content;
using Sedulous.Script.Resource;
using Sedulous.Script.Pipeline;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core.Tests;

/// The behaviors a project names, checked against what its code provides: a missing one is named
/// with where it is and the keys closest to it, the editor's check runs again only when the code's
/// keys change, and an export naming one is refused before anything is built.
static class NamedBehaviorTests
{
	/// A language no official plugin brings, so the export's plugin checks leave its scripts be.
	private static void RegisterLanguage()
	{
		ScriptPipeline.RegisterAll();
		ScriptLanguageCooks.Register("adopted", "ad", new AdoptedLanguageCook()); // once: a second is let go
	}

	private static void AddScript(EditorProject project, StringView pathInCode)
	{
		let path = PathJoin(project.CodeRoot(.. scope .()), pathInCode, .. scope .());
		System.IO.Directory.CreateDirectory(PathParent(path, .. scope .())).IgnoreError();
		let text = "// a script\n";
		Test.Assert(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok);
	}

	/// A behavior is missing when no file or class of the code has its key in its language; a
	/// setting with no language beside it matches any. A missing one is offered the keys closest to
	/// it, a file moved into a folder first. The run behavior is named by its setting.
	[Test]
	public static void ABehaviorNoFileOrClassProvidesIsMissingWithTheNearestKeys()
	{
		RegisterLanguage();
		let fx = scope ExportProjectFixture("scratch_named_behaviors_missing");
		AddScript(fx.Project, "Pickups/Coin.ad");
		AddScript(fx.Project, "Door.ad");
		fx.Project.Settings.RunBehaviorLanguage.Set("adopted");
		fx.Project.Settings.RunBehaviorClass.Set("Gam.ad");

		let named = scope List<NamedBehavior>();
		defer { ClearAndDeleteItems!(named); }
		named.Add(new NamedBehavior("Level1, entity Coin", "adopted", "Coin.ad"));
		named.Add(new NamedBehavior("Level1, entity Gold", "adopted", "Pickups/Coin.ad"));
		named.Add(new NamedBehavior("a setting", "", "Door.ad"));
		named.Add(new NamedBehavior("Level1, entity Exit", "luau", "Door.ad"));
		NamedBehaviors.CollectSettingBehaviors(fx.Project, null, named);
		Test.Assert(named.Count == 5);
		Test.Assert(named[4].Where == "the project's setting 'runBehaviorClass'", named[4].Where);
		Test.Assert((named[4].Key.Language == "adopted") && (named[4].Key.Key == "Gam.ad"));

		let missing = scope List<MissingBehavior>();
		defer { ClearAndDeleteItems!(missing); }
		NamedBehaviors.FindMissing(fx.Project, named, missing);
		Test.Assert(missing.Count == 3);
		Test.Assert(missing[0].Where == "Level1, entity Coin");
		Test.Assert((missing[0].Nearest.Count >= 1) && (missing[0].Nearest[0] == "Pickups/Coin.ad"), "the file, moved into a folder");
		let line = NamedBehaviors.Describe(missing[0], .. scope .());
		Test.Assert(line == "Level1, entity Coin: no adopted behavior 'Coin.ad' (nearest: Pickups/Coin.ad)", line);
		Test.Assert(missing[1].Where == "Level1, entity Exit", "Door.ad is the adopted language's, not Luau's");
		Test.Assert(missing[1].Nearest.IsEmpty, "nothing of Luau's");
		Test.Assert(missing[2].Key.Key == "Gam.ad");
		Test.Assert(missing[2].Nearest.IsEmpty, "no key is near enough to offer");

		// A misspelt key is offered the one it likely meant.
		let typo = scope List<NamedBehavior>();
		defer { ClearAndDeleteItems!(typo); }
		typo.Add(new NamedBehavior("Level1, entity Exit", "adopted", "Dor.ad"));
		let near = scope List<MissingBehavior>();
		defer { ClearAndDeleteItems!(near); }
		NamedBehaviors.FindMissing(fx.Project, typo, near);
		Test.Assert((near.Count == 1) && (near[0].Nearest.Count == 1) && (near[0].Nearest[0] == "Door.ad"));
	}

	/// The check a host runs after a cook reads every scene, so it runs only when the keys the code
	/// provides changed since its last run: the first time, then after a file is added, not after a
	/// cook that changed no code.
	[Test]
	public static void TheNamedBehaviorCheckRunsAgainOnlyWhenTheCodesKeysChanged()
	{
		RegisterLanguage();
		let fx = scope ExportProjectFixture("scratch_named_behaviors_runs");
		int scans = 0;
		SceneReferenceScanner scanner = scope [&] (instance, db, outReferences) =>
			{
				scans++;
				outReferences.Behaviors.Add(new BehaviorUse(scope BehaviorClassKey("adopted", "Coin.ad"), "Gold"));
			};
		let check = scope NamedBehaviorCheck();
		let missing = scope List<MissingBehavior>();
		defer { ClearAndDeleteItems!(missing); }
		Test.Assert(check.RunIfCodeChanged(fx.Project, null, scanner, missing));
		Test.Assert(scans == 1, "the fixture's one scene");
		Test.Assert(missing.Count == 1, "no Coin.ad yet");
		ClearAndDeleteItems!(missing);
		Test.Assert(!check.RunIfCodeChanged(fx.Project, null, scanner, missing), "the code is as it was");
		Test.Assert(scans == 1);
		AddScript(fx.Project, "Coin.ad");
		Test.Assert(check.RunIfCodeChanged(fx.Project, null, scanner, missing));
		Test.Assert(scans == 2);
		Test.Assert(missing.IsEmpty);
		check.Reset();
		Test.Assert(check.RunIfCodeChanged(fx.Project, null, scanner, missing), "afresh after a reset");
	}

	/// An export whose scenes name a behavior the code does not provide is refused before anything
	/// is built, each one named with where it is; the scenes are read through the scanner the host
	/// gives.
	[Test]
	public static void AnExportNamingAMissingBehaviorIsRefusedSayingWhere()
	{
		RegisterLanguage();
		let fx = scope ExportProjectFixture("scratch_named_behaviors_export");
		AddScript(fx.Project, "Coin.ad");
		SceneReferenceScanner scanner = scope (instance, db, outReferences) =>
			{
				outReferences.Behaviors.Add(new BehaviorUse(scope BehaviorClassKey("adopted", "Coin.ad"), "Gold"));
				outReferences.Behaviors.Add(new BehaviorUse(scope BehaviorClassKey("adopted", "Coins.ad"), "Silver"));
			};
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let preset = ExportProjectFixture.HostPreset("Host", "host");
		defer delete preset;
		let refused = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, refused,
			null, true, null, scanner) case .Err(.InvalidArgument));
		Test.Assert(refused.Refusal.Contains("Scenes/Main, entity Silver: no adopted behavior 'Coins.ad' (nearest: Coin.ad)"), refused.Refusal);
		Test.Assert(!refused.Refusal.Contains("entity Gold"), "its behavior is there");
		Test.Assert(!System.IO.Directory.Exists(PathJoin(fx.OutRoot, "host", .. scope .())), "nothing was built");
	}
}
