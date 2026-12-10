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
}
