using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using zstd_Beef;

namespace Sedulous.VFS.Pak;

/// The offline writer: add entries, then write the archive.
///
/// Nothing reads a .pak into existence at runtime, so this has no counterpart on the
/// PakFileSystem side. It is a build-time tool that happens to live beside the reader so
/// the two cannot disagree about the format.
class PakBuilder
{
	private struct PendingEntry : IDisposable
	{
		public String Locator;
		/// The stored form.
		public List<uint8> Data;
		public uint64 OriginalSize;
		public uint16 Compression;

		public void Dispose() mut
		{
			delete Locator;
			delete Data;
		}
	}

	private List<PendingEntry> mEntries = new .() ~ delete _;
	private ZSTD_CCtx* mContext;
	private int32 mLevel = cPakDefaultCompressionLevel;

	public ~this()
	{
		for (var entry in ref mEntries)
			entry.Dispose();
		if (mContext != null)
			Zstd.ZSTD_freeCCtx(mContext);
	}

	public int Count => mEntries.Count;

	/// zstd's level for the entries added after it; nought stores every entry as it is.
	public int32 CompressionLevel
	{
		get => mLevel;
		set => mLevel = value;
	}

	/// Copies the data immediately, compressed when that shrinks it, so the builder holds the
	/// stored form alone; the caller may free its buffer straight after.
	public void Add(StringView locator, Span<uint8> data)
	{
		var pending = PendingEntry()
			{
				Locator = new String(locator),
				Data = new List<uint8>(),
				OriginalSize = (uint64)data.Length,
				Compression = cCompressionZstdBlocks
			};
		if (!((mLevel > 0) && (data.Length > 0) && Compress(data, pending.Data)))
		{
			pending.Compression = cCompressionNone;
			pending.Data.Clear();
			if (data.Length > 0)
			{
				let raw = pending.Data.GrowUninitialized(data.Length);
				Internal.MemCpy(raw, data.Ptr, data.Length);
			}
		}
		mEntries.Add(pending);
	}

	/// Straight to the file, rather than through a copy of the whole archive in memory.
	public Result<void, ErrorCode> Write(StringView path)
	{
		let output = scope FileStream(path, .Write);
		if (!output.IsValid)
			return .Err(.Internal);
		let writer = scope BinaryWriter(output);

		uint64 tocOffset = 0;
		uint64 tocSize = 0;

		// A placeholder, patched once the offsets are known.
		WriteHeader(writer, (uint64)mEntries.Count, tocOffset, tocSize);

		let offsets = scope List<uint64>();
		var at = (uint64)cPakHeaderSize;
		for (let entry in mEntries)
		{
			offsets.Add(at);
			if (!entry.Data.IsEmpty)
				writer.WriteBytes(.(entry.Data.Ptr, entry.Data.Count));
			at += (uint64)entry.Data.Count;
		}

		tocOffset = at;
		for (int i < mEntries.Count)
		{
			let locator = mEntries[i].Locator;
			let locatorLength = (uint16)locator.Length;
			writer.Write(locatorLength);
			if (locatorLength > 0)
				writer.WriteBytes(.((uint8*)locator.Ptr, locator.Length));

			writer.Write(offsets[i]);
			writer.Write((uint64)mEntries[i].Data.Count); // stored
			writer.Write(mEntries[i].OriginalSize);
			writer.Write(mEntries[i].Compression);
			at += 2 + (uint64)locatorLength + 8 + 8 + 8 + 2;
		}
		tocSize = at - tocOffset;

		// Patch the header now that the table is placed.
		if (output.Seek(0, .Begin) != 0)
			return .Err(.Internal);
		WriteHeader(writer, (uint64)mEntries.Count, tocOffset, tocSize);

		if (!writer.IsOk)
			return .Err(.Internal);
		return .Ok;
	}

	/// `data` as zstd blocks into `outData`; false when that would not shrink it, or zstd failed.
	private bool Compress(Span<uint8> data, List<uint8> outData)
	{
		if (mContext == null)
		{
			mContext = Zstd.ZSTD_createCCtx();
			if (mContext == null)
				return false;
		}
		let blockCount = ((uint64)data.Length + cPakBlockSize - 1) / cPakBlockSize;
		if (blockCount > 0xFFFFFFFF)
			return false;
		let tableBytes = 8 + 4 * (int)blockCount;
		outData.Clear();
		outData.GrowUninitialized(tableBytes);
		*(uint32*)outData.Ptr = cPakBlockSize;
		*(uint32*)(outData.Ptr + 4) = (uint32)blockCount;

		let frame = scope List<uint8>();
		frame.GrowUninitialized((int)Zstd.ZSTD_compressBound(cPakBlockSize));
		for (int i < (int)blockCount)
		{
			let start = i * (int)cPakBlockSize;
			let bytes = Math.Min((int)cPakBlockSize, data.Length - start);
			let source = data.Ptr + start;
			let packed = Zstd.ZSTD_compressCCtx(mContext, frame.Ptr, (uint)frame.Count, source, (uint)bytes, mLevel);
			// A block that does not shrink is stored as it is, and read straight from the file.
			let plain = (Zstd.ZSTD_isError(packed) != 0) || (packed >= (uint)bytes);
			let stored = plain ? source : frame.Ptr;
			let storedSize = plain ? (uint32)bytes : (uint32)packed;
			*(uint32*)(outData.Ptr + 8 + 4 * i) = storedSize;
			let raw = outData.GrowUninitialized((int)storedSize);
			Internal.MemCpy(raw, stored, (int)storedSize);
			if (outData.Count >= data.Length)
				return false; // the blocks do not shrink the entry: it is stored as it is
		}
		return true;
	}

	private static void WriteHeader(BinaryWriter writer, uint64 entryCount, uint64 tocOffset, uint64 tocSize)
	{
		writer.Write(cPakMagic);
		writer.Write(cPakVersion);
		writer.Write(entryCount);
		writer.Write(tocOffset);
		writer.Write(tocSize);
	}
}
