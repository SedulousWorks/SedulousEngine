using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Runtime;
using Sedulous.VFS;
using Sedulous.Engine.DefaultApp;
using Sedulous.Content;
using Sedulous.Editor.Project;

namespace Sedulous.Integration.Plugins;

/// The official plugin packages' data files: each package's Data/ is laid over the engine's data
/// root, and a path two of them hold, or one of them and the data root, is refused when it is
/// laid. This keeps the tree free of such clashes, so no host ever meets one.
class PluginDataTests
{
	/// The checkout's official packages, Code/Plugins/<Name>, beside the data root it found.
	private static void OfficialPackages(StringView dataRoot, List<String> outPackages)
	{
		let plugins = PathJoin(PathParent(dataRoot, .. scope .()), "Code/Plugins", .. scope .());
		ListDirectory(plugins, scope [&](name, isDirectory) =>
			{
				if (isDirectory)
					outPackages.Add(PathJoin(plugins, name, .. new .()));
			});
	}

	[Test]
	public static void TheOfficialPackagesDataHoldsNoPathTheDataRootOrAnotherPackageHolds()
	{
		let dataRoot = FindDataRoot(.. scope .());
		Test.Assert(!dataRoot.IsEmpty);
		let data = scope LayeredFileSystem(new NativeFileSystem(dataRoot), "the data root");
		let packages = scope List<String>();
		defer { ClearAndDeleteItems!(packages); }
		OfficialPackages(dataRoot, packages);
		Test.Assert(!packages.IsEmpty);
		for (let package in packages)
		{
			let folder = PathJoin(package, "Data", .. scope .());
			if (!DirectoryExists(folder))
				continue;
			let refusal = scope String();
			let laid = data.AddLayer(PathFilename(package, .. scope .()), new NativeFileSystem(folder), refusal);
			Test.Assert(laid case .Ok, refusal);
		}

		// The dialogue plugin's page markup is in its package, read at the path it had under the
		// data root.
		Test.Assert(!FileExists(PathJoin(dataRoot, "Editor/Dialogue/CastPage.xml", .. scope .())));
		Test.Assert(data.Exists("Editor/Dialogue/CastPage.xml"));
	}

	[Test]
	public static void AHostLaysTheDataOfEachPluginItLinksFromItsCheckout()
	{
		let dataRoot = FindDataRoot(.. scope .());
		Test.Assert(!dataRoot.IsEmpty);
		let data = scope LayeredFileSystem(new NativeFileSystem(dataRoot), "the data root");
		PluginData.LayOwn(data, dataRoot);
		let folders = scope List<LinkedPluginFolder>();
		defer { ClearAndDeleteItems!(folders); }
		PluginPackages.OwnPackageFolders(folders);
		Test.Assert(!folders.IsEmpty, "a test binary in the checkout's build finds its plugins' packages");
		for (let plugin in folders)
			Test.Assert(data.HasLayer(plugin.Id) == DirectoryExists(PathJoin(plugin.PackageDir, "Data", .. scope .())), plugin.Id);
	}

	/// The dialogue plugin's content holds a conversation box to start from: a project that enables
	/// the plugin sees its document and its sheet in Plugins/dialogue, read from the package.
	[Test]
	public static void TheDialoguePluginsContentHoldsItsConversationBox()
	{
		let dir = PathJoin(GetCurrentDirectory(.. scope .()), "scratch_plugin_dialogue_box", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Box") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		project.Settings.EnablePlugin("dialogue");
		project.RelinkPluginContent(scope ContentChanges());
		let document = project.SourceDb.GetInstanceByPath("Plugins/dialogue/DialogueBox");
		let sheet = project.SourceDb.GetInstanceByPath("Plugins/dialogue/DialogueBoxSheet");
		Test.Assert((document != null) && (document.TypeName == "Sedulous.GUI.Pipeline.GuiDocumentAsset"));
		Test.Assert((sheet != null) && (sheet.TypeName == "Sedulous.GUI.Pipeline.GuiStyleSheetAsset"));
		Test.Assert(FileExists(project.SourceFile("Plugins/dialogue/DialogueBox.xml", .. scope .())), "its source in the package");
	}
}
