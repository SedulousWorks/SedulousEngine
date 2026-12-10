using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;

namespace Sedulous.Runtime;

/// A plugin this binary links and the package folder its files are in: the checkout's
/// Code/Plugins/<Name> for an engine plugin.
class LinkedPluginFolder
{
	public String Id = new .() ~ delete _;
	public String PackageDir = new .() ~ delete _;
}

/// A plugin's data folder: the files it reads at the paths they would have under the data root.
class PluginDataFolder
{
	public String Id = new .() ~ delete _;
	public String Folder = new .() ~ delete _;
}

/// Where the packages of the plugins a binary links are on disk. Plugins are compiled into each
/// binary, so a binary built in an engine checkout (build/<Config>_<Platform>/<Project>) finds them
/// in that checkout's Code/Plugins; a binary outside one (a distribution, the web) has none.
static class PluginPackages
{
	/// Where an editor distribution keeps the official plugins' files, under its data root: each
	/// plugin's under `Plugins/<id>/` (its data files in `Plugins/<id>/Data`), since no package
	/// folder is there.
	public const String cDistributionPluginsFolder = "Plugins";

	/// The engine checkout's plugin packages a binary in its build directory was built from:
	/// <checkout>/Code/Plugins, three folders above build/<Config>_<Platform>/<Project>. Empty when
	/// there is none.
	public static void PackagesRootOf(StringView binaryDir, String outRoot)
	{
		outRoot.Clear();
		let trimmed = scope String(binaryDir);
		while (trimmed.EndsWith("/") || trimmed.EndsWith("\\"))
			trimmed.RemoveFromEnd(1);
		let code = PathParent(PathParent(PathParent(trimmed, .. scope .()), .. scope .()), .. scope .());
		let root = PathJoin(code, "Plugins", .. scope .());
		if (!code.IsEmpty && DirectoryExists(root))
			outRoot.Set(root);
	}

	/// The package folder under `packagesRoot` whose Plugin.xml is plugin `id`'s.
	public static bool FindPackage(StringView packagesRoot, StringView id, String outDir)
	{
		if (packagesRoot.IsEmpty)
			return false;
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		ListDirectory(packagesRoot, scope [&](name, isDirectory) =>
			{
				if (isDirectory)
					names.Add(new .(name));
			});
		for (let name in names)
		{
			let dir = PathJoin(packagesRoot, name, .. scope .());
			let manifest = scope PluginManifest();
			if ((PluginManifest.Load(dir, manifest) case .Ok) && (manifest.Id == id))
			{
				outDir.Set(dir);
				return true;
			}
		}
		return false;
	}

	/// The plugins the running binary links (PluginRegistry) whose package folder it can find, each
	/// once, sorted by id, appended to `outFolders` (the caller's to delete); none outside a checkout.
	public static void OwnPackageFolders(List<LinkedPluginFolder> outFolders)
	{
		let root = PackagesRootOf(GetExecutableDirectory(.. scope .()), .. scope .());
		if (root.IsEmpty)
			return;
		let ids = scope List<StringView>();
		for (let part in PluginRegistry.Parts)
		{
			if (!ids.Contains(part.PluginId))
				ids.Add(part.PluginId);
		}
		ids.Sort(scope (a, b) => a <=> b);
		for (let id in ids)
		{
			let dir = scope String();
			if (!FindPackage(root, id, dir))
				continue;
			let folder = new LinkedPluginFolder();
			folder.Id.Set(id);
			folder.PackageDir.Set(dir);
			outFolders.Add(folder);
		}
	}

	/// Where plugin `id`'s data files are, into `outFolder`: its package's Data/ as `listed` names
	/// the package (a source checkout's), else the copy an editor distribution keeps under
	/// `dataRoot` (`Plugins/<id>/Data`); empty when neither is there.
	public static void FindPluginDataFolder(StringView dataRoot, StringView id, Span<LinkedPluginFolder> listed, String outFolder)
	{
		outFolder.Clear();
		for (let plugin in listed)
		{
			if (plugin.Id != id)
				continue;
			let folder = PathJoin(plugin.PackageDir, "Data", .. scope .());
			if (DirectoryExists(folder))
			{
				outFolder.Set(folder);
				return;
			}
		}
		if (dataRoot.IsEmpty)
			return;
		let copied = PathJoin(PathJoin(PathJoin(dataRoot, cDistributionPluginsFolder, .. scope .()), id, .. scope .()), "Data", .. scope .());
		if (DirectoryExists(copied))
			outFolder.Set(copied);
	}

	/// Every plugin data folder the running binary has, appended to `outFolders` (the caller's to
	/// delete): each of its packages' Data/ (a source checkout's), and each copy an editor
	/// distribution keeps under `dataRoot`.
	public static void FindOwnPluginDataFolders(StringView dataRoot, List<PluginDataFolder> outFolders)
	{
		let listed = scope List<LinkedPluginFolder>();
		defer { ClearAndDeleteItems!(listed); }
		OwnPackageFolders(listed);
		for (let plugin in listed)
		{
			let folder = PathJoin(plugin.PackageDir, "Data", .. scope .());
			if (!DirectoryExists(folder))
				continue;
			let found = new PluginDataFolder();
			found.Id.Set(plugin.Id);
			found.Folder.Set(folder);
			outFolders.Add(found);
		}
		if (dataRoot.IsEmpty)
			return;
		let copies = PathJoin(dataRoot, cDistributionPluginsFolder, .. scope .());
		let ids = scope List<String>();
		defer { ClearAndDeleteItems!(ids); }
		ListDirectory(copies, scope [&](name, isDirectory) =>
			{
				if (isDirectory)
					ids.Add(new .(name));
			});
		ids.Sort(scope (a, b) => a <=> b);
		for (let id in ids)
		{
			bool known = false;
			for (let plugin in outFolders)
				known |= (plugin.Id == id);
			let folder = PathJoin(PathJoin(copies, id, .. scope .()), "Data", .. scope .());
			if (known || !DirectoryExists(folder))
				continue;
			let found = new PluginDataFolder();
			found.Id.Set(id);
			found.Folder.Set(folder);
			outFolders.Add(found);
		}
	}
}
