using System;
using System.Collections;
using System.IO;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.Script;
using Sedulous.Script.Pipeline;
using Sedulous.Script.Resource;
using Sedulous.VFS;

namespace Sedulous.Script.Pipeline.Tests;

/// A stand-in project build: the image is the paths of the sources it was given, and each
/// source's "class X" is a class with an onUpdate handler. A project file saying "broken" does
/// not build.
class StandInAssemblyCook : IScriptAssemblyCook
{
	public StringView ProjectExtension => "siproj";
	public StringView SourceExtension => "si";

	public bool Build(StringView projectPath, StringView project, Span<ScriptAssemblyFile> sources, ScriptAssemblySource outAssembly,
		List<String> problems)
	{
		if (project.Contains("broken"))
		{
			problems.Add(new String("Broken.si:3: does not build"));
			return false;
		}
		for (let file in sources)
		{
			for (int i < file.Path.Length)
				outAssembly.Image.Add((uint8)file.Path[i]);
			outAssembly.Image.Add((uint8)';');
			let at = file.Text.IndexOf("class ");
			if (at < 0)
				continue;
			let declared = new ScriptAssemblyClass();
			declared.ClassName.Set(StringView(file.Text, at + 6));
			declared.Handlers.Add(new String("onUpdate"));
			outAssembly.Classes.Add(declared);
		}
		return true;
	}

	public void NewProjectTemplate(StringView name, String outText)
	{
		outText.AppendF("project {}", name);
	}

	public void LocalFiles(List<ScriptAssemblyFile> outFiles)
	{
		let file = outFiles.Add(.. new ScriptAssemblyFile());
		file.Path.Set("obj/Local.txt");
		file.Text.Set("this machine");
	}
}

/// The stand-in language's class cook: its classes build in their project, so a class cooks
/// from the assembly, named by its source's "class X". It compiles nothing itself.
class StandInClassCook : IScriptLanguageCook
{
	/// Nought, so the class builder's version stays the shell's plus the other cooks'.
	public int32 CookVersion => 0;

	public void NewAssetTemplate(BehaviorKind kind, StringView className, String outSource)
	{
		outSource.AppendF("class {}", className);
	}

	public bool Cook(StringView source, StringView sourceName, BehaviorClassSource outRecord, List<String> problems,
		IScriptIncludeReader includes = null) => false;

	public bool Check(StringView source, StringView sourceName, String outClassName, List<String> problems, Span<StringView> hidden,
		IScriptIncludeReader includes = null) => true;

	public bool BuildsInAssembly => true;

	// Each "class X" line declares X.
	public void ListClasses(StringView source, List<String> outNames)
	{
		for (var line in source.Split('\n'))
		{
			if (line.StartsWith("class "))
				outNames.Add(new String(line, 6));
		}
	}

	public bool CookFromAssembly(StringView source, StringView sourceName, StringView className, ScriptAssemblySource assembly,
		BehaviorClassSource outRecord, List<String> problems)
	{
		let at = source.IndexOf("class ");
		let name = !className.IsEmpty ? className : ((at < 0) ? StringView() : StringView(source, at + 6));
		let declared = assembly.FindClass(name);
		if (declared == null)
		{
			problems.Add(new String(scope $"{sourceName}: not in the assembly"));
			return false;
		}
		outRecord.Language.Set(ScriptAssemblyPipelineTests.cLanguage);
		outRecord.ClassName.Set(declared.ClassName);
		for (let handler in declared.Handlers)
			outRecord.Handlers.Add(new String(handler));
		return true;
	}
}

/// A language whose files stand alone, each a class of its own; it cooks nothing.
class PlainClassCook : IScriptLanguageCook
{
	public void NewAssetTemplate(BehaviorKind kind, StringView className, String outSource) { }

	public bool Cook(StringView source, StringView sourceName, BehaviorClassSource outRecord, List<String> problems,
		IScriptIncludeReader includes = null) => false;

