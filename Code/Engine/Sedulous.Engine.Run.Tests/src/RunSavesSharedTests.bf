using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Input;
using Sedulous.Engine.Run;

namespace Sedulous.Engine.Run.Tests;

/// Two copies of a game on one saves folder (two play-in-editor instances, or a game started
/// twice): each copy's writes to the global store keep what the other wrote since, values and
/// removals alike, and a copy that writes sees the other's values from then on.
class RunSavesSharedTests
{
	private static int64 sNow = 1000;
	private static int64 SharedClock() => sNow;

	private static void SharedFolder(StringView name, String outFolder)
	{
		PathJoin("scratch_saves_shared", name, outFolder);
		RemoveDirectoryRecursive(outFolder);
		CreateDirectory("scratch_saves_shared");
		CreateDirectory(outFolder);
	}

	private static void Open(RunSaves saves, StringView folder)
	{
		saves.SetClock(=> SharedClock);
		saves.Open(folder);
	}

	/// The global store as the file holds it.
	private static void ReadGlobal(SaveFile file, StringView folder)
	{
		Test.Assert(file.Read(PathJoin(folder, "global.save.xml", .. scope .())));
	}

	[Test]
	public static void BothCopiesValuesSurviveEachOthersWritesToTheGlobalStore()
	{
		let folder = SharedFolder("both", .. scope .());
		let a = scope RunSaves();
		let b = scope RunSaves();
		Open(a, folder);
		Open(b, folder);

		a.Global.Values.SetText("profile.a.name", "Ann");
		b.Global.Values.SetText("profile.b.name", "Bo");
		sNow = 1001;
		Test.Assert(a.Flush());
		sNow = 1002;
		Test.Assert(b.Flush());

		{
			let onDisk = scope SaveFile();
			ReadGlobal(onDisk, folder);
			Test.Assert(onDisk.Values.GetText("profile.a.name", "") == "Ann");
			Test.Assert(onDisk.Values.GetText("profile.b.name", "") == "Bo");
		}
		// The copy that wrote last took the other's in.
		Test.Assert(b.Global.Values.GetText("profile.a.name", "") == "Ann");

		// The first copy sees the other's at its next write, and its own change still wins.
		a.Global.Values.SetText("profile.b.name", "Bob");
		sNow = 1003;
		Test.Assert(a.Flush());
		let onDisk = scope SaveFile();
		ReadGlobal(onDisk, folder);
		Test.Assert(onDisk.Values.GetText("profile.b.name", "") == "Bob");
		Test.Assert(a.Global.Values.GetText("profile.a.name", "") == "Ann");
	}

	[Test]
	public static void ARemovalInOneCopyIsNotUndoneByTheOthersWrite()
	{
		let folder = SharedFolder("removal", .. scope .());
		{
			let first = scope RunSaves();
			Open(first, folder);
			first.Global.Values.SetInt("kept", 1);
			first.Global.Values.SetInt("dropped", 2);
			Test.Assert(first.Flush());
		}
		let a = scope RunSaves();
		let b = scope RunSaves();
		Open(a, folder);
		Open(b, folder);
		a.Global.Values.Remove("dropped");
		Test.Assert(a.Flush());
		b.Global.Values.SetInt("kept", 3);
		Test.Assert(b.Flush());

		let onDisk = scope SaveFile();
		ReadGlobal(onDisk, folder);
		Test.Assert(!onDisk.Values.Has("dropped"), "b never touched it, so a's removal stands");
		Test.Assert(onDisk.Values.GetInt("kept", 0) == 3);
		Test.Assert(!b.Global.Values.Has("dropped"));
	}

	[Test]
	public static void BindingsAreTakenFromTheFileUnlessThisCopyChangedThem()
	{
		let folder = SharedFolder("bindings", .. scope .());
		let a = scope RunSaves();
		let b = scope RunSaves();
		Open(a, folder);
		Open(b, folder);

		a.Global.Bindings.Set("Gameplay", "Jump", .());
		a.Global.MarkChanged();
		Test.Assert(a.Flush());

		// b changed a value only: its write keeps a's bindings, in the section the run holds.
		let held = b.Global.Bindings;
		b.Global.Values.SetInt("volume", 7);
		Test.Assert(b.Flush());
		Test.Assert(b.Global.Bindings === held);
		Test.Assert(held.Overrides.Count == 1);
		{
			let onDisk = scope SaveFile();
			ReadGlobal(onDisk, folder);
			Test.Assert(onDisk.Bindings.Overrides.Count == 1);
		}

		// A copy that changed its bindings writes its own.
		ClearAndDeleteItems!(b.Global.Bindings.Overrides);
		b.Global.MarkChanged();
		Test.Assert(b.Flush());
		let onDisk = scope SaveFile();
		ReadGlobal(onDisk, folder);
		Test.Assert(onDisk.Bindings.Overrides.IsEmpty);
	}

	[Test]
	public static void ACopyWithNothingChangedWritesNothing()
	{
		let folder = SharedFolder("unchanged", .. scope .());
		let a = scope RunSaves();
		Open(a, folder);
		Test.Assert(a.Flush());
		Test.Assert(!FileExists(PathJoin(folder, "global.save.xml", .. scope .())));
	}
}
