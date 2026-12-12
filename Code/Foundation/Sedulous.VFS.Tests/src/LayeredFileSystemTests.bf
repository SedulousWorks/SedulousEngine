using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.VFS;

namespace Sedulous.VFS.Tests;

/// Folders laid over a base and read as one tree: what a plugin package's Data/ is to the data root.
class LayeredFileSystemTests
{
	/// A folder of files on disk: `files` written with one byte each.
	private static void WriteTree(StringView root, params StringView[] files)
	{
		let disk = scope NativeFileSystem(root);
		uint8[1] one = .(1);
		for (let file in files)
			Test.Assert(disk.Save(file, .(&one[0], 1)) case .Ok);
	}

	/// Whether listing `folder` names `name` exactly once.
	private static bool Lists(LayeredFileSystem fs, StringView folder, StringView name)
	{
		let entries = scope List<DirEntry>();
		defer { for (var entry in ref entries) entry.Dispose(); }
		if (fs.Enumerate(folder, entries) case .Err)
			return false;
		int count = 0;
		for (let entry in entries)
			count += (entry.Name == name) ? 1 : 0;
		return count == 1;
	}

	[Test]
	public static void ALayersFilesAreReadAtTheirPathsInTheBaseAndLeaveWithIt()
	{
		let root = "scratch_vfs_layers";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		WriteTree("scratch_vfs_layers/Data", "Engine/Shaders/forward.hlsl", "Editor/Code/xml.xml");
		WriteTree("scratch_vfs_layers/Lamp/Data", "Engine/Shaders/lamp.hlsl", "Editor/Lamp/Page.xml");

		let data = scope LayeredFileSystem(new NativeFileSystem("scratch_vfs_layers/Data"), "the data root");
		Test.Assert(!data.Exists("Engine/Shaders/lamp.hlsl"));
		Test.Assert(data.AddLayer("lamp", new NativeFileSystem("scratch_vfs_layers/Lamp/Data")) case .Ok);
		Test.Assert(data.HasLayer("lamp"));
		Test.Assert(data.Exists("Engine/Shaders/lamp.hlsl"));
		Test.Assert(data.Exists("Engine/Shaders/forward.hlsl"));
		let stream = data.Open("Editor/Lamp/Page.xml", .Read);
		Test.Assert(stream != null);
		delete stream;
		Test.Assert(data.Stat("Engine/Shaders/lamp.hlsl", var info));
		Test.Assert(info.Size == 1);

		// A folder both hold is listed once, with the files of each.
		Test.Assert(Lists(data, "", "Engine"));
		Test.Assert(Lists(data, "Engine/Shaders", "forward.hlsl"));
		Test.Assert(Lists(data, "Engine/Shaders", "lamp.hlsl"));
		Test.Assert(Lists(data, "Editor", "Lamp"));

		// A write lands where the path is held; a new file goes to the base.
		uint8[2] two = .(2, 2);
		Test.Assert(data.Save("Editor/Lamp/Page.xml", .(&two[0], 2)) case .Ok);
		Test.Assert(FileExists("scratch_vfs_layers/Lamp/Data/Editor/Lamp/Page.xml"));
		Test.Assert(!FileExists("scratch_vfs_layers/Data/Editor/Lamp/Page.xml"));
		Test.Assert(data.Save("Editor/new.xml", .(&two[0], 2)) case .Ok);
		Test.Assert(FileExists("scratch_vfs_layers/Data/Editor/new.xml"));

		Test.Assert(data.RemoveLayer("lamp"));
		Test.Assert(!data.RemoveLayer("lamp"));
		Test.Assert(!data.Exists("Engine/Shaders/lamp.hlsl"));
		Test.Assert(!Lists(data, "Editor", "Lamp"));
		Test.Assert(data.Exists("Engine/Shaders/forward.hlsl"));
	}

	[Test]
	public static void ALayerHoldingAPathAlreadyHeldIsRefusedNamingBoth()
	{
		let root = "scratch_vfs_clash";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		WriteTree("scratch_vfs_clash/Data", "Engine/Shaders/forward.hlsl");
		WriteTree("scratch_vfs_clash/Lamp", "Engine/Shaders/lamp.hlsl");
		WriteTree("scratch_vfs_clash/Torch", "Engine/Shaders/lamp.hlsl");
		WriteTree("scratch_vfs_clash/Bad", "Engine/Shaders/forward.hlsl");

		let data = scope LayeredFileSystem(new NativeFileSystem("scratch_vfs_clash/Data"), "the data root");
		Test.Assert(data.AddLayer("lamp", new NativeFileSystem("scratch_vfs_clash/Lamp")) case .Ok);

		let refusal = scope String();
		Test.Assert(data.AddLayer("torch", new NativeFileSystem("scratch_vfs_clash/Torch"), refusal) case .Err(.AlreadyExists));
		Test.Assert(refusal == "'Engine/Shaders/lamp.hlsl' is in both torch and lamp", refusal);
		Test.Assert(!data.HasLayer("torch"));

		Test.Assert(data.AddLayer("bad", new NativeFileSystem("scratch_vfs_clash/Bad"), refusal) case .Err(.AlreadyExists));
		Test.Assert(refusal == "'Engine/Shaders/forward.hlsl' is in both bad and the data root", refusal);

		// A second layer of a name already laid is refused too.
		Test.Assert(data.AddLayer("lamp", new NativeFileSystem("scratch_vfs_clash/Torch"), refusal) case .Err(.InvalidArgument));
		Test.Assert(data.LayerCount == 1);
	}

	[Test]
	public static void ALayeredMountsWatchSeesAChangeInALayerLaidAfterTheWatchBegan()
	{
		let root = "scratch_vfs_layer_watch";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		WriteTree("scratch_vfs_layer_watch/Data", "Engine/Shaders/forward.hlsl");
		WriteTree("scratch_vfs_layer_watch/Lamp", "Engine/Shaders/lamp.hlsl");

		let data = scope LayeredFileSystem(new NativeFileSystem("scratch_vfs_layer_watch/Data"), "the data root");
		let changes = data.ChangeSource;
		Test.Assert(changes != null);
		changes.Track("Engine/Shaders");
		Test.Assert(data.AddLayer("lamp", new NativeFileSystem("scratch_vfs_layer_watch/Lamp")) case .Ok);
		let changed = scope List<String>();
		defer { ClearAndDeleteItems!(changed); }
		Test.Assert(!changes.Poll(changed), "what was there when it was laid is no change");

		WriteTree("scratch_vfs_layer_watch/Lamp", "Engine/Shaders/lamp_extra.hlsl");
		Test.Assert(changes.Poll(changed));
		bool sawExtra = false;
		for (let path in changed)
			sawExtra |= (path == "Engine/Shaders/lamp_extra.hlsl");
		Test.Assert(sawExtra);
	}
}