	public bool Check(StringView source, StringView sourceName, String outClassName, List<String> problems, Span<StringView> hidden,
		IScriptIncludeReader includes = null) => true;
}

/// A language whose classes build together into their project's assembly, through the neutral
/// builders, with a stand-in language (so these are the pipeline's rules, not a compiler's): the
/// project builds from every source of its language under its folder (sorted, an IDE's bin and obj
/// passed over, a file of another language left out), and its sources are the build's inputs; a
/// class finds its project (the nearest when they nest), reads its cooked assembly, takes its
/// description from it and names it; a class in no project, or whose project has not built, fails
/// its cook; a project file imports as the project of its language, and File > New makes one.
static class ScriptAssemblyPipelineTests
{
	public const String cLanguage = "stand-in";
	internal const String cClassType = "Sedulous.Script.Resource.BehaviorClassSource";
	internal const String cAssemblyType = "Sedulous.Script.Resource.ScriptAssemblySource";

	private static bool sRegistered = false;

	internal static void Registered()
	{
		if (sRegistered)
			return;
		ScriptResources.RegisterAll();
		ScriptPipeline.RegisterAll();
		ScriptAssemblyCooks.Register(cLanguage, new StandInAssemblyCook());
		ScriptLanguageCooks.Register(cLanguage, "si", new StandInClassCook());
		sRegistered = true;
	}

	/// A project tree: its sources, the source database its assets live in, and the cooked one.
	private class Bed
	{
		public String Root = new .() ~ delete _;
		public String Src = new .() ~ delete _;
		public NativeFileSystem Sources ~ delete _;
		private NativeFileSystem mSourceMount ~ delete _;
		private NativeFileSystem mOutputMount ~ delete _;
		private SerializerFactory mSerializers ~ delete _;
		public ContentDatabase SourceDb ~ delete _;
		public ContentDatabase OutputDb ~ delete _;
		private int mCooked = 0;

		public this(StringView root)
		{
			ScriptAssemblyPipelineTests.Registered();
			Root.Set(root);
			RemoveDirectoryRecursive(Root);
			Test.Assert(CreateDirectory(Root));
			PathJoin(Directory.GetCurrentDirectory(.. scope .()), scope $"{root}/src", Src);
			let db = scope $"{root}/db";
			let output = scope $"{root}/out";
			for (let folder in scope StringView[](Src, db, output))
				Test.Assert(CreateDirectory(folder));
			Sources = new NativeFileSystem(Src);
			mSourceMount = new NativeFileSystem(db);
			mOutputMount = new NativeFileSystem(output);
			mSerializers = new (stream, mode) => new BinarySerializerContext(stream, mode);
			SourceDb = new ContentDatabase(mSourceMount, mSerializers, "asset");
			OutputDb = new ContentDatabase(mOutputMount, mSerializers, "rasset");
		}

		public ~this()
		{
			// The databases before the mounts they read.
			delete OutputDb;
			OutputDb = null;
			delete SourceDb;
			SourceDb = null;
			RemoveDirectoryRecursive(Root);
		}

		public void Write(StringView path, StringView text)
		{
			Test.Assert(CreateDirectory(PathParent(PathJoin(Src, path, .. scope .()), .. scope .())));
			Test.Assert(Sources.Save(path, .((uint8*)text.Ptr, text.Length)) case .Ok);
		}

		public String Read(StringView path, String outText)
		{
			outText.Clear();
			File.ReadAllText(PathJoin(Src, path, .. scope .()), outText).IgnoreError();
			return outText;
		}

		public Instance AddProject(StringView name, StringView file)
		{
			let asset = scope ScriptAssemblyCode();
			asset.FileName.Set(file);
			asset.Language.Set(ScriptAssemblyPipelineTests.cLanguage);
			let instance = SourceDb.RootGroup.CreateInstance(name, typeof(ScriptAssemblyCode).GetFullName(.. scope .()));
			Test.Assert(instance != null);
			Test.Assert(instance.WriteObject(asset) case .Ok);
			return instance;
		}

