using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;

namespace Sedulous.VFS;

/// Backs logical paths with a real directory prefix.
///
/// Reads, enumerates, writes, stats and watches, so it implements every capability: one
/// class and a list of interfaces.
///
/// Links make a folder within the mount another folder on disk ("Code" a project's code folder,
/// "Plugins/dialogue" a plugin package's content): a path under a link resolves under its folder,
/// listing the link's parent shows it in place of any folder of its name there, and the folders
/// above it are listed though nothing is on disk for them. A read-only link refuses every write
/// through it (ErrorCode.ReadOnly), and a link's own folder, or one above it, cannot be moved,
/// deleted or made by hand.
class NativeFileSystem : IFileSystem, IEnumerableFileSystem, IWritableFileSystem, IStatFileSystem, IWatchableFileSystem
{
	private class LinkedFolder
	{
		/// Within the mount.
		public String Path = new .() ~ delete _;
		/// On disk.
		public String Folder = new .() ~ delete _;
		public bool ReadOnly;
	}

	private String mRoot = new .() ~ delete _;
	private List<LinkedFolder> mLinks = new .() ~ DeleteContainerAndItems!(_);
	/// Lazy: most mounts are never watched, and a change source carries a file snapshot.
	private NativeChangeSource mChangeSource ~ delete _;

	public this(StringView root)
	{
		mRoot.Set(root);
	}

	public StringView Root => mRoot;

	/// Told, after the attempt, of each path a write through this mount touched: a file saved or
	/// deleted, a directory made or removed, both ends of a move. Whoever watches the folder for
	/// changes made elsewhere hears its own process's writes here, so they never come back to it as
	/// outside changes. Called on the thread that wrote. Owned.
	public delegate void(StringView path) OnWritten ~ delete _;

	private void Wrote(StringView path)
	{
		if (OnWritten != null)
			OnWritten(path);
	}

	/// Makes the folder `path` within this mount (one part, "Code", or more, "Plugins/dialogue")
	/// the folder `folder` on disk: a path under it resolves under `folder`, and listing its parent
	/// shows it in place of any folder of its name there. A read-only link refuses every write
	/// through it. A second link at the same path replaces the first.
	public void Link(StringView path, StringView folder, bool readOnly = false)
	{
		Unlink(path);
		let link = new LinkedFolder();
		link.Path.Set(path);
		link.Folder.Set(folder);
		link.ReadOnly = readOnly;
		mLinks.Add(link);
	}

	/// Takes the link at `path` away; what it showed is gone from the mount. False when none is
	/// there.
	public bool Unlink(StringView path)
	{
		for (int i < mLinks.Count)
		{
			if (mLinks[i].Path == path)
			{
				delete mLinks[i];
				mLinks.RemoveAt(i);
				return true;
			}
		}
		return false;
	}

	/// Takes every link away (what follows a changed set links it again).
	public void UnlinkAll() => ClearAndDeleteItems!(mLinks);

	/// Whether a write to `path` is refused: it is under a read-only link.
	public bool IsReadOnly(StringView path)
	{
		let link = LinkOf(path, let rest);
		return (link != null) && link.ReadOnly;
	}

	/// Whether `path` is a link's own folder or one on the way to a link ("Plugins" for
	/// "Plugins/dialogue"): the links', which no write through the mount moves or deletes.
	public bool IsFixed(StringView path) => IsLink(path) || AboveLink(path);

	/// Whether `path` is a link's own folder.
	public bool IsLink(StringView path)
	{
		for (let link in mLinks)
			if (link.Path == path)
				return true;
		return false;
	}

	/// The file on disk that `path` (relative to the mount) names, into `outFull`.
	public void FullPath(StringView path, String outFull)
	{
		if (let link = LinkOf(path, let rest))
		{
			if (rest.IsEmpty)
				outFull.Set(link.Folder);
			else
				PathJoin(link.Folder, rest, outFull);
			return;
		}
		PathJoin(mRoot, path, outFull);
	}

	private void Resolve(StringView path, String outFull) => FullPath(path, outFull);

	/// Whether `path` is `folder` or under it (the root, "" or ".", holds everything); `outRest`
	/// is what follows it.
	private static bool Within(StringView path, StringView folder, out StringView outRest)
	{
		if (folder.IsEmpty || (folder == "."))
		{
			outRest = path;
			return true;
		}
		return SourcePath.AfterFolder(path, folder, out outRest);
	}

	/// The link `path` is at or under (the deepest), `outRest` what follows it; null when none.
	private LinkedFolder LinkOf(StringView path, out StringView outRest)
	{
		outRest = default;
		LinkedFolder found = null;
		for (let link in mLinks)
		{
			if (SourcePath.AfterFolder(path, link.Path, let candidate) && ((found == null) || (link.Path.Length > found.Path.Length)))
			{
				found = link;
				outRest = candidate;
			}
		}
		return found;
	}

	/// Whether `path` is a folder on the way to a link ("Plugins" for "Plugins/dialogue"), which
	/// the mount shows whether or not it is on disk.
	private bool AboveLink(StringView path)
	{
		if (path.IsEmpty)
			return false;
		for (let link in mLinks)
		{
			if (SourcePath.AfterFolder(link.Path, path, let below) && !below.IsEmpty)
				return true;
		}
		return false;
	}

	/// Why a write to `path` is refused, or Ok: under a read-only link (ReadOnly), or a link's own
	/// folder, one above it or something new in one above it, which are the links' and not the
	/// mount's (NotSupported).
	private Result<void, ErrorCode> RefuseWrite(StringView path)
	{
		// Nor is anything made beside the links in a folder above them ("Plugins/Other").
		if (IsLink(path) || AboveLink(path) || AboveLink(PathParent(path, .. scope .())))
			return .Err(.NotSupported);
		return IsReadOnly(path) ? .Err(.ReadOnly) : .Ok;
	}

