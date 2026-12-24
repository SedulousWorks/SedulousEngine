using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Script;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Engine.Project;
using Sedulous.Editor.Project;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.Render.Pipeline;
using Sedulous.Script.Pipeline;
using Sedulous.Script.Resource;

namespace Sedulous.Editor.Core.Tests;

/// An asset whose file names the files that go with it, one per line, as a .gltf names its
/// buffers and images.
[Serializable]
class CompanionedAsset : Asset
{
	public override void CompanionFiles(StringView fileOnDisk, List<String> outFiles)
	{
		let text = scope String();
		if (File.ReadAllText(fileOnDisk, text) case .Err)
			return;
		for (let line in text.Split('\n'))
		{
			if (!line.IsEmpty)
				outFiles.Add(new String(line));
		}
	}
}

/// An asset that counts its reads: each read makes one. It names no file in the test that uses it
/// (a model's clip), so placing the files must make none.
[Serializable]
class CountedAsset : Asset
{
	public static int Made;

	public this()
	{
		Made++;
	}
}

/// A code language for the adoption test alone ("ad" files): its importer is the script one, which
/// imports code; it compiles nothing.
class AdoptedLanguageCook : IScriptLanguageCook
{
	public void NewAssetTemplate(BehaviorKind kind, StringView className, String outSource)
	{
		outSource.AppendF("class {}", className);
	}

	public bool Cook(StringView source, StringView sourceName, BehaviorClassSource outRecord, List<String> problems,
		IScriptIncludeReader includes = null) => false;

	public bool Check(StringView source, StringView sourceName, String outClassName, List<String> problems, Span<StringView> hidden,
		IScriptIncludeReader includes = null) => true;

	/// Its declarations take the language's own extension, as a language's may.
	public StringView DeclarationsFile => "engine.d.ad";
}

/// A language whose tools write obj/ beside a project's code, as a build from an outside editor
/// does.
class BuildOutputLanguageCook : IScriptLanguageCook
{
	public void NewAssetTemplate(BehaviorKind kind, StringView className, String outSource)
	{
		outSource.AppendF("class {}", className);
	}

	public bool Cook(StringView source, StringView sourceName, BehaviorClassSource outRecord, List<String> problems,
		IScriptIncludeReader includes = null) => false;

	public bool Check(StringView source, StringView sourceName, String outClassName, List<String> problems, Span<StringView> hidden,
		IScriptIncludeReader includes = null) => true;

	public void BuildOutputFolders(List<String> outFolders)
	{
		outFolders.Add(new .("obj"));
	}
}

