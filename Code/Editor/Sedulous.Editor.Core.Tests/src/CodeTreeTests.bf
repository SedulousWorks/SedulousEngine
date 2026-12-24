using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core.Tests;

/// The project's code folders as a tree (CodeTree): what is listed and in what order, and how it
/// follows the files a sweep found changed.
static class CodeTreeTests
{
	private static void Root(String outRoot)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_editor_code_tree", outRoot);
	}

	private static void Write(StringView root, StringView path)
	{
		let full = PathJoin(root, path, .. scope .());
		Test.Assert(CreateDirectory(PathParent(full, .. scope .())));
		Test.Assert(System.IO.File.WriteAllText(full, "x") case .Ok);
	}

	private static bool NamesAre(CodeEntry folder, params StringView[] expected)
	{
		if (folder.Children.Count != expected.Count)
			return false;
		for (int i < expected.Count)
		{
			if (folder.Children[i].Name != expected[i])
				return false;
		}
		return true;
	}

	/// Code/ is listed folders first, each by name, without a language's build output or anything
	/// hidden; Plugins/ is no tree while the project has no such folder.
	[Test]
	public static void TheCodeTreeListsCodeFoldersFirstWithoutBuildOutputOrHiddenNames()
	{
		let root = Root(.. scope .());
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		Write(root, "Code/Enemies/Boss.as");
		Write(root, "Code/Enemies/Grunt.as");
		Write(root, "Code/Enemies/obj/Generated.cs");
		Write(root, "Code/.vscode/settings.json");
		Write(root, "Code/.editorconfig");
		Write(root, "Code/README.md");
		Write(root, "Code/aardvark.txt");
		let buildOutput = scope List<String>() { "obj" };

		let tree = scope CodeTree(root);
		tree.Load(buildOutput);
		Test.Assert(tree.Root("Plugins") == null);
		let code = tree.Root("Code");
		Test.Assert(code != null);
		Test.Assert(NamesAre(code, "Enemies", "aardvark.txt", "README.md"));
		let enemies = tree.Find("Code/Enemies");
		Test.Assert(enemies != null);
		Test.Assert(enemies.IsFolder);
		Test.Assert(enemies.Path == "Code/Enemies");
		Test.Assert(NamesAre(enemies, "Boss.as", "Grunt.as"));
		Test.Assert(tree.Find("Code/Enemies/Boss.as").Parent == enemies);
		Test.Assert(tree.Find("Code/Enemies/obj/Generated.cs") == null);
	}

	/// What a sweep found is applied: a file in a new folder brings the folder, Plugins/ appears with
	/// its first file, a file gone goes, and a folder gone from disk goes with its files. A path
	/// passed by, outside the code folders, or none, changes nothing.
	[Test]
	public static void TheCodeTreeFollowsWhatASweepFound()
	{
		let root = Root(.. scope .());
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		Write(root, "Code/Enemies/Boss.as");
		Write(root, "Code/Enemies/Grunt.as");
		Write(root, "Code/README.md");
		let buildOutput = scope List<String>() { "obj" };
		let tree = scope CodeTree(root);
		tree.Load(buildOutput);
		var version = tree.Version;

		Write(root, "Code/Ui/Hud.as");
		Write(root, "Plugins/Weather/Plugin.xml");
		Test.Assert(System.IO.File.Delete(PathJoin(root, "Code/README.md", .. scope .())) case .Ok);
		Test.Assert(RemoveDirectoryRecursive(PathJoin(root, "Code/Enemies", .. scope .())));
		let found = scope List<String>() { "Code/Ui/Hud.as", "Plugins/Weather/Plugin.xml", "Code/README.md",
			"Code/Enemies/Boss.as", "Code/Enemies/Grunt.as" };
		Test.Assert(tree.Apply(found, buildOutput));
		Test.Assert(tree.Version > version);
		Test.Assert(NamesAre(tree.Root("Code"), "Ui"));
		Test.Assert(tree.Find("Code/Ui/Hud.as") != null);
		Test.Assert(tree.Root("Plugins") != null);
		Test.Assert(NamesAre(tree.Root("Plugins"), "Weather"));

		// The last file of Plugins/ gone with the folder: no tree again.
		Test.Assert(RemoveDirectoryRecursive(PathJoin(root, "Plugins", .. scope .())));
		Test.Assert(tree.Apply(scope List<String>() { "Plugins/Weather/Plugin.xml" }, buildOutput));
		Test.Assert(tree.Root("Plugins") == null);

		// A file emptied out of a folder still there keeps the folder.
		Test.Assert(System.IO.File.Delete(PathJoin(root, "Code/Ui/Hud.as", .. scope .())) case .Ok);
		Test.Assert(tree.Apply(scope List<String>() { "Code/Ui/Hud.as" }, buildOutput));
		Test.Assert(tree.Find("Code/Ui") != null);
		Test.Assert(tree.Find("Code/Ui").Children.IsEmpty);

		version = tree.Version;
		Write(root, "Code/obj/Generated.cs");
		Test.Assert(!tree.Apply(scope List<String>() { "Code/obj/Generated.cs", "Sources/Level.xasset", "Code" }, buildOutput));
		Test.Assert(!tree.Apply(Span<String>(), buildOutput));
		Test.Assert(tree.Version == version);
	}

	/// CodeFolders: the tree loads on the watch lane; a Code/ change the cook's sweep found is
	/// applied, a path outside Code/ is not; Plugins/ is swept by its own watch, which passes by a
	/// hidden folder.
	[Test]
	public static void TheCodeFoldersFollowTheCooksSweepForCodeAndTheirOwnForPlugins()
	{
		let root = Root(.. scope .());
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		Write(root, "Code/Player.as");
		let tasks = scope TaskPool(1);
		let lane = tasks.CreateLane("Watch");
		let folders = scope CodeFolders(root);
		defer tasks.Finish();
		Test.Assert(folders.Tree == null);
		folders.Start(tasks, lane);
		tasks.Finish();
		Test.Assert(folders.Tree != null);
		Test.Assert(folders.Tree.Find("Code/Player.as") != null);
		Test.Assert(folders.Tree.Root("Plugins") == null);

		Write(root, "Code/Ui/Hud.as");
		Write(root, "Sources/Level.xasset");
		folders.TakeSourceChanges(scope List<String>() { "Code/Ui/Hud.as", "Level.xasset" });
		Test.Assert(folders.Tree.Find("Code/Ui/Hud.as") != null);

		Write(root, "Plugins/Weather/Plugin.xml");
		Write(root, "Plugins/Weather/.vs/state.json");
		bool seen = false;
		for (int i = 0; (i < 400) && !seen; i++)
		{
			folders.Update();
			tasks.Finish();
			seen = folders.Tree.Find("Plugins/Weather/Plugin.xml") != null;
			System.Threading.Thread.Sleep(10);
		}
		Test.Assert(seen);
		Test.Assert(folders.Tree.Find("Plugins/Weather/.vs") == null);
	}
}
