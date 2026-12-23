using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Input; // InputBindingOverrides: the player's rebinding, kept in the global store
using Sedulous.Settings;
using Sedulous.Script;
using Sedulous.Xml.Serialization;

namespace Sedulous.Engine.Run;

/// One store's file and its values: the global store, a slot open for writing, or a slot read.
/// The file is an ordinary settings file holding a SaveValues section and a SaveInfo section (when
/// it was last saved), written whole and atomically.
class SaveFile : ISaveValuesObserver
{
	private String mPath = new .() ~ delete _;
	/// The file's whole settings store: its sections, and any section a newer build wrote, kept so
	/// this build's write does not drop it.
	private Settings mStore = new .() ~ delete _;
	private bool mChanged = false;
	/// The values this copy changed since it last wrote: the ones a merge puts over the file's.
	private List<String> mChangedKeys = new .() ~ DeleteContainerAndItems!(_);
	/// A section other than the values changed (MarkChanged): written as this copy has it.
	private bool mSectionsChanged = false;
	/// While a merge takes the file's values in, which are not this copy's changes.
	private bool mMerging = false;
	private bool mMergesOnWrite = false;
	/// The saved time the file had when this copy last read or wrote it.
	private int64 mKnownSavedAt = 0;
	private uint64 mSerial = 0;

	/// The types of a save file's sections (its values, its saved time, the bindings): a load makes
	/// each by its name.
	private static void RegisterSections()
	{
		SaveValues.Register();
		SaveInfo.Register();
		InputBindingOverrides.Register();
	}

	/// Reads the settings file at `path` into `store`. False when it cannot be opened or read; the
	/// file is closed on return either way.
	private static bool LoadInto(Settings store, StringView path)
	{
		RegisterSections(); // the load makes each section by its name
		let file = scope FileStream(path, .Read);
		let factory = XmlSerializerFactory();
		defer delete factory;
		return file.IsValid && (store.Load(file, factory) case .Ok);
	}

	/// Names the store's file and reads it. Absent is an empty store. Unreadable is an empty store
	/// and a warning, and the file is set aside first ("<path>.unreadable", SetAsideUnreadable) so
	/// the next write never replaces the player's progress; when it cannot be moved, the store is
	/// closed instead and writes nowhere. An empty path closes the store: values stay readable but
	/// are written nowhere. False when it was closed that way.
	public bool Open(StringView path)
	{
		mPath.Set(path);
		delete mStore;
		mStore = new .();
		ForgetChanges();
		mKnownSavedAt = 0;
		if (mPath.IsEmpty || !FileExists(mPath))
			return true;

		// Closed on return, before the file may be moved aside below.
		if (LoadInto(mStore, mPath))
		{
			mKnownSavedAt = SavedAt;
			return true;
		}

		delete mStore;
		mStore = new .();
		let aside = scope String();
		if (SetAsideUnreadable(mPath, aside) case .Ok)
		{
			GlobalLog(.Warning, "Save: could not read the save '{}'; it was moved to '{}', and the game starts from an empty save", mPath, aside);
			return true;
		}
		GlobalLog(.Warning, "Save: could not read the save '{}', nor move it aside; this run writes no save, so the file stays as it is", mPath);
		mPath.Clear();
		return false;
	}

	/// Reads the file at `path` as it is, without naming it for writing: a slot read. False, and an
	/// empty store, when it is absent or cannot be read; the file is left where it is.
	public bool Read(StringView path)
	{
		mPath.Clear(); // a read names no file to write
		delete mStore;
		mStore = new .();
		ForgetChanges();
		if (!FileExists(path))
			return false;
		if (LoadInto(mStore, path))
		{
			mKnownSavedAt = SavedAt;
			return true;
		}
		delete mStore;
		mStore = new .();
		return false;
	}

	public bool IsOpen => !mPath.IsEmpty;
	public StringView Path => mPath;
	/// The game's values. A change to them marks the file, so the next Flush writes it.
	public SaveValues Values
	{
		get
		{
			let values = mStore.Section<SaveValues>();
			values.SetObserver(this);
			return values;
		}
	}
	/// The player's own bindings of the game's controls, a section of their own beside the values
	/// (so clearing the values keeps them); the global store's alone. Open replaces the store: ask
	/// again after it.
	public InputBindingOverrides Bindings => mStore.Section<InputBindingOverrides>();
	/// When this store was last saved (Unix seconds), nought for one never saved.
	public int64 SavedAt
	{
		get
		{
			let info = mStore.Find<SaveInfo>();
			return (info != null) ? info.SavedAt : 0;
		}
	}

	/// A change the next Flush writes to a section other than the values (the bindings), or a write
	/// wanted though nothing changed. The values mark their own changes, by key.
	public void MarkChanged()
	{
		mChanged = true;
		mSectionsChanged = true;
	}
	public bool HasChanges => mChanged;

	/// Which store this is, for a handle: a number no other store of the run has had.
	public uint64 Serial
	{
		get => mSerial;
		set => mSerial = value;
	}

	/// Writes the store if it changed since the last write, its saved time set to `now`. True when
	/// the file holds it afterwards (nothing to write counts); false when the write failed or there
	/// is no file.
	public bool Flush(int64 now)
	{
		if (!IsOpen)
			return false;
		if (!mChanged)
			return true;
		if (mMergesOnWrite)
			return MergeAndWrite(now);
		WarnIfReplaced();
		return WriteSaved(now);
	}

	/// Whether a write merges with the file as another copy left it (the global store), rather
	/// than replacing it whole.
	public void SetMergesOnWrite(bool merges) => mMergesOnWrite = merges;