/// A project's files follow its asset groups: Sources/<group>/, Code/<group>/ for code.
static class ProjectFilePlacementTests
{
	private static void Scratch(StringView name, String outPath)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), name, outPath);
		RemoveDirectoryRecursive(outPath);
	}

	private static void WriteText(StringView path, StringView text)
	{
		Test.Assert(CreateDirectory(PathParent(path, .. scope .())));
		Test.Assert(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok);
	}

	/// The file an instance's asset names, appended.
	private static void FileNameOf(Instance instance, String outFileName)
	{
		let object = instance.ReadObject();
		Test.Assert(object != null);
		defer delete object;
		if (let asset = Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as Asset)
			outFileName.Append(asset.FileName.Value);
	}

	/// A file-backed asset `asset` named `name` in `group`, naming `file`.
	private static Guid Add<T>(Group group, StringView name, T asset, StringView file) where T : Asset, ISerializable
	{
		let instance = group.CreateInstance(name, typeof(T).GetFullName(.. scope .()));
		Test.Assert(instance != null);
		asset.FileName.Set(file);
		Test.Assert(instance.WriteObject(asset) case .Ok);
		return instance.Id;
	}

	/// A project from before its files followed their groups: everything flat under Sources/,
	/// scripts too. Opened, each file moves into its group's folder and its asset follows (id kept,
	/// the import ledger's origin carried); its code goes into Code/ as its code assets go, a script
	/// in a folder at Sources/Code, which Code/ would hide, following it there once the folder is
	/// renamed; opening again moves nothing more. The host places them (PlaceAllFiles, then
	/// NameBehaviorsByKey) once its types are registered.
	[Test]
	public static void AnOlderProjectsFilesMoveIntoTheirGroupsFoldersWhenItOpens()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let dir = Scratch("scratch_editor_code_move", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let sources = PathJoin(dir, ProjectLayout.SourcesDir, .. scope .());
		let code = PathJoin(dir, ProjectLayout.CodeDir, .. scope .());
		let ledger = ImportPaths.ImportLedgerPath(PathJoin(dir, ProjectLayout.CacheDir, .. scope .()), .. scope .());

		// As an older editor left it: the assets naming files under Sources/, a folder Code there.
		let heroId = Guid(0x4E50, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1);
		let projectId = Guid(0x4E50, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2);
		let notesId = Guid(0x4E50, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3);
		OldCodeAssets.Write(dir, heroId, "", "Hero", EditorProject.cOldScriptType, "Hero.as", "angelscript");
		OldCodeAssets.Write(dir, projectId, "", "Game", EditorProject.cOldAssemblyType, "Game/Game.siproj", "silang");
		// A script that was in the folder Code/ will hide.
		OldCodeAssets.Write(dir, notesId, "", "Notes", EditorProject.cOldScriptType, "Code/Notes.as", "angelscript");
		WriteText(PathJoin(sources, "Hero.as", .. scope .()), "class Hero {}");
		WriteText(PathJoin(sources, "Game/Game.siproj", .. scope .()), "project");
		WriteText(PathJoin(sources, "Code/Notes.as", .. scope .()), "older");
		WriteText(PathJoin(sources, "Tiles.png", .. scope .()), "png");
		ImportPaths.RecordImportOrigin(ledger, "Tiles.png", "/elsewhere/Tiles.png");
		Guid tilesId;
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			let quality = project.SourceDb.RootGroup.CreateGroup("Quality");
			Test.Assert(quality != null);
			tilesId = Add(quality, "Tiles", scope RenderQualityAsset(), "Tiles.png"); // not code
		}

		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			project.PlaceAllFiles();
			project.NameBehaviorsByKey();
			let db = project.SourceDb;
			// Code: in Code/, its assets gone.
			Test.Assert(FileExists(PathJoin(code, "Hero.as", .. scope .())));
			Test.Assert(!FileExists(PathJoin(sources, "Hero.as", .. scope .())));
			Test.Assert(db.GetInstance(heroId) == null);
			// In the root group: Code/ itself (its folder under Sources/, Game/, left empty and gone).
			Test.Assert(FileExists(PathJoin(code, "Game.siproj", .. scope .())));
			Test.Assert(!DirectoryExists(PathJoin(sources, "Game", .. scope .())));
			Test.Assert(db.GetInstance(projectId) == null);
			// Not code, in the Quality group: Sources/Quality/, its origin carried.
			Test.Assert(FileNameOf(db.GetInstance(tilesId), .. scope .()) == "Quality/Tiles.png");
			Test.Assert(FileExists(PathJoin(sources, "Quality/Tiles.png", .. scope .())));
			Test.Assert(ImportPaths.ImportOriginOf(ledger, "Quality/Tiles.png", .. scope .()) == "/elsewhere/Tiles.png", "the origin follows the file");
			// The older folder, renamed; its script moved from it into Code/ (the renamed folder, left
			// empty, gone).
			Test.Assert(FileExists(PathJoin(code, "Notes.as", .. scope .())));
			Test.Assert(db.GetInstance(notesId) == null);
			Test.Assert(!DirectoryExists(PathJoin(sources, "Code", .. scope .())));
			Test.Assert(!DirectoryExists(PathJoin(sources, "Code.moved", .. scope .())));
			Test.Assert(project.SourceFile("Code/Hero.as", .. scope .()) == PathJoin(code, "Hero.as", .. scope .()));
			// And back: a file's source path, under Code/ or Sources/, either separator standing in it.
			Test.Assert(project.SourceNameOf(PathJoin(code, "Hero.as", .. scope .()), .. scope .()) == "Code/Hero.as");
			Test.Assert(project.SourceNameOf(scope $"{code}\\Enemies\\Wolf.as", .. scope .()) == "Code/Enemies/Wolf.as");
			// The project's folder itself in backslashes, as Windows gives it.
			let backslashed = scope String(code)..Replace('/', '\\');
			Test.Assert(project.SourceNameOf(scope $"{backslashed}\\Boss.as", .. scope .()) == "Code/Boss.as");
			Test.Assert(project.SourceNameOf(PathJoin(sources, "Quality/Tiles.png", .. scope .()), .. scope .()) == "Quality/Tiles.png");
			Test.Assert(project.SourceNameOf(PathJoin(dir, "Elsewhere/Hero.as", .. scope .()), .. scope .()).IsEmpty);
			Test.Assert(project.SourceNameOf(code, .. scope .()).IsEmpty, "the folder itself is no file in it");
		}

		// Again: nothing left to move.
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		project.PlaceAllFiles();
		let again = scope BehaviorNaming();
		project.NameBehaviorsByKey(again);
		Test.Assert(again.AssetsRemoved == 0);
		Test.Assert(FileNameOf(project.SourceDb.GetInstance(tilesId), .. scope .()) == "Quality/Tiles.png");
		Test.Assert(FileExists(PathJoin(code, "Hero.as", .. scope .())));
		Test.Assert(project.PlaceInGroupFolders(scope Instance[](project.SourceDb.GetInstance(tilesId))) == 0);
	}

	/// Placing the files reads only the assets whose header names one: a project of thousands of a
	/// model's clips, meshes and materials, which name none, read them all at each open and each
	/// group rename, for minutes.
	[Test]
	public static void PlacingFilesReadsNoAssetThatNamesNone()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		TestSerializables.RegisterAll(); // the counted asset, read back as itself
		let dir = Scratch("scratch_editor_place_reads", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let sources = PathJoin(dir, ProjectLayout.SourcesDir, .. scope .());
		Guid loneId;
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			let clips = project.SourceDb.RootGroup.CreateGroup("Clips");
			Test.Assert(clips != null);
			for (int i < 20)
			{
				let clip = clips.CreateInstance(scope $"Clip {i}", "Sedulous.Editor.Core.Tests.CountedAsset");
				Test.Assert(clip != null);
				Test.Assert(clip.WriteObject(scope CountedAsset()) case .Ok);
			}
			// One asset whose file is out of its group's folder, which the next open places.
			let art = project.SourceDb.RootGroup.CreateGroup("Art");
			loneId = Add(art, "Lone", scope RenderQualityAsset(), "Lone.png");
			WriteText(PathJoin(sources, "Lone.png", .. scope .()), "png");
			// A folder Code/ would hide, so the open's rename pass runs over every asset too.
			WriteText(PathJoin(sources, "Code/Old.txt", .. scope .()), "older");
		}

		// Opened again, as a project is: each asset's header is read by the scan, and none whole. Its
		// assets' types may not be registered yet (a plugin's, the pipeline's), and an asset of an
		// unknown type does not read: the host places the files once they are, reading only the one
		// naming a file.
		CountedAsset.Made = 0;
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		Test.Assert(FileExists(PathJoin(sources, "Lone.png", .. scope .())), "opening places nothing");
		Test.Assert(DirectoryExists(PathJoin(sources, "Code", .. scope .())));
		project.PlaceAllFiles();
		Test.Assert(FileExists(PathJoin(sources, "Art/Lone.png", .. scope .())), "the named one was placed");
		Test.Assert(FileNameOf(project.SourceDb.GetInstance(loneId), .. scope .()) == "Art/Lone.png");
		Test.Assert(CountedAsset.Made == 0, scope $"{CountedAsset.Made} reads of assets naming no file");

		// A rename of the clips' group reads none of them either.
		let all = scope List<Instance>();
		let clips = project.SourceDb.RootGroup.GetGroup("Clips");
		Test.Assert(clips != null);
		for (let instance in clips.Instances)
			all.Add(instance);
		Test.Assert(all.Count == 20);
		Test.Assert(project.PlaceInGroupFolders(all) == 0);
		Test.Assert(CountedAsset.Made == 0);
	}

	/// Files follow their groups: a move into another group moves the file into that group's
	/// folder (made when missing, the old one removed once empty), a file assets in two groups
	/// share stays where it is until they agree, and a name already taken in the folder takes the
	/// next free one.
	[Test]
	public static void AnAssetsFileFollowsItIntoItsGroupsFolder()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let dir = Scratch("scratch_editor_group_folders", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let sources = project.SourcesRoot(.. scope .());
		let root = project.SourceDb.RootGroup;
		let a = root.CreateGroup("A");
		let b = root.CreateGroup("B");
		WriteText(PathJoin(sources, "A/Lone.png", .. scope .()), "lone");
		WriteText(PathJoin(sources, "Shared.png", .. scope .()), "shared");
		WriteText(PathJoin(sources, "B/Lone.png", .. scope .()), "B's own"); // B's folder already has a Lone.png
		let lone = project.SourceDb.GetInstance(Add(a, "Lone", scope RenderQualityAsset(), "A/Lone.png"));
		let sharedA = project.SourceDb.GetInstance(Add(a, "SharedA", scope RenderQualityAsset(), "Shared.png"));
		let sharedB = project.SourceDb.GetInstance(Add(b, "SharedB", scope RenderQualityAsset(), "Shared.png"));

		// Moved to B: the file follows, beside B's own Lone.png under the next free name; A's
		// folder, empty now, goes.
		Test.Assert(project.SourceDb.MoveInstance(lone.Id, b) case .Ok);
		Test.Assert(project.PlaceInGroupFolders(scope Instance[](lone)) == 1);
		Test.Assert(FileNameOf(lone, .. scope .()) == "B/Lone.2.png");
		Test.Assert(FileExists(PathJoin(sources, "B/Lone.2.png", .. scope .())));
		Test.Assert(FileExists(PathJoin(sources, "B/Lone.png", .. scope .())));
		Test.Assert(!DirectoryExists(PathJoin(sources, "A", .. scope .())));

		// Shared by assets in A and B: stays.
		Test.Assert(project.PlaceInGroupFolders(scope Instance[](sharedA, sharedB)) == 0);
		Test.Assert(FileNameOf(sharedA, .. scope .()) == "Shared.png");
		Test.Assert(FileExists(PathJoin(sources, "Shared.png", .. scope .())));
		// Once both are in B, it follows them there.
		Test.Assert(project.SourceDb.MoveInstance(sharedA.Id, b) case .Ok);
		Test.Assert(project.PlaceInGroupFolders(scope Instance[](sharedA, sharedB)) == 1);
		Test.Assert(FileNameOf(sharedA, .. scope .()) == "B/Shared.png");
		Test.Assert(FileNameOf(sharedB, .. scope .()) == "B/Shared.png");
		Test.Assert(!FileExists(PathJoin(sources, "Shared.png", .. scope .())));
	}

	/// A file's companions (a model's buffers and textures beside it) move with it, keeping their
	/// places relative to it, and an asset naming one follows; one never moves on its own, so a
	/// texture in the model's tex/ folder stays there while its model is in place; and a file
	/// whose companion another file shares stays.
	[Test]
	public static void AFilesCompanionsMoveWithItAndNeverOnTheirOwn()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		TestSerializables.RegisterAll();
		let dir = Scratch("scratch_editor_companions", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let sources = project.SourcesRoot(.. scope .());
		let root = project.SourceDb.RootGroup;
		let crate = root.CreateGroup("Crate");
		WriteText(PathJoin(sources, "Crate/Crate.model", .. scope .()), "Crate.bin\ntex/wood.png\n");
		WriteText(PathJoin(sources, "Crate/Crate.bin", .. scope .()), "bin");
		WriteText(PathJoin(sources, "Crate/tex/wood.png", .. scope .()), "png");
		let model = project.SourceDb.GetInstance(Add(crate, "Crate", scope CompanionedAsset(), "Crate/Crate.model"));
		let wood = project.SourceDb.GetInstance(Add(crate, "wood", scope RenderQualityAsset(), "Crate/tex/wood.png"));

		// In place: the texture in tex/ is the model's, and stays.
		Test.Assert(project.PlaceInGroupFolders(scope Instance[](model, wood)) == 0);
		Test.Assert(FileNameOf(wood, .. scope .()) == "Crate/tex/wood.png");

		// The model's group renamed: the model moves, its companions with it, the texture's asset
		// following.
		Test.Assert(project.SourceDb.RenameGroup(crate, "Box") case .Ok);
		Test.Assert(project.PlaceInGroupFolders(scope Instance[](model, wood)) == 1);
		Test.Assert(FileNameOf(model, .. scope .()) == "Box/Crate.model");
		Test.Assert(FileNameOf(wood, .. scope .()) == "Box/tex/wood.png");
		Test.Assert(FileExists(PathJoin(sources, "Box/Crate.bin", .. scope .())));
		Test.Assert(FileExists(PathJoin(sources, "Box/tex/wood.png", .. scope .())));
		Test.Assert(!DirectoryExists(PathJoin(sources, "Crate", .. scope .())));

		// Two files sharing a companion (flat models naming one texture): neither moves, or the
		// other would lose it.
		let twins = root.CreateGroup("Twins");
		WriteText(PathJoin(sources, "One.model", .. scope .()), "shared.png\n");
		WriteText(PathJoin(sources, "Two.model", .. scope .()), "shared.png\n");
		WriteText(PathJoin(sources, "shared.png", .. scope .()), "png");
		let one = project.SourceDb.GetInstance(Add(twins, "One", scope CompanionedAsset(), "One.model"));
		let two = project.SourceDb.GetInstance(Add(twins, "Two", scope CompanionedAsset(), "Two.model"));
		Test.Assert(project.PlaceInGroupFolders(scope Instance[](one, two)) == 0);
		Test.Assert(FileNameOf(one, .. scope .()) == "One.model");
		Test.Assert(FileExists(PathJoin(sources, "shared.png", .. scope .())));
	}

	/// The keys of the project's code records in `language`, in the order listed.
	static void CodeKeys(EditorProject project, StringView language, List<String> outKeys)
	{
		let records = project.ListCode(.. scope .());
		defer { ClearAndDeleteItems!(records); }
		for (let record in records)
			if (record.Language == language)
				outKeys.Add(new .(record.Key));
	}

	/// The code is the files under Code/: a script is code where it lies, in any folder, while a
	/// file no language takes and the declarations written there for an outside editor are none.
	[Test]
	public static void TheFilesWrittenForAnOutsideEditorAreNoCode()
	{
		ScriptPipeline.RegisterAll();
		ScriptLanguageCooks.Register("adopted", "ad", new AdoptedLanguageCook());
		let dir = Scratch("scratch_editor_code_tooling", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;

		let code = project.CodeRoot(.. scope .());
		CreateDirectory(code);
		WriteText(PathJoin(code, "Enemies/Boss.ad", .. scope .()), "class Boss {}");
		WriteText(PathJoin(code, "Notes.txt", .. scope .()), "not code");
		WriteText(PathJoin(code, "engine.d.ad", .. scope .()), "class Declared {}");
		let keys = CodeKeys(project, "adopted", .. scope .());
		defer { ClearAndDeleteItems!(keys); }
		Test.Assert((keys.Count == 1) && (keys[0] == "Enemies/Boss.ad"), "the declarations are no code");
		Test.Assert(project.SourceDb.RootGroup.GetGroup("Enemies") == null, "code is no asset");
	}

	/// What a language's own tools write under Code/ (the folders its cook names, where a build
	/// from an outside editor puts generated sources) and a hidden folder (.vscode/) are not the
	/// project's code: a script there is no code record, at any depth, while the script beside
	/// them is.
	[Test]
	public static void ALanguagesBuildOutputAndHiddenFoldersUnderCodeAreNoCode()
	{
		ScriptPipeline.RegisterAll();
		ScriptLanguageCooks.Register("adopted", "ad", new AdoptedLanguageCook());
		ScriptLanguageCooks.Register("build-output-test", "bo", new BuildOutputLanguageCook());
		defer ScriptLanguageCooks.Unregister("build-output-test");
		let dir = Scratch("scratch_editor_code_build_output", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;

		String[4] files = .("Code/Enemies/Boss.ad", "Code/obj/Debug/Generated.ad", "Code/Tools/obj/Generated.ad",
			"Code/.vscode/Tool.ad");
		for (let path in files)
			WriteText(project.SourceFile(path, .. scope .()), "class Boss {}");
		let keys = CodeKeys(project, "adopted", .. scope .());
		defer { ClearAndDeleteItems!(keys); }
		Test.Assert((keys.Count == 1) && (keys[0] == "Enemies/Boss.ad"));
	}
}