		/// A build's context: the sources, both databases, the output.
		public void Context(AssetBuildContext context, Instance output)
		{
			context.Sources = Sources;
			context.SourceDatabase = SourceDb;
			context.Database = OutputDb;
			context.Output = output;
		}

		/// The project's product, written where a class's cook looks for it: its asset's id.
		public Result<void, ErrorCode> BuildProject(Instance project)
		{
			var product = OutputDb.GetInstance(project.Id);
			if (product == null)
				product = OutputDb.RootGroup.CreateInstanceWithId(project.Id, project.Name, ScriptAssemblyPipelineTests.cAssemblyType);
			let object = project.ReadObject();
			defer delete object;
			let context = scope AssetBuildContext();
			Context(context, product);
			let builder = scope ScriptAssemblyBuilder();
			return builder.Build((ScriptAssemblyCode)object, context);
		}

		/// The project's cooked record; null when it has none. The caller deletes it.
		public ScriptAssemblySource BuiltProject(Instance project)
		{
			let product = OutputDb.GetInstance(project.Id);
			if (product == null)
				return null;
			let object = product.ReadObject();
			let built = object as ScriptAssemblySource;
			if (built == null)
				delete object;
			return built;
		}

		/// Cooks the class at `file`, built into the assembly `assembly` (empty: in no project), into
		/// `outRecord`; with `deps`, scans it first as the cook driver does.
		public Result<void, ErrorCode> CookClass(StringView file, BehaviorClassSource outRecord, AssetDependencies deps = null, Guid assembly = .Empty)
		{
			let asset = scope ScriptClassCode();
			asset.FileName.Set(file);
			asset.Language.Set(ScriptAssemblyPipelineTests.cLanguage);
			asset.Assembly = assembly;
			let product = OutputDb.RootGroup.CreateInstance(scope $"class{mCooked++}", ScriptAssemblyPipelineTests.cClassType);
			let builder = scope ScriptClassBuilder();
			if (deps != null)
			{
				let scan = scope AssetBuildContext();
				scan.Sources = Sources;
				scan.Database = SourceDb;
				builder.ScanDependencies(asset, scan, deps);
			}
			let context = scope AssetBuildContext();
			Context(context, product);
			let built = builder.Build(asset, context);
			if (built case .Ok)
			{
				let object = product.ReadObject();
				defer delete object;
				let cooked = object as BehaviorClassSource;
				Test.Assert(cooked != null);
				outRecord.ClassName.Set(cooked.ClassName);
				ClearAndDeleteItems!(outRecord.Handlers);
				for (let handler in cooked.Handlers)
					outRecord.Handlers.Add(new String(handler));
				outRecord.Source.Set(cooked.Source);
				outRecord.Assembly = cooked.Assembly;
			}
			return built;
		}
	}

	private static StringView ImageText(ScriptAssemblySource assembly) => StringView((char8*)assembly.Image.Ptr, assembly.Image.Count);

	private static bool IsNotFound(Result<void, ErrorCode> result)
	{
		if (result case .Err(let error))
			return error == .NotFound;
		return false;
	}

	/// The cook skips a script or a project whose language's plugin is not loaded instead of
	/// failing it: its builder answers Unavailable, which the driver counts as skipped.
	[Test]
	public static void TheBuildersSkipAScriptOrProjectWhoseLanguagesPluginIsNotLoaded()
	{
		let bed = scope Bed("scratch_scriptassembly_unavailable");
		bed.Write("lost.lost", "anything");
		bed.Write("Lost/Lost.lostproj", "project");

		let script = scope ScriptClassCode();
		script.FileName.Set("lost.lost");
		script.Language.Set("lostlang");
		let classContext = scope AssetBuildContext();
		bed.Context(classContext, bed.OutputDb.RootGroup.CreateInstance("lost", cClassType));
		Test.Assert(scope ScriptClassBuilder().Build(script, classContext) case .Err(.Unavailable));

		let project = scope ScriptAssemblyCode();
		project.FileName.Set("Lost/Lost.lostproj");
		project.Language.Set("lostlang");
		let projectContext = scope AssetBuildContext();
		bed.Context(projectContext, bed.OutputDb.RootGroup.CreateInstance("lostproj", cAssemblyType));
		Test.Assert(scope ScriptAssemblyBuilder().Build(project, projectContext) case .Err(.Unavailable));
	}