	/// A value this copy changed, which the next write puts over another copy's.
	public void ValueChanged(StringView key)
	{
		if (mMerging)
			return;
		mChanged = true;
		for (let known in mChangedKeys)
		{
			if (known == key)
				return;
		}
		mChangedKeys.Add(new String(key));
	}

	private void ForgetChanges()
	{
		mChanged = false;
		ClearAndDeleteItems!(mChangedKeys);
		mSectionsChanged = false;
	}

	/// Writes the store with its saved time set to `now`; the changes forgotten once written.
	private bool WriteSaved(int64 now)
	{
		let info = mStore.Section<SaveInfo>();
		let before = info.SavedAt;
		info.SavedAt = now;
		if (!Write())
		{
			info.SavedAt = before;
			return false;
		}
		ForgetChanges();
		mKnownSavedAt = now;
		return true;
	}

	/// Takes the file as another copy left it, puts this copy's changes over it and writes the
	/// result, under the file's lock; this store becomes the merged one.
	private bool MergeAndWrite(int64 now)
	{
		let held = scope SaveLock(mPath);
		if (FileExists(mPath))
		{
			let onDisk = scope Settings();
			if (LoadInto(onDisk, mPath))
				TakeTheRest(onDisk);
			else
				GlobalLog(.Warning, "Save: could not read the save '{}' to merge with it; this copy's save replaces it", mPath);
		}
		let written = WriteSaved(now);
		held.Release();
		return written;
	}

	/// Every value this copy did not change as `onDisk` has it, and the other sections as it has
	/// them when this copy changed none.
	private void TakeTheRest(Settings onDisk)
	{
		let mine = Values;
		let theirs = onDisk.Section<SaveValues>();
		let keys = scope List<String>();
		defer { ClearAndDeleteItems!(keys); }
		void Note(StringView key)
		{
			for (let known in keys)
			{
				if (known == key)
					return;
			}
			keys.Add(new String(key));
		}
		for (int i < mine.Count)
			Note(mine[i].Key);
		for (int i < theirs.Count)
			Note(theirs[i].Key);
		mMerging = true;
		for (let key in keys)
		{
			bool changedHere = false;
			for (let changed in mChangedKeys)
				changedHere = changedHere || (changed == key);
			if (!changedHere)
				mine.SetFrom(theirs, key);
		}
		mMerging = false;
		if (!mSectionsChanged)
		{
			// The same object the run's bindings hold, given the file's overrides.
			let bindings = Bindings;
			ClearAndDeleteItems!(bindings.Overrides);
			for (let entry in onDisk.Section<InputBindingOverrides>().Overrides)
				bindings.Set(entry.SetName, entry.ActionName, entry.Bindings);
		}
	}

	/// Warns when another copy saved the file since this one read or wrote it.
	private void WarnIfReplaced()
	{
		if (mPath.IsEmpty || !FileExists(mPath))
			return;
		let onDisk = scope Settings();
		if (!LoadInto(onDisk, mPath))
			return;
		let info = onDisk.Find<SaveInfo>();
		if ((info != null) && (info.SavedAt > mKnownSavedAt))
			GlobalLog(.Warning, "Save: '{}' was saved by another copy of the game since this one read it; this save replaces it", mPath);
	}

	/// Writes the store as it is, its saved time unchanged: a slot made empty, never saved.
	public bool WriteAsIs() => IsOpen && Write();

	private bool Write()
	{
		let buffer = scope MemoryStream();
		let factory = XmlSerializerFactory();
		defer delete factory;
		if (mStore.Save(buffer, factory) case .Err)
		{
			GlobalLog(.Warning, "Save: could not encode the save '{}'", mPath);
			return false;
		}
		let directory = scope String();
		PathParent(mPath, directory);
		if (!directory.IsEmpty)
			CreateDirectory(directory);
		if (WriteFileAtomic(mPath, buffer.Bytes) case .Err)
		{
			GlobalLog(.Warning, "Save: could not write the save '{}'", mPath);
			return false;
		}
		// A browser keeps it only once pushed to the page's storage.
		PersistUserData();
		return true;
	}
}

/// A save file's lock, held until Release or the lock goes; none when it cannot be had (a browser
/// has one page per store, and no locks) or another copy kept it past the wait.
class SaveLock
{
	private const int cTries = 400;
	private const int cTryMilliseconds = 5;
	private FileStream mFile = null ~ delete _;
	private bool mHeld = false;

	public this(StringView savePath)
	{
#if !BF_PLATFORM_WASM
		let directory = PathParent(savePath, .. scope .());
		if (!directory.IsEmpty)
			CreateDirectory(directory);
		let lockPath = scope String(savePath)..Append(".lock");
		mFile = new FileStream(lockPath, .ReadWrite);
		for (int i = 0; mFile.IsValid && (i < cTries); i++)
		{
			if (mFile.TryLock())
			{
				mHeld = true;
				return;
			}
			System.Threading.Thread.Sleep(cTryMilliseconds);
		}
		GlobalLog(.Warning, "Save: could not lock the save '{}'; it is written without the lock", savePath);
#endif
	}

	public ~this()
	{
		Release();
	}

	/// Lets the lock go and closes its file.
	public void Release()
	{
		if (mFile == null)
			return;
		if (mHeld)
			mFile.Unlock();
		mHeld = false;
		mFile.Close();
	}
}

/// How a slot open for writing is written: as the game plays (when the run stops, when the
/// application goes to the background, on a flush), or only at its save points (its own flush).
[Scriptable]
enum SlotWrites : uint8
{
	AsItPlays,
	AtSavePoints
}

