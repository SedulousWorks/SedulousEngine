using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Engine.Run;

namespace Sedulous.Engine.Run.Tests;

/// A run's saves: the global store and the slots in one folder. Slots apart from the global store,
/// opened, read, listed by the time saved inside each, copied, deleted; names folded; the two write
/// rules; unreadable files. Every time comes from a clock the test sets, so nothing sleeps.
class RunSavesTests
{
	private static int64 sNow = 1000;
	private static int64 TestClock() => sNow;

	private static void FreshFolder(StringView name, String outFolder)
	{
		PathJoin("scratch_saves", name, outFolder);
		RemoveDirectoryRecursive(outFolder);
		CreateDirectory("scratch_saves");
		CreateDirectory(outFolder);
	}

	private static void File(StringView folder, StringView name, String outPath) => PathJoin(folder, name, outPath);

	/// Sets a value in a store through its handle; the value marks its file.
	private static void SetInt(RunSaves saves, SaveStoreHandle handle, StringView key, int32 value)
	{
		let file = saves.Resolve(handle);
		Test.Assert(file != null);
		file.Values.SetInt(key, value);
	}

	private static int32 GetInt(RunSaves saves, SaveStoreHandle handle, StringView key)
	{
		let file = saves.Resolve(handle);
		return (file != null) ? file.Values.GetInt(key, -1) : -1;
	}

