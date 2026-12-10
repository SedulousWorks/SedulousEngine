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
	/// Lays the plugin's data folder `folder` (its package's Data/) over `data` under `id`. True
	/// when laid, or when there is no such folder or it is laid already; false, logged naming both,
	/// when a file in it is already in the mount.
	public static bool Lay(LayeredFileSystem data, StringView id, StringView folder)
	{
		if (!DirectoryExists(folder) || data.HasLayer(id))
			return true;
		let refusal = scope String();
		if (data.AddLayer(id, new NativeFileSystem(folder), refusal) case .Err)
		{
			GlobalLog(.Error, "plugin '{}': its data files are not laid over the data root: {}", id, refusal);
			return false;
		}
		GlobalLog(.Information, "plugin '{}': data files laid over the data root from {}", id, folder);
		return true;
	}

	/// Lays the data folder of every plugin the running binary has: its packages in its checkout,
	/// and the copies an editor distribution keeps under `dataRoot` (Plugins/<id>/Data).
	public static void LayOwn(LayeredFileSystem data, StringView dataRoot)
	{
		let folders = scope List<PluginDataFolder>();
		defer { ClearAndDeleteItems!(folders); }
		PluginPackages.FindOwnPluginDataFolders(dataRoot, folders);
		for (let plugin in folders)
			Lay(data, plugin.Id, plugin.Folder);
	}
}
