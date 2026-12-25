using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.Render;

/// Every material's constants in one GPU buffer of sixteen byte rows. A constant buffer packs its
/// members in such rows, so a material's constants take the rows they took in a buffer of their
/// own, whatever its properties: one table serves every shader, and a draw says which material it
/// reads by that material's first row. Draws that differ only by their constants can then be one
/// draw.
class MaterialTable
{
	public const uint32 cRowBytes = (uint32)sizeof(Float4);
	/// No material's rows.
	public const uint32 cNoRow = 0xFFFFFFFF;

	private GpuRecordBuffer<Float4> mGpu ~ delete _;
	/// Every row in use or given back: the CPU's copy.
	private List<Float4> mRows = new .() ~ delete _;
	/// By row: in mChanged already.
	private List<uint8> mIsChanged = new .() ~ delete _;
	/// Rows to upload.
	private List<uint32> mChanged = new .() ~ delete _;
	/// By length: the first rows of the ranges given back.
	private Dictionary<uint32, List<uint32>> mFree = new .() ~ DeleteDictionaryAndValues!(_);
	private InstanceTableFrameStats mStats = .();

	public this(IDevice device, uint32 framesInFlight)
	{
		mGpu = new .(device, framesInFlight, "mesh.materials");
	}

	/// The rows that hold `bytes` of constants.
	public static uint32 RowsFor(int bytes) => (uint32)((bytes + (int)cRowBytes - 1) / (int)cRowBytes);

	/// The first of `count` neighbouring rows, zeroed; cNoRow for none. A range of the same length
	/// given back is taken again first. Frames in flight are safe from that: the rows change on the
	/// GPU's own timeline, in the copy Upload records, after every earlier frame has read them.
	public uint32 Allocate(uint32 count)
	{
		if (count == 0)
			return cNoRow;
		if (mFree.TryGetValue(count, let free) && !free.IsEmpty)
		{
			let first = free.PopBack();
			for (var row = first; row < first + count; row++)
			{
				mRows[(int)row] = .();
				MarkChanged(row);
			}
			return first;
		}
		let first = (uint32)mRows.Count;
		for (uint32 i < count)
		{
			mRows.Add(.());
			mIsChanged.Add(0);
		}
		for (var row = first; row < first + count; row++)
			MarkChanged(row);
		return first;
	}

	/// Gives back the rows Allocate(count) answered.
	public void Free(uint32 first, uint32 count)
	{
		if ((first == cNoRow) || (count == 0))
			return;
		List<uint32> free;
		if (!mFree.TryGetValue(count, out free))
		{
			free = new .();
			mFree[count] = free;
		}
		free.Add(first);
	}

	/// Writes constants into the rows from `first`, as they lie in a constant buffer. Only the rows
	/// that differ are uploaded.
	public void Write(uint32 first, Span<uint8> constants)
	{
		let count = RowsFor(constants.Length);
		for (uint32 i < count)
		{
			let at = (int)i * (int)cRowBytes;
			var row = Float4();
			Internal.MemCpy(&row, constants.Ptr + at, Math.Min((int)cRowBytes, constants.Length - at));
			if (Internal.MemCmp(&row, &mRows[(int)first + (int)i], (int)cRowBytes) != 0)
			{
				mRows[(int)first + (int)i] = row;
				MarkChanged(first + i);
			}
		}
	}

	/// Records the copy of every row changed since the last one, before the passes that read them.
	public void Upload(ICommandEncoder encoder, uint32 frameIndex)
	{
		mStats = .();
		mStats.Written = (uint32)mChanged.Count;
		if (mRows.IsEmpty)
			return;
		mGpu.Upload(encoder, frameIndex, .(mRows.Ptr, mRows.Count), .(mChanged.Ptr, mChanged.Count), ref mStats);
		for (let row in mChanged)
			mIsChanged[(int)row] = 0;
		mChanged.Clear();
	}

	public BufferHandle Buffer => mGpu.Buffer;
	/// Moves when the buffer is made again, and with it every bind group over it.
	public uint32 Generation => mGpu.Generation;
	public uint32 RowCount => (uint32)mRows.Count;
	public Float4 Row(uint32 row) => mRows[(int)row];
	public InstanceTableFrameStats FrameStats => mStats;

	private void MarkChanged(uint32 row)
	{
		if (mIsChanged[(int)row] == 0)
		{
			mIsChanged[(int)row] = 1;
			mChanged.Add(row);
		}
	}
}
