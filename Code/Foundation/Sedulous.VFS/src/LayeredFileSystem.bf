using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;

namespace Sedulous.VFS;

/// One mount made of a base and named layers over it, read as one tree. A plugin package's Data/
/// is laid over the engine's data root this way, so a file the package holds is read at the same
/// path it had under the data root, and no caller knows where it is.
///
/// Nothing shadows anything: a layer that holds a file the base or another layer already holds is
/// refused when it is added, naming both, so which one answers never depends on order. A write
/// goes to the place that holds the path, and a new file to the base. The change source watches
/// the base and every layer, those added after a Track included.
class LayeredFileSystem : IFileSystem, IEnumerableFileSystem, IWritableFileSystem, IStatFileSystem, IWatchableFileSystem
{
	private class Layer
	{
		public String Name = new .() ~ delete _;
		public IFileSystem FileSystem ~ delete _;
	}

	private IFileSystem mBase ~ delete _;
	private String mBaseName = new .() ~ delete _;
	private List<Layer> mLayers = new .() ~ DeleteContainerAndItems!(_);
	/// Lazy: most mounts are never watched.
	private LayeredChangeSource mChangeSource ~ delete _;

	/// `base` is CONSUMED; `baseName` is how a refusal names it ("the data root").
	public this(IFileSystem @base, StringView baseName)
	{
		mBase = @base;
		mBaseName.Set(baseName);
	}

	public IFileSystem Base => mBase;
	public int LayerCount => mLayers.Count;
	public StringView LayerName(int index) => mLayers[index].Name;
	public bool HasLayer(StringView name) => FindLayer(name) != null;

	/// Lays `layer` over the mount under `name`; CONSUMED, and deleted when refused. Refused
	/// (AlreadyExists) when a file it holds is also held by the base or another layer, with
	/// `outRefusal` saying which path and where; and (InvalidArgument) when a layer of that name is
	/// already laid or the layer cannot be listed.
	public Result<void, ErrorCode> AddLayer(StringView name, IFileSystem layer, String outRefusal = null)
	{
		let enumerable = layer as IEnumerableFileSystem;
		if ((enumerable == null) || (FindLayer(name) != null))
		{
			if (outRefusal != null)
				outRefusal.Set(scope $"'{name}' cannot be laid over {mBaseName}: {(enumerable == null) ? "it cannot be listed" : "a layer of that name is there"}");
			delete layer;
			return .Err(.InvalidArgument);
		}
		let clash = scope String();
		CheckClashes(name, layer, enumerable, "", clash);
		if (!clash.IsEmpty)
		{
			if (outRefusal != null)
				outRefusal.Set(clash);
			delete layer;
			return .Err(.AlreadyExists);
		}
		let laid = new Layer();
		laid.Name.Set(name);
		laid.FileSystem = layer;
		mLayers.Add(laid);
		if (mChangeSource != null)
			mChangeSource.LayerAdded(layer);
		return .Ok;
	}

	/// Takes the layer `name` away; its files are no longer in the mount. False when none is laid.
	public bool RemoveLayer(StringView name)
	{
		for (int i < mLayers.Count)
		{
			if (mLayers[i].Name == name)
			{
				delete mLayers[i];
				mLayers.RemoveAt(i);
				return true;
			}
		}
		return false;
	}

	/// Calls `visit` with the base, then each layer in the order they were laid.
	public void ForEachMount(delegate void(IFileSystem fs) visit)
	{
		visit(mBase);
		for (let layer in mLayers)
			visit(layer.FileSystem);
	}

	// ---- IFileSystem ----

	public IStream Open(StringView path, FileMode mode)
	{
		let holder = Holder(path);
		return ((holder != null) ? holder : mBase).Open(path, mode);
	}

	public bool Exists(StringView path) => Holder(path) != null;

	// ---- IEnumerableFileSystem: the folder's entries in every mount, a folder named once ----

	public Result<void, ErrorCode> Enumerate(StringView folder, List<DirEntry> outEntries)
	{
		bool found = false;
		let first = outEntries.Count;
		ForEachMount(scope [&](fs) =>
			{
				let enumerable = fs as IEnumerableFileSystem;
				if (enumerable == null)
					return;
				let entries = scope List<DirEntry>();
				defer { for (var entry in ref entries) entry.Dispose(); }
				if (enumerable.Enumerate(folder, entries) case .Err)
					return;
				found = true;
				for (var entry in ref entries)
				{
					bool known = false;
					for (int i = first; (i < outEntries.Count) && !known; i++)
						known = outEntries[i].Name == entry.Name;
					if (!known)
						outEntries.Add(DirEntry(entry.Name, entry.IsDirectory));
				}
			});
		return found ? .Ok : .Err(.NotFound);
	}

	// ---- IStatFileSystem ----

	public bool Stat(StringView path, out FileStatInfo info)
	{
		info = default;
		let stat = Holder(path) as IStatFileSystem;
		return (stat != null) && stat.Stat(path, out info);
	}

