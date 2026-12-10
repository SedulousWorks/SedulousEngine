using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using System.IO;
using Sedulous.Core.Serialization;
using Sedulous.Resource;
using Sedulous.Pipeline.Core;
using Sedulous.Script;
using AngelScript;
using Sedulous.Script.Fixture;
using Sedulous.Script.Pipeline;
using Sedulous.Script.Resource;
using Sedulous.VFS;
using Sedulous.Xml.Serialization;

namespace Sedulous.Script.Pipeline.Tests;

/// The cook: a script file to its class record, through the language's cook, into a
/// database a fresh session binds from.
static class ScriptClassCookTests
{
	private const String cRoot = "scratch_script_cook";
	private const String cProductType = "Sedulous.Script.Resource.BehaviorClassSource";

	private static ScriptSurface sSurface = null ~ delete _;

	private static void Registered()
	{
		if (sSurface == null)
		{
			sSurface = new ScriptSurface();
			FixtureSurface.Populate(sSurface);
			ScriptResources.RegisterAll();
			ScriptPipeline.RegisterAll();
		}
		// Again when a test of the plugin took it back.
		if (ScriptLanguageCooks.Find("angelscript") == null)
			AngelScriptCook.Register(sSurface);
	}

	[Test]
	public static void ACookedClassBindsInAFreshSession()
	{
		Registered();
		RemoveDirectoryRecursive(cRoot);
		CreateDirectory(cRoot);
		defer { RemoveDirectoryRecursive(cRoot); }
		CreateDirectory(scope $"{cRoot}/scripts");
		let source = """
			// The mover.
			class Mover : EntityBehavior
			{
				Entity self;
				[2.5, "How fast"] float speed;
				[3] int lives;
				["m"] string label;
				int plain = 1;
				private int state = 0;
				void onStart() { startCoroutine(ScriptCoroutine(this.run)); }
				void onUpdate(float dt) {}
				void onHit(int damage) {}
				void run() { wait(1); }
			}
			""";
		Test.Assert(File.WriteAllText(scope $"{cRoot}/scripts/Mover.as", source) case .Ok);

		let mount = scope NativeFileSystem(cRoot);
		SerializerFactory serializers = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		Guid id;
		{
			let database = scope ContentDatabase(mount, serializers, "rasset");
			let instance = database.RootGroup.CreateInstance("mover", cProductType);
			id = instance.Id;

			let asset = scope ScriptClassAsset();
			asset.FileName.Set("scripts/Mover.as");
			asset.Language.Set("angelscript");

			let context = scope AssetBuildContext();
			context.Sources = mount;
			context.Output = instance;
			let builder = scope ScriptClassAssetBuilder();
			Test.Assert(builder.Version == 9, "the shell's 8 plus the cook's 1");
			Test.Assert(builder.Build(asset, context) case .Ok, "cooked");
		}

		let database = scope ContentDatabase(mount, serializers, "rasset");
		let manager = scope ResourceManager(database, null);
		let factory = scope BehaviorClassFactory();
		manager.AddFactory(factory);
		let proxy = manager.Bind<BehaviorClass>(id);
		let product = proxy.Get;
		Test.Assert(product != null, "bound");
		Test.Assert(product.Language == "angelscript");
		Test.Assert(product.ClassName == "Mover", "its only class, found through the comment");
		Test.Assert(product.SourceName == "scripts/Mover.as");
		Test.Assert(product.Source == source);
		Test.Assert(product.Properties.Count == 3, scope $"{product.Properties.Count} properties: the annotated ones, not self, not a plain field, not the private state");
		Test.Assert(product.FindProperty("plain") == null);
		Test.Assert(product.FindProperty("speed").Description == "How fast");
		Test.Assert((product.FindProperty("speed").Type == .Float) && (product.FindProperty("speed").Default.Number == 2.5));
		Test.Assert(product.FindProperty("label").Default.Text == "m");
		Test.Assert(product.HasHandler("onStart") && product.HasHandler("onUpdate") && product.HasHandler("onHit"));
		Test.Assert(!product.HasHandler("run"), "a helper is not a handler");
		Test.Assert(product.UsesCoroutines);
	}