/// A store a game holds: the serial of a store of the run's saves. Invalid (nought), or stale once
/// its store is gone (a slot closed, deleted, replaced, or read again), it reaches nothing. Scripts
/// hold it as a SaveStore, which names the run's saves too.
struct SaveStoreHandle : IEquatable<SaveStoreHandle>
{
	public uint64 Serial = 0;

	public this() {}
	public this(uint64 serial) { Serial = serial; }

	public bool IsSet => Serial != 0;
	public bool Equals(SaveStoreHandle other) => Serial == other.Serial;
	public static bool operator==(SaveStoreHandle a, SaveStoreHandle b) => a.Serial == b.Serial;
}

/// A run's saves, the values a game keeps between runs, in stores. Every game's saves are a folder
/// (`<project>.saves/`): the global store (`global.save.xml`, the values every playthrough shares
/// and the player's bindings) and a game's slots (`slot-<name>.save.xml`, one playthrough's values
/// each), at most one open for writing, and the slots read for a menu. The host names the folder
/// (the player in the user data directory, a Game tab in the project's Editor/ folder). One per
/// run; the run registers it, and its scripts reach it through their facades.
class RunSaves
{
	private const String cGlobalFile = "global.save.xml";
	private const String cSlotPrefix = "slot-";
	private const String cSlotSuffix = ".save.xml";
	private const int cSlotNameMax = 32;
	private const String cPlayersFolder = "players";
	/// The longest name a whole-file write's temporary adds to a slot's path (TemporaryPathFor's
	/// ".<process>-<n>.tmp", each number up to ten digits).
	private const int cTemporarySuffixMax = 26;
	/// Windows' MAX_PATH less its terminator: a longer path fails to open there.
	private const int cWindowsPathMax = 259;

	/// The clock a save's time comes from: Unix seconds. Tests set one.
	public typealias Clock = function int64();

	private class SlotRead
	{
		public String Name = new .() ~ delete _;
		public SaveFile File ~ delete _;
	}

	private String mFolder = new .() ~ delete _;
	/// The player whose slots these are (folded), empty for the slots outside any player.
	private String mPlayer = new .() ~ delete _;
#if BF_PLATFORM_WINDOWS
	private int mPathLimit = cWindowsPathMax;
#else
	private int mPathLimit = int.MaxValue;
#endif
	/// A player was set in this run: a slot opened outside any player since is worth a warning.
	private bool mPlayersUsed = false;
	private bool mWarnedNoPlayer = false;
	private SaveFile mGlobal = new .() ~ delete _;
	private SaveFile mSlot ~ delete _;
	private String mSlotName = new .() ~ delete _;
	private SlotWrites mSlotWrites = .AsItPlays;
	private List<SlotRead> mReads = new .() ~ DeleteContainerAndItems!(_);
	/// Each slot's saved time as last read or written by this run, so a menu's Slots, SlotTime and
	/// ReadSlot read each file once. Kept by every write this run makes to the slot; a file changed
	/// from outside the run (none while it plays) is read again once forgotten.
	private Dictionary<String, int64> mTimes = new .() ~ DeleteDictionaryAndKeys!(_);
	private uint64 mNextSerial = 1;
	private Clock mClock = null;
	/// The saves' place in the process's weak table, which the SaveStores scripts hold name.
	private ScriptWeakSlot mScriptSlot;
	private bool mWarnedStale = false;
	private bool mWarnedReadOnly = false;

	public this()
	{
		mGlobal.Serial = mNextSerial++;
		// Every copy of the game shares it: a write keeps what another copy wrote since.
		mGlobal.SetMergesOnWrite(true);
	}

	public ~this()
	{
		mScriptSlot.Free(); // every SaveStore a script holds reaches nothing from here
	}

	/// The store `handle` reaches, as a script holds it.
	public SaveStore StoreOf(SaveStoreHandle handle) => .(mScriptSlot.Take(this), handle);

	/// Names the saves folder and reads the global store from it; any slot open or read before is
	/// let go, unwritten. An empty folder keeps the global store for the run only, and has no slots.
	public void Open(StringView folder)
	{
		DeleteAndNullify!(mSlot);
		mSlotName.Clear();
		mPlayer.Clear();
		mPlayersUsed = false;
		mWarnedNoPlayer = false;
		ClearAndDeleteItems!(mReads);
		ForgetAllTimes();
		mFolder.Set(folder);
		mGlobal.Open(mFolder.IsEmpty ? StringView() : GlobalPath(.. scope String()));
		mGlobal.Serial = mNextSerial++; // a handle to the store before reaches nothing
	}

	public StringView Folder => mFolder;

	/// Makes the slot calls reach `player`'s slots, in a folder of their own (players/<key>/); the
	/// global store stays the one every player shares, where the game keeps its list of players.
	/// The key is the game's own for the player (a profile's id it made, such as a GUID without its
	/// dashes), named by the slot names' rule: 1 to 32 letters, digits, '-' and '_', case not
	/// counting. Empty returns to the slots outside any player.
	///
	/// The open slot is written first by its rule and let go, and every slot read and time is
	/// forgotten, so nothing of one player's reaches another's menu. False, and the player as it
	/// was, when the key breaks the rule, there is no folder, or the player's slot files would be
	/// longer than this platform opens.
	public bool SetPlayer(StringView player)
	{
		let folded = scope String();
		if (!player.IsEmpty)
		{
			if (!CheckSlotName(player, "SetPlayer", folded))
				return false;
			let longestName = scope String()..Append('x', cSlotNameMax);
			let folder = PlayerFolder(mFolder, folded, .. scope String());
			let longest = SlotFile(folder, longestName, .. scope String());
			if (!PathIsAbsolute(longest))
			{
				let relative = scope String(longest);
				longest.Clear();
				PathJoin(GetCurrentDirectory(.. scope String()), relative, longest);
			}
			if (longest.Length + cTemporarySuffixMax > mPathLimit)
			{
				GlobalLog(.Warning, "Save: SetPlayer: the player's slot files would be too long for this system to open ('{}', {} characters with a write's temporary, over {}); keep the game's saves in a shorter folder",
					longest, longest.Length + cTemporarySuffixMax, mPathLimit);
				return false;
			}
		}
		if (mPlayer == folded)
			return true;
		LetGoOfSlot(true);
		ClearAndDeleteItems!(mReads);
		ForgetAllTimes();
		mPlayersUsed = mPlayersUsed || !folded.IsEmpty;
		mPlayer.Set(folded);
		return true;
	}

