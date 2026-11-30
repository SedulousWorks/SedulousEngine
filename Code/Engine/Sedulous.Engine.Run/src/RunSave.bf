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
class SaveFile
{
	private String mPath = new .() ~ delete _;
	/// The file's whole settings store: its sections, and any section a newer build wrote, kept so
	/// this build's write does not drop it.
	private Settings mStore = new .() ~ delete _;
	private bool mChanged = false;
	private uint64 mSerial = 0;

	/// The types of a save file's sections (its values, its saved time, the bindings): a load makes
	/// each by its name.
	private static void RegisterSections()
	{
		SaveValues.Register();
		SaveInfo.Register();
		InputBindingOverrides.Register();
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
		mChanged = false;
		if (mPath.IsEmpty || !FileExists(mPath))
			return true;

		RegisterSections();
		bool read;
		{
			// Closed at the end of this block, before the file may be moved aside below.
			let file = scope FileStream(mPath, .Read);
			let factory = XmlSerializerFactory();
			defer delete factory;
			read = file.IsValid && (mStore.Load(file, factory) case .Ok);
		}
		if (read)
			return true;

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
		mChanged = false;
		if (!FileExists(path))
			return false;
		RegisterSections();
		let file = scope FileStream(path, .Read);
		let factory = XmlSerializerFactory();
		defer delete factory;
		if (file.IsValid && (mStore.Load(file, factory) case .Ok))
			return true;
		delete mStore;
		mStore = new .();
		return false;
	}

	public bool IsOpen => !mPath.IsEmpty;
	public StringView Path => mPath;
	public SaveValues Values => mStore.Section<SaveValues>();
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

	/// A change the next Flush writes. The facade calls it when a setter reports a change.
	public void MarkChanged() => mChanged = true;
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
		let info = mStore.Section<SaveInfo>();
		let before = info.SavedAt;
		info.SavedAt = now;
		if (!Write())
		{
			info.SavedAt = before;
			return false;
		}
		mChanged = false;
		return true;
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

/// How a slot open for writing is written: as the game plays (when the run stops, when the
/// application goes to the background, on a flush), or only at its save points (its own flush).
enum SlotWrites : uint8
{
	AsItPlays,
	AtSavePoints
}

/// A store a game holds: the serial of a store of the run's saves. Invalid (nought), or stale once
/// its store is gone (a slot closed, deleted, replaced, or read again), it reaches nothing.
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

	/// The clock a save's time comes from: Unix seconds. Tests set one.
	public typealias Clock = function int64();

	private class SlotRead
	{
		public String Name = new .() ~ delete _;
		public SaveFile File ~ delete _;
	}

	private String mFolder = new .() ~ delete _;
	private SaveFile mGlobal = new .() ~ delete _;
	private SaveFile mSlot ~ delete _;
	private String mSlotName = new .() ~ delete _;
	private SlotWrites mSlotWrites = .AsItPlays;
	private List<SlotRead> mReads = new .() ~ DeleteContainerAndItems!(_);
	private uint64 mNextSerial = 1;
	private Clock mClock = null;

	public this()
	{
		mGlobal.Serial = mNextSerial++;
	}

	/// Names the saves folder and reads the global store from it; any slot open or read before is
	/// let go, unwritten. An empty folder keeps the global store for the run only, and has no slots.
	public void Open(StringView folder)
	{
		DeleteAndNullify!(mSlot);
		mSlotName.Clear();
		ClearAndDeleteItems!(mReads);
		mFolder.Set(folder);
		mGlobal.Open(mFolder.IsEmpty ? StringView() : GlobalPath(.. scope String()));
		mGlobal.Serial = mNextSerial++; // a handle to the store before reaches nothing
	}