	/// An include resolves against the including file, inside the sources: the builder declares
	/// every included file as a cook input (an edit to one recooks), the record carries them,
	/// and a handler inherited from a class in one is found. The builder read includes from
	/// nowhere and never declared them.
	[Test]
	public static void AnIncludedFileIsACookInputAndTravelsWithTheRecord()
	{
		Registered();
		let root = "scratch_script_include";
		RemoveDirectoryRecursive(root);
		CreateDirectory(root);
		defer { RemoveDirectoryRecursive(root); }
		CreateDirectory(scope $"{root}/scripts");
		CreateDirectory(scope $"{root}/scripts/lib");
		CreateDirectory(scope $"{root}/common");
		Test.Assert(File.WriteAllText(scope $"{root}/scripts/Player.as",
			"#include \"lib/Base.as\"\nclass Player : Base, EntityBehavior\n{\n\tint lives = 3;\n}\n") case .Ok);
		Test.Assert(File.WriteAllText(scope $"{root}/scripts/lib/Base.as",
			"#include \"../../common/Math.as\"\nclass Base\n{\n\tint ticks = 0;\n\tvoid onUpdate(float dt) { ticks = twice(ticks); }\n}\n") case .Ok);
		Test.Assert(File.WriteAllText(scope $"{root}/common/Math.as", "int twice(int x) { return x * 2; }\n") case .Ok);

		let mount = scope NativeFileSystem(root);
		SerializerFactory serializers = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let database = scope ContentDatabase(mount, serializers, "rasset");
		let instance = database.RootGroup.CreateInstance("player", cProductType);
		let asset = scope ScriptClassAsset();
		asset.FileName.Set("scripts/Player.as");
		asset.Language.Set("angelscript");
		let context = scope AssetBuildContext();
		context.Sources = mount;
		context.Output = instance;
		let builder = scope ScriptClassAssetBuilder();

		let deps = scope AssetDependencies();
		builder.ScanDependencies(asset, context, deps);
		Test.Assert(deps.Files.Count == 2, scope $"{deps.Files.Count} inputs");
		Test.Assert(builder.Build(asset, context) case .Ok, "cooked");

		let record = instance.ReadObject() as BehaviorClassSource;
		Test.Assert(record != null);
		defer delete record;
		Test.Assert(record.Includes.Count == 2);
		Test.Assert(record.Includes[0].Path == "scripts/lib/Base.as");
		Test.Assert(record.Includes[1].Path == "common/Math.as");
		bool inherited = false;
		for (let handler in record.Handlers)
			inherited |= (handler == "onUpdate");
		Test.Assert(inherited, "a handler inherited from the included base");

		// A file that cannot be read, or a path out of the sources, fails the cook and says so.
		let cook = ScriptLanguageCooks.Find("angelscript");
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		let missing = scope BehaviorClassSource();
		Test.Assert(!cook.Cook("#include \"lib/Nope.as\"\nclass Player {}\n", "scripts/Player.as", missing, problems, scope SourcesIncludeReader(scope NativeFileSystem(root))));
		Test.Assert(!problems.IsEmpty && problems.Back.Contains("scripts/lib/Nope.as"), problems.IsEmpty ? "" : problems.Back);
		Test.Assert(!cook.Cook("#include \"../../outside.as\"\nclass Player {}\n", "scripts/Player.as", missing, problems, scope SourcesIncludeReader(scope NativeFileSystem(root))));
		Test.Assert(problems.Back.Contains("leaves"), problems.Back);
	}

