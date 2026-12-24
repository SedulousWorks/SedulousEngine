using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Content;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.VFS;
using Sedulous.Script.Pipeline;

namespace Sedulous.Editor.Core.Tests;

/// The cook service: the mutation lock defers structural work, and a real project cooks
/// through the three phases on a background worker with the badges and the hot reload list
/// following.
static class EditorCookServiceTests
{
	[Test]
	public static void TheExternalMutationLockDefersRunWhenIdleUntilReleased()
	{
		// The app wires it to the job service: a background export reads the databases from
		// its worker, so structural mutations defer exactly as during a cook.
		let cook = scope EditorCookService();
		bool busy = false;
		cook.ExternalMutationLock = new [&busy]() => busy;
		Test.Assert(!cook.MutationLocked);
		int ran = 0;
		cook.RunWhenIdle(new [&ran]() => { ran++; });
		Test.Assert(ran == 1, "unlocked runs immediately");
		busy = true;
		Test.Assert(cook.MutationLocked);
		cook.RunWhenIdle(new [&ran]() => { ran++; });
		Test.Assert(ran == 1, "locked defers");
		cook.Update();
		Test.Assert(ran == 1, "still locked");
		busy = false;
		cook.Update();
		Test.Assert(ran == 2, "released: the deferred action replays");
	}

	/// Pumps until the cook is idle; bounded so a hang fails.
	private static void PumpUntilIdle(EditorCookService cook, List<String> lines)
	{
		// By time, not by a count of spins: a script's cook compiles it against the whole script
		// surface, which took 0.86 s on a machine where four million spins took less.
		let watch = scope System.Diagnostics.Stopwatch(true);
		while (!cook.IsIdle && (watch.ElapsedMilliseconds < 60000))
			cook.Update(scope [&](line) => { lines.Add(new String(line)); });
		cook.Update(scope [&](line) => { lines.Add(new String(line)); });
	}