	/// The player whose slots the slot calls reach (folded), empty for those outside any player.
	public StringView Player => mPlayer;

	/// Every player with a slots folder (folded keys), in order, into `outPlayers`.
	public void Players(List<String> outPlayers)
	{
		if (mFolder.IsEmpty)
			return;
		let found = scope List<String>();
		ListDirectory(PathJoin(mFolder, cPlayersFolder, .. scope String()), scope [&] (entry, isDirectory) =>
			{
				if (isDirectory && IsSlotName(entry) && (FoldSlotName(entry, .. scope String()) == entry))
					found.Add(new String(entry));
			});
		found.Sort(scope (lhs, rhs) => String.Compare(lhs, rhs, false));
		outPlayers.AddRange(found);
	}

	/// Deletes a player's slots, their folder and all. Refused for the player set now (set another
	/// first); false when there was none.
	public bool DeletePlayer(StringView player)
	{
		let folded = scope String();
		if (!CheckSlotName(player, "DeletePlayer", folded))
			return false;
		if (mPlayer == folded)
		{
			GlobalLog(.Warning, "Save: DeletePlayer: '{}' is the player set now; set another first", folded);
			return false;
		}
		let folder = PlayerFolder(mFolder, folded, .. scope String());
		let deleted = DirectoryExists(folder) && RemoveDirectoryRecursive(folder);
		if (deleted)
			PersistUserData();
		return deleted;
	}

	/// The longest path a slot's file may have: a player whose slots would be longer is refused.
	/// Windows' limit there, none elsewhere; tests set their own.
	public void SetPathLimit(int limit) => mPathLimit = limit;

	public SaveFile Global => mGlobal;
	public SaveStoreHandle GlobalHandle => .(mGlobal.Serial);

	public void SetClock(Clock clock) => mClock = clock;
	public int64 Now => (mClock != null) ? mClock() : GetUnixTime();

	/// The slot `name` open for writing, made at once (an empty file, never saved) when it has no
	/// file. The slot open before is written first by its rule, then let go. Invalid, and the open
	/// slot as it was, when the name breaks the rule, there is no folder, or the file cannot be read
	/// and cannot be set aside. The open slot again returns its handle, its rule changed to `writes`.
	public SaveStoreHandle OpenSlot(StringView name, SlotWrites writes = .AsItPlays)
	{
		let folded = scope String();
		if (!CheckSlotName(name, "OpenSlot", folded))
			return .();
		if (mPlayersUsed && mPlayer.IsEmpty && !mWarnedNoPlayer)
		{
			// Most likely a game with players that forgot to set one again.
			mWarnedNoPlayer = true;
			GlobalLog(.Warning, "Save: OpenSlot: '{}' opens outside any player, though this run has set one; SetPlayer chooses whose slots these are", folded);
		}
		if ((mSlot != null) && (mSlotName == folded))
		{
			mSlotWrites = writes;
			return .(mSlot.Serial);
		}
		let path = SlotPath(folded, .. scope String());
		let file = new SaveFile();
		if (!file.Open(path))
		{
			delete file;
			return .(); // the warning named the file; the open slot stays as it was
		}
		// A new slot, or one whose unreadable file was just set aside: its file is written now,
		// empty and never saved, so the slot is there from the start.
		if (!FileExists(path) && !file.WriteAsIs())
		{
			delete file;
			return .(); // a slot that cannot be made is not opened
		}
		KnowTime(folded, file.SavedAt);
		LetGoOfSlot(true);
		file.Serial = mNextSerial++;
		mSlot = file;
		mSlotName.Set(folded);
		mSlotWrites = writes;
		return .(mSlot.Serial);
	}

	/// The slot `name` as it is on disk now, read only: a snapshot for a menu's summary. A slot read
	/// again replaces the earlier read of it. Invalid when there is no such slot, or its file cannot
	/// be read (left where it is, with a warning).
	public SaveStoreHandle ReadSlot(StringView name)
	{
		let folded = scope String();
		if (!CheckSlotName(name, "ReadSlot", folded))
			return .();
		ForgetReads(folded);
		let path = SlotPath(folded, .. scope String());
		if (!FileExists(path))
			return .();
		let file = new SaveFile();
		if (!file.Read(path))
		{
			ForgetTime(folded);
			GlobalLog(.Warning, "Save: could not read the slot '{}' ('{}'); it is left as it is", folded, path);
			delete file;
			return .();
		}
		KnowTime(folded, file.SavedAt);
		file.Serial = mNextSerial++;
		let read = new SlotRead();
		read.Name.Set(folded);
		read.File = file;
		mReads.Add(read);
		return .(file.Serial);
	}

	public SaveStoreHandle OpenedSlot => (mSlot != null) ? SaveStoreHandle(mSlot.Serial) : .();
	public StringView OpenedSlotName => mSlotName;