	[Test]
	public static void ASlotsValuesAreApartFromTheGlobalStoresAndBothAreWrittenWhereTheyBelong()
	{
		let folder = FreshFolder("apart", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		sNow = 1000;
		saves.Open(folder);
		let global = saves.GlobalHandle;
		let slot = saves.OpenSlot("one");
		Test.Assert(slot.IsSet);
		Test.Assert(FileExists(File(folder, "slot-one.save.xml", .. scope .())), "made at once");
		Test.Assert(saves.SlotTime("one") == 0, "never saved yet");
		SetInt(saves, global, "fairs", 2);
		SetInt(saves, slot, "errands", 3);
		Test.Assert(GetInt(saves, global, "errands") == -1);
		Test.Assert(GetInt(saves, slot, "fairs") == -1);
		Test.Assert(saves.Flush());

		let global2 = scope SaveFile();
		global2.Open(File(folder, "global.save.xml", .. scope .()));
		Test.Assert(global2.Values.GetInt("fairs", 0) == 2);
		Test.Assert(!global2.Values.Has("errands"));
		Test.Assert(global2.SavedAt == 1000);
		Test.Assert(saves.SlotTime("one") == 1000);
	}

	[Test]
	public static void ABindingChangeIsWrittenToTheGlobalStoreWithASlotOpen()
	{
		let folder = FreshFolder("bindings", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		saves.Open(folder);
		saves.OpenSlot("one");
		Test.Assert(saves.Global.Bindings != null); // the section the bindings write
		saves.Global.MarkChanged(); // as a rebinding marks it
		Test.Assert(saves.Flush());
		Test.Assert(FileExists(File(folder, "global.save.xml", .. scope .())));
		Test.Assert(saves.SlotTime("one") == 0, "the slot did not change, so it was not saved");
	}

	[Test]
	public static void OpeningAnotherSlotWritesTheFirstAndStalesItsHandlesNamesFoldBadNamesAreRefused()
	{
		let folder = FreshFolder("switch", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		sNow = 2000;
		saves.Open(folder);
		let a = saves.OpenSlot("Slot1");
		SetInt(saves, a, "place", 4);
		let b = saves.OpenSlot("slot2");
		Test.Assert(saves.Resolve(a) == null, "let go");
		Test.Assert(GetInt(saves, a, "place") == -1);
		Test.Assert(saves.SlotTime("slot1") == 2000, "written as the next opened");
		Test.Assert(saves.OpenedSlot == b);

		// Slot1 and slot1 are one slot.
		let again = saves.OpenSlot("SLOT1");
		Test.Assert(GetInt(saves, again, "place") == 4);
		Test.Assert(saves.OpenedSlotName == "slot1");
		Test.Assert(FileExists(File(folder, "slot-slot1.save.xml", .. scope .())));

		Test.Assert(!saves.OpenSlot("").IsSet);
		Test.Assert(!saves.OpenSlot("no spaces").IsSet);
		Test.Assert(!saves.OpenSlot("a/b").IsSet);
		Test.Assert(!saves.OpenSlot("abcdefghijklmnopqrstuvwxyz0123456").IsSet); // 33
		Test.Assert(saves.OpenedSlotName == "slot1", "a refused open leaves the open slot");
	}

	[Test]
	public static void SlotsAreListedByTheTimeSavedInsideEachACopyKeepsItsTimeANeverSavedSlotIsLast()
	{
		let folder = FreshFolder("order", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		saves.Open(folder);
		// Each slot saved at its own time (a slot is written when flushed, or when the next opens).
		sNow = 100;
		SetInt(saves, saves.OpenSlot("b"), "x", 1);
		Test.Assert(saves.Flush());
		sNow = 300;
		SetInt(saves, saves.OpenSlot("a"), "x", 1);
		Test.Assert(saves.Flush());
		sNow = 200;
		SetInt(saves, saves.OpenSlot("c"), "x", 1);
		saves.CloseSlot(); // c written at 200
		saves.OpenSlot("fresh");
		saves.CloseSlot(); // never saved

		let order = scope List<String>();
		defer { ClearAndDeleteItems!(order); }
		saves.Slots(order);
		Test.Assert(order.Count == 4);
		Test.Assert((order[0] == "a") && (order[1] == "c") && (order[2] == "b") && (order[3] == "fresh"));

		// A backup made later than everything is not the slot saved last.
		sNow = 900;
		Test.Assert(saves.CopySlot("b", "backup"));
		Test.Assert(saves.SlotTime("backup") == 100);
		ClearAndDeleteItems!(order);
		saves.Slots(order);
		Test.Assert(order[0] == "a");
		Test.Assert((order[2] == "b") && (order[3] == "backup"), "equal times by name: b before backup");
	}

	[Test]
	public static void CopyingOntoTheOpenSlotIsRefusedDeletingTheOpenSlotLetsItGoUnwritten()
	{
		let folder = FreshFolder("copy", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		sNow = 500;
		saves.Open(folder);
		SetInt(saves, saves.OpenSlot("one"), "x", 1);
		saves.CloseSlot();
		let two = saves.OpenSlot("two");
		Test.Assert(!saves.CopySlot("one", "two"));
		Test.Assert(GetInt(saves, two, "x") == -1);

		SetInt(saves, two, "y", 2);
		Test.Assert(saves.DeleteSlot("two"));
		Test.Assert(!saves.OpenedSlot.IsSet);
		Test.Assert(saves.Resolve(two) == null);
		Test.Assert(!saves.HasSlot("two"));
		saves.Flush(); // nothing brings it back
		Test.Assert(!FileExists(File(folder, "slot-two.save.xml", .. scope .())));
		Test.Assert(!saves.DeleteSlot("two"));
	}

	[Test]
	public static void ASlotReadIsASnapshotReadOnlyAndAReadOfAMissingSlotIsInvalid()
	{
		let folder = FreshFolder("read", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		sNow = 700;
		saves.Open(folder);
		let open = saves.OpenSlot("one");
		SetInt(saves, open, "x", 1);
		Test.Assert(saves.Flush());
		let read = saves.ReadSlot("one");
		Test.Assert(read.IsSet);
		Test.Assert(saves.IsReadOnly(read));
		Test.Assert(!saves.IsReadOnly(open));
		Test.Assert(GetInt(saves, read, "x") == 1);
		SetInt(saves, open, "x", 2);
		Test.Assert(saves.Flush());
		Test.Assert(GetInt(saves, read, "x") == 1, "it does not follow the later write");
		Test.Assert(!saves.Flush(read), "nor is it written");

		let reread = saves.ReadSlot("one");
		Test.Assert(GetInt(saves, reread, "x") == 2);
		Test.Assert(saves.Resolve(read) == null, "a read again replaces the earlier read");
		Test.Assert(!saves.ReadSlot("none").IsSet);
	}

	[Test]
	public static void AnUnreadableSlotIsSetAsideWhenOpenedAndLeftOutOfTheListAndLeftWhereItIsOtherwise()
	{
		let folder = FreshFolder("unreadable", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		saves.Open(folder);
		let garbage = "not a save";
		let bad = File(folder, "slot-bad.save.xml", .. scope .());
		Test.Assert(WriteFile(bad, .((uint8*)garbage.Ptr, garbage.Length)) case .Ok);
		SetInt(saves, saves.OpenSlot("good"), "x", 1);
		saves.CloseSlot();

		let listed = scope List<String>();
		defer { ClearAndDeleteItems!(listed); }
		saves.Slots(listed);
		Test.Assert((listed.Count == 1) && (listed[0] == "good"));
		Test.Assert(!saves.ReadSlot("bad").IsSet);
		Test.Assert(FileExists(bad), "listing and reading leave it");

		let opened = saves.OpenSlot("bad");
		Test.Assert(opened.IsSet, "an empty slot in its place");
		let aside = scope String(bad)..Append(".unreadable");
		Test.Assert(FileExists(aside));
		Test.Assert(saves.HasSlot("bad"), "its empty file written at once, as a new slot's is");
		ClearAndDeleteItems!(listed);
		saves.Slots(listed);
		Test.Assert(listed.Count == 2);
		DeleteFile(aside);
	}

	[Test]
	public static void ASlotOpenedAtSavePointsIsWrittenOnlyByItsOwnFlush()
	{
		let folder = FreshFolder("savepoints", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		sNow = 800;
		saves.Open(folder);
		let slot = saves.OpenSlot("one", .AtSavePoints);
		SetInt(saves, slot, "x", 1);
		Test.Assert(saves.SlotTime("one") == 0, "made, never saved");
		Test.Assert(saves.Flush(slot), "a save point");
		Test.Assert(saves.SlotTime("one") == 800);
		SetInt(saves, slot, "x", 2);
		Test.Assert(saves.Flush(), "a general flush (the run stopping, the background) leaves it");
		saves.CloseSlot(); // and so does closing it

		let read = saves.ReadSlot("one");
		Test.Assert(GetInt(saves, read, "x") == 1);
	}

	[Test]
	public static void TheFilesNamesAreSpelledInOnePlaceASlotsFolded()
	{
		Test.Assert(RunSaves.GlobalFile("Game.saves", .. scope String()) == PathJoin("Game.saves", "global.save.xml", .. scope String()));
		Test.Assert(RunSaves.SlotFile("Game.saves", "Slot1", .. scope String()) == PathJoin("Game.saves", "slot-slot1.save.xml", .. scope String()));
	}

	[Test]
	public static void ASlotsTimeReadOnceForAMenuStaysRightThroughThisRunsWrites()
	{
		let folder = FreshFolder("times", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		saves.Open(folder);
		sNow = 100;
		SetInt(saves, saves.OpenSlot("a"), "x", 1);
		saves.CloseSlot();
		Test.Assert(saves.SlotTime("a") == 100);
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		saves.Slots(names);
		Test.Assert(names.Count == 1);
		sNow = 200;
		SetInt(saves, saves.OpenSlot("a"), "x", 2); // written again through the open slot
		Test.Assert(saves.Flush());
		Test.Assert(saves.SlotTime("a") == 200);
		saves.CloseSlot();
		Test.Assert(saves.SlotTime("a") == 200);
		Test.Assert(saves.CopySlot("a", "b"));
		Test.Assert(saves.SlotTime("b") == 200, "the copy keeps the source's");
		Test.Assert(saves.DeleteSlot("a"));
		Test.Assert(saves.SlotTime("a") == 0);
		ClearAndDeleteItems!(names);
		saves.Slots(names);
		Test.Assert(names.Count == 1);
	}

	[Test]
	public static void ValuesWrittenStraightToTheGlobalStoreAreWritten()
	{
		// With nothing else changed in the run: the values mark their file themselves.
		let folder = FreshFolder("straight", .. scope .());
		let saves = scope RunSaves();
		saves.SetClock(=> TestClock);
		saves.Open(folder);
		Test.Assert(saves.Global.Values.SetInt("best", 4210));
		Test.Assert(saves.Global.HasChanges);
		Test.Assert(saves.Flush());
		{
			let reread = scope SaveFile();
			reread.Open(File(folder, "global.save.xml", .. scope .()));
			Test.Assert(reread.Values.GetInt("best", 0) == 4210);
		}

		// So is a removal, and a value set to what it already was is no change to write.
		saves.Open(folder);
		Test.Assert(!saves.Global.Values.SetInt("best", 4210));
		Test.Assert(!saves.Global.HasChanges);
		Test.Assert(saves.Global.Values.Remove("best"));
		Test.Assert(saves.Flush());
		let after = scope SaveFile();
		after.Open(File(folder, "global.save.xml", .. scope .()));
		Test.Assert(!after.Values.Has("best"));
	}

	[Test]
	public static void WithNoFolderTheGlobalStoreLastsTheRunAndThereAreNoSlots()
	{
		let saves = scope RunSaves();
		saves.Open(StringView());
		SetInt(saves, saves.GlobalHandle, "coins", 5);
		Test.Assert(GetInt(saves, saves.GlobalHandle, "coins") == 5);
		Test.Assert(!saves.OpenSlot("one").IsSet);
		let none = scope List<String>();
		saves.Slots(none);
		Test.Assert(none.IsEmpty);
		Test.Assert(saves.Flush(), "nothing to write, and that is fine");
	}
}
