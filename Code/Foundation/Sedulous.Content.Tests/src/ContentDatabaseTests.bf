using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.VFS;
using Sedulous.Content;

namespace Sedulous.Content.Tests;

class ContentDatabaseTests
{
	private static void Fill(TestAsset asset)
	{
		asset.Width = 1920;
		asset.Height = 1080;
		asset.Scale = 1.5f;
		asset.Tint = .(0.25f, 0.5f, 0.75f);
	}

	private static void CheckFilled(TestAsset asset)
	{
		Test.Assert(asset.Width == 1920);
		Test.Assert(asset.Height == 1080);
		Test.Assert(asset.Scale == 1.5f);
		Test.Assert(asset.Tint == Float3(0.25f, 0.5f, 0.75f));
	}

	/// The same store through both backends. The database never names a format, so which
	/// one is on disk should change nothing above the mount.
	private static void RoundTrip(StringView scratch, bool useXml)
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture(scratch, useXml);

		Guid id = default;
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let group = database.RootGroup.CreateGroup("textures");
			let instance = group.CreateInstance("ground", "Sedulous.Content.Tests.TestAsset");
			id = instance.Id;

			let asset = scope TestAsset();
			Fill(asset);
			Test.Assert(instance.WriteObject(asset) case .Ok);
		}

		// A FRESH database over the same directory: everything has to come back from the
		// files alone.
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let instance = database.GetInstance(id);
			Test.Assert(instance != null, "found again by identity after a rescan");
			Test.Assert(instance.Name == "ground");
			Test.Assert(instance.TypeName == "Sedulous.Content.Tests.TestAsset");
			Test.Assert(instance.GetPath(.. scope String()) == "textures/ground");

			Test.Assert(database.GetInstanceByPath("textures/ground") == instance);
			Test.Assert(database.GetInstanceByPath("textures/missing") == null);

			let loaded = database.ReadObject(id);
			Test.Assert(loaded != null);
			defer delete loaded;
			CheckFilled((TestAsset)loaded);
		}
	}

	[Test]
	public static void BinaryRoundTrip() => RoundTrip("scratch_content_bin", false);

	[Test]
	public static void XmlRoundTrip() => RoundTrip("scratch_content_xml", true);

	/// Both formats have to produce the SAME object, or the choice of backend would be a
	/// choice about the data.
	[Test]
	public static void BothBackendsAgree()
	{
		TestSerializables.RegisterAll();

		let readBack = scope List<TestAsset>();
		defer { ClearAndDeleteItems!(readBack); }

		for (let useXml in bool[?](false, true))
		{
			let fixture = scope:: ContentFixture(useXml ? "scratch_agree_xml" : "scratch_agree_bin", useXml);
			let database = scope:: ContentDatabase(fixture.Mount, fixture.Factory, "asset");

			let instance = database.RootGroup.CreateInstance("a", "Sedulous.Content.Tests.TestAsset");
			let asset = scope:: TestAsset();
			Fill(asset);
			Test.Assert(instance.WriteObject(asset) case .Ok);

			let loaded = (TestAsset)instance.ReadObject();
			Test.Assert(loaded != null);
			readBack.Add(loaded);
		}

		Test.Assert(readBack.Count == 2);
		Test.Assert(readBack[0].Width == readBack[1].Width);
		Test.Assert(readBack[0].Scale == readBack[1].Scale);
		Test.Assert(readBack[0].Tint == readBack[1].Tint);
	}

	[Test]
	public static void DataStreamsRoundTrip()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_streams", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let instance = database.RootGroup.CreateInstance("mesh", "Sedulous.Content.Tests.TestAsset");
		let asset = scope TestAsset();
		Test.Assert(instance.WriteObject(asset) case .Ok);

		uint8[4] payload = .(1, 2, 3, 4);
		Test.Assert(instance.WriteData("vertices", .(&payload[0], 4)) case .Ok);

		let stream = instance.ReadData("vertices");
		Test.Assert(stream != null);
		defer delete stream;
		uint8[4] readBack = default;
		Test.Assert(stream.Read(.(&readBack[0], 4)) == 4);
		for (int i < 4)
			Test.Assert(readBack[i] == payload[i]);

		Test.Assert(instance.ReadData("absent") == null);
	}

	/// A stream exists under ONE suffix at a time, and rewriting it the other way moves
	/// it rather than leaving both to be found in whatever order.
	[Test]
	public static void AStreamNeverExistsUnderBothSuffixes()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_suffix", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let instance = database.RootGroup.CreateInstance("a", "Sedulous.Content.Tests.TestAsset");
		uint8[2] payload = .(7, 7);

		Test.Assert(instance.WriteData("s", .(&payload[0], 2), .Binary) case .Ok);
		Test.Assert(fixture.Mount.Exists("a.s.bin"));
		Test.Assert(!fixture.Mount.Exists("a.s.data"));

		// Rewritten as text: the binary sibling goes.
		Test.Assert(instance.WriteData("s", .(&payload[0], 2), .Text) case .Ok);
		Test.Assert(fixture.Mount.Exists("a.s.data"));
		Test.Assert(!fixture.Mount.Exists("a.s.bin"), "the other suffix was removed");

		// And it still reads, since a reader accepts either.
		let stream = instance.ReadData("s");
		Test.Assert(stream != null);
		delete stream;
	}

	/// Idempotent, because a re-cook that no longer produces a stream has to be able to
	/// clear a stale one without knowing whether it is there.
	[Test]
	public static void DeleteDataRemovesOneStreamIdempotently()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_deletedata", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let instance = database.RootGroup.CreateInstance("a", "Sedulous.Content.Tests.TestAsset");
		uint8[1] payload = .(1);
		Test.Assert(instance.WriteData("keep", .(&payload[0], 1)) case .Ok);
		Test.Assert(instance.WriteData("drop", .(&payload[0], 1)) case .Ok);

		Test.Assert(instance.DeleteData("drop") case .Ok);
		Test.Assert(instance.ReadData("drop") == null);
		let kept = instance.ReadData("keep");
		Test.Assert(kept != null, "the other stream is untouched");
		delete kept;

		Test.Assert(instance.DeleteData("drop") case .Ok, "an absent stream is not an error");
		Test.Assert(instance.DeleteData("never-existed") case .Ok);
	}

	/// The cook keeps what it learnt from an envelope and a stream while their size and last
	/// write hold, so an instance states them without reading either; a mount that cannot stat
	/// says nothing.
	[Test]
	public static void AnInstanceStatesItsEnvelopeAndAStreamsSidecarWithoutReadingThem()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_stat", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let instance = database.RootGroup.CreateInstance("thing", "Sedulous.Content.Tests.TestAsset");
		Test.Assert(instance.WriteObject(scope TestAsset()) case .Ok);
		uint8[3] bytes = .(7, 8, 9);
		Test.Assert(instance.WriteData("alpha", .(&bytes[0], 3)) case .Ok);
		Test.Assert(instance.WriteData("beta", .(&bytes[0], 2), .Text) case .Ok);

		Test.Assert(instance.StatEnvelope(var envelope));
		Test.Assert(fixture.Mount.Stat("thing.asset", var direct));
		Test.Assert(envelope.Size == direct.Size);
		Test.Assert(envelope.ModifiedTicks == direct.ModifiedTicks);

		Test.Assert(instance.StatData("alpha", var alpha));
		Test.Assert(alpha.Size == 3);
		Test.Assert(instance.StatData("beta", var beta), "a text sidecar, as ReadData finds it");
		Test.Assert(beta.Size == 2);
		Test.Assert(!instance.StatData("never-written", var none));

		// A mount that cannot stat says nothing.
		let counting = scope CountingMount(fixture.Mount);
		let unstated = scope ContentDatabase(counting, fixture.Factory, "asset");
		let same = unstated.GetInstance(instance.Id);
		Test.Assert(same != null);
		Test.Assert(!same.StatEnvelope(var unknown));
		Test.Assert(!same.StatData("alpha", var unknownStream));
	}

	[Test]
	public static void DeleteInstanceRemovesEverything()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_delete", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let instance = database.RootGroup.CreateInstance("doomed", "Sedulous.Content.Tests.TestAsset");
		let id = instance.Id;
		let asset = scope TestAsset();
		Test.Assert(instance.WriteObject(asset) case .Ok);
		uint8[1] payload = .(1);
		Test.Assert(instance.WriteData("s", .(&payload[0], 1)) case .Ok);

		Test.Assert(fixture.Mount.Exists("doomed.asset"));
		Test.Assert(fixture.Mount.Exists("doomed.s.bin"));

		Test.Assert(database.DeleteInstance(id) case .Ok);
		Test.Assert(!fixture.Mount.Exists("doomed.asset"), "the envelope is gone");
		Test.Assert(!fixture.Mount.Exists("doomed.s.bin"), "and so is the sidecar");
		Test.Assert(database.GetInstance(id) == null, "and the registration");
		Test.Assert(database.RootGroup.GetInstance("doomed") == null);

		Test.Assert(database.DeleteInstance(id) case .Err(.NotFound));
	}

	[Test]
	public static void RenameInstanceMovesItsFiles()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_rename", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let instance = database.RootGroup.CreateInstance("before", "Sedulous.Content.Tests.TestAsset");
		let id = instance.Id;
		let asset = scope TestAsset();
		Fill(asset);
		Test.Assert(instance.WriteObject(asset) case .Ok);
		uint8[2] payload = .(5, 6);
		Test.Assert(instance.WriteData("s", .(&payload[0], 2)) case .Ok);

		Test.Assert(database.RenameInstance(id, "after") case .Ok);

		Test.Assert(!fixture.Mount.Exists("before.asset"));
		Test.Assert(fixture.Mount.Exists("after.asset"));
		Test.Assert(!fixture.Mount.Exists("before.s.bin"));
		Test.Assert(fixture.Mount.Exists("after.s.bin"), "the sidecar moved too");

		// Identity is untouched, which is the point: a reference by guid still resolves.
		Test.Assert(database.GetInstance(id) == instance);
		Test.Assert(instance.Name == "after");

		let loaded = database.ReadObject(id);
		Test.Assert(loaded != null);
		defer delete loaded;
		CheckFilled((TestAsset)loaded);

		// A taken name is refused rather than clobbering.
		database.RootGroup.CreateInstance("taken", "Sedulous.Content.Tests.TestAsset");
		Test.Assert(database.RenameInstance(id, "taken") case .Err(.AlreadyExists));
		Test.Assert(instance.Name == "after", "and the node was left alone");
	}

	[Test]
	public static void RenameGroupMovesTheDirectory()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_renamegroup", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let group = database.RootGroup.CreateGroup("before");
		let instance = group.CreateInstance("a", "Sedulous.Content.Tests.TestAsset");
		let id = instance.Id;
		let asset = scope TestAsset();
		Test.Assert(instance.WriteObject(asset) case .Ok);
		Test.Assert(fixture.Mount.Exists("before/a.asset"));

		Test.Assert(database.RenameGroup(group, "after") case .Ok);
		Test.Assert(fixture.Mount.Exists("after/a.asset"));

		// Descendant paths are derived, so nothing beneath needed fixing.
		Test.Assert(instance.GetPath(.. scope String()) == "after/a");
		Test.Assert(database.GetInstance(id) == instance);

		Test.Assert(database.RenameGroup(database.RootGroup, "x") case .Err(.NotSupported));
	}

	[Test]
	public static void DeleteGroupRemovesTheSubtree()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_deletegroup", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let outer = database.RootGroup.CreateGroup("outer");
		let inner = outer.CreateGroup("inner");
		let a = outer.CreateInstance("a", "Sedulous.Content.Tests.TestAsset");
		let b = inner.CreateInstance("b", "Sedulous.Content.Tests.TestAsset");
		let idA = a.Id;
		let idB = b.Id;
		let asset = scope TestAsset();
		Test.Assert(a.WriteObject(asset) case .Ok);
		Test.Assert(b.WriteObject(asset) case .Ok);

		Test.Assert(database.DeleteGroup(outer) case .Ok);

		Test.Assert(!fixture.Mount.Exists("outer/a.asset"));
		Test.Assert(!fixture.Mount.Exists("outer/inner/b.asset"));
		Test.Assert(!fixture.Mount.Exists("outer"), "the directories went too, so a rescan finds no ghost");
		Test.Assert(database.GetInstance(idA) == null);
		Test.Assert(database.GetInstance(idB) == null);
		Test.Assert(database.RootGroup.GetGroup("outer") == null);
	}

	[Test]
	public static void CloneInstanceDeepCopies()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_clone", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let source = database.RootGroup.CreateInstance("original", "Sedulous.Content.Tests.TestAsset");
		let asset = scope TestAsset();
		Fill(asset);
		Test.Assert(source.WriteObject(asset) case .Ok);
		uint8[3] payload = .(9, 8, 7);
		Test.Assert(source.WriteData("s", .(&payload[0], 3)) case .Ok);

		let copy = database.CloneInstance(source.Id, "duplicate");
		Test.Assert(copy != null);
		Test.Assert(copy.Id != source.Id, "a fresh identity, or the two would be the same asset");
		Test.Assert(copy.Name == "duplicate");

		let loaded = copy.ReadObject();
		Test.Assert(loaded != null);
		defer delete loaded;
		CheckFilled((TestAsset)loaded);

		let stream = copy.ReadData("s");
		Test.Assert(stream != null, "the sidecar came with it");
		defer delete stream;
		uint8[3] readBack = default;
		Test.Assert(stream.Read(.(&readBack[0], 3)) == 3);
		Test.Assert(readBack[0] == 9);

		Test.Assert(database.CloneInstance(source.Id, "duplicate") == null, "the name is taken");
	}

	/// Identity has to survive the process, or a reference stored in one session would
	/// resolve to something else in the next.
	[Test]
	public static void IdentitiesAreStableAndUnique()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_ids", false);

		let ids = scope List<Guid>();
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let asset = scope TestAsset();
			for (int i < 5)
			{
				let instance = database.RootGroup.CreateInstance(scope $"a{i}", "Sedulous.Content.Tests.TestAsset");
				Test.Assert(instance.WriteObject(asset) case .Ok);
				ids.Add(instance.Id);
			}
		}

		// Distinct within the session.
		for (int i < ids.Count)
		{
			for (int j = i + 1; j < ids.Count; j++)
				Test.Assert(ids[i] != ids[j]);
		}

		// And the same after a rescan.
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		for (let id in ids)
			Test.Assert(database.GetInstance(id) != null, "the identity survived the session");
	}

	/// A taken name returns the EXISTING instance, which is what makes a reimport
	/// idempotent, and is exactly why a creator of new assets must ask for a free name.
	[Test]
	public static void CreateIsIdempotentAndUniqueNamesAreAvailable()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_unique", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let root = database.RootGroup;

		let first = root.CreateInstance("thing", "Sedulous.Content.Tests.TestAsset");
		let again = root.CreateInstance("thing", "Sedulous.Content.Tests.TestAsset");
		Test.Assert(first == again, "the same instance, not a second one");

		Test.Assert(root.UniqueInstanceName("thing", .. scope String()) == "thing.2");
		root.CreateInstance("thing.2", "Sedulous.Content.Tests.TestAsset");
		Test.Assert(root.UniqueInstanceName("thing", .. scope String()) == "thing.3");
		Test.Assert(root.UniqueInstanceName("fresh", .. scope String()) == "fresh");

		root.CreateGroup("folder");
		Test.Assert(root.UniqueGroupName("folder", .. scope String()) == "folder.2");
		Test.Assert(root.CreateGroup("folder") == root.GetGroup("folder"), "groups are idempotent too");
	}

	/// The scan hands entries back in whatever order the filesystem chose, and imports
	/// append, so without an invariant every session showed a different order.
	[Test]
	public static void ChildrenStayNameSorted()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_sorted", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let root = database.RootGroup;

		let asset = scope TestAsset();
		for (let name in StringView[?]("delta", "Alpha", "charlie", "Bravo"))
		{
			let instance = root.CreateInstance(name, "Sedulous.Content.Tests.TestAsset");
			Test.Assert(instance.WriteObject(asset) case .Ok);
		}

		let order = scope String();
		for (let instance in root.Instances)
		{
			order.Append(instance.Name);
			order.Append(' ');
		}
		Test.Assert(order == "Alpha Bravo charlie delta ", scope $"got '{order}'");

		// A rename re-establishes it rather than leaving the node where it was.
		Test.Assert(database.RenameInstance(root.GetInstance("Alpha").Id, "zulu") case .Ok);
		order.Clear();
		for (let instance in root.Instances)
		{
			order.Append(instance.Name);
			order.Append(' ');
		}
		Test.Assert(order == "Bravo charlie delta zulu ", scope $"got '{order}'");
	}

	/// A group is a directory and an instance is a file, so the layout on disk is
	/// browsable with any file manager rather than being an opaque store.
	[Test]
	public static void TheLayoutIsOrdinaryFilesAndDirectories()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_layout", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let group = database.RootGroup.CreateGroup("materials").CreateGroup("metal");
		let instance = group.CreateInstance("steel", "Sedulous.Content.Tests.TestAsset");
		let asset = scope TestAsset();
		Test.Assert(instance.WriteObject(asset) case .Ok);

		Test.Assert(fixture.Mount.Exists("materials/metal/steel.asset"));
		Test.Assert(instance.GetPath(.. scope String()) == "materials/metal/steel");
		Test.Assert(group.GetPath(.. scope String()) == "materials/metal");
		Test.Assert(database.RootGroup.GetPath(.. scope String()) == "", "the root is the mount itself");
	}

	[Test]
	public static void TheScanReportsWhatItCost()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_scan", false);
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let asset = scope TestAsset();
			for (int i < 3)
			{
				let instance = database.RootGroup.CreateInstance(scope $"a{i}", "Sedulous.Content.Tests.TestAsset");
				Test.Assert(instance.WriteObject(asset) case .Ok);
			}
		}

		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let stats = database.LastScanStats;
		Test.Assert(stats.Envelopes == 3, scope $"opened {stats.Envelopes} envelopes");
		Test.Assert(stats.BytesOpened > 0, "and it says how much it had to read to do it");
	}

	/// A type this build does not have reads as null rather than failing the database: the
	/// instance is still listed, so a browser can show it and a tool can move it.
	[Test]
	public static void AnUnknownTypeStillScans()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_unknown", false);

		Guid id = default;
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let instance = database.RootGroup.CreateInstance("mystery", "Some.Other.Build.OnlyType");
			id = instance.Id;
			let asset = scope TestAsset();
			Test.Assert(instance.WriteObject(asset) case .Ok);
		}

		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let instance = database.GetInstance(id);
		Test.Assert(instance != null, "it is still in the tree");
		Test.Assert(instance.TypeName == "Some.Other.Build.OnlyType");
		Test.Assert(instance.ReadObject() == null, "but it cannot be constructed here");
	}

	/// A payload its version chain refuses is not read as this build's layout: in binary
	/// that walks the stored bytes as the wrong fields, garbage counts included.
	[Test]
	public static void ARefusedPayloadIsLeftUnread()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_refused", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let typeName = "Sedulous.Content.Tests.CountedRecord";
		let instance = database.RootGroup.CreateInstance("old", typeName);
		let record = scope CountedRecord();
		record.Value = 5;
		Test.Assert(instance.WriteObject(record) case .Ok);

		CountedRecord.Reads = 0;
		let same = instance.ReadObject();
		Test.Assert(same != null, "an untouched envelope reads");
		delete same;
		Test.Assert(CountedRecord.Reads == 1);

		// Point the envelope's version chain at another type: the binary envelope is the guid,
		// the type name (length then bytes), the chain's count, then its first type id.
		let bytes = scope List<uint8>();
		{
			let stream = instance.OpenEnvelope();
			defer delete stream;
			bytes.Count = (int)stream.Size();
			Test.Assert(stream.Read(.(bytes.Ptr, bytes.Count)) == bytes.Count);
		}
		let at = 16 + 4 + typeName.Length + 4;
		Test.Assert(*(uint64*)&bytes[at] == TypeIdOf(typeName), "the chain is where the layout says");
		*(uint64*)&bytes[at] = TypeIdOf("Some.Other.Type");
		Test.Assert(fixture.Mount.Save(instance.EnvelopePath(.. scope String()), bytes) case .Ok);

		CountedRecord.Reads = 0;
		Test.Assert(instance.ReadObject() == null);
		Test.Assert(CountedRecord.Reads == 0, "the refused payload was read");
	}

	/// A binary envelope reads field by field; straight off a mount's stream each field
	/// would be a read of its own.
	[Test]
	public static void AnObjectReadsFromItsFileInAFewLargeReads()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_buffered", false);
		Guid id = default;
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let instance = database.RootGroup.CreateInstance("words", "Sedulous.Content.Tests.WordsRecord");
			id = instance.Id;
			let record = scope WordsRecord();
			for (int i < 500)
				record.Words.Add(new $"word{i}");
			Test.Assert(instance.WriteObject(record) case .Ok);
		}

		let counting = scope CountingMount(fixture.Mount);
		let database = scope ContentDatabase(counting, fixture.Factory, "asset");
		let instance = database.GetInstance(id);
		Test.Assert(instance != null);
		counting.Reads = 0;
		let read = instance.ReadObject() as WordsRecord;
		defer delete read;
		Test.Assert(read != null);
		Test.Assert(read.Words.Count == 500);
		Test.Assert(read.Words[499] == "word499");
		Test.Assert(counting.Reads < 8, "one read per count, length and string: over a thousand");
	}

	/// A view of the tree builds again when the revision moves, so it has to move with
	/// every change to the shape, and not with an instance's content being written.
	[Test]
	public static void TheRevisionMovesWithTheShapeAndNotWithContent()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_revision", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		var seen = database.Revision;
		bool Moved()
		{
			let changed = database.Revision != seen;
			seen = database.Revision;
			return changed;
		}

		let materials = database.RootGroup.CreateGroup("materials");
		Test.Assert(Moved(), "a group added");
		let steel = materials.CreateInstance("steel", "Sedulous.Content.Tests.TestAsset");
		Test.Assert(steel != null);
		Test.Assert(Moved(), "an instance added");
		let asset = scope TestAsset();
		Test.Assert(steel.WriteObject(asset) case .Ok);
		Test.Assert(!Moved(), "its content: not the shape");
		Test.Assert(database.RenameInstance(steel.Id, "bronze") case .Ok);
		Test.Assert(Moved(), "an instance renamed");
		Test.Assert(database.RenameGroup(materials, "metals") case .Ok);
		Test.Assert(Moved(), "a group renamed");
		Test.Assert(database.DeleteInstance(steel.Id) case .Ok);
		Test.Assert(Moved(), "an instance removed");
		Test.Assert(database.DeleteGroup(materials) case .Ok);
		Test.Assert(Moved(), "a group removed");
	}

	[Test]
	public static void MoveInstanceMovesItsFilesToAnotherGroup()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_move", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");

		let materials = database.RootGroup.CreateGroup("materials");
		let metals = database.RootGroup.CreateGroup("metals"); // no folder yet: the move makes it
		let steel = materials.CreateInstance("steel", "Sedulous.Content.Tests.TestAsset");
		Test.Assert(steel != null);
		let id = steel.Id;
		let asset = scope TestAsset();
		Fill(asset);
		Test.Assert(steel.WriteObject(asset) case .Ok);
		uint8[2] extra = .(1, 2);
		Test.Assert(steel.WriteData("extra", .(&extra[0], 2)) case .Ok);

		let before = database.Revision;
		Test.Assert(database.MoveInstance(id, metals) case .Ok);
		Test.Assert(database.Revision != before);
		Test.Assert(steel.OwningGroup == metals);
		Test.Assert(materials.GetInstance("steel") == null);
		Test.Assert(metals.GetInstance("steel") == steel);
		Test.Assert(database.GetInstance(id) == steel, "its identity kept");
		Test.Assert(steel.GetPath(.. scope String()) == "metals/steel");
		Test.Assert(!fixture.Mount.Exists("materials/steel.asset"));
		Test.Assert(fixture.Mount.Exists("metals/steel.asset"));
		Test.Assert(!fixture.Mount.Exists("materials/steel.extra.bin"));
		Test.Assert(fixture.Mount.Exists("metals/steel.extra.bin"), "the sidecar moved too");
		{
			let loaded = steel.ReadObject();
			Test.Assert(loaded != null);
			defer delete loaded;
			CheckFilled((TestAsset)loaded);
		}

		// Already there, and a name taken there: refused, nothing moved.
		Test.Assert(database.MoveInstance(id, metals) case .Err(.InvalidArgument));
		let other = materials.CreateInstance("steel", "Sedulous.Content.Tests.TestAsset");
		Test.Assert(other != null);
		Test.Assert(database.MoveInstance(other.Id, metals) case .Err(.AlreadyExists));
		Test.Assert(other.OwningGroup == materials);
	}

	/// The text of an envelope as it stands on the mount.
	private static void EnvelopeText(ContentFixture fixture, StringView path, String outText)
	{
		let stream = fixture.Mount.Open(path, .Read);
		Test.Assert(stream != null);
		defer delete stream;
		let bytes = scope List<uint8>();
		bytes.Count = (int)stream.Size();
		Test.Assert(stream.Read(.(bytes.Ptr, bytes.Count)) == bytes.Count);
		outText.Append(StringView((char8*)bytes.Ptr, bytes.Count));
	}

	/// A record knows the file its object was made from: a self-describing envelope's header
	/// carries it, so the scan learns it with the type and asking reads no payload; an envelope
	/// written before the header carried it is read once on asking; a binary envelope keeps its
	/// layout and reads on asking.
	[Test]
	public static void OneInstanceReadByEightThreadsAtOnceAsACooksBuildersDo()
	{
		// Each read rewrote the instance's cached source name: two at once wrote one String
		// together. A read that finds it known writes nothing.
		TestSerializables.RegisterAll();
		let typeName = "Sedulous.Content.Tests.SourcedRecord";
		let fixture = scope ContentFixture("scratch_content_parallel", true);
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let record = scope SourcedRecord();
			record.File.Set("Art/shared.png");
			let art = database.RootGroup.CreateInstance("skeleton", typeName);
			Test.Assert(art.WriteObject(record) case .Ok);
		}
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let art = database.GetInstanceByPath("skeleton");
		Test.Assert(art != null);
		int32 failed = 0;
		let threads = scope List<System.Threading.Thread>();
		defer { ClearAndDeleteItems!(threads); }
		for (int t < 8)
		{
			let thread = new System.Threading.Thread(new [&failed, =art] () =>
				{
					for (int i < 200)
					{
						let read = art.ReadObject();
						if (read == null)
							System.Threading.Interlocked.Increment(ref failed);
						delete read;
					}
				});
			thread.Start(false);
			threads.Add(thread);
		}
		for (let thread in threads)
			thread.Join();
		Test.Assert(failed == 0);
		Test.Assert(art.SourceName == "Art/shared.png");
	}

	[Test]
	public static void ARecordsSourceFileComesFromItsHeaderWithoutReadingThePayload()
	{
		TestSerializables.RegisterAll();
		let typeName = "Sedulous.Content.Tests.SourcedRecord";
		let record = scope SourcedRecord();
		record.File.Set("Art/stone.png");

		// XML: written, then a fresh database's scan.
		{
			let fixture = scope ContentFixture("scratch_content_source_xml", true);
			{
				let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
				let art = database.RootGroup.CreateGroup("records").CreateInstance("art", typeName);
				Test.Assert(art.WriteObject(record) case .Ok);
				SourcedRecord.Reads = 0;
				Test.Assert(art.SourceName == "Art/stone.png", "the write keeps it");
				Test.Assert(SourcedRecord.Reads == 0);
			}
			let path = "records/art.asset";
			let text = EnvelopeText(fixture, path, .. scope String());
			let header = "<string name=\"source\">Art/stone.png</string>";
			Test.Assert(text.Contains(header), text);
			{
				SourcedRecord.Reads = 0;
				let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
				let art = database.GetInstanceByPath("records/art");
				Test.Assert(art != null);
				Test.Assert(art.SourceName == "Art/stone.png");
				Test.Assert(SourcedRecord.Reads == 0, "the scan knew it");
				let read = art.ReadObject() as SourcedRecord;
				Test.Assert(read != null, "the header's field does not upset the payload");
				defer delete read;
				Test.Assert(read.File == "Art/stone.png");
				Test.Assert(SourcedRecord.Reads == 1);
			}

			// An envelope from before the header named its source: read once on asking, then kept.
			let old = scope String(text);
			old.Replace(header, "");
			Test.Assert(old != text);
			Test.Assert(fixture.Mount.Save(path, .((uint8*)old.Ptr, old.Length)) case .Ok);
			{
				SourcedRecord.Reads = 0;
				let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
				let art = database.GetInstanceByPath("records/art");
				Test.Assert(art != null);
				Test.Assert(art.SourceName == "Art/stone.png");
				Test.Assert(SourcedRecord.Reads == 1);
				Test.Assert(art.SourceName == "Art/stone.png");
				Test.Assert(SourcedRecord.Reads == 1, "kept");
			}
		}

		// Binary: no header field (its layout is positional); asking reads the payload once.
		{
			let fixture = scope ContentFixture("scratch_content_source_bin", false);
			{
				let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
				let art = database.RootGroup.CreateGroup("records").CreateInstance("art", typeName);
				Test.Assert(art.WriteObject(record) case .Ok);
			}
			SourcedRecord.Reads = 0;
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let art = database.GetInstanceByPath("records/art");
			Test.Assert(art != null);
			Test.Assert(art.SourceName == "Art/stone.png");
			Test.Assert(SourcedRecord.Reads == 1);
			Test.Assert(art.SourceName == "Art/stone.png");
			Test.Assert(SourcedRecord.Reads == 1, "kept");
		}
	}

	/// A database brings its index in line with files changed on disk after its scan, as a
	/// watcher reports them. A second database over the same folder stands for the outside writer
	/// (a git pull, another tool).
	[Test]
	public static void ARefreshTakesInWhatChangedOnDisk()
	{
		TestSerializables.RegisterAll();
		let typeName = "Sedulous.Content.Tests.SourcedRecord";
		let fixture = scope ContentFixture("scratch_content_refresh", true);
		let record = scope SourcedRecord();
		record.File.Set("Art/stone.png");

		let outside = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let first = outside.RootGroup.CreateGroup("records").CreateInstance("art", typeName);
		Test.Assert(first.WriteObject(record) case .Ok);
		let artId = first.Id;

		let editor = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let art = editor.GetInstance(artId);
		Test.Assert(art != null, "the scan found it");
		let changes = scope ContentChanges();

		// Added, under a folder the index has never seen.
		let added = outside.RootGroup.CreateGroup("more").CreateGroup("deep").CreateInstance("rock", typeName);
		Test.Assert(added.WriteObject(record) case .Ok);
		Test.Assert(editor.GetInstance(added.Id) == null, "not seen before a refresh");
		editor.Refresh(scope StringView[]("more/deep/rock.asset"), changes);
		Test.Assert((changes.Added.Count == 1) && (changes.Added[0] == added.Id));
		let rock = editor.GetInstanceByPath("more/deep/rock");
		Test.Assert((rock != null) && (rock.Id == added.Id) && (rock.TypeName == typeName));
		Test.Assert(rock.SourceName == "Art/stone.png", "its header's source");

		// Changed: the same record, kept, its source refreshed.
		changes.Clear();
		record.File.Set("Art/marble.png");
		Test.Assert(first.WriteObject(record) case .Ok);
		editor.Refresh(scope StringView[]("records/art.asset"), changes);
		Test.Assert((changes.Changed.Count == 1) && (changes.Changed[0] == artId) && changes.Added.IsEmpty);
		Test.Assert(editor.GetInstance(artId) == art, "the record held stays the live one");
		Test.Assert(art.SourceName == "Art/marble.png");

		// A data stream changed: its record reported, the index unchanged.
		changes.Clear();
		let words = "hello";
		Test.Assert(first.WriteData("scene", .((uint8*)words.Ptr, words.Length), .Text) case .Ok);
		editor.Refresh(scope StringView[]("records/art.scene.data"), changes);
		Test.Assert((changes.Changed.Count == 1) && (changes.Changed[0] == artId));

		// Cut off inside its header (being written, or broken): unreadable, the old record kept,
		// the path reported for a later try. (One cut after the header reads as changed: the
		// index reads headers alone, and a payload still being written is the watcher's to wait
		// out before anything reads it.)
		changes.Clear();
		let whole = EnvelopeText(fixture, "records/art.asset", .. scope String());
		let typeAt = whole.IndexOf("typeName");
		Test.Assert(typeAt > 0, whole);
		let half = StringView(whole, 0, typeAt);
		Test.Assert(fixture.Mount.Save("records/art.asset", .((uint8*)half.Ptr, half.Length)) case .Ok);
		editor.Refresh(scope StringView[]("records/art.asset"), changes);
		Test.Assert((changes.Unreadable.Count == 1) && (changes.Unreadable[0] == "records/art.asset"));
		Test.Assert(changes.Changed.IsEmpty && changes.Removed.IsEmpty);
		Test.Assert(editor.GetInstance(artId) == art, "kept as it was");
		// Written whole again: read.
		changes.Clear();
		Test.Assert(fixture.Mount.Save("records/art.asset", .((uint8*)whole.Ptr, whole.Length)) case .Ok);
		editor.Refresh(scope StringView[]("records/art.asset"), changes);
		Test.Assert(changes.Unreadable.IsEmpty && (changes.Changed.Count == 1));

		// Another identity under the same path: the old record goes, a new one comes.
		changes.Clear();
		let otherId = Guid.Create();
		let swapped = scope String(whole);
		swapped.Replace(artId.ToString(.. scope String()), otherId.ToString(.. scope String()));
		Test.Assert(swapped != whole, "the guid is in the envelope's text");
		Test.Assert(fixture.Mount.Save("records/art.asset", .((uint8*)swapped.Ptr, swapped.Length)) case .Ok);
		editor.Refresh(scope StringView[]("records/art.asset"), changes);
		Test.Assert((changes.Removed.Count == 1) && (changes.Removed[0] == artId));
		Test.Assert((changes.Added.Count == 1) && (changes.Added[0] == otherId));
		Test.Assert(editor.GetInstance(artId) == null);
		Test.Assert(editor.GetInstanceByPath("records/art").Id == otherId);

		// Removed: out of the index, nothing else touched.
		changes.Clear();
		let rockId = added.Id; // the delete frees the outside's record
		Test.Assert(outside.DeleteInstance(rockId) case .Ok);
		editor.Refresh(scope StringView[]("more/deep/rock.asset"), changes);
		Test.Assert((changes.Removed.Count == 1) && (changes.Removed[0] == rockId));
		Test.Assert(editor.GetInstance(rockId) == null);
		Test.Assert(editor.GetInstanceByPath("more/deep/rock") == null);

		// A path naming nothing it knows changes nothing.
		changes.Clear();
		editor.Refresh(scope StringView[]("nowhere/ghost.asset", "nowhere/ghost.scene.data", "notes.txt"), changes);
		Test.Assert(changes.IsEmpty);
	}

	/// "Rock" and its duplicate "Rock.2" in one group, each with a "geometry" stream holding its
	/// own byte: the layout the engine's own naming makes (a second "Rock" is "Rock.2").
	private static void MakeRockPair(Group models, out Instance rock, out Instance rock2)
	{
		rock = models.CreateInstance("Rock", "Sedulous.Content.Tests.TestAsset");
		let second = models.UniqueInstanceName("Rock", .. scope String());
		Test.Assert(second == "Rock.2");
		rock2 = models.CreateInstance(second, "Sedulous.Content.Tests.TestAsset");
		let asset = scope TestAsset();
		Test.Assert(rock.WriteObject(asset) case .Ok);
		Test.Assert(rock2.WriteObject(asset) case .Ok);
		uint8[1] one = .(1);
		uint8[1] two = .(2);
		Test.Assert(rock.WriteData("geometry", .(&one[0], 1)) case .Ok);
		Test.Assert(rock2.WriteData("geometry", .(&two[0], 1)) case .Ok);
	}

	/// The single byte an instance's "geometry" stream holds, or -1 when it has none.
	private static int GeometryByte(Instance instance)
	{
		let data = instance.ReadData("geometry");
		if (data == null)
			return -1;
		defer delete data;
		uint8[1] value = default;
		if (data.Read(.(&value[0], 1)) != 1)
			return -1;
		return value[0];
	}

	[Test]
	public static void DeletingRockLeavesRock2sFiles()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_sidecar_delete", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		MakeRockPair(database.RootGroup.CreateGroup("models"), let rock, let rock2);

		Test.Assert(database.DeleteInstance(rock.Id) case .Ok);
		Test.Assert(!fixture.Mount.Exists("models/Rock.geometry.bin"));
		Test.Assert(fixture.Mount.Exists("models/Rock.2.geometry.bin"), "Rock.2's stream is its own");
		Test.Assert(fixture.Mount.Exists("models/Rock.2.asset"), "and so is its envelope");
		Test.Assert(GeometryByte(rock2) == 2);
	}

	[Test]
	public static void RenamingRockLeavesRock2sFiles()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_sidecar_rename", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		MakeRockPair(database.RootGroup.CreateGroup("models"), let rock, let rock2);

		Test.Assert(database.RenameInstance(rock.Id, "Stone") case .Ok);
		Test.Assert(fixture.Mount.Exists("models/Stone.geometry.bin"));
		Test.Assert(!fixture.Mount.Exists("models/Stone.2.geometry.bin"));
		Test.Assert(!fixture.Mount.Exists("models/Stone.2.asset"));
		Test.Assert(GeometryByte(rock) == 1);
		Test.Assert(GeometryByte(rock2) == 2);
	}

	[Test]
	public static void MovingRockLeavesRock2sFiles()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_sidecar_move", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		MakeRockPair(database.RootGroup.CreateGroup("models"), let rock, let rock2);
		let props = database.RootGroup.CreateGroup("props");

		Test.Assert(database.MoveInstance(rock.Id, props) case .Ok);
		Test.Assert(fixture.Mount.Exists("props/Rock.geometry.bin"));
		Test.Assert(!fixture.Mount.Exists("props/Rock.2.geometry.bin"));
		Test.Assert(!fixture.Mount.Exists("props/Rock.2.asset"));
		Test.Assert(GeometryByte(rock2) == 2);
	}

	[Test]
	public static void CloningRockCopiesOnlyItsOwnStreams()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_sidecar_clone", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		MakeRockPair(database.RootGroup.CreateGroup("models"), let rock, ?);

		let copy = database.CloneInstance(rock.Id, "Boulder");
		Test.Assert(copy != null);
		Test.Assert(GeometryByte(copy) == 1);
		// Only the clone's own stream: no "2.geometry" stream taken from Rock.2.
		Test.Assert(!fixture.Mount.Exists("models/Boulder.2.geometry.bin"));
		Test.Assert(!fixture.Mount.Exists("models/Boulder.2.asset"));
	}

	/// A stream name with a dot or a separator names a file another instance could own.
	[Test]
	public static void AStreamNameWithADotOrASeparatorIsRefused()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_stream_name", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let rock = database.RootGroup.CreateInstance("Rock", "Sedulous.Content.Tests.TestAsset");
		uint8[1] one = .(1);
		for (let bad in StringView[?]("2.geometry", "", "a/b", "a\\b"))
		{
			Test.Assert(rock.WriteData(bad, .(&one[0], 1)) case .Err(.InvalidArgument));
			Test.Assert(rock.DeleteData(bad) case .Err(.InvalidArgument));
			Test.Assert(rock.ReadData(bad) == null);
		}
		Test.Assert(!fixture.Mount.Exists("Rock.2.geometry.bin"));
	}

	[Test]
	public static void AFilesOwnerIsItsEnvelopesOrItsSidecarsExactInstance()
	{
		Test.Assert(Sidecars.OwnerPathOf("models/Rock.rasset", "rasset") == "models/Rock");
		Test.Assert(Sidecars.OwnerPathOf("models/Rock.2.rasset", "rasset") == "models/Rock.2");
		Test.Assert(Sidecars.OwnerPathOf("models/Rock.geometry.bin", "rasset") == "models/Rock");
		Test.Assert(Sidecars.OwnerPathOf("models/Rock.2.geometry.bin", "rasset") == "models/Rock.2");
		Test.Assert(Sidecars.OwnerPathOf("models/Rock.2.scene.data", "rasset") == "models/Rock.2");
		Test.Assert(Sidecars.OwnerPathOf("Rock.geometry.bin", "rasset") == "Rock");
		// Neither an envelope nor a sidecar, or no owner name before the stream.
		Test.Assert(Sidecars.OwnerPathOf("models/Rock.txt", "rasset").IsEmpty);
		Test.Assert(Sidecars.OwnerPathOf("models/geometry.bin", "rasset").IsEmpty);
		Test.Assert(Sidecars.OwnerPathOf("models/.geometry.bin", "rasset").IsEmpty);
		Test.Assert(Sidecars.OwnerPathOf("models/.rasset", "rasset").IsEmpty);

		Test.Assert(Sidecars.MatchSidecar("Rock", "Rock.geometry.bin", var stream, var encoding));
		Test.Assert(stream == "geometry");
		Test.Assert(encoding == .Binary);
		Test.Assert(Sidecars.MatchSidecar("Rock.2", "Rock.2.scene.data", out stream, out encoding));
		Test.Assert(encoding == .Text);
		Test.Assert(!Sidecars.MatchSidecar("Rock", "Rock.2.geometry.bin", out stream, out encoding));
		Test.Assert(!Sidecars.MatchSidecar("Rock", "Rock.asset", out stream, out encoding));
		Test.Assert(!Sidecars.MatchSidecar("Rock", "RockBig.geometry.bin", out stream, out encoding));
	}

	/// A copied envelope (a file duplicated outside the editor) kept its guid; the scan kept the
	/// first and said nothing, so references silently reached one of the two.
	[Test]
	public static void TwoEnvelopesWithOneGuidAreReportedBothNamed()
	{
		TestSerializables.RegisterAll();
		let root = "scratch_content_duplicate";
		let fixture = scope ContentFixture(root, false);
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let instance = database.RootGroup.CreateInstance("original", "Sedulous.Content.Tests.TestAsset");
			Test.Assert(instance.WriteObject(scope TestAsset()) case .Ok);
			Test.Assert(database.DuplicateIds.IsEmpty);
		}
		let bytes = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(root, "original.asset", .. scope String()), bytes) case .Ok);
		Test.Assert(fixture.Mount.Save("copy.asset", bytes) case .Ok);

		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		Test.Assert(database.DuplicateIds.Length == 1, scope $"{database.DuplicateIds.Length} duplicates");
		let duplicate = database.DuplicateIds[0];
		let both = ((duplicate.Answering == "original") && (duplicate.Other == "copy"))
			|| ((duplicate.Answering == "copy") && (duplicate.Other == "original"));
		Test.Assert(both, scope $"answering '{duplicate.Answering}', other '{duplicate.Other}'");
	}

	/// A project's own record and a plugin's with one guid: the project's answers whichever the
	/// scan reads first, as the scan option says.
	[Test]
	public static void AScansKeepsIdentityDecidesWhichOfTwoRecordsWithOneGuidAnswers()
	{
		TestSerializables.RegisterAll();
		let root = "scratch_content_keeps_identity";
		let fixture = scope ContentFixture(root, false);
		Guid id;
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let plugins = database.RootGroup.CreateGroup("Plugins");
			let theirs = plugins.CreateInstance("shade", "Sedulous.Content.Tests.TestAsset");
			Test.Assert(theirs.WriteObject(scope TestAsset()) case .Ok);
			id = theirs.Id;
		}
		let bytes = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(root, "Plugins/shade.asset", .. scope String()), bytes) case .Ok);
		// The same envelope, under a group the scan reads after Plugins and one it reads before.
		for (let group in StringView[?]("Zinc", "Alder"))
		{
			let copy = scope $"{group}/shade.asset";
			Test.Assert(fixture.Mount.Save(copy, bytes) case .Ok);
			var options = ContentScanOptions();
			options.KeepsIdentity = scope (held, claiming) => !held.StartsWith("Plugins/") && claiming.StartsWith("Plugins/");
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset", options);
			let answering = database.GetInstance(id);
			Test.Assert(answering != null);
			let expected = scope $"{group}/shade";
			Test.Assert(answering.GetPath(.. scope .()) == expected);
			Test.Assert(database.DuplicateIds.Length == 1);
			Test.Assert(database.DuplicateIds[0].Answering == expected, database.DuplicateIds[0].Answering);
			Test.Assert(database.DuplicateIds[0].Other == "Plugins/shade", database.DuplicateIds[0].Other);
			Test.Assert(fixture.Mount.Delete(copy) case .Ok);
		}
	}

	/// A plugin's content linked read-only (an official plugin's in a distribution): its records
	/// read, and every change to them is refused with the mount's ReadOnly, nothing on disk
	/// touched.
	[Test]
	public static void ARecordUnderAReadOnlyLinkReadsAndAWriteRenameMoveOrDeleteIsRefused()
	{
		TestSerializables.RegisterAll();
		let root = "scratch_content_readonly_link";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		SerializerFactory factory = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let torch = PathJoin(root, "Torch", .. scope .());
		Guid id;
		{
			let package = scope NativeFileSystem(torch);
			let database = scope ContentDatabase(package, factory, "asset");
			let record = database.RootGroup.CreateInstance("flame", "Sedulous.Content.Tests.TestAsset");
			Test.Assert(record.WriteObject(scope TestAsset()) case .Ok);
			id = record.Id;
		}
		Test.Assert(CreateDirectory(PathJoin(root, "Content/Mine", .. scope .())));
		let mount = scope NativeFileSystem(PathJoin(root, "Content", .. scope .()));
		mount.Link("Plugins/torch", torch, true);
		let database = scope ContentDatabase(mount, factory, "asset");
		let record = database.GetInstance(id);
		Test.Assert(record != null);
		let read = record.ReadObject();
		Test.Assert(read != null);
		delete read;

		Test.Assert(record.WriteObject(scope TestAsset()) case .Err(.ReadOnly));
		Test.Assert(database.RenameInstance(id, "ember") case .Err(.ReadOnly));
		let mine = database.RootGroup.GetGroup("Mine");
		Test.Assert(mine != null);
		Test.Assert(database.MoveInstance(id, mine) case .Err(.ReadOnly));
		Test.Assert(database.DeleteInstance(id) case .Err(.ReadOnly));
		Test.Assert(database.GetInstance(id) != null);
		Test.Assert(FileExists(PathJoin(torch, "flame.asset", .. scope .())));

		// What the editor asks of a group: the link's is linked, fixed and read-only; the one above
		// it is fixed only; the project's own is none of them.
		let torchGroup = record.OwningGroup;
		let above = torchGroup.Parent;
		Test.Assert(torchGroup.Database === database);
		Test.Assert(database.IsLinked(torchGroup) && database.IsFixed(torchGroup) && database.IsReadOnly(torchGroup));
		Test.Assert(!database.IsLinked(above) && database.IsFixed(above) && !database.IsReadOnly(above));
		Test.Assert(!database.IsLinked(mine) && !database.IsFixed(mine) && !database.IsReadOnly(mine));

		// The link's group, and the one above it, keep their place.
		let plugins = database.RootGroup.GetGroup("Plugins");
		Test.Assert(plugins != null);
		Test.Assert(database.RenameGroup(plugins, "Extras") case .Err(.NotSupported));
		Test.Assert(database.DeleteGroup(plugins.GetGroup("torch")) case .Err(.NotSupported));
	}

	/// "Rock" and "rock" were two assets in one group, one file on Windows and macOS: whichever wrote
	/// last replaced the other.
	[Test]
	public static void ANameIsClaimedIgnoringCaseAsACaseInsensitiveFileSystemSeesIt()
	{
		TestSerializables.RegisterAll();
		let fixture = scope ContentFixture("scratch_content_case", false);
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
		let type = "Sedulous.Content.Tests.TestAsset";
		let group = database.RootGroup.CreateGroup("Materials");
		Test.Assert(group != null);
		Test.Assert(database.RootGroup.CreateGroup("materials") === group); // one directory

		let rock = group.CreateInstance("Rock", type);
		Test.Assert(rock != null);
		Test.Assert(group.CreateInstance("Rock", type) === rock);
		Test.Assert(group.CreateInstance("rock", type) == null);
		Test.Assert(group.UniqueInstanceName("ROCK", .. scope .()) == "ROCK.2");

		let asset = scope TestAsset();
		Test.Assert(rock.WriteObject(asset) case .Ok);
		let stone = group.CreateInstance("Stone", type);
		Test.Assert(stone != null);
		Test.Assert(stone.WriteObject(asset) case .Ok);
		Test.Assert(database.RenameInstance(stone.Id, "rOCK") case .Err(.AlreadyExists));
		Test.Assert(database.RenameInstance(rock.Id, "ROCK") case .Ok); // its own name in another case
	}

	/// A leading header factory reads the envelopes' headers without parsing their payloads: each
	/// payload is cut off after the header, which a whole parse refuses and a header read never
	/// reaches; the scan tells its count as it reads.
	[Test]
	public static void ALeadingHeaderFactoryReadsTheHeadersWithoutParsingThePayloads()
	{
		TestSerializables.RegisterAll();
		let typeName = "Sedulous.Content.Tests.SourcedRecord";
		let fixture = scope ContentFixture("scratch_content_leading_header", true);
		let ids = scope List<Guid>();
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			let records = database.RootGroup.CreateGroup("records");
			for (int i < 3)
			{
				let record = records.CreateInstance(scope $"r{i}", typeName);
				let value = scope SourcedRecord();
				value.File.Set(scope $"Art/r{i}.png");
				Test.Assert(record.WriteObject(value) case .Ok);
				ids.Add(record.Id);
			}
		}
		for (int i < 3)
		{
			let path = scope $"records/r{i}.asset";
			let text = EnvelopeText(fixture, path, .. scope String());
			let payload = text.IndexOf("<array name=\"dataVersions\"");
			Test.Assert(payload > 0, text);
			let cut = scope String(text, 0, payload);
			cut.Append("<array name=\"dataVersions\" count=\"1\"><broken");
			Test.Assert(fixture.Mount.Save(path, .((uint8*)cut.Ptr, cut.Length)) case .Ok);
		}
		{
			let whole = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			Test.Assert(whole.GetInstance(ids[0]) == null, "a whole parse refuses the cut file");
		}

		let leading = Sedulous.Xml.Serialization.XmlLeadingSerializerFactory(ContentDatabase.cHeaderKeyCount);
		defer delete leading;
		let told = scope List<int>();
		var options = ContentScanOptions();
		options.HeaderFactory = leading;
		options.OnScanned = scope [&told] (scanned) => { told.Add(scanned); };
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset", options);
		for (int i < 3)
		{
			let record = database.GetInstance(ids[i]);
			Test.Assert(record != null);
			Test.Assert(record.Name == scope $"r{i}");
			Test.Assert(record.TypeName == typeName);
			Test.Assert(record.SourceName == scope $"Art/r{i}.png");
		}
		Test.Assert((told.Count == 3) && (told[0] == 1) && (told[2] == 3));
	}

	/// A leading header factory reads a header past its first piece, and one from before the header
	/// named its source (its third key the payload's), whose source is learnt from the payload on
	/// asking.
	[Test]
	public static void ALeadingHeaderFactoryReadsALongHeaderAndOneWithoutASource()
	{
		TestSerializables.RegisterAll();
		let typeName = "Sedulous.Content.Tests.SourcedRecord";
		let fixture = scope ContentFixture("scratch_content_leading_long", true);
		Guid longId;
		Guid oldId;
		{
			let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset");
			// A source name longer than the first piece the reader takes.
			let value = scope SourcedRecord();
			for (int i < 600)
				value.File.Append("Folder/");
			value.File.Append("art.png");
			let longRecord = database.RootGroup.CreateInstance("long", typeName);
			Test.Assert(longRecord.WriteObject(value) case .Ok);
			longId = longRecord.Id;
			value.File.Set("Art/old.png");
			let oldRecord = database.RootGroup.CreateInstance("old", typeName);
			Test.Assert(oldRecord.WriteObject(value) case .Ok);
			oldId = oldRecord.Id;
		}
		let text = EnvelopeText(fixture, "old.asset", .. scope String());
		let old = scope String(text);
		old.Replace("<string name=\"source\">Art/old.png</string>", "");
		Test.Assert(old != text);
		Test.Assert(fixture.Mount.Save("old.asset", .((uint8*)old.Ptr, old.Length)) case .Ok);

		let leading = Sedulous.Xml.Serialization.XmlLeadingSerializerFactory(ContentDatabase.cHeaderKeyCount);
		defer delete leading;
		var options = ContentScanOptions();
		options.HeaderFactory = leading;
		let database = scope ContentDatabase(fixture.Mount, fixture.Factory, "asset", options);
		let longRecord = database.GetInstance(longId);
		Test.Assert(longRecord != null);
		Test.Assert((longRecord.SourceName.Length > 4096) && longRecord.SourceName.EndsWith("/art.png"));
		SourcedRecord.Reads = 0;
		let oldRecord = database.GetInstance(oldId);
		Test.Assert(oldRecord != null);
		Test.Assert(oldRecord.SourceName == "Art/old.png", "learnt from the payload, on asking");
		Test.Assert(SourcedRecord.Reads == 1);
	}
}
