using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Runtime;

namespace Sedulous.Runtime.Tests;

/// Where a binary's plugin packages are: its checkout's Code/Plugins, three folders above its build
/// folder, and in it the package whose manifest names a plugin.
class PluginPackagesTests
{
	private static void WritePackage(StringView dir, StringView id)
	{
		Test.Assert(CreateDirectory(dir));
		let manifest = scope PluginManifest();
		manifest.Id.Set(id);
		manifest.Name.Set(id);
		manifest.Version.Set("1.0.0");
		Test.Assert(System.IO.File.WriteAllText(PathJoin(dir, PluginManifest.cFileName, .. scope .()), manifest.Write(.. scope .())) case .Ok);
	}

	[Test]
	public static void ABinaryInACheckoutsBuildFindsItsPackagesByManifest()
	{
		let root = PathJoin(GetCurrentDirectory(.. scope .()), "scratch_plugin_packages", .. scope .());
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		let binary = PathJoin(root, "Code/build/Debug_Linux64/Player", .. scope .());
		Test.Assert(CreateDirectory(binary));
		let packages = PathJoin(root, "Code/Plugins", .. scope .());
		WritePackage(PathJoin(packages, "Lamp", .. scope .()), "lamp");
		WritePackage(PathJoin(packages, "Torch", .. scope .()), "torch");

		let found = PluginPackages.PackagesRootOf(binary, .. scope .());
		Test.Assert(found == packages, found);
		Test.Assert(PluginPackages.PackagesRootOf(scope $"{binary}/", .. scope .()) == packages, "a trailing separator is the same folder");
		let dir = scope String();
		Test.Assert(PluginPackages.FindPackage(packages, "torch", dir));
		Test.Assert(dir == PathJoin(packages, "Torch", .. scope .()), dir);
		Test.Assert(!PluginPackages.FindPackage(packages, "candle", dir), "no package names it");
		Test.Assert(!PluginPackages.FindPackage("", "torch", dir), "no packages folder");

		// A binary not in a checkout's build has none.
		let outside = PathJoin(root, "Games/Lamp/bin", .. scope .());
		Test.Assert(CreateDirectory(outside));
		Test.Assert(PluginPackages.PackagesRootOf(outside, .. scope .()).IsEmpty);
	}

	/// A plugin's data files are in its package in a source checkout, and in the copy an editor
	/// distribution keeps under its data root, where no package folder is.
	[Test]
	public static void APluginsDataFolderIsItsPackagesDataElseTheDistributionsCopy()
	{
		let root = PathJoin(GetCurrentDirectory(.. scope .()), "scratch_runtime_plugin_data", .. scope .());
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		Test.Assert(CreateDirectory(PathJoin(root, "Code/Plugins/Lamp/Data/Engine", .. scope .())));
		Test.Assert(CreateDirectory(PathJoin(root, "Data/Plugins/torch/Data/Editor", .. scope .())));
		Test.Assert(CreateDirectory(PathJoin(root, "Code/Plugins/Bare", .. scope .())));
		let data = PathJoin(root, "Data", .. scope .());

		let listed = scope List<LinkedPluginFolder>();
		defer { ClearAndDeleteItems!(listed); }
		void AddListed(StringView id, StringView name)
		{
			let folder = new LinkedPluginFolder();
			folder.Id.Set(id);
			PathJoin(root, scope $"Code/Plugins/{name}", folder.PackageDir);
			listed.Add(folder);
		}
		AddListed("lamp", "Lamp");
		AddListed("bare", "Bare");
		let found = scope String();
		PluginPackages.FindPluginDataFolder(data, "lamp", listed, found);
		Test.Assert(found == PathJoin(root, "Code/Plugins/Lamp/Data", .. scope .()), found);
		PluginPackages.FindPluginDataFolder(data, "torch", listed, found);
		Test.Assert(found == PathJoin(data, "Plugins/torch/Data", .. scope .()), found);
		PluginPackages.FindPluginDataFolder(data, "bare", listed, found);
		Test.Assert(found.IsEmpty, "a package with no Data/");
		PluginPackages.FindPluginDataFolder("", "torch", listed, found);
		Test.Assert(found.IsEmpty, "no data root: no copy");
	}
}