	/// A sources reader reads an include starting Code/ from where its mount lays the code folder,
	/// and any other from the sources folder; through a mount with no code folder laid in, Code/ is
	/// a folder of the sources; with no mount it reads nothing.
	[Test]
	public static void ASourcesReaderReadsACodePathThroughItsMount()
	{
		let root = "scratch_scriptpipe_code_includes";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		let sources = PathJoin(root, "Sources", .. scope .());
		let code = PathJoin(root, "Code", .. scope .());
		Test.Assert(CreateDirectory(PathJoin(code, "lib", .. scope .())));
		Test.Assert(CreateDirectory(PathJoin(sources, "Code/lib", .. scope .())));
		Test.Assert(File.WriteAllText(PathJoin(code, "lib/Util.as", .. scope .()), "code") case .Ok);
		Test.Assert(File.WriteAllText(PathJoin(sources, "Code/lib/Util.as", .. scope .()), "sources") case .Ok);
		Test.Assert(File.WriteAllText(PathJoin(sources, "Data.as", .. scope .()), "data") case .Ok);

		let text = scope String();
		let codeMount = scope NativeFileSystem(sources);
		codeMount.MapFolder(SourceGroups.Code, code);
		let withCode = scope SourcesIncludeReader(codeMount);
		Test.Assert(withCode.Read("Code/lib/Util.as", text) && (text == "code"), text);
		text.Clear();
		Test.Assert(withCode.Read("Data.as", text) && (text == "data"), text);
		text.Clear();
		let plain = scope SourcesIncludeReader(scope NativeFileSystem(sources));
		Test.Assert(plain.Read("Code/lib/Util.as", text) && (text == "sources"), text);
		text.Clear();
		Test.Assert(!scope SourcesIncludeReader(null).Read("Data.as", text) && text.IsEmpty);
	}

	[Test]
	public static void AnIncludeResolvesAgainstItsFileInsideTheSources()
	{
		let path = scope String();
		Test.Assert(ScriptIncludes.Resolve("Scripts/Player.as", "Lib/Math.as", path) && (path == "Scripts/Lib/Math.as"));
		Test.Assert(ScriptIncludes.Resolve("Scripts/A/b.as", "../Common.as", path) && (path == "Scripts/Common.as"));
		Test.Assert(ScriptIncludes.Resolve("Player.as", "./x\\y.as", path) && (path == "x/y.as"));
		Test.Assert(!ScriptIncludes.Resolve("Player.as", "../x.as", path), "out of the sources");
		Test.Assert(!ScriptIncludes.Resolve("Player.as", "/x.as", path), "absolute");
		Test.Assert(!ScriptIncludes.Resolve("Player.as", "C:x.as", path), "a drive");
		Test.Assert(!ScriptIncludes.Resolve("Player.as", "", path));
	}

	/// What an outside editor reads for AngelScript: the cook gives the declarations of the API its
	/// checks see (as.predefined, the surface's types in it), and the backend names angel-lsp, which
	/// needs no settings.
	[Test]
	public static void TheCookGivesItsDeclarationsAndTheBackendNamesItsExtension()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		let fileName = scope String();
		let text = scope String();
		Test.Assert(cook.Declarations(fileName, text));
		Test.Assert(fileName == "as.predefined");
		Test.Assert(text.Contains("Gadget"), "the surface's types are declared");