	[Test]
	public static void AProjectBuildsEverySourceUnderItsFolderAndItsClassesCookFromIt()
	{
		let bed = scope Bed("scratch_scriptassembly");
		bed.Write("Game/Game.siproj", "project");
		bed.Write("Game/Player.si", "class Player");
		bed.Write("Game/Enemies/Wolf.si", "class Wolf");
		bed.Write("Game/Helpers.si", "helpers, no class");
		bed.Write("Game/bin/Stale.si", "class Stale"); // an IDE's build output: not a source
		bed.Write("Game/Notes.txt", "class Notes"); // another language's file
		bed.Write("Tools/Tools.siproj", "project");
		bed.Write("Loose.si", "class Loose"); // in no project
		let game = bed.AddProject("Game", "Game/Game.siproj");
		let tools = bed.AddProject("Tools", "Tools/Tools.siproj");

		// The sources a project builds from are its inputs, sorted.
		{
			let object = game.ReadObject();
			defer delete object;
			let context = scope AssetBuildContext();
			bed.Context(context, null);
			let deps = scope AssetDependencies();
			let builder = scope ScriptAssemblyBuilder();
			builder.ScanDependencies((ScriptAssemblyCode)object, context, deps);
			Test.Assert(deps.Files.Count == 3, scope $"{deps.Files.Count} inputs");
			Test.Assert(deps.Files[0].Value == "Game/Enemies/Wolf.si");
			Test.Assert(deps.Files[1].Value == "Game/Helpers.si");
			Test.Assert(deps.Files[2].Value == "Game/Player.si");
		}
		Test.Assert(bed.BuildProject(game) case .Ok);
		{
			let built = bed.BuiltProject(game);
			Test.Assert(built != null);
			defer delete built;
			Test.Assert(built.Language == cLanguage);
			Test.Assert(ImageText(built) == "Game/Enemies/Wolf.si;Game/Helpers.si;Game/Player.si;");
			Test.Assert(built.FindClass("Wolf") != null);
		}

		// A class reads its project (which cooks first) and names it; its description is the build's.
		let player = scope BehaviorClassSource();
		let deps = scope AssetDependencies();
		Test.Assert(bed.CookClass("Game/Player.si", player, deps, game.Id) case .Ok);
		Test.Assert((deps.Reads.Count == 1) && (deps.Reads[0] == game.Id), "the scan reads the class's project");
		Test.Assert((deps.References.Count == 1) && (deps.References[0] == game.Id));
		Test.Assert(deps.Files.IsEmpty);
		Test.Assert(player.Assembly == game.Id);
		Test.Assert(player.ClassName == "Player");
		Test.Assert((player.Handlers.Count == 1) && (player.Handlers[0] == "onUpdate"));
		Test.Assert(player.Source == "class Player", "the record keeps its source");

		// In no project, or in one that has not built: the cook fails.
		let loose = scope BehaviorClassSource();
		Test.Assert(IsNotFound(bed.CookClass("Loose.si", loose)));
		bed.Write("Tools/Tool.si", "class Tool");
		let tool = scope BehaviorClassSource();
		Test.Assert(IsNotFound(bed.CookClass("Tools/Tool.si", tool, null, tools.Id)));
	}