	// ---- IWritableFileSystem: to the mount that holds the path, a new one to the base ----

	public Result<void, ErrorCode> Save(StringView path, Span<uint8> data)
	{
		let writable = WritableFor(path);
		return (writable != null) ? writable.Save(path, data) : .Err(.NotSupported);
	}

	public Result<void, ErrorCode> Delete(StringView path)
	{
		let writable = WritableFor(path);
		return (writable != null) ? writable.Delete(path) : .Err(.NotSupported);
	}

	public Result<void, ErrorCode> CreateDirectory(StringView path)
	{
		let writable = WritableFor(path);
		return (writable != null) ? writable.CreateDirectory(path) : .Err(.NotSupported);
	}

	/// Within one mount: the one that holds `from`.
	public Result<void, ErrorCode> Move(StringView from, StringView to)
	{
		let writable = WritableFor(from);
		return (writable != null) ? writable.Move(from, to) : .Err(.NotSupported);
	}

	public Result<void, ErrorCode> DeleteDirectory(StringView path)
	{
		let writable = WritableFor(path);
		return (writable != null) ? writable.DeleteDirectory(path) : .Err(.NotSupported);
	}

	// ---- IWatchableFileSystem ----

	public IChangeSource ChangeSource
	{
		get
		{
			if (mChangeSource == null)
				mChangeSource = new LayeredChangeSource(this);
			return mChangeSource;
		}
	}

	private Layer FindLayer(StringView name)
	{
		for (let layer in mLayers)
			if (layer.Name == name)
				return layer;
		return null;
	}

	/// The mount that holds `path`: the base, else the layer that has it; null when none does.
	private IFileSystem Holder(StringView path)
	{
		if (mBase.Exists(path))
			return mBase;
		for (let layer in mLayers)
			if (layer.FileSystem.Exists(path))
				return layer.FileSystem;
		return null;
	}

	private IWritableFileSystem WritableFor(StringView path)
	{
		let holder = Holder(path);
		return ((holder != null) ? holder : mBase) as IWritableFileSystem;
	}

	/// Walks `layer` under `folder`; the first file the base or a laid layer also holds is
	/// described in `outClash`.
	private void CheckClashes(StringView name, IFileSystem layer, IEnumerableFileSystem enumerable, StringView folder, String outClash)
	{
		let entries = scope List<DirEntry>();
		defer { for (var entry in ref entries) entry.Dispose(); }
		if (enumerable.Enumerate(folder, entries) case .Err)
			return;
		for (let entry in entries)
		{
			if (!outClash.IsEmpty)
				return;
			let path = scope String();
			if (!folder.IsEmpty)
				path.AppendF("{}/", folder);
			path.Append(entry.Name);
			if (entry.IsDirectory)
			{
				CheckClashes(name, layer, enumerable, path, outClash);
				continue;
			}
			if (mBase.Exists(path))
			{
				outClash.Set(scope $"'{path}' is in both {name} and {mBaseName}");
				return;
			}
			for (let other in mLayers)
			{
				if (other.FileSystem.Exists(path))
				{
					outClash.Set(scope $"'{path}' is in both {name} and {other.Name}");
					return;
				}
			}
		}
	}
}

/// The change source of a LayeredFileSystem: each tracked folder is tracked in the base and in
/// every layer that can be watched, and a poll asks each of them.
class LayeredChangeSource : IChangeSource
{
	private LayeredFileSystem mOwner;
	private List<String> mRoots = new .() ~ DeleteContainerAndItems!(_);

	public this(LayeredFileSystem owner)
	{
		mOwner = owner;
	}

	private static IChangeSource SourceOf(IFileSystem fs)
	{
		let watchable = fs as IWatchableFileSystem;
		return (watchable != null) ? watchable.ChangeSource : null;
	}

	/// A layer was added: it starts watching what is already tracked.
	public void LayerAdded(IFileSystem layer)
	{
		if (let source = SourceOf(layer))
			for (let root in mRoots)
				source.Track(root);
	}

	public void Track(StringView locator)
	{
		for (let root in mRoots)
			if (root == locator)
				return;
		mRoots.Add(new String(locator));
		mOwner.ForEachMount(scope (fs) =>
			{
				if (let source = SourceOf(fs))
					source.Track(locator);
			});
	}

	public void Untrack(StringView locator)
	{
		for (int i < mRoots.Count)
		{
			if (mRoots[i] == locator)
			{
				delete mRoots[i];
				mRoots.RemoveAt(i);
				break;
			}
		}
		mOwner.ForEachMount(scope (fs) =>
			{
				if (let source = SourceOf(fs))
					source.Untrack(locator);
			});
	}

	public bool Poll(List<String> outChanged)
	{
		bool any = false;
		mOwner.ForEachMount(scope [&](fs) =>
			{
				if (let source = SourceOf(fs))
					any = source.Poll(outChanged) || any;
			});
		return any;
	}
}
