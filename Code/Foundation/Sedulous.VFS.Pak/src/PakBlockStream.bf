using System;
using System.Collections;
using Sedulous.Core.IO;
using zstd_Beef;

namespace Sedulous.VFS.Pak;

/// An entry stored as zstd blocks, read as the plain bytes it holds. Seekable: a read decodes the
/// blocks it touches, and keeps the last one.
class PakBlockStream : IStream
{
	private FileRegionStream mRegion ~ delete _;
	private uint64 mOriginalSize;
	private uint64 mPosition;
	private uint32 mBlockSize;
	/// Where each block's stored bytes end, from the entry's start.
	private List<uint64> mBlockEnds = new .() ~ delete _;
	/// The last block decoded.
	private List<uint8> mDecoded = new .() ~ delete _;
	/// A block's stored bytes, before decoding.
	private List<uint8> mStaged = new .() ~ delete _;
	private int64 mDecodedBlock = -1;
	private ZSTD_DCtx* mContext;
	private bool mValid;

	/// The entry's stored bytes are `storedSize` bytes from `offset` of the file at `path`.
	public this(StringView path, uint64 offset, uint64 storedSize, uint64 originalSize)
	{
		mRegion = new FileRegionStream(path, offset, storedSize);
		mOriginalSize = originalSize;
		mValid = mRegion.IsValid && ReadTable(storedSize);
		if (mValid)
		{
			mContext = Zstd.ZSTD_createDCtx();
			mValid = mContext != null;
		}
	}

	public ~this()
	{
		if (mContext != null)
			Zstd.ZSTD_freeDCtx(mContext);
	}

	public override bool IsValid => mValid;

	public override int Read(Span<uint8> destination)
	{
		int done = 0;
		while (mValid && (done < destination.Length) && (mPosition < mOriginalSize))
		{
			let block = (uint32)(mPosition / mBlockSize);
			if (!Decode(block))
			{
				mValid = false;
				break;
			}
			let within = (int)(mPosition - (uint64)block * mBlockSize);
			let wanted = Math.Min(mDecoded.Count - within, destination.Length - done);
			Internal.MemCpy(destination.Ptr + done, mDecoded.Ptr + within, wanted);
			done += wanted;
			mPosition += (uint64)wanted;
		}
		return done;
	}

	/// Read-only: nothing is written.
	public override int Write(Span<uint8> source) => 0;

	public override int64 Seek(int64 offset, SeekOrigin origin)
	{
		var target = offset;
		if (origin == .Current)
			target += (int64)mPosition;
		else if (origin == .End)
			target += (int64)mOriginalSize;
		if ((target < 0) || ((uint64)target > mOriginalSize) || !mValid)
			return -1;
		mPosition = (uint64)target;
		return target;
	}

	public override int64 Tell() => (int64)mPosition;
	public override int64 Size() => (int64)mOriginalSize;

	/// The block table is read from a file that may be corrupt or hostile, and everything is sized
	/// from it: every count and size is checked against the entry's stored bytes before anything is
	/// allocated from it.
	private bool ReadTable(uint64 storedSize)
	{
		let reader = scope BinaryReader(mRegion);
		uint32 blockSize = 0;
		uint32 blockCount = 0;
		reader.Read(out blockSize);
		reader.Read(out blockCount);
		if (!reader.IsOk || (blockSize < 4096) || (blockSize > 4 * 1024 * 1024) || ((blockSize & (blockSize - 1)) != 0))
			return false;
		let expectedBlocks = (mOriginalSize + blockSize - 1) / blockSize;
		let tableBytes = 8 + 4 * (uint64)blockCount;
		if (((uint64)blockCount != expectedBlocks) || (tableBytes > storedSize))
			return false;
		mBlockSize = blockSize;
		mBlockEnds.Resize((int)blockCount);
		var end = tableBytes;
		for (uint32 i < blockCount)
		{
			uint32 stored = 0;
			reader.Read(out stored);
			// A block stores no more than it holds, and holds at least a byte.
			if (!reader.IsOk || (stored == 0) || ((uint64)stored > BlockBytes(i)) || ((uint64)stored > storedSize - end))
				return false;
			end += stored;
			mBlockEnds[(int)i] = end;
		}
		return end == storedSize;
	}

	/// The bytes block `block` holds: the block size, or the rest for the last.
	private uint64 BlockBytes(uint32 block)
	{
		let start = (uint64)block * mBlockSize;
		return Math.Min((uint64)mBlockSize, mOriginalSize - start);
	}

	private bool Decode(uint32 block)
	{
		if (mDecodedBlock == (int64)block)
			return true;
		let start = (block == 0) ? (8 + 4 * (uint64)mBlockEnds.Count) : mBlockEnds[(int)block - 1];
		let stored = mBlockEnds[(int)block] - start;
		let bytes = BlockBytes(block);
		mDecodedBlock = -1;
		mDecoded.Resize((int)bytes);
		if (mRegion.Seek((int64)start, .Begin) != (int64)start)
			return false;
		if (stored == bytes) // did not shrink: stored as it is
		{
			if (mRegion.Read(.(mDecoded.Ptr, (int)bytes)) != (int)bytes)
				return false;
		}
		else
		{
			mStaged.Resize((int)stored);
			if (mRegion.Read(.(mStaged.Ptr, (int)stored)) != (int)stored)
				return false;
			// Exactly the block's bytes, or it is refused: a frame that decodes to more fails in
			// zstd, and one that decodes to fewer fails here.
			let got = Zstd.ZSTD_decompressDCtx(mContext, mDecoded.Ptr, (uint)bytes, mStaged.Ptr, (uint)stored);
			if ((Zstd.ZSTD_isError(got) != 0) || (got != (uint)bytes))
				return false;
		}
		mDecodedBlock = (int64)block;
		return true;
	}
}