	/// Writes the open slot by its rule and lets it go.
	public void CloseSlot() => LetGoOfSlot(true);

	/// Every slot's name, the one saved last first (by the time inside each, then by name; never
	/// saved last), into `outNames`. A file that cannot be read is left out, with a warning.
	public void Slots(List<String> outNames)
	{
		if (mFolder.IsEmpty)
			return;
		let found = scope List<String>();
		defer { ClearAndDeleteItems!(found); }
		ListDirectory(SlotFolder(.. scope String()), scope [&] (entry, isDirectory) =>
			{
				if (!isDirectory && entry.StartsWith(cSlotPrefix) && entry.EndsWith(cSlotSuffix)
					&& (entry.Length > cSlotPrefix.Length + cSlotSuffix.Length))
					found.Add(new String(entry.Substring(cSlotPrefix.Length, entry.Length - cSlotPrefix.Length - cSlotSuffix.Length)));
			});
		let listed = scope List<(String name, int64 savedAt)>();
		for (let name in found)
		{
			if (!IsSlotName(name) || (FoldSlotName(name, .. scope String()) != name))
				continue; // not a file this engine wrote
			if (mTimes.TryGetValueAlt(name, let known))
			{
				listed.Add((name, known)); // read or written this run already
				continue;
			}
			let file = scope SaveFile();
			if (!file.Read(SlotPath(name, .. scope String())))
			{
				GlobalLog(.Warning, "Save: could not read the slot '{}'; it is left out of the slots, and left as it is", name);
				continue;
			}
			KnowTime(name, file.SavedAt);
			listed.Add((name, file.SavedAt));
		}
		// The one saved last first; never saved (nought) last; equal times by name.
		listed.Sort(scope (a, b) =>
			{
				if (a.savedAt != b.savedAt)
					return (a.savedAt > b.savedAt) ? -1 : 1;
				return String.Compare(a.name, b.name, false);
			});
		for (let slot in listed)
			outNames.Add(new String(slot.name));
	}

	public bool HasSlot(StringView name)
	{
		let folded = scope String();
		return CheckSlotName(name, "HasSlot", folded) && FileExists(SlotPath(folded, .. scope String()));
	}

	/// Deletes the slot's file; the open slot is let go first, unwritten. False when there was none.
	public bool DeleteSlot(StringView name)
	{
		let folded = scope String();
		if (!CheckSlotName(name, "DeleteSlot", folded))
			return false;
		if ((mSlot != null) && (mSlotName == folded))
			LetGoOfSlot(false);
		ForgetReads(folded);
		ForgetTime(folded);
		let path = SlotPath(folded, .. scope String());
		let deleted = FileExists(path) && DeleteFile(path); // a missing file deletes "fine": there was none
		if (deleted)
			PersistUserData();
		return deleted;
	}

	/// Copies `from` over `to` (made or replaced), keeping its saved time. The open slot as `from`
	/// is written first when it is written as it plays (one written at save points is copied as it
	/// was last saved). Refused onto the open slot: its next write would undo the copy.
	public bool CopySlot(StringView from, StringView to) => CopySlot(from, to, mPlayer, "CopySlot");

	/// Copies `fromPlayer`'s slot `from` over the slot `to` of the player set now (empty for the
	/// slots outside any player): a game taking slots made before it had players into a player's.
	/// The same rules as CopySlot.
	public bool CopySlotFromPlayer(StringView fromPlayer, StringView from, StringView to)
	{
		let player = scope String();
		if (!fromPlayer.IsEmpty && !CheckSlotName(fromPlayer, "CopySlotFromPlayer", player))
			return false;
		return CopySlot(from, to, player, "CopySlotFromPlayer");
	}

	private bool CopySlot(StringView from, StringView to, StringView fromPlayer, StringView call)
	{
		let source = scope String();
		let target = scope String();
		if (!CheckSlotName(from, call, source) || !CheckSlotName(to, call, target))
			return false;
		let samePlayer = fromPlayer == mPlayer;
		let sourceFolder = scope String();
		if (fromPlayer.IsEmpty)
			sourceFolder.Append(mFolder);
		else
			PlayerFolder(mFolder, fromPlayer, sourceFolder);
		let sourcePath = SlotFile(sourceFolder, source, .. scope String());
		if ((mSlot != null) && (mSlotName == target))
		{
			GlobalLog(.Warning, "Save: {}: '{}' is the open slot, and its next write would undo the copy; close it first", call, target);
			return false;
		}
		if (samePlayer && (source == target))
			return HasSlot(source);
		if (samePlayer && (mSlot != null) && (mSlotName == source) && (mSlotWrites == .AsItPlays))
			mSlot.Flush(Now);
		let bytes = scope List<uint8>();
		if (ReadFile(sourcePath, bytes) case .Err)
			return false;
		ForgetReads(target);
		ForgetTime(target); // the copy's time is the source's, read when next asked
		CreateDirectory(SlotFolder(.. scope String()));
		if (WriteFileAtomic(SlotPath(target, .. scope String()), bytes) case .Err)
		{
			GlobalLog(.Warning, "Save: {}: could not write the slot '{}'", call, target);
			return false;
		}
		PersistUserData();
		return true;
	}

	/// When the slot was last saved (Unix seconds); nought when it was never saved or there is none.
	public int64 SlotTime(StringView name)
	{
		let folded = scope String();
		if (!CheckSlotName(name, "SlotTime", folded))
			return 0;
		if ((mSlot != null) && (mSlotName == folded))
			return mSlot.SavedAt; // as last written
		if (mTimes.TryGetValueAlt(folded, let known))
			return known;
		let file = scope SaveFile();
		if (!file.Read(SlotPath(folded, .. scope String())))
			return 0;
		KnowTime(folded, file.SavedAt);
		return file.SavedAt;
	}

