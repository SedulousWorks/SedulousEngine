using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Runtime;
using Sedulous.VFS;

namespace Sedulous.Engine.DefaultApp;

/// A plugin package's data files: its `Data/` folder laid over the data mount under the plugin's
/// id, so a file it holds is read at the path it would have under the data root.
static class PluginData
{
	/// Lays the `Data/` folder of the plugin package `packageDir` over `data` under `id`. True when
	/// laid, or when the package has no Data/ or is laid already; false, logged naming both, when a
	/// file in it is already in the mount.
	public static bool Lay(LayeredFileSystem data, StringView id, StringView packageDir)
	{
		let folder = PathJoin(packageDir, "Data", .. scope .());
		if (!DirectoryExists(folder) || data.HasLayer(id))
			return true;
		let refusal = scope String();
		if (data.AddLayer(id, new NativeFileSystem(folder), refusal) case .Err)
		{
			GlobalLog(.Error, "plugin '{}': its Data/ is not laid over the data root: {}", id, refusal);
			return false;
		}
		GlobalLog(.Information, "plugin '{}': Data/ laid over the data root from {}", id, folder);
		return true;
	}

	/// Lays the Data/ of every plugin the running binary links whose package its checkout holds
	/// (PluginPackages.OwnPackageFolders; outside a checkout, none).
	public static void LayLinked(LayeredFileSystem data)
	{
		let folders = scope List<LinkedPluginFolder>();
		defer { ClearAndDeleteItems!(folders); }
		PluginPackages.OwnPackageFolders(folders);
		for (let plugin in folders)
			Lay(data, plugin.Id, plugin.PackageDir);
	}
}