	/// Code cooks from the files under Code/: a code asset an older project kept is passed by,
	/// neither cooked, failed nor skipped, until the project names its behaviors by key and
	/// removes it.
	[Test]
	public static void ACodeAssetAnOlderProjectKeptIsPassedBy()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_editor_cook_skipped", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Skipped", Span<StringView>()) case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		Sedulous.Script.Pipeline.ScriptPipeline.RegisterAll();
		Sedulous.Script.Resource.ScriptResources.RegisterAll();
		let text = "anything\n";
		Test.Assert(WriteFile(PathJoin(project.SourcesRoot(.. scope .()), "lost.lost", .. scope .()), .((uint8*)text.Ptr, text.Length)) case .Ok);
		let instance = project.SourceDb.RootGroup.CreateInstance("Lost", typeof(Sedulous.Script.Pipeline.ScriptClassAsset).GetFullName(.. scope .()));
		let script = scope Sedulous.Script.Pipeline.ScriptClassAsset();
		script.FileName.Set("lost.lost");
		script.Language.Set("lostlang");
		Test.Assert(instance.WriteObject(script) case .Ok);

		let builders = scope BuilderRegistry();
		builders.Register(new Sedulous.Script.Pipeline.ScriptClassAssetBuilder());
		let cook = scope EditorCookService();
		cook.Initialize(project, builders);
		Test.Assert(cook.IsReady);
		let lines = scope List<String>();
		defer { ClearAndDeleteItems(lines); }
		cook.RequestCook();
		PumpUntilIdle(cook, lines);
		let summary = cook.LastCookSummary;
		Test.Assert((summary.Cooked == 0) && (summary.Skipped == 0) && (summary.Failed == 0),
			scope $"{summary.Cooked} cooked, {summary.Skipped} skipped, {summary.Failed} failed");
		Test.Assert(project.CookedDb.GetInstance(instance.Id) == null);
	}

	[Test]
	public static void AProjectCooksOnTheWorkerAndTheBadgesFollow()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_editor_cook_service", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Cook") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		// The script's language, its cook registered as the angelscript plugin registers it (this
		// host loads no plugins).
		AngelScript.AngelScriptCook.Register(Sedulous.Script.Pipeline.ScriptLanguageCooks.CookSurface);
		let builders = scope BuilderRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllImporters(importers);

		// A vector image dropped in through its importer: buildable, so it has a badge.
		let dropped = PathJoin(dir, "Badge.svg", .. scope .());
		File.WriteAllText(dropped, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\"><rect width=\"4\" height=\"4\" fill=\"#f00\"/></svg>\n").IgnoreError();
		let context = scope ImportContext(project.SourcesMount);
		let imported = importers.FindFor("svg").Import(dropped, context, project.SourceDb.RootGroup, null, null, null);
		Test.Assert(imported case .Ok);
		let instance = imported.Value;
		let scene = project.SourceDb.RootGroup.CreateInstance("level", "Sedulous.Scene.Resource.SceneDocument");

		let cook = scope EditorCookService();
		Test.Assert(!cook.IsReady);
		cook.Initialize(project, builders);
		Test.Assert(cook.IsReady && cook.IsIdle);
		Test.Assert(cook.BadgeFor(instance) == .Missing, "never cooked");
		Test.Assert(cook.BadgeFor(scene) == .NoBuilder, "a scene stages, it does not cook");
		Test.Assert(cook.RecipeHashFor(instance.Id) == 0);

		int finished = 0;
		cook.OnCookFinished = new [&finished]() => { finished++; };
		let lines = scope List<String>();
		defer { ClearAndDeleteItems(lines); }
		cook.RequestCook();
		Test.Assert(cook.IsCooking && cook.MutationLocked && !cook.IsIdle);
		// A structural mutation while cooking defers; a second request is remembered.
		int deferred = 0;
		cook.RunWhenIdle(new [&deferred]() => { deferred++; });
		cook.RequestCook();
		Test.Assert(deferred == 0);
		PumpUntilIdle(cook, lines);

		Test.Assert(finished == 2, scope $"the remembered request re-issued: {finished} finishes");
		Test.Assert(deferred == 1, "the deferred mutation ran once the lock released");
		Test.Assert(cook.Revision == 2);
		Test.Assert(cook.BadgeFor(instance) == .Cooked);
		Test.Assert(cook.RecipeHashFor(instance.Id) != 0);
		Test.Assert(project.CookedDb.GetInstance(instance.Id) != null, "the product exists");
		bool sawPlanned = false;
		bool sawCooked = false;
		for (let line in lines)
		{
			if (line.StartsWith("cooking 1 asset"))
				sawPlanned = true;
			if (line.StartsWith("cooked ") && line.Contains("Badge"))
				sawCooked = true;
		}
		Test.Assert(sawPlanned && sawCooked, "the progress lines reached the status");

		// A scoped request for the same asset finds nothing to do and reports silently.
		ClearAndDeleteItems(lines);
		Guid[1] roots = .(instance.Id);
		cook.RequestCookFor(roots);
		PumpUntilIdle(cook, lines);
		Test.Assert(finished == 3);
		Test.Assert(cook.LastCookSummary.Cooked == 0);
		cook.Shutdown();
		Test.Assert(!cook.IsReady);
	}

	/// Code is files: a script under Code/ cooks with no asset of its own, its class stored under
	/// the id its language and its path within Code/ make, and its file's removal sweeps the class.
	[Test]
	public static void EachScriptUnderCodeCooksWithNoAssetOfItsOwnUnderTheIdItsPathMakes()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_cook_service_code", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Code") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		// The scripts' language, its cook registered as the angelscript plugin registers it (this
		// host loads no plugins).
		AngelScript.AngelScriptCook.Register(Sedulous.Script.Pipeline.ScriptLanguageCooks.CookSurface);
		void Write(StringView path, StringView text)
		{
			let file = project.SourceFile(path, .. scope .());
			Test.Assert(CreateDirectory(PathParent(file, .. scope .())));
			Test.Assert(WriteFile(file, .((uint8*)text.Ptr, text.Length)) case .Ok);
		}
		Write("Code/Pickups/Coin.as", "class Coin : EntityBehavior\n{\n\tvoid onStart() {}\n}\n");
		Write("Code/Game.as", "class Game : RunBehavior\n{\n\tvoid onStart() {}\n}\n");

		let builders = scope BuilderRegistry();
		builders.Register(new Sedulous.Script.Pipeline.ScriptClassAssetBuilder());
		let cook = scope EditorCookService();
		cook.Initialize(project, builders);
		Test.Assert(cook.IsReady);
		cook.RequestCook(false);
		Test.Assert(PumpUntil(cook, scope [&]() => (cook.Revision == 1) && cook.IsIdle, 60000));
		Test.Assert((cook.LastCookSummary.Cooked == 2) && (cook.LastCookSummary.Failed == 0),
			scope $"{cook.LastCookSummary.Cooked} cooked, {cook.LastCookSummary.Failed} failed");

		let coin = Sedulous.Script.Resource.BehaviorKeys.BehaviorClassId("angelscript", "Pickups/Coin.as");
		let game = Sedulous.Script.Resource.BehaviorKeys.BehaviorClassId("angelscript", "Game.as");
		for (let id in scope Guid[](coin, game))
		{
			let object = project.CookedDb.ReadObject(id);
			defer delete object;
			let made = object as Sedulous.Script.Resource.BehaviorClassSource;
			Test.Assert(made != null);
			Test.Assert(made.ClassName == ((id == coin) ? "Coin" : "Game"));
		}
		// No asset was made for either: the content holds no script.
		let all = scope List<Instance>();
		let groups = scope List<Group>() { project.SourceDb.RootGroup };
		for (int at = 0; at < groups.Count; at++)
		{
			all.AddRange(groups[at].Instances);
			groups.AddRange(groups[at].Groups);
		}
		let scriptType = typeof(Sedulous.Script.Pipeline.ScriptClassAsset).GetFullName(.. scope .());
		for (let instance in all)
			Test.Assert(instance.TypeName != scriptType);

		// The file goes: its class is swept with it.
		Test.Assert(project.SourcesMount.Delete("Code/Pickups/Coin.as") case .Ok);
		cook.RequestCook(false);
		Test.Assert(PumpUntil(cook, scope [&]() => (cook.Revision == 2) && cook.IsIdle, 60000));
		Test.Assert(project.CookedDb.GetInstance(coin) == null, "swept");
		Test.Assert(project.CookedDb.GetInstance(game) != null);
		cook.Shutdown();
	}

	/// Pumps until done says so, or about five seconds pass: a cook of nothing takes far less.
	private static bool PumpUntil(EditorCookService cook, delegate bool() done, int spins = 5000)
	{
		for (int i < spins)
		{
			cook.Update();
			if (done())
				return true;
			System.Threading.Thread.Sleep(1);
		}
		return false;
	}

	[Test]
	public static void ARequestLandsThroughUpdateWithItsSummaryAndShutdownLeavesItQuiescent()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_cook_service_summary", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Cooked") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let builders = scope BuilderRegistry(); // nothing buildable: an empty plan

		let cook = scope EditorCookService();
		Test.Assert(!cook.IsReady);
		cook.Initialize(project, builders);
		Test.Assert(cook.IsReady);
		Test.Assert(cook.IsIdle);
		Test.Assert(cook.Revision == 0);
		int finished = 0;
		cook.OnCookFinished = new [&finished]() => { finished++; };

		// One cook: it runs on the worker and is observed only through Update on this thread.
		cook.RequestCook(false);
		Test.Assert(!cook.IsIdle);
		Test.Assert(PumpUntil(cook, scope [&]() => (cook.Revision == 1) && cook.IsIdle));
		Test.Assert(finished == 1);
		let summary = cook.LastCookSummary;
		Test.Assert(summary.Planned == 0);
		Test.Assert(summary.Cooked == 0);
		Test.Assert(summary.Failed == 0);
		Test.Assert(cook.LastCookedProducts.Length == 0);

		// A request while one is in flight is REMEMBERED and re-issued: two cooks land.
		cook.RequestCook(false);
		cook.RequestCook(true); // arrives mid cook, or just after the plan: never lost
		Test.Assert(PumpUntil(cook, scope [&]() => (cook.Revision == 3) && cook.IsIdle));
		Test.Assert(finished == 3);

		// Shutdown joins whatever is running and leaves the service quiescent; a request after
		// it is ignored.
		cook.RequestCook(false);
		cook.Shutdown();
		Test.Assert(!cook.IsReady);
		cook.RequestCook(false);
		Test.Assert(cook.IsIdle);
	}

	/// A Sources/ file changed outside, swept on a task pool's lane when the window comes back: the
	/// change found is acted on (a cook) once no reader has the databases, not dropped while one
	/// does.
	[Test]
	public static void ASourcesChangeSweptOnATaskLaneCooksHeldWhileAReaderHasTheDatabases()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_cook_service_sources", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Sourced") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let builders = scope BuilderRegistry();
		let tasks = scope TaskPool(1);
		let lane = tasks.CreateLane("Watch");
		let cook = scope EditorCookService();
		cook.Initialize(project, builders);
		defer cook.Shutdown();
		cook.SetTasks(tasks, lane);
		bool busy = false;
		cook.ExternalMutationLock = new [&busy]() => busy;

		// Nothing changed: a look starts no cook.
		cook.PollSoon();
		cook.Update();
		Test.Assert(cook.IsSweeping, "the sweep is out");
		tasks.Finish();
		Test.Assert(!cook.IsSweeping);
		Test.Assert(cook.IsIdle && (cook.Revision == 0));

		let sources = project.SourcesRoot(.. scope .());
		CreateDirectory(sources);
		Test.Assert(System.IO.File.WriteAllText(PathJoin(sources, "note.txt", .. scope .()), "painted outside") case .Ok);
		cook.PollSoon();
		cook.Update();
		busy = true; // a reader took the databases while the sweep was out
		tasks.Finish();
		for (int i < 20)
			cook.Update();
		Test.Assert(cook.Revision == 0, "held, not cooked");
		busy = false;
		Test.Assert(PumpUntil(cook, scope [&]() => (cook.Revision == 1) && cook.IsIdle));
	}

	/// Under Code/, what a language's tools write (the folders its cook names) and a hidden folder
	/// are not walked: a build from an outside editor writing there starts no cook, while a file
	/// beside them does, and is told to OnSourcesSwept.
	[Test]
	public static void ALanguagesBuildOutputAndHiddenFoldersUnderCodeAreNotSwept()
	{
		ScriptLanguageCooks.Register("build-output-test", "bo", new BuildOutputLanguageCook());
		defer ScriptLanguageCooks.Unregister("build-output-test");
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_cook_service_code_skip", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Skipped") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let builders = scope BuilderRegistry();
		let tasks = scope TaskPool(1);
		let lane = tasks.CreateLane("Watch");
		let cook = scope EditorCookService();
		cook.Initialize(project, builders);
		defer cook.Shutdown();
		cook.SetTasks(tasks, lane);
		let swept = scope List<String>();
		defer { ClearAndDeleteItems!(swept); }
		cook.OnSourcesSwept = new [&](changed) =>
			{
				for (let path in changed)
					swept.Add(new String(path));
			};

		let code = project.CodeRoot(.. scope .());
		for (let path in StringView[3]("obj/Debug/Generated.cs", "Tools/obj/project.assets.json", ".vscode/launch.json"))
		{
			let full = PathJoin(code, path, .. scope .());
			Test.Assert(CreateDirectory(PathParent(full, .. scope .())));
			Test.Assert(System.IO.File.WriteAllText(full, "written outside") case .Ok);
		}
		cook.PollSoon();
		cook.Update();
		tasks.Finish();
		// Given the time a cook takes, none comes.
		Test.Assert(!PumpUntil(cook, scope [&]() => { tasks.Finish(); return cook.Revision != 0; }));
		Test.Assert(swept.IsEmpty);

		Test.Assert(System.IO.File.WriteAllText(PathJoin(code, "Notes.txt", .. scope .()), "written outside") case .Ok);
		cook.PollSoon();
		cook.Update();
		tasks.Finish();
		Test.Assert(PumpUntil(cook, scope [&]() => { tasks.Finish(); return (cook.Revision == 1) && cook.IsIdle; }));
		// What the sweep found is told as it is found, in the mount's paths (the code tree follows it).
		Test.Assert(swept.Count == 1);
		Test.Assert(swept[0] == "Code/Notes.txt");
	}
}