	/// The store a handle reaches, or null when it is invalid or stale.
	public SaveFile Resolve(SaveStoreHandle handle)
	{
		if (!handle.IsSet)
			return null;
		if (handle.Serial == mGlobal.Serial)
			return mGlobal;
		if ((mSlot != null) && (handle.Serial == mSlot.Serial))
			return mSlot;
		for (let read in mReads)
		{
			if (handle.Serial == read.File.Serial)
				return read.File;
		}
		return null;
	}

	/// The store's name: a slot's (folded), empty for the global store or a stale handle.
	public StringView NameOf(SaveStoreHandle handle)
	{
		if ((mSlot != null) && (handle.Serial == mSlot.Serial))
			return mSlotName;
		for (let read in mReads)
		{
			if (handle.Serial == read.File.Serial)
				return read.Name;
		}
		return "";
	}

	/// One warning a run, for a store used after it was gone.
	public void WarnStale()
	{
		if (mWarnedStale)
			return;
		mWarnedStale = true;
		GlobalLog(.Warning, "Save: a save store was used after it was closed, deleted or replaced (or was never opened): its reads give their fallbacks and its writes go nowhere");
	}

	/// One warning a run, for a slot read written.
	public void WarnReadOnly()
	{
		if (mWarnedReadOnly)
			return;
		mWarnedReadOnly = true;
		GlobalLog(.Warning, "Save: a slot read (Saves.ReadSlot) is read only: write to the slot opened with Saves.OpenSlot");
	}

	/// Whether the handle reaches a slot read, whose values are not for writing.
	public bool IsReadOnly(SaveStoreHandle handle)
	{
		for (let read in mReads)
		{
			if (handle.Serial == read.File.Serial)
				return true;
		}
		return false;
	}

	/// Writes every store that changed, but a slot written at its save points: the end of a run,
	/// the application going to the background, a general flush. True when every store written
	/// holds its values afterwards.
	public bool Flush()
	{
		let now = Now;
		var written = !mGlobal.IsOpen || mGlobal.Flush(now);
		if ((mSlot != null) && (mSlotWrites == .AsItPlays))
		{
			written = mSlot.Flush(now) && written;
			KnowTime(mSlotName, mSlot.SavedAt);
		}
		return written;
	}

	/// A store's own flush: writes it whatever its rule (a save point). False for a slot read, a
	/// stale handle, or a failed write.
	public bool Flush(SaveStoreHandle handle)
	{
		if (IsReadOnly(handle))
			return false;
		let file = Resolve(handle);
		if ((file == null) || !file.Flush(Now))
			return false;
		if (file == mSlot)
			KnowTime(mSlotName, file.SavedAt);
		return true;
	}

	/// A slot name: 1 to 32 letters, digits, '-' and '_'. Folded to lower case for the file, so a
	/// name is one slot on every platform.
	public static bool IsSlotName(StringView name)
	{
		if (name.IsEmpty || (name.Length > cSlotNameMax))
			return false;
		for (let c in name.RawChars)
		{
			if (!c.IsLetterOrDigit && (c != '-') && (c != '_'))
				return false;
			if ((uint8)c >= 0x80)
				return false;
		}
		return true;
	}

	public static void FoldSlotName(StringView name, String outFolded)
	{
		outFolded.Append(name);
		outFolded.ToLower();
	}

	/// The global store's file in a saves folder: one of the two places the files' names are spelled.
	public static void GlobalFile(StringView folder, String outPath) => PathJoin(folder, cGlobalFile, outPath);

	/// The slot `name`'s file in a saves folder (folded; `name` already a slot name).
	public static void SlotFile(StringView folder, StringView name, String outPath)
	{
		let file = scope String()..AppendF("{}{}{}", cSlotPrefix, FoldSlotName(name, .. scope String()), cSlotSuffix);
		PathJoin(folder, file, outPath);
	}

	private void GlobalPath(String outPath) => GlobalFile(mFolder, outPath);

	/// The folder of a player's slots in a saves folder (`player` a slot name, folded): one beside
	/// the global store, which every player shares.
	public static void PlayerFolder(StringView folder, StringView player, String outPath)
	{
		let players = PathJoin(folder, cPlayersFolder, .. scope String());
		PathJoin(players, FoldSlotName(player, .. scope String()), outPath);
	}

	private void SlotPath(StringView folded, String outPath) => SlotFile(SlotFolder(.. scope String()), folded, outPath);

	/// Where the slot calls reach: the player's folder, or the saves folder outside any player.
	private void SlotFolder(String outPath)
	{
		if (mPlayer.IsEmpty)
			outPath.Append(mFolder);
		else
			PlayerFolder(mFolder, mPlayer, outPath);
	}

	private void KnowTime(StringView folded, int64 savedAt)
	{
		if (mTimes.TryGetAlt(folded, let key, ?))
		{
			mTimes[key] = savedAt;
			return;
		}
		mTimes[new String(folded)] = savedAt;
	}

	private void ForgetTime(StringView folded)
	{
		if (mTimes.GetAndRemoveAlt(folded) case .Ok(let removed))
			delete removed.key;
	}

	private void ForgetAllTimes()
	{
		for (let key in mTimes.Keys)
			delete key;
		mTimes.Clear();
	}

	/// The folded name when it is a slot name and there is a folder; else a warning and false.
	private bool CheckSlotName(StringView name, StringView call, String outFolded)
	{
		if (!IsSlotName(name))
		{
			GlobalLog(.Warning, "Save: {}: '{}' is not a slot name (1 to 32 letters, digits, '-' and '_')", call, name);
			return false;
		}
		if (mFolder.IsEmpty)
		{
			GlobalLog(.Warning, "Save: {}: this run keeps no saves folder, so it has no slots", call);
			return false;
		}
		FoldSlotName(name, outFolded);
		return true;
	}