	[Test]
	public static void AProjectThatDoesNotBuildWritesNothing()
	{
		let bed = scope Bed("scratch_scriptassembly_broken");
		bed.Write("Game/Game.siproj", "broken");
		bed.Write("Game/Player.si", "class Player");
		let game = bed.AddProject("Game", "Game/Game.siproj");
		Test.Assert(bed.BuildProject(game) case .Err);
		let built = bed.BuiltProject(game);
		Test.Assert(built == null, "nothing written");
		delete built;
	}

	/// A project's local files (this machine's, for an IDE) are written beside it when it is made
	/// and at each cook, again when they are no longer what the cook would write, and are never an
	/// input to its build.
	[Test]
	public static void AProjectsLocalFilesAreWrittenBesideItWhenItIsMadeAndAtEachCook()
	{
		let bed = scope Bed("scratch_scriptassembly_local");
		let text = scope String();

		// Made: the project file from its build's template in the project's code folder and, beside
		// it, the local files; nothing under the sources folder. A name taken is refused, the file
		// kept.
		let code = PathJoin(Directory.GetCurrentDirectory(.. scope .()), scope $"{bed.Root}/code", .. scope .());
		String ReadAt(StringView path, String outText)
		{
			outText.Clear();
			File.ReadAllText(PathJoin(code, path, .. scope .()), outText).IgnoreError();
			return outText;
		}
		let sourcesMount = scope NativeFileSystem(bed.Src);
		sourcesMount.Link(SourceGroups.Code, code);
		let made = ScriptCreators.CreateScriptProjectFile(sourcesMount, cLanguage, "", "Made", .. scope .());
		Test.Assert(made == "Code/Made.siproj", made);
		Test.Assert(ReadAt("Made.siproj", text) == "project Made");
		Test.Assert(ReadAt("obj/Local.txt", text) == "this machine");
		Test.Assert(!File.Exists(PathJoin(bed.Src, "Made.siproj", .. scope .())));
		File.WriteAllText(PathJoin(code, "Made.siproj", .. scope .()), "kept").IgnoreError();
		Test.Assert(!ScriptCreators.CreateScriptProjectFile(sourcesMount, cLanguage, "", "Made", scope .()));
		Test.Assert(ReadAt("Made.siproj", text) == "kept");
		// Made in a folder under Code/, its local files beside it.
		let grouped = ScriptCreators.CreateScriptProjectFile(sourcesMount, cLanguage, "Tools", "Builder", .. scope .());
		Test.Assert(grouped == "Code/Tools/Builder.siproj", grouped);
		Test.Assert(ReadAt("Tools/Builder.siproj", text) == "project Builder");
		Test.Assert(ReadAt("Tools/obj/Local.txt", text) == "this machine");

		// Cooked: written beside the project's file, and written again when another machine's (or
		// an edit) is there.
		bed.Write("Game/Game.siproj", "project");
		bed.Write("Game/Player.si", "class Player");
		let game = bed.AddProject("Game", "Game/Game.siproj");
		Test.Assert(bed.BuildProject(game) case .Ok);
		Test.Assert(bed.Read("Game/obj/Local.txt", text) == "this machine");
		bed.Write("Game/obj/Local.txt", "another machine");
		Test.Assert(bed.BuildProject(game) case .Ok);
		Test.Assert(bed.Read("Game/obj/Local.txt", text) == "this machine");

		// Never an input: the project still builds only its sources.
		let built = bed.BuiltProject(game);
		Test.Assert(built != null);
		defer delete built;
		Test.Assert(ImageText(built) == "Game/Player.si;");
	}

	[Test]
	public static void ANativeBehaviorCodeNamingNoClassCooksToTheEmptyClass()
	{
		let bed = scope Bed("scratch_scriptassembly_native_unnamed");
		let product = bed.OutputDb.RootGroup.CreateInstance("Unnamed", cClassType);
		Test.Assert(product != null);
		let context = scope AssetBuildContext();
		bed.Context(context, product);
		Test.Assert(scope NativeBehaviorBuilder().Build(scope NativeBehaviorCode(), context) case .Ok);
		let object = product.ReadObject();
		defer delete object;
		let cooked = object as BehaviorClassSource;
		Test.Assert(cooked != null);
		Test.Assert(cooked.ClassName.IsEmpty);
	}

