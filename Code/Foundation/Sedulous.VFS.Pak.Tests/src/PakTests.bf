using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.VFS;
using Sedulous.VFS.Pak;

namespace Sedulous.VFS.Pak.Tests;

class PakTests
{
	private const String kScratch = "scratch_pak";

	private static void FreshScratch()
	{
		RemoveDirectoryRecursive(kScratch);
		Test.Assert(CreateDirectory(kScratch));
	}

	private static void PakPath(String outPath) => PathJoin(kScratch, "test.pak", outPath);

	private static void Add(PakBuilder builder, StringView locator, StringView text)
	{
		builder.Add(locator, .((uint8*)text.Ptr, text.Length));
	}

	private static void ReadAll(IStream stream, String outText)
	{
		outText.Clear();
		let size = (int)stream.Size();
		if (size == 0)
			return;
		let buffer = scope List<uint8>();
		let raw = buffer.GrowUninitialized(size);
		let read = stream.Read(.(raw, size));
		outText.Append(StringView((char8*)raw, read));
	}

	[Test]
	public static void BuildOpenReadEnumerate()
	{
		FreshScratch();
		let path = PakPath(.. scope String());

		{
			let builder = scope PakBuilder();
			Add(builder, "root.txt", "at the root");
			Add(builder, "Assets/a.txt", "asset a");
			Add(builder, "Assets/b.txt", "asset b");
			Add(builder, "Assets/Deep/c.txt", "asset c");
			Test.Assert(builder.Count == 4);
			Test.Assert(builder.Write(path) case .Ok);
		}
		Test.Assert(FileExists(path));

		let pak = scope PakFileSystem(path);
		Test.Assert(pak.IsValid);
		Test.Assert(pak.EntryCount == 4);

		Test.Assert(pak.Exists("Assets/a.txt"));
		Test.Assert(!pak.Exists("Assets/missing.txt"));

		let text = scope String();
		{
			let stream = pak.Open("Assets/a.txt", .Read);
			Test.Assert(stream != null);
			defer delete stream;
			ReadAll(stream, text);
		}
		Test.Assert(text == "asset a");

		{
			let stream = pak.Open("Assets/Deep/c.txt", .Read);
			Test.Assert(stream != null);
			defer delete stream;
			ReadAll(stream, text);
		}
		Test.Assert(text == "asset c");

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	/// An archive stores a flat list of locators and has no directory entries, so the
	/// directories a caller sees are synthesised from the paths.
	[Test]
	public static void EnumerationSynthesisesDirectories()
	{
		FreshScratch();
		let path = PakPath(.. scope String());
		{
			let builder = scope PakBuilder();
			Add(builder, "root.txt", "x");
			Add(builder, "Assets/a.txt", "x");
			Add(builder, "Assets/b.txt", "x");
			Add(builder, "Assets/Deep/c.txt", "x");
			// A sibling whose name STARTS WITH "Assets". Without it, being under a folder
			// and merely starting with its name cannot be told apart, and a prefix match
			// passes every assertion below.
			Add(builder, "AssetsExtra/d.txt", "x");
			Test.Assert(builder.Write(path) case .Ok);
		}

		let pak = scope PakFileSystem(path);

		let atRoot = scope List<DirEntry>();
		defer { for (var entry in ref atRoot) entry.Dispose(); }
		Test.Assert(pak.Enumerate("", atRoot) case .Ok);
		Test.Assert(atRoot.Count == 3, scope $"saw {atRoot.Count}");

		var sawFile = false, sawDirectory = false;
		for (let entry in atRoot)
		{
			if ((entry.Name == "root.txt") && !entry.IsDirectory) sawFile = true;
			// One directory entry, not one per file inside it.
			if ((entry.Name == "Assets") && entry.IsDirectory) sawDirectory = true;
		}
		Test.Assert(sawFile && sawDirectory);

		let inAssets = scope List<DirEntry>();
		defer { for (var entry in ref inAssets) entry.Dispose(); }
		Test.Assert(pak.Enumerate("Assets", inAssets) case .Ok);
		Test.Assert(inAssets.Count == 3, "two files and the Deep directory, and nothing from AssetsExtra");
		for (let entry in inAssets)
			Test.Assert(entry.Name != "d.txt", "a sibling that merely shares the prefix is not under it");

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	/// Immutable at runtime, and honestly so: the capabilities it does not have are simply
	/// not implemented, rather than implemented to fail.
	[Test]
	public static void AnArchiveAdvertisesOnlyWhatItCanDo()
	{
		FreshScratch();
		let path = PakPath(.. scope String());
		{
			let builder = scope PakBuilder();
			Add(builder, "a.txt", "x");
			Test.Assert(builder.Write(path) case .Ok);
		}

		let pak = scope PakFileSystem(path);
		IFileSystem asFileSystem = pak;

		Test.Assert((asFileSystem as IEnumerableFileSystem) != null);
		Test.Assert((asFileSystem as IWritableFileSystem) == null);
		Test.Assert((asFileSystem as IWatchableFileSystem) == null);
		// Content that cannot change has no modification time worth asking for, so a
		// consumer that needs an identity for it hashes the bytes instead.
		Test.Assert((asFileSystem as IStatFileSystem) == null);

		// And opening for write is refused rather than silently opening for read.
		Test.Assert(pak.Open("a.txt", .Write) == null);
		Test.Assert(pak.Open("a.txt", .ReadWrite) == null);

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	[Test]
	public static void EmptyArchivesAndEmptyEntries()
	{
		FreshScratch();

		let emptyPak = PathJoin(kScratch, "empty.pak", .. scope String());
		{
			let builder = scope PakBuilder();
			Test.Assert(builder.Write(emptyPak) case .Ok);
		}
		let empty = scope PakFileSystem(emptyPak);
		Test.Assert(empty.IsValid, "an archive with no entries is still an archive");
		Test.Assert(empty.EntryCount == 0);
		Test.Assert(!empty.Exists("anything"));

		let entries = scope List<DirEntry>();
		defer { for (var entry in ref entries) entry.Dispose(); }
		Test.Assert(empty.Enumerate("", entries) case .Ok);
		Test.Assert(entries.Count == 0);

		// A zero byte entry is a file, not an absence.
		let withEmpty = PathJoin(kScratch, "withempty.pak", .. scope String());
		{
			let builder = scope PakBuilder();
			builder.Add("zero.bin", Span<uint8>());
			Add(builder, "one.txt", "x");
			Test.Assert(builder.Write(withEmpty) case .Ok);
		}
		let pak = scope PakFileSystem(withEmpty);
		Test.Assert(pak.IsValid);
		Test.Assert(pak.Exists("zero.bin"));
		let stream = pak.Open("zero.bin", .Read);
		Test.Assert(stream != null);
		Test.Assert(stream.Size() == 0);
		delete stream;

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	[Test]
	public static void ANonPakFileIsRejected()
	{
		FreshScratch();

		let notAPak = PathJoin(kScratch, "notapak.bin", .. scope String());
		let text = "this is definitely not an archive, but it is long enough to be one";
		Test.Assert(WriteFile(notAPak, .((uint8*)text.Ptr, text.Length)) case .Ok);

		let pak = scope PakFileSystem(notAPak);
		Test.Assert(!pak.IsValid);
		Test.Assert(pak.EntryCount == 0);
		Test.Assert(!pak.Exists("anything"));
		Test.Assert(pak.Open("anything", .Read) == null);
		Test.Assert(pak.Enumerate("", scope List<DirEntry>()) case .Err(.NotFound));

		// A file that does not exist at all behaves the same way.
		let missing = scope PakFileSystem(PathJoin(kScratch, "no.pak", .. scope String()));
		Test.Assert(!missing.IsValid);

		// And so does one too short to hold a header.
		let stub = PathJoin(kScratch, "stub.pak", .. scope String());
		uint8[4] tiny = default;
		Test.Assert(WriteFile(stub, .(&tiny[0], 4)) case .Ok);
		Test.Assert(!(scope PakFileSystem(stub)).IsValid);

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	/// A pak mounts behind the same interfaces as a directory, which is the whole point:
	/// shipping swaps the backend and nothing above the mount changes.
	[Test]
	public static void AnArchiveMountsLikeADirectory()
	{
		FreshScratch();
		let path = PakPath(.. scope String());
		{
			let builder = scope PakBuilder();
			Add(builder, "Assets/shipped.txt", "from the archive");
			Test.Assert(builder.Write(path) case .Ok);
		}

		let pak = scope PakFileSystem(path);
		let vfs = scope VirtualFileSystem();
		vfs.Mount("data", pak);

		Test.Assert(vfs.Exists("data://Assets/shipped.txt"));
		let text = scope String();
		let stream = vfs.Open("data://Assets/shipped.txt", .Read);
		Test.Assert(stream != null);
		ReadAll(stream, text);
		delete stream;
		Test.Assert(text == "from the archive");

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	/// A pak stored inside a larger file (a game's Content.pak in an Android APK) reads where it
	/// lies: a pak over a region of that file, its offsets its own.
	[Test]
	public static void APakInsideALargerFileReadsInPlaceFromItsRegion()
	{
		FreshScratch();
		let pakPath = PakPath(.. scope String());
		{
			let builder = scope PakBuilder();
			Add(builder, "hello.txt", "hello world");
			Add(builder, "data/leaf.txt", "leaf");
			Test.Assert(builder.Write(pakPath) case .Ok);
		}
		let pak = scope List<uint8>();
		Test.Assert(ReadFile(pakPath, pak) case .Ok);
		let outer = scope List<uint8>();
		for (int i < 37)
			outer.Add(0xAB); // what lies before it in the file
		outer.AddRange(pak);
		for (int i < 11)
			outer.Add(0xCD); // and after
		let outerPath = PathJoin(kScratch, "outer.bin", .. scope String());
		Test.Assert(WriteFile(outerPath, outer) case .Ok);

		let fs = scope PakFileSystem(outerPath, 37, (uint64)pak.Count);
		Test.Assert(fs.IsValid);
		Test.Assert(fs.EntryCount == 2);
		let text = scope String();
		{
			let stream = fs.Open("hello.txt", .Read);
			Test.Assert(stream != null);
			defer delete stream;
			ReadAll(stream, text);
		}
		Test.Assert(text == "hello world");
		Test.Assert(fs.Exists("data/leaf.txt"));
		{
			let stream = fs.Open("data/leaf.txt", .Read);
			Test.Assert(stream != null);
			defer delete stream;
			ReadAll(stream, text);
		}
		Test.Assert(text == "leaf");

		let misplaced = scope PakFileSystem(outerPath, 36, (uint64)pak.Count); // one byte off
		Test.Assert(!misplaced.IsValid);
		let pastEnd = scope PakFileSystem(outerPath, 37, (uint64)outer.Count); // runs past the file
		Test.Assert(!pastEnd.IsValid);

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	/// Writes a header by hand, so a corrupt one can be built on purpose.
	private static void WriteHeader(StringView path, uint32 magic, uint32 version, uint64 entryCount,
		uint64 tocOffset, uint64 tocSize, int trailingBytes)
	{
		let stream = scope MemoryStream();
		let writer = scope BinaryWriter(stream);
		writer.Write(magic);
		writer.Write(version);
		writer.Write(entryCount);
		writer.Write(tocOffset);
		writer.Write(tocSize);
		for (int i < trailingBytes)
			writer.Write((uint8)0);
		Test.Assert(WriteFile(path, stream.Bytes) case .Ok);
	}

	/// A pak of one four byte entry "a" after the header, its table after the data, the
	/// entry's offset, stored size and compression as given.
	private static void WriteOneEntryPak(StringView path, uint64 offset, uint64 storedSize, uint16 compression)
	{
		let stream = scope MemoryStream();
		let writer = scope BinaryWriter(stream);
		let tocOffset = (uint64)cPakHeaderSize + 4;
		let tocSize = (uint64)(2 + 1 + 8 + 8 + 8 + 2);
		writer.Write(cPakMagic);
		writer.Write(cPakVersion);
		writer.Write((uint64)1);
		writer.Write(tocOffset);
		writer.Write(tocSize);
		for (int i < 4)
			writer.Write((uint8)(i + 1));
		writer.Write((uint16)1);
		writer.Write((uint8)'a');
		writer.Write(offset);
		writer.Write(storedSize);
		writer.Write(storedSize);
		writer.Write(compression);
		Test.Assert(WriteFile(path, stream.Bytes) case .Ok);
	}

	/// An entry's bytes live in the data heap between the header and the table: one that
	/// reaches into either would serve the header's or the table's bytes as its content, so
	/// the whole pak is refused, as it is for a compression that does not exist.
	[Test]
	public static void AnEntryOutsideTheDataHeapIsRefused()
	{
		FreshScratch();
		let path = PathValid(.. scope String());

		// The sound entry loads, so the guards are not refusing everything.
		WriteOneEntryPak(path, (uint64)cPakHeaderSize, 4, cCompressionNone);
		Test.Assert((scope PakFileSystem(path)).IsValid);

		WriteOneEntryPak(path, 0, 4, cCompressionNone);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "an entry inside the header");
		WriteOneEntryPak(path, (uint64)cPakHeaderSize, 10, cCompressionNone);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "an entry running into the table");
		WriteOneEntryPak(path, (uint64)cPakHeaderSize + 4, 1, cCompressionNone);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "an entry starting inside the table");
		WriteOneEntryPak(path, (uint64)cPakHeaderSize, 4, 7);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "a compression that does not exist");
	}

	/// The header is the least trustworthy part of a corrupt file, and everything below it
	/// is sized from it. Seeking to tocOffset and looping entryCount times without asking
	/// whether either could be real turns a damaged byte into a wild seek or an allocation
	/// of whatever the count happened to be.
	[Test]
	public static void AnImpossibleHeaderIsRejectedRatherThanFollowed()
	{
		FreshScratch();
		let path = PathValid(.. scope String());

		// A count far larger than the table could hold.
		WriteHeader(path, cPakMagic, cPakVersion, 0xFFFFFFFF, 32, 16, 16);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "entry count cannot fit the table");

		// A table starting past the end of the file.
		WriteHeader(path, cPakMagic, cPakVersion, 1, 0xFFFFFFFF, 16, 16);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "table offset is past the end");

		// A table claiming to run past the end of the file.
		WriteHeader(path, cPakMagic, cPakVersion, 1, 32, 0xFFFFFFFF, 16);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "table runs past the end");

		// A table inside the header itself.
		WriteHeader(path, cPakMagic, cPakVersion, 1, 8, 16, 16);
		Test.Assert(!(scope PakFileSystem(path)).IsValid, "table overlaps the header");

		// A wrong version is refused even with the right magic, so a future format does
		// not get read as this one.
		WriteHeader(path, cPakMagic, cPakVersion + 1, 0, 32, 0, 16);
		Test.Assert(!(scope PakFileSystem(path)).IsValid);

		// And a plausible empty archive still loads, so the guards are not just refusing
		// everything.
		WriteHeader(path, cPakMagic, cPakVersion, 0, 32, 0, 0);
		Test.Assert((scope PakFileSystem(path)).IsValid);

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	/// Open read the entry whole into a buffer and copied it again into a memory stream, so a scan
	/// that wants an envelope's header paid for the whole of it. An entry is now a view over its
	/// region, and every one of thousands is found.
	[Test]
	public static void AnEntryOpensAsAViewOverItsRegionAndEveryOneOfThousandsIsFound()
	{
		FreshScratch();
		let path = PakPath(.. scope String());
		const int cEntries = 3000;
		{
			let builder = scope PakBuilder();
			builder.CompressionLevel = 0; // stored, as it is a stored entry that opens as a view
			let name = scope String();
			let text = scope String();
			for (int i < cEntries)
			{
				name..Clear().AppendF("set/entry{}.bin", i);
				text..Clear().AppendF("payload-{}-", i);
				for (int r < 20)
					text.Append("0123456789");
				Add(builder, name, text);
			}
			Test.Assert(builder.Write(path) case .Ok);
		}

		let pak = scope PakFileSystem(path);
		Test.Assert(pak.IsValid);
		Test.Assert(pak.EntryCount == cEntries);
		int[3] probes = .(0, 1234, cEntries - 1);
		for (let i in probes)
		{
			let name = scope String()..AppendF("set/entry{}.bin", i);
			let stream = pak.Open(name, .Read);
			Test.Assert(stream != null);
			defer delete stream;
			// Read in place, never copied out first.
			Test.Assert(stream is FileRegionStream);

			let head = scope String()..AppendF("payload-{}-", i);
			Test.Assert(stream.Size() == head.Length + 200);
			let buffer = scope List<uint8>();
			let raw = buffer.GrowUninitialized(head.Length);
			Test.Assert(stream.Read(.(raw, head.Length)) == head.Length);
			Test.Assert(StringView((char8*)raw, head.Length) == head);

			// A seek within the region reads from it, not from the archive's start.
			Test.Assert(stream.Seek(-10, .End) >= 0);
			uint8[10] tail = default;
			Test.Assert(stream.Read(.(&tail[0], 10)) == 10);
			Test.Assert(StringView((char8*)&tail[0], 10) == "0123456789");
		}
		Test.Assert(!pak.Exists("set/entry3000.bin"));

		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	private static void PathValid(String outPath) => PathJoin(kScratch, "crafted.pak", outPath);

	/// Bytes that compress: runs of text with a counter in them, so no two blocks are alike.
	private static void Compressible(int size, List<uint8> outData)
	{
		const String cText = "the quick brown fox ";
		outData.Clear();
		for (int i < size)
			outData.Add((uint8)((int)cText[i % 20] + (i / 4096) % 7));
	}

	/// Bytes that do not: a xorshift's output.
	private static void Noise(int size, List<uint8> outData)
	{
		outData.Clear();
		uint64 state = 0x9E3779B97F4A7C15;
		for (int i < size)
		{
			state ^= state << 13;
			state ^= state >> 7;
			state ^= state << 17;
			outData.Add((uint8)(state & 0xFF));
		}
	}

	private static uint64 U64At(List<uint8> bytes, int at) => *(uint64*)(bytes.Ptr + at);

	/// Where entry `index`'s fixed fields start in the table of contents (its uint64 offset).
	private static int EntryFields(List<uint8> bytes, int index)
	{
		var at = (int)U64At(bytes, 16);
		for (int i = 0; ; i++)
		{
			let length = (int)bytes[at] | ((int)bytes[at + 1] << 8);
			if (i == index)
				return at + 2 + length;
			at += 2 + length + 8 + 8 + 8 + 2;
		}
	}

	private static uint16 EntryCompression(List<uint8> bytes, int index)
	{
		let at = EntryFields(bytes, index) + 24;
		return (uint16)((int)bytes[at] | ((int)bytes[at + 1] << 8));
	}

	private static bool Same(Span<uint8> a, Span<uint8> b) =>
		(a.Length == b.Length) && (Internal.MemCmp(a.Ptr, b.Ptr, a.Length) == 0);

	[Test]
	public static void AnEntryThatCompressesIsStoredAsZstdBlocksAndReadsBackWholeAndBySeeking()
	{
		FreshScratch();
		let path = PakPath(.. scope String());
		let big = Compressible(5 * (int)cPakBlockSize + 1234, .. scope .()); // six blocks, the last short
		{
			let builder = scope PakBuilder();
			builder.Add("big.bin", big);
			Test.Assert(builder.Write(path) case .Ok);
		}
		let file = scope List<uint8>();
		Test.Assert(ReadFile(path, file) case .Ok);
		Test.Assert(file.Count < big.Count / 4, scope $"{file.Count} bytes"); // it shrank
		Test.Assert(EntryCompression(file, 0) == cCompressionZstdBlocks);

		let pak = scope PakFileSystem(path);
		Test.Assert(pak.IsValid);
		let stream = pak.Open("big.bin", .Read);
		Test.Assert(stream != null);
		defer delete stream;
		Test.Assert(stream.Size() == big.Count);

		let whole = scope List<uint8>();
		let raw = whole.GrowUninitialized(big.Count + 16);
		Test.Assert(stream.Read(.(raw, big.Count + 16)) == big.Count); // and no further
		Test.Assert(Same(.(raw, big.Count), big));

		// A read that starts in one block and ends in the next, after seeking back.
		let at = 3 * (int)cPakBlockSize - 100;
		Test.Assert(stream.Seek(at, .Begin) == at);
		uint8[300] span = default;
		Test.Assert(stream.Read(.(&span[0], 300)) == 300);
		Test.Assert(Same(.(&span[0], 300), .(big.Ptr + at, 300)));
		Test.Assert(stream.Tell() == at + 300);

		// The tail of the short last block.
		Test.Assert(stream.Seek(-10, .End) >= 0);
		uint8[10] tail = default;
		Test.Assert(stream.Read(.(&tail[0], 10)) == 10);
		Test.Assert(Same(.(&tail[0], 10), .(big.Ptr + big.Count - 10, 10)));
		Test.Assert(stream.Seek(1, .End) == -1);
		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	[Test]
	public static void AnEntryThatDoesNotShrinkAndEveryEntryAtLevelZeroIsStoredAsItIs()
	{
		FreshScratch();
		let path = PakPath(.. scope String());
		let noise = Noise(3 * (int)cPakBlockSize, .. scope .());
		let text = Compressible(2 * (int)cPakBlockSize, .. scope .());
		{
			let builder = scope PakBuilder();
			builder.Add("noise.bin", noise);
			builder.CompressionLevel = 0;
			builder.Add("text.bin", text);
			Test.Assert(builder.Write(path) case .Ok);
		}
		let file = scope List<uint8>();
		Test.Assert(ReadFile(path, file) case .Ok);
		Test.Assert(EntryCompression(file, 0) == cCompressionNone);
		Test.Assert(EntryCompression(file, 1) == cCompressionNone);

		let pak = scope PakFileSystem(path);
		Test.Assert(pak.IsValid);
		let stream = pak.Open("noise.bin", .Read);
		Test.Assert(stream != null);
		defer delete stream;
		let back = scope List<uint8>();
		let raw = back.GrowUninitialized(noise.Count);
		Test.Assert(stream.Read(.(raw, noise.Count)) == noise.Count);
		Test.Assert(Same(.(raw, noise.Count), noise));
		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	[Test]
	public static void AVersionOnePakStillOpens()
	{
		FreshScratch();
		let path = PakPath(.. scope String());
		{
			let builder = scope PakBuilder();
			builder.CompressionLevel = 0; // version 1 stored every entry
			Add(builder, "a.txt", "alpha");
			Test.Assert(builder.Write(path) case .Ok);
		}
		let bytes = scope List<uint8>();
		Test.Assert(ReadFile(path, bytes) case .Ok);
		bytes[4] = 1; // the version, as a version 1 builder wrote it
		Test.Assert(WriteFile(path, bytes) case .Ok);
		{
			let pak = scope PakFileSystem(path);
			Test.Assert(pak.IsValid);
			let stream = pak.Open("a.txt", .Read);
			Test.Assert(stream != null);
			defer delete stream;
			let text = ReadAll(stream, .. scope .());
			Test.Assert(text == "alpha");
		}

		// Version 1 knows no compression, so an entry that claims one is refused.
		bytes[EntryFields(bytes, 0) + 24] = (uint8)cCompressionZstdBlocks;
		Test.Assert(WriteFile(path, bytes) case .Ok);
		Test.Assert(!(scope PakFileSystem(path)).IsValid);
		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}

	/// Whether the pak at `path`, written from `bytes`, opens its one entry and reads back `expected`.
	/// The table of contents is sound; the entry is what may be broken.
	private static bool OpensWhole(StringView path, List<uint8> bytes, List<uint8> expected)
	{
		Test.Assert(WriteFile(path, bytes) case .Ok);
		let pak = scope PakFileSystem(path);
		Test.Assert(pak.IsValid);
		let stream = pak.Open("big.bin", .Read);
		if (stream == null)
			return false;
		defer delete stream;
		let whole = scope List<uint8>();
		let raw = whole.GrowUninitialized(expected.Count);
		return (stream.Read(.(raw, expected.Count)) == expected.Count) && Same(.(raw, expected.Count), expected);
	}

	[Test]
	public static void ACorruptBlockTableOrBlockIsRefusedRatherThanSizedFrom()
	{
		FreshScratch();
		let good = PakPath(.. scope String());
		let bad = PathValid(.. scope String());
		let big = Compressible(3 * (int)cPakBlockSize, .. scope .());
		{
			let builder = scope PakBuilder();
			builder.Add("big.bin", big);
			Test.Assert(builder.Write(good) case .Ok);
		}
		let original = scope List<uint8>();
		Test.Assert(ReadFile(good, original) case .Ok);
		let entry = (int)U64At(original, EntryFields(original, 0)); // the entry's stored bytes
		Test.Assert(EntryCompression(original, 0) == cCompressionZstdBlocks);

		let bytes = scope List<uint8>();
		// A block count that does not match the entry's size.
		bytes..Clear().AddRange(original);
		bytes[entry + 4] = 0xFF; // uint32 blockCount at +4
		bytes[entry + 7] = 0x7F;
		Test.Assert(!OpensWhole(bad, bytes, big), "a block count that does not match");
		// A block size that is not a power of two.
		bytes..Clear().AddRange(original);
		bytes[entry + 0] = 0x01; // uint32 blockSize at +0
		Test.Assert(!OpensWhole(bad, bytes, big), "a block size that is not a power of two");
		// A block that claims more than the entry stores.
		bytes..Clear().AddRange(original);
		bytes[entry + 8 + 3] = 0x40; // the first block's stored size, past the entry's end
		Test.Assert(!OpensWhole(bad, bytes, big), "a block that claims more than the entry stores");
		// A block whose frame is broken: the first frame, after a table of three sizes.
		bytes..Clear().AddRange(original);
		bytes[entry + 8 + 4 * 3] ^= 0xFF; // its magic number
		Test.Assert(!OpensWhole(bad, bytes, big), "a block whose frame is broken");
		// The untouched file reads back.
		Test.Assert(OpensWhole(bad, original, big), "the untouched file");
		Test.Assert(RemoveDirectoryRecursive(kScratch));
	}
}