	private void ForgetReads(StringView folded)
	{
		for (int i = mReads.Count - 1; i >= 0; i--)
		{
			if (mReads[i].Name == folded)
			{
				delete mReads[i];
				mReads.RemoveAt(i);
			}
		}
	}

	private void LetGoOfSlot(bool write)
	{
		if ((mSlot != null) && write && (mSlotWrites == .AsItPlays))
		{
			mSlot.Flush(Now);
			KnowTime(mSlotName, mSlot.SavedAt);
		}
		DeleteAndNullify!(mSlot);
		mSlotName.Clear();
	}
}

/// A store of a run's saves, as a script holds it (`SaveStore slot = Saves.OpenSlot("1");`): the
/// saves, weakly, and the store's handle. A copy is the same store. Once the store is gone (a slot
/// closed, deleted, replaced or read again) or was never there, its reads give their fallbacks and
/// its writes go nowhere, with one warning a run. A script hands it to what keeps state for it
/// (`Dialogue.UseSave(store)`).
[Scriptable]
struct SaveStore
{
	private uint32 mSavesSlot = 0;
	/// Generation 0 names no saves.
	private uint32 mSavesGeneration = 0;
	private uint64 mSerial = 0;

	public this() {}

	public this(ScriptWeakRef saves, SaveStoreHandle handle)
	{
		if (handle.IsSet && (saves.Generation != 0))
		{
			mSavesSlot = saves.Slot;
			mSavesGeneration = saves.Generation;
			mSerial = handle.Serial;
		}
	}

	/// The store's handle in its run's saves.
	public SaveStoreHandle Handle => .(mSerial);
	/// The run's saves it belongs to; null when they are gone or it names none.
	public RunSaves Saves => (mSavesGeneration != 0) ? ScriptWeakTable.Shared.ResolveWeak(mSavesSlot, mSavesGeneration) as RunSaves : null;

	/// Whether the store is still there.
	[Scriptable]
	public bool IsValid()
	{
		let saves = Saves;
		return (saves != null) && (saves.Resolve(Handle) != null);
	}

	/// The slot's name (in lower case); empty for the global store, or a store that is gone.
	[Scriptable]
	public StringView Name()
	{
		let saves = Saves;
		return (saves != null) ? saves.NameOf(Handle) : "";
	}

	[Scriptable]
	public bool Has(StringView key)
	{
		let file = Store(false);
		return (file != null) && file.Values.Has(key);
	}

	[Scriptable]
	public void Remove(StringView key)
	{
		let file = Store(true);
		if (file != null)
			file.Values.Remove(key);
	}

	/// Forgets every value in the store.
	[Scriptable]
	public void Clear()
	{
		let file = Store(true);
		if (file != null)
			file.Values.Clear();
	}

	[Scriptable]
	public int32 GetInt(StringView key, int32 fallback)
	{
		let file = Store(false);
		return (file != null) ? file.Values.GetInt(key, fallback) : fallback;
	}

	[Scriptable]
	public void SetInt(StringView key, int32 value)
	{
		let file = Store(true);
		if (file != null)
			file.Values.SetInt(key, value);
	}

	/// A value saved as an int reads as a float too.
	[Scriptable]
	public float GetFloat(StringView key, float fallback)
	{
		let file = Store(false);
		return (file != null) ? file.Values.GetFloat(key, fallback) : fallback;
	}

	[Scriptable]
	public void SetFloat(StringView key, float value)
	{
		let file = Store(true);
		if (file != null)
			file.Values.SetFloat(key, value);
	}

	[Scriptable]
	public bool GetBool(StringView key, bool fallback)
	{
		let file = Store(false);
		return (file != null) ? file.Values.GetBool(key, fallback) : fallback;
	}

	[Scriptable]
	public void SetBool(StringView key, bool value)
	{
		let file = Store(true);
		if (file != null)
			file.Values.SetBool(key, value);
	}

	[Scriptable]
	public StringView GetString(StringView key, StringView fallback)
	{
		let file = Store(false);
		return (file != null) ? file.Values.GetText(key, fallback) : fallback;
	}

	[Scriptable]
	public void SetString(StringView key, StringView value)
	{
		let file = Store(true);
		if (file != null)
			file.Values.SetText(key, value);
	}

	/// A list of numbers, saved whole (a recorded run): `store.SetFloats("ghost", samples)`.
	[Scriptable]
	public void SetFloats(StringView key, List<float> values)
	{
		let file = Store(true);
		if ((file != null) && (values != null))
			file.Values.SetFloats(key, values);
	}

	/// Fills `outValues` with the list under `key`; false, and empty, when there is none (or the
	/// value under it is not a list).
	[Scriptable]
	public bool GetFloats(StringView key, List<float> outValues)
	{
		if (outValues == null)
			return false;
		outValues.Clear();
		let file = Store(false);
		return (file != null) && file.Values.GetFloats(key, outValues);
	}

	/// The store's own flush: writes it now if it changed (a save point, for a slot written at its
	/// save points). False for a slot read, a store that is gone, or a failed write.
	[Scriptable]
	public bool Flush()
	{
		let saves = Saves;
		if (saves == null)
			return false;
		if (saves.Resolve(Handle) == null)
		{
			saves.WarnStale();
			return false;
		}
		return saves.Flush(Handle);
	}