		AngelScript.AngelScriptBackend.Register();
		let tooling = ScriptBackends.EditorTooling("angelscript");
		Test.Assert((tooling != null) && (tooling.VscodeExtension == "sashi0034.angel-lsp"));
		Test.Assert(tooling.VscodeSettings.IsEmpty);
		Test.Assert(ScriptBackends.EditorTooling("no-such-language") == null);
	}

	[Test]
	public static void ABrokenScriptDoesNotCookAndSaysWhere()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		Test.Assert(cook != null);
		let record = scope BehaviorClassSource();
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		Test.Assert(!cook.Cook("class Broken : EntityBehavior { void onStart() { Nope(); } }", "Broken.as", record, problems));
		Test.Assert(!problems.IsEmpty && problems[0].Contains("Broken.as"), problems[0]);

		// Two behavior classes is a failure naming them, not a guess.
		ClearAndDeleteItems(problems);
		Test.Assert(!cook.Cook("class Fine : EntityBehavior {}\nclass Also : SceneBehavior {}\n", "Fine.as", record, problems));
		Test.Assert(problems.Back.Contains("behavior classes Fine, Also"), problems.Back);

		// A script reaching beyond the surface it is cooked against is refused here.
		ClearAndDeleteItems(problems);
		Test.Assert(!cook.Cook("class Reach : EntityBehavior { void onStart() { PhysicsSceneSystem@ p; } }", "Reach.as", record, problems));

		// An annotated field of a type a property cannot be is refused, by name, rather than
		// silently dropped; so is a Guid without its asset tag.
		ClearAndDeleteItems(problems);
		Test.Assert(!cook.Cook("class Odd : EntityBehavior { [0] array<int> list; }", "Odd.as", record, problems));
		Test.Assert(problems.Back.Contains("Odd.as") && problems.Back.Contains("'list'") && problems.Back.Contains("unsupported"), problems.Back);
		ClearAndDeleteItems(problems);
		Test.Assert(!cook.Cook("class Untagged : EntityBehavior { [null] Guid clip; }", "Untagged.as", record, problems));
		Test.Assert(problems.Back.Contains("'clip'"), problems.Back);
	}

	/// What the editor checks as a script is typed: a compile as the cook's, with nothing in
	/// the source run and nothing harvested. Neither runs script: a global initializer's fault
	/// is the game's to meet when it loads the script, under the call budget.
	[Test]
	public static void ACheckCompilesWithoutRunningTheScript()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		// An initializer that faults when run; the check and the cook pass it.
		let faulting = """
			int Zero() { return 0; }
			int boom = 10 / Zero();
			class Mover : EntityBehavior
			{
				[4.5] float speed;
			}
			""";
		let className = scope String();
		Test.Assert(cook.Check(faulting, "Mover.as", className, problems, default), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(className == "Mover");
		Test.Assert(problems.IsEmpty);
		let record = scope BehaviorClassSource();
		Test.Assert(cook.Cook(faulting, "Mover.as", record, problems), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(record.ClassName == "Mover");

		// A compile error still fails it, where it is.
		ClearAndDeleteItems(problems);
		Test.Assert(!cook.Check("class Broken { void onStart() { Nope(); } }", "Broken.as", className, problems, default));
		Test.Assert(className.IsEmpty);
		Test.Assert(!problems.IsEmpty && problems.Back.StartsWith("Broken.as(1,"), problems.IsEmpty ? "" : problems.Back);
	}

	/// Checks share one runtime, each script in a module of its own: every check bound the whole
	/// surface into a new runtime, about half a second, for a compile of a few milliseconds.
	[Test]
	public static void ChecksShareOneRuntimeEachScriptInAModuleOfItsOwn()
	{
		let surface = scope ScriptSurface();
		FixtureSurface.Populate(surface);
		let cook = scope AngelScriptCook(surface);
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		let className = scope String();
		Test.Assert(cook.CheckRuntimeBuildCount == 0);
		Test.Assert(cook.Check("class Alpha { int x; }\n", "Alpha.as", className, problems, default), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(cook.CheckRuntimeBuildCount == 1);

		// The next checks make no runtime, and see nothing of the scripts checked before them.
		Test.Assert(!cook.Check("class Beta { Alpha@ a; }\n", "Beta.as", className, problems, default));
		Test.Assert(!problems.IsEmpty);
		ClearAndDeleteItems(problems);
		Test.Assert(cook.Check("class Alpha { float y; }\n", "Alpha.as", className, problems, default), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(cook.CheckRuntimeBuildCount == 1);

		// A check with types hidden binds a runtime of its own, the shared one kept.
		StringView[1] hidden = .("Fixture.NoSuchType");
		Test.Assert(cook.Check("class Gamma { }\n", "Gamma.as", className, problems, hidden), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(cook.CheckRuntimeBuildCount == 1);

		// The surface changed (a plugin's types joined): it is made again, once.
		surface.AddType("Fixture.Joined", .Enum, ScriptDomains.Runtime);
		Test.Assert(cook.Check("class Alpha { }\n", "Alpha.as", className, problems, default), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(cook.Check("class Alpha { }\n", "Alpha.as", className, problems, default));
		Test.Assert(cook.CheckRuntimeBuildCount == 2);
	}

	/// The API a page's completion and browser read comes from the cook's check runtime for the
	/// surface it checks against, and from nothing for another.
	[Test]
	public static void TheCookDescribesTheApiOfItsOwnSurfaceOnly()
	{
		let surface = scope ScriptSurface();
		FixtureSurface.Populate(surface);
		let cook = scope AngelScriptCook(surface);
		let types = scope List<ScriptApiType>();
		defer { ClearAndDeleteItems!(types); }
		Test.Assert(cook.DescribeApi(surface, types));
		Test.Assert(!types.IsEmpty);
		Test.Assert(cook.CheckRuntimeBuildCount == 1);
		let other = scope ScriptSurface();
		let none = scope List<ScriptApiType>();
		Test.Assert(!cook.DescribeApi(other, none));
		Test.Assert(none.IsEmpty);
	}

	/// A compiler warning is reported as a warning, and the check still passes.
	[Test]
	public static void ACompilerWarningIsReportedAsAWarningAndTheCheckStillPasses()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		let className = scope String();
		Test.Assert(cook.Check("class Shade : EntityBehavior { int f() { int a = 1; { int a = 2; return a; } } }\n", "Shade.as", className, problems, default));
		Test.Assert(problems.Count == 1, problems.IsEmpty ? "" : problems[0]);
		Test.Assert(ScriptProblems.IsWarning(problems[0]), problems[0]);
		Test.Assert(className == "Shade");
	}

	/// A check against a surface without some types (a platform without the plugin that registers
	/// them) fails a script that uses one and passes one that does not; the full surface passes
	/// both, and the types that name a hidden one in a member still bind without that member.
	[Test]
	public static void ACheckWithoutATypeFailsTheScriptThatUsesItAndOnlyThatOne()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		let usesVec2 = """
			class Mover
			{
				float reach() { Vec2 v = Vec2(1, 2); return v.X; }
			}
			""";
		let usesThing = """
			class Holder : EntityBehavior
			{
				Thing@ held;
			}
			""";
		let hidden = scope StringView[]("Sedulous.Script.Fixture.Vec2");
		let className = scope String();
		Test.Assert(cook.Check(usesVec2, "Mover.as", className, problems, default), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(!cook.Check(usesVec2, "Mover.as", className, problems, hidden));
		Test.Assert(!problems.IsEmpty && problems.Back.StartsWith("Mover.as(3,"), problems.IsEmpty ? "" : problems.Back);
		ClearAndDeleteItems(problems);
		Test.Assert(cook.Check(usesThing, "Holder.as", className, problems, hidden), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(className == "Holder");
		Test.Assert(cook.Check("double twice(double v) { return v * 2.0; }", "Twice.as", className, problems, hidden));
		Test.Assert(problems.IsEmpty);
	}

	/// The class scan lists every top-level class in order, comments and strings aside.
	[Test]
	public static void TheClassScanListsEveryTopLevelClass()
	{
		let two = scope List<String>();
		defer { ClearAndDeleteItems!(two); }
		ScriptClasses.ListClasses("class Helper {\n}\nclass Mover {\n}\n", two);
		Test.Assert((two.Count == 2) && (two[0] == "Helper") && (two[1] == "Mover"));
		let real = scope List<String>();
		defer { ClearAndDeleteItems!(real); }
		ScriptClasses.ListClasses("// class Fake {\n/* class Ghost { */\nstring s = \"class Quoted\";\nclass Real {\n}\n", real);
		Test.Assert((real.Count == 1) && (real[0] == "Real"));
	}

	/// The class a script plays is the one deriving from a kind, whatever its name or place;
	/// classes deriving from none make a module of helpers; two behavior classes is a problem
	/// naming them.
	[Test]
	public static void TheClassAScriptPlaysIsTheOneDerivingFromAKind()
	{
		let declared = scope List<String>() { "EffectDef", "Fighter", "Battle" };
		let played = scope String();
		let problem = scope String();
		BehaviorKind kind;
		Test.Assert(ScriptClasses.ChooseBehavior(declared, scope List<BehaviorKind>() { .None, .None, .Scene }, played, out kind, problem));
		Test.Assert((played == "Battle") && (kind == .Scene) && problem.IsEmpty);
		Test.Assert(ScriptClasses.ChooseBehavior(declared, scope List<BehaviorKind>() { .Run, .None, .None }, played, out kind, problem));
		Test.Assert((played == "EffectDef") && (kind == .Run));
		Test.Assert(ScriptClasses.ChooseBehavior(declared, scope List<BehaviorKind>() { .None, .None, .None }, played, out kind, problem));
		Test.Assert(played.IsEmpty && (kind == .None) && problem.IsEmpty, "helpers only: a module");
		Test.Assert(!ScriptClasses.ChooseBehavior(declared, scope List<BehaviorKind>() { .None, .Entity, .Entity }, played, out kind, problem));
		Test.Assert(played.IsEmpty && (kind == .None) && problem.Contains("behavior classes Fighter, Battle"), problem);
	}

	/// The cook and the check play the behavior class beside its helpers, named however the
	/// file is, and refuse a file with two.
	[Test]
	public static void TheCookAndTheCheckPlayTheBehaviorClassBesideItsHelpers()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		let source = "class Stats { int hp; }\nclass Hero : EntityBehavior { Stats stats; void onUpdate(float dt) {} }\nclass Damage { int amount; }\n";
		let record = scope BehaviorClassSource();
		Test.Assert(cook.Cook(source, "Player.as", record, problems), problems.IsEmpty ? "" : problems[0]);
		Test.Assert((record.ClassName == "Hero") && (record.Kind == .Entity), scope String(record.ClassName));
		let className = scope String();
		Test.Assert(cook.Check(source, "Player.as", className, problems, default), problems.IsEmpty ? "" : problems[0]);
		Test.Assert(className == "Hero");
		let hidden = scope StringView[]("Sedulous.Script.Fixture.Vec2");
		Test.Assert(cook.Check(source, "Player.as", className, problems, hidden));
		Test.Assert(className == "Hero", "the check with types hidden chooses the same");

		let two = "class Hero : EntityBehavior {}\nclass Arena : SceneBehavior {}\n";
		Test.Assert(!cook.Check(two, "Two.as", className, problems, default));
		Test.Assert(className.IsEmpty && problems.Back.Contains("behavior classes Hero, Arena"), problems.Back);
	}

	/// An imported script lands in the code folder and plays the class that derives from a kind,
	/// wherever its copy lands: kept beside another file's ("Battle.2.as") it still plays Battle,
	/// where the file's stem names no class and the first one (EffectDef) is a helper.
	[Test]
	public static void AnImportedScriptPlaysItsClassDerivingFromAKindWhereverItsCopyLands()
	{
		Registered();
		let root = "scratch_scriptpipe_import_class";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		let sources = PathJoin(root, "Sources", .. scope .());
		let code = PathJoin(root, "Code", .. scope .());
		let one = PathJoin(root, "one", .. scope .());
		let two = PathJoin(root, "two", .. scope .());
		let dbRoot = PathJoin(root, "db", .. scope .());
		CreateDirectory(root);
		for (let folder in scope StringView[](sources, code, one, two, dbRoot))
			Test.Assert(CreateDirectory(folder));
		let first = PathJoin(one, "Battle.as", .. scope .());
		let second = PathJoin(two, "Battle.as", .. scope .());
		Test.Assert(File.WriteAllText(first, "class EffectDef { int turns; }\nclass Battle : EntityBehavior { void onStart() {} }\n") case .Ok);
		Test.Assert(File.WriteAllText(second, "class EffectDef { int turns; }\nclass Fighter { int hp; }\nclass Battle : EntityBehavior { void onUpdate(float dt) {} }\n") case .Ok);

		let mount = scope NativeFileSystem(dbRoot);
		SerializerFactory serializers = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let sourceDb = scope ContentDatabase(mount, serializers, "asset");
		let group = sourceDb.RootGroup;
		let importMount = scope NativeFileSystem(sources);
		importMount.MapFolder(SourceGroups.Code, code);
		let context = scope Sedulous.Pipeline.Importer.ImportContext(importMount);
		Sedulous.Pipeline.Importer.ImportPaths.ImportLedgerPath(PathJoin(root, ".cache", .. scope .()), context.LedgerPath);
		let importer = scope ScriptFileImporter();

		ScriptClassAsset AssetOf(Instance instance)
		{
			let object = instance.ReadObject();
			let asset = object as ScriptClassAsset;
			Test.Assert(asset != null);
			return asset;
		}
		let sourcesMount = scope NativeFileSystem(sources);
		sourcesMount.MapFolder(SourceGroups.Code, code);
		let cookedMount = scope NativeFileSystem(PathJoin(root, "cooked", .. scope .()));
		CreateDirectory(PathJoin(root, "cooked", .. scope .()));
		let cooked = scope ContentDatabase(cookedMount, serializers, "rasset");
		let output = cooked.RootGroup.CreateInstance("cooked", cProductType);
		bool CookClass(ScriptClassAsset asset, String outClass)
		{
			let build = scope AssetBuildContext();
			build.Sources = sourcesMount;
			build.Output = output;
			let builder = scope ScriptClassAssetBuilder();
			if (builder.Build(asset, build) case .Err)
				return false;
			let object = output.ReadObject();
			defer delete object;
			if (let record = object as BehaviorClassSource)
				outClass.Set(record.ClassName);
			return true;
		}

		Instance made = null;
		if (importer.Import(first, context, group, null, null, null) case .Ok(let instance))
			made = instance;
		Test.Assert(made != null);
		{
			let asset = AssetOf(made);
			defer delete asset;
			// A script lands in the code folder.
			Test.Assert(asset.FileName.Value == "Code/Battle.as", scope String(asset.FileName.Value));
			Test.Assert(FileExists(PathJoin(code, "Battle.as", .. scope .())));
			Test.Assert(!FileExists(PathJoin(sources, "Battle.as", .. scope .())));
		}

		context.OnConflict = .KeepBoth;
		Instance beside = null;
		if (importer.Import(second, context, group, null, null, null) case .Ok(let besideInstance))
			beside = besideInstance;
		Test.Assert(beside != null);
		let kept = AssetOf(beside);
		defer delete kept;
		Test.Assert(kept.FileName.Value == "Code/Battle.2.as", scope String(kept.FileName.Value));
		let played = scope String();
		Test.Assert(CookClass(kept, played));
		Test.Assert(played == "Battle");
	}

	/// A script asset saved while it recorded its class (every one written before kinds) still
	/// reads, the name passed over, as does one that never had it; written again, it carries none.
	[Test]
	public static void AScriptAssetThatRecordedItsClassReadsAndIsWrittenWithoutIt()
	{
		Registered();
		let root = "scratch_scriptpipe_class_gone";
		for (let recorded in scope StringView[]("\t\t\t<string name=\"className\">Paper</string>\n", "\t\t\t<string name=\"className\"/>\n", ""))
		{
			RemoveDirectoryRecursive(root);
			Test.Assert(CreateDirectory(root));
			defer RemoveDirectoryRecursive(root);
			let text = scope String();
			text.AppendF("""
				<root>
					<string name="guid">20ce951c-b789-4c02-b3b0-63e3ba3993ef</string>
					<string name="typeName">Sedulous.Script.Pipeline.ScriptClassAsset</string>
					<string name="source">Code/Paper.as</string>
					<array name="dataVersions" count="1">
						<u64 name="type">{}</u64>
						<u32 name="version">0</u32>
					</array>
					<object name="payload">
						<object>
							<string name="fileName">Code/Paper.as</string>
							<string name="language">angelscript</string>

				""", ScriptClassAsset.TypeId);
			text.Append(recorded);
			text.Append("\t\t</object>\n\t</object>\n</root>\n");
			let file = PathJoin(root, "Paper.xasset", .. scope .());
			Test.Assert(File.WriteAllText(file, text) case .Ok);
			{
				let mount = scope NativeFileSystem(root);
				SerializerFactory xml = scope (stream, mode) => new XmlSerializerContext(stream, mode);
				let db = scope ContentDatabase(mount, xml, "xasset");
				let instance = db.RootGroup.GetInstance("Paper");
				Test.Assert(instance != null);
				let object = instance.ReadObject();
				defer delete object;
				let asset = object as ScriptClassAsset;
				Test.Assert(asset != null, "it reads");
				Test.Assert((asset.FileName.Value == "Code/Paper.as") && (asset.Language == "angelscript"));
				Test.Assert(instance.WriteObject(asset) case .Ok);
			}
			let saved = scope String();
			Test.Assert(File.ReadAllText(file, saved) case .Ok);
			Test.Assert(!saved.Contains("className") && saved.Contains("<string name=\"language\">angelscript</string>"), saved);
		}
	}

	[Test]
	public static void AUtilityModuleCooksWithNoClass()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		let record = scope BehaviorClassSource();
		let problems = scope List<String>();
		defer { ClearAndDeleteItems(problems); }
		Test.Assert(cook.Cook("float Helper(float x) { return x * 2; }", "Helpers.as", record, problems));
		Test.Assert(record.ClassName.IsEmpty && record.Properties.IsEmpty && record.Handlers.IsEmpty);
	}

	[Test]
	public static void TheImporterClaimsTheCooksExtension()
	{
		Registered();
		let importer = scope ScriptFileImporter();
		Test.Assert(importer.Accepts("as") && !importer.Accepts("lua"));
		let template = scope String();
		ScriptLanguageCooks.Find("angelscript").NewAssetTemplate(.Entity, "", template);
		Test.Assert(template.Contains("class NewEntityBehavior") && template.Contains("onUpdate"));
	}

	/// Each kind's starter declares its class named after the asset, deriving from its kind's
	/// behavior kind.
	/// That they compile against the engine
	/// surface is the MCP golden's to prove: this suite's cook binds the fixture surface, which
	/// has no Scene.
	[Test]
	public static void EveryTiersStarterNamesItsClass()
	{
		Registered();
		let cook = ScriptLanguageCooks.Find("angelscript");
		for (let (kind, name, className) in scope (BehaviorKind, StringView, StringView)[](
			(.Entity, "Coin", "class Coin : EntityBehavior"), (.Scene, "Arena", "class Arena : SceneBehavior"), (.Run, "Heist", "class Heist : RunBehavior")))
		{
			let source = scope String();
			cook.NewAssetTemplate(kind, name, source);
			Test.Assert(source.Contains(className), scope $"{kind}");
			Test.Assert(!source.Contains("{CLASSNAME}"), scope $"{kind}");
		}
	}

	/// A class records the kind it derives from, beside another interface it implements; one
	/// deriving from none records None.
	[Test]
	public static void AClassRecordsTheKindItDerivesFrom()
	{
		let surface = scope ScriptSurface();
		FixtureSurface.Populate(surface);
		let cook = scope AngelScriptCook(surface);
		(StringView source, StringView asset, StringView className, BehaviorKind kind)[4] cases = .(
			("class Game : RunBehavior { void onStart() {} }", "Game.as", "Game", .Run),
			("class Arena : SceneBehavior { void onUpdate(float dt) {} }", "Arena.as", "Arena", .Scene),
			("interface Hurtable { void hurt(); }\nclass Mover : EntityBehavior, Hurtable { void hurt() {} void onUpdate(float dt) {} }", "Mover.as", "Mover", .Entity),
			("class Helper { int twice(int x) { return x * 2; } }", "Helper.as", "Helper", .None));
		for (let c in cases)
		{
			let problems = scope List<String>();
			defer { ClearAndDeleteItems(problems); }
			let record = scope BehaviorClassSource();
			record.Kind = .Scene; // overwritten
			Test.Assert(cook.Cook(c.source, c.asset, record, problems), problems.IsEmpty ? scope String(c.asset) : problems[0]);
			Test.Assert(record.Kind == c.kind, scope String()..AppendF("{}: {}", c.asset, record.Kind));
		}
	}
}