	// ---- IFileSystem ----

	public IStream Open(StringView path, FileMode mode)
	{
		let full = Resolve(path, .. scope String());
		let stream = new FileStream(full, mode);
		if (!stream.IsValid)
		{
			delete stream;
			return null;
		}
		return stream;
	}

	public bool Exists(StringView path)
	{
		if (AboveLink(path))
			return true;
		let full = Resolve(path, .. scope String());
		return FileExists(full) || DirectoryExists(full);
	}

	// ---- IWatchableFileSystem ----

	public IChangeSource ChangeSource
	{
		get
		{
			if (mChangeSource == null)
				mChangeSource = new NativeChangeSource(this);
			return mChangeSource;
		}
	}

	/// The folders this mount's change source does not walk (NativeChangeSource.SetSkipFolder).
	/// TAKES OWNERSHIP of `skip`.
	public void SetChangeSkip(delegate bool(StringView folder) skip)
	{
		(ChangeSource as NativeChangeSource).SetSkipFolder(skip);
	}

	// ---- IStatFileSystem ----

	public bool Stat(StringView path, out FileStatInfo info)
	{
		info = default;
		let full = Resolve(path, .. scope String());
		if (!FileStat(full, let size, let modified))
			return false;

		info.Size = size;
		info.ModifiedTicks = modified;
		return true;
	}

	// ---- IEnumerableFileSystem ----

	public Result<void, ErrorCode> Enumerate(StringView folder, List<DirEntry> outEntries)
	{
		let full = Resolve(folder, .. scope String());
		let before = outEntries.Count;
		var ok = ListDirectory(full, scope (name, isDirectory) => outEntries.Add(DirEntry(name, isDirectory)));
		// A link directly in the folder stands in for any folder of its name there; one deeper
		// shows the folder on its way, made or not.
		for (let link in mLinks)
		{
			if (!Within(link.Path, folder, let below) || below.IsEmpty)
				continue;
			let slash = below.IndexOf('/');
			let name = (slash < 0) ? below : StringView(below, 0, slash);
			let direct = slash < 0;
			bool listed = false;
			for (int i = outEntries.Count - 1; i >= before; i--)
			{
				if (outEntries[i].Name != name)
					continue;
				if (direct)
				{
					outEntries[i].Dispose();
					outEntries.RemoveAt(i);
				}
				else
				{
					listed |= outEntries[i].IsDirectory;
				}
			}
			if (!listed && (!direct || DirectoryExists(link.Folder)))
			{
				outEntries.Add(DirEntry(name, true));
				ok = true;
			}
		}
		return ok ? .Ok : .Err(.NotFound);
	}

	// ---- IWritableFileSystem ----

	public Result<void, ErrorCode> Save(StringView path, Span<uint8> data)
	{
		if (RefuseWrite(path) case .Err(let refused))
			return .Err(refused);
		let full = Resolve(path, .. scope String());
		EnsureParentDirectories(full);

		// Whole or not at all: a crash or a full disk mid-save leaves the old file, never a
		// truncated one.
		let written = WriteFileAtomic(full, data);
		Wrote(path); // the file is as it will stay
		return written;
	}

	public Result<void, ErrorCode> Delete(StringView path)
	{
		if (RefuseWrite(path) case .Err(let refused))
			return .Err(refused);
		let full = Resolve(path, .. scope String());
		// Checked rather than inferred from the platform call: unlink reports success for
		// a file that was never there on some targets and failure on others, and a mount
		// should answer the same question the same way everywhere. A caller that wants
		// this to be idempotent asks Exists first.
		if (!FileExists(full))
			return .Err(.NotFound);
		let deleted = DeleteFile(full);
		Wrote(path);
		return deleted ? .Ok : .Err(.Internal);
	}

	public Result<void, ErrorCode> Move(StringView from, StringView to)
	{
		if (RefuseWrite(from) case .Err(let refusedFrom))
			return .Err(refusedFrom);
		if (RefuseWrite(to) case .Err(let refusedTo))
			return .Err(refusedTo);
		let fullFrom = Resolve(from, .. scope String());
		let fullTo = Resolve(to, .. scope String());
		EnsureParentDirectories(fullTo);
		let moved = MoveFile(fullFrom, fullTo);
		Wrote(from);
		Wrote(to);
		return moved ? .Ok : .Err(.NotFound);
	}

	public Result<void, ErrorCode> DeleteDirectory(StringView path)
	{
		if (RefuseWrite(path) case .Err(let refused))
			return .Err(refused);
		let full = Resolve(path, .. scope String());
		let removed = RemoveDirectory(full);
		Wrote(path);
		return removed ? .Ok : .Err(.NotFound);
	}

	public Result<void, ErrorCode> CreateDirectory(StringView path)
	{
		if (AboveLink(path) || IsLink(path))
			return .Ok; // there already
		if (RefuseWrite(path) case .Err(let refused))
			return .Err(refused);
		let full = Resolve(path, .. scope String());
		EnsureParentDirectories(full);
		let made = Sedulous.Core.IO.CreateDirectory(full);
		Wrote(path);
		return made ? .Ok : .Err(.Unknown);
	}

	/// Creates every ancestor directory of a full path. The last component is the file
	/// itself and is left to the caller, which is why this walks separators rather than
	/// taking the parent: an intermediate directory may be missing too.
	private static void EnsureParentDirectories(StringView full)
	{
		for (int i = 1; i < full.Length; i++)
		{
			if (PathIsSeparator(full[i]))
				Sedulous.Core.IO.CreateDirectory(.(full, 0, i));
		}
	}
}