	/// The store this reaches; null (and a warning once) when it is gone. `write`: refused for a
	/// slot read.
	private SaveFile Store(bool write)
	{
		let saves = Saves;
		if (saves == null)
			return null; // no run (an editor tool), or its saves are gone: every fallback
		let file = saves.Resolve(Handle);
		if (file == null)
		{
			saves.WarnStale();
			return null;
		}
		if (write && saves.IsReadOnly(Handle))
		{
			saves.WarnReadOnly();
			return null;
		}
		return file;
	}
}

/// `Saves`: the calling run's saves, which hand out stores: `Saves.Global()` (the values every
/// playthrough shares), `Saves.OpenSlot("1")` (one playthrough's, written as it plays, or at its save
/// points), `Saves.ReadSlot("2")` (a slot's values for a Load menu, read only). A script outside a run
/// (an editor tool, Simulate) gets stores that are not there, which read every fallback and write
/// nothing.
[Scriptable, ServiceFacade("Saves")]
class SavesFacade
{
	/// BORROWED: the run's saves; null outside a run.
	private RunSaves mSaves;
	/// What Slots hands a script, held until the next call (the VM copies).
	private List<String> mNames = new .() ~ DeleteContainerAndItems!(_);

	public this(RunSaves saves)
	{
		mSaves = saves;
	}

	private SaveStore Of(SaveStoreHandle handle) => (mSaves != null) ? mSaves.StoreOf(handle) : .();

	/// The global store: the values every playthrough shares.
	[Scriptable]
	public SaveStore Global() => Of((mSaves != null) ? mSaves.GlobalHandle : .());

	/// The slot `name` open for writing as the game plays (made when it has no file); the slot open
	/// before is written and let go. A store that is not there when the name is not a slot name (1
	/// to 32 letters, digits, '-' and '_') or the run keeps no saves.
	[Scriptable]
	public SaveStore OpenSlot(StringView name) => OpenSlot(name, .AsItPlays);

	/// The same, written as `writes` says: `SlotWrites.AtSavePoints` writes it only at its own flush.
	[Scriptable]
	public SaveStore OpenSlot(StringView name, SlotWrites writes) => Of((mSaves != null) ? mSaves.OpenSlot(name, writes) : .());

	/// The slot `name`'s values as they were last saved, read only, for a menu; reading it again
	/// replaces this read. A store that is not there when the slot is not.
	[Scriptable]
	public SaveStore ReadSlot(StringView name) => Of((mSaves != null) ? mSaves.ReadSlot(name) : .());

	/// The slot open for writing; a store that is not there when none is.
	[Scriptable]
	public SaveStore OpenedSlot() => Of((mSaves != null) ? mSaves.OpenedSlot : .());

	/// Writes the open slot by its rule and lets it go.
	[Scriptable]
	public void CloseSlot() => mSaves?.CloseSlot();

	/// Fills `outNames` with the slots, the one saved last first (Continue's), never-saved ones last.
	[Scriptable]
	public void Slots(List<StringView> outNames)
	{
		if (outNames == null)
			return;
		outNames.Clear();
		ClearAndDeleteItems!(mNames);
		if (mSaves == null)
			return;
		mSaves.Slots(mNames);
		for (let name in mNames)
			outNames.Add(name);
	}

	[Scriptable]
	public bool HasSlot(StringView name) => (mSaves != null) && mSaves.HasSlot(name);

	/// Deletes the slot's file; the open slot is let go unwritten. False when there is none.
	[Scriptable]
	public bool DeleteSlot(StringView name) => (mSaves != null) && mSaves.DeleteSlot(name);

	/// Copies a slot's file, its saved time with it (a backup is not the slot saved last). False
	/// onto the open slot, or when there is no such slot.
	[Scriptable]
	public bool CopySlot(StringView from, StringView to) => (mSaves != null) && mSaves.CopySlot(from, to);

	/// Whose slots the slot calls reach: the game's key for the player (1 to 32 letters, digits,
	/// '-' and '_'), "" for the slots outside any player. False, and the player as it was, when
	/// refused.
	[Scriptable]
	public bool SetPlayer(StringView player) => (mSaves != null) && mSaves.SetPlayer(player);

	/// The player set now (folded), "" for none.
	[Scriptable]
	public StringView Player() => (mSaves != null) ? mSaves.Player : "";

	/// Fills `outPlayers` with every player that has slots, in order.
	[Scriptable]
	public void Players(List<StringView> outPlayers)
	{
		if (outPlayers == null)
			return;
		outPlayers.Clear();
		ClearAndDeleteItems!(mNames);
		if (mSaves == null)
			return;
		mSaves.Players(mNames);
		for (let name in mNames)
			outPlayers.Add(name);
	}

	/// Deletes a player's slots; refused for the player set now. False when there was none.
	[Scriptable]
	public bool DeletePlayer(StringView player) => (mSaves != null) && mSaves.DeletePlayer(player);

	/// Copies another player's slot (or one outside any player, "") over a slot of the player set
	/// now.
	[Scriptable]
	public bool CopySlotFromPlayer(StringView fromPlayer, StringView from, StringView to) => (mSaves != null) && mSaves.CopySlotFromPlayer(fromPlayer, from, to);

	/// When the slot was last saved, in Unix seconds (UnixNow's clock); 0 when it never was or
	/// there is none.
	[Scriptable]
	public double SlotTime(StringView name) => (mSaves != null) ? (double)mSaves.SlotTime(name) : 0.0;

	/// Writes every store that changed, but a slot written at its save points (its own flush). False
	/// when a write failed or the run keeps no saves.
	[Scriptable]
	public bool Flush() => (mSaves != null) && mSaves.Global.IsOpen && mSaves.Flush();
}