	public StringView Folder => mFolder;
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
		if ((mSlot != null) && (mSlotName == folded))
		{
			mSlotWrites = writes;
			return .(mSlot.Serial);
		}
		let path = SlotPath(folded, .. scope String());
		let made = !FileExists(path);
		let file = new SaveFile();
		if (!file.Open(path))
		{
			delete file;
			return .(); // the warning named the file; the open slot stays as it was
		}
		if (made && !file.WriteAsIs())
		{
			delete file;
			return .(); // a slot that cannot be made is not opened
		}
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
			GlobalLog(.Warning, "Save: could not read the slot '{}' ('{}'); it is left as it is", folded, path);
			delete file;
			return .();
		}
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
		ListDirectory(mFolder, scope [&] (entry, isDirectory) =>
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
			let file = scope SaveFile();
			if (!file.Read(SlotPath(name, .. scope String())))
			{
				GlobalLog(.Warning, "Save: could not read the slot '{}'; it is left out of the slots, and left as it is", name);
				continue;
			}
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
		let path = SlotPath(folded, .. scope String());
		let deleted = FileExists(path) && DeleteFile(path); // a missing file deletes "fine": there was none
		if (deleted)
			PersistUserData();
		return deleted;
	}

	/// Copies `from` over `to` (made or replaced), keeping its saved time. The open slot as `from`
	/// is written first when it is written as it plays (one written at save points is copied as it
	/// was last saved). Refused onto the open slot: its next write would undo the copy.
	public bool CopySlot(StringView from, StringView to)
	{
		let source = scope String();
		let target = scope String();
		if (!CheckSlotName(from, "CopySlot", source) || !CheckSlotName(to, "CopySlot", target))
			return false;
		if ((mSlot != null) && (mSlotName == target))
		{
			GlobalLog(.Warning, "Save: CopySlot: '{}' is the open slot, and its next write would undo the copy; close it first", target);
			return false;
		}
		if (source == target)
			return HasSlot(source);
		if ((mSlot != null) && (mSlotName == source) && (mSlotWrites == .AsItPlays))
			mSlot.Flush(Now);
		let bytes = scope List<uint8>();
		if (ReadFile(SlotPath(source, .. scope String()), bytes) case .Err)
			return false;
		ForgetReads(target);
		if (WriteFileAtomic(SlotPath(target, .. scope String()), bytes) case .Err)
		{
			GlobalLog(.Warning, "Save: CopySlot: could not write the slot '{}'", target);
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
		let file = scope SaveFile();
		return file.Read(SlotPath(folded, .. scope String())) ? file.SavedAt : 0;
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
			written = mSlot.Flush(now) && written;
		return written;
	}

	/// A store's own flush: writes it whatever its rule (a save point). False for a slot read, a
	/// stale handle, or a failed write.
	public bool Flush(SaveStoreHandle handle)
	{
		if (IsReadOnly(handle))
			return false;
		let file = Resolve(handle);
		return (file != null) && file.Flush(Now);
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

	private void GlobalPath(String outPath) => PathJoin(mFolder, cGlobalFile, outPath);

	private void SlotPath(StringView folded, String outPath)
	{
		let file = scope String()..AppendF("{}{}{}", cSlotPrefix, folded, cSlotSuffix);
		PathJoin(mFolder, file, outPath);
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
			mSlot.Flush(Now);
		DeleteAndNullify!(mSlot);
		mSlotName.Clear();
	}
}

/// `Save`: the calling run's global store, as `Save.SetInt("best.level2", 4210)`,
/// `Save.GetInt("best.level2", 0)`. The run writes what changed as it ends; `Flush` writes now. A
/// script outside a run (an editor tool, Simulate) reads every fallback and writes nowhere.
[Scriptable, ServiceFacade("Save")]
class SaveFacade
{
	/// BORROWED: the run's saves; null outside a run.
	private RunSaves mSaves;

	public this(RunSaves saves)
	{
		mSaves = saves;
	}

	private SaveFile Store => (mSaves != null) ? mSaves.Global : null;

	[Scriptable]
	public bool Has(StringView key) => (Store != null) && Store.Values.Has(key);

	[Scriptable]
	public void Remove(StringView key)
	{
		if ((Store != null) && Store.Values.Remove(key))
			Store.MarkChanged();
	}

	/// Forgets every saved value.
	[Scriptable]
	public void Clear()
	{
		if ((Store != null) && Store.Values.Clear())
			Store.MarkChanged();
	}

	[Scriptable]
	public int32 GetInt(StringView key, int32 fallback) => (Store != null) ? Store.Values.GetInt(key, fallback) : fallback;

	[Scriptable]
	public void SetInt(StringView key, int32 value)
	{
		if ((Store != null) && Store.Values.SetInt(key, value))
			Store.MarkChanged();
	}

	/// A value saved as an int reads as a float too.
	[Scriptable]
	public float GetFloat(StringView key, float fallback) => (Store != null) ? Store.Values.GetFloat(key, fallback) : fallback;

	[Scriptable]
	public void SetFloat(StringView key, float value)
	{
		if ((Store != null) && Store.Values.SetFloat(key, value))
			Store.MarkChanged();
	}

	[Scriptable]
	public bool GetBool(StringView key, bool fallback) => (Store != null) ? Store.Values.GetBool(key, fallback) : fallback;

	[Scriptable]
	public void SetBool(StringView key, bool value)
	{
		if ((Store != null) && Store.Values.SetBool(key, value))
			Store.MarkChanged();
	}

	[Scriptable]
	public StringView GetString(StringView key, StringView fallback) => (Store != null) ? Store.Values.GetText(key, fallback) : fallback;

	[Scriptable]
	public void SetString(StringView key, StringView value)
	{
		if ((Store != null) && Store.Values.SetText(key, value))
			Store.MarkChanged();
	}

	/// A list of numbers, saved whole (a recorded run): `Save.SetFloats("ghost", samples)`.
	[Scriptable]
	public void SetFloats(StringView key, List<float> values)
	{
		if ((Store != null) && (values != null) && Store.Values.SetFloats(key, values))
			Store.MarkChanged();
	}

	/// Fills `outValues` with the saved list, answering whether there was one: false, the array
	/// left empty, when the key is absent or holds another kind.
	[Scriptable]
	public bool GetFloats(StringView key, List<float> outValues)
	{
		if (outValues == null)
			return false;
		if (Store == null)
		{
			outValues.Clear();
			return false;
		}
		return Store.Values.GetFloats(key, outValues);
	}

	/// Writes now if anything changed; false if the write failed or the run has no saves folder.
	[Scriptable]
	public bool Flush() => (mSaves != null) && mSaves.Global.IsOpen && mSaves.Flush();
}