	/// The code's records are each script, project and class, by what names it: a class of a
	/// language that builds per project by its name, naming its assembly; a file standing alone by
	/// its path within Code/; what the caller passes by, none. A class moved to another file keeps
	/// its id and goes where it is now.
	[Test]
	public static void TheCodesRecordsAreEachScriptProjectAndClassByWhatNamesIt()
	{
		let bed = scope Bed("scratch_script_assembly_code_records");
		ScriptLanguageCooks.Register("plain", "pl", new PlainClassCook());
		defer ScriptLanguageCooks.Unregister("plain");

		bed.Write("Code/Game/Game.siproj", "project");
		bed.Write("Code/Game/Enemies/Turret.si", "class Game.Turret\nclass Game.Shot");
		bed.Write("Code/Game/bin/Built.si", "class Game.Built");
		bed.Write("Code/Scripts/Coin.pl", "coin");
		bed.Write("Code/notes.txt", "no language");
		delegate bool(StringView pathInCode, bool folder) passBy = scope (pathInCode, folder) => folder && (PathFilename(pathInCode, .. scope .()) == "bin");
		CodeRecord find(List<CodeRecord> records, Guid id)
		{
			for (let record in records)
			{
				if (record.Id == id)
					return record;
			}
			return null;
		}

		let records = scope List<CodeRecord>();
		defer { ClearAndDeleteItems!(records); }
		CodeRecords.List(bed.Sources, passBy, records);
		Test.Assert(records.Count == 4);
		let assembly = BehaviorKeys.ScriptAssemblyId(cLanguage, "Game");
		let project = find(records, assembly);
		Test.Assert(project != null);
		Test.Assert(project.Path == "Code/Game/Game.siproj");
		Test.Assert(project.Key.IsEmpty, "nothing names an assembly where it is used");
		// Each class of a project's language is a record of its own, by its name, naming its assembly.
		let turret = find(records, BehaviorKeys.BehaviorClassId(cLanguage, "Game.Turret"));
		Test.Assert(turret != null);
		Test.Assert(turret.Path == "Code/Game/Enemies/Game.Turret");
		Test.Assert((turret.Language == cLanguage) && (turret.Key == "Game.Turret"));
		let turretClass = turret.Asset as ScriptClassCode;
		Test.Assert(turretClass != null);
		Test.Assert(turretClass.FileName.Value == "Code/Game/Enemies/Turret.si");
		Test.Assert(turretClass.AssemblyClass == "Game.Turret");
		Test.Assert(turretClass.Assembly == assembly);
		Test.Assert(find(records, BehaviorKeys.BehaviorClassId(cLanguage, "Game.Shot")) != null);
		Test.Assert(find(records, BehaviorKeys.BehaviorClassId(cLanguage, "Game.Built")) == null, "passed by");
		// A file standing alone is a record named by its path within Code/.
		let coin = find(records, BehaviorKeys.BehaviorClassId("plain", "Scripts/Coin.pl"));
		Test.Assert(coin != null);
		Test.Assert(coin.Path == "Code/Scripts/Coin.pl");
		Test.Assert((coin.Language == "plain") && (coin.Key == "Scripts/Coin.pl"));

		// A class moved to another file keeps its id (its key is its name) and goes where it is now.
		bed.Write("Code/Game/Enemies/Turret.si", "class Game.Shot");
		bed.Write("Code/Game/Turret.si", "class Game.Turret");
		let moved = scope List<CodeRecord>();
		defer { ClearAndDeleteItems!(moved); }
		CodeRecords.List(bed.Sources, passBy, moved);
		let movedTurret = find(moved, BehaviorKeys.BehaviorClassId(cLanguage, "Game.Turret"));
		Test.Assert(movedTurret != null);
		Test.Assert(movedTurret.Path == "Code/Game/Game.Turret");
	}
}
