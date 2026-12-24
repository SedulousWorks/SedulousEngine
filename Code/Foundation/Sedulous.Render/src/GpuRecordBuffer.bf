using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.Render;

/// The instance table's and each retained mesh scene's buffer of instance records.
typealias GpuInstanceBuffer = GpuRecordBuffer<MeshInstanceData>;

/// A GPU buffer of records of one kind, brought up to date from a CPU copy once a frame: only the
/// changed records are copied, through a staging ring, as runs of neighbouring slots (or one span
/// over them all when they scatter too far), between a transition from shader reads to the copy
/// and back. Outgrown, it is made again twice as large (Generation moves, so a bind group over it
/// is made again) and filled whole. The instance table and each retained mesh scene keep one of
/// instance records, and the material table one of its rows.
class GpuRecordBuffer<TRecord> where TRecord : struct
{
	public const uint32 cInitialSlots = 1024;
	/// Above this many runs of changed slots, one copy covers them all, from the first to the last.
	public const uint32 cMaxCopyRuns = 64;
	/// Staging records copied per job when a frame stages enough to split.
	private const uint32 cStagePieceRecords = 4096;

	private struct Run
	{
		/// Its first slot.
		public uint32 First;
		public uint32 Count;
		/// Its first record's place in this frame's staging.
		public uint32 Staged;

		public this(uint32 first, uint32 count, uint32 staged = 0)
		{
			First = first;
			Count = count;
			Staged = staged;
		}
	}

	private IDevice mDevice;
	/// The changed records, a region per frame in flight.
	private DynamicUniformRing mStaging ~ delete _;
	private String mLabel = new .() ~ delete _;
	private BufferHandle mBuffer = .Invalid;
	private uint32 mCapacity = 0;
	private uint32 mGeneration = 0;
	/// Scratch: this frame's changed slots, sorted when they scatter.
	private List<uint32> mChanged = new .() ~ delete _;

	/// `label` names the buffer; its staging ring is `label` with ".staging" after it.
	public this(IDevice device, uint32 framesInFlight, StringView label)
	{
		mDevice = device;
		mLabel.Set(label);
		let stagingLabel = scope String()..AppendF("{}.staging", label);
		mStaging = new .(device, framesInFlight, (uint64)sizeof(TRecord), .CopySrc, stagingLabel);
	}

	public ~this()
	{
		if (mBuffer.IsValid)
			mDevice.DestroyBuffer(ref mBuffer);
	}

	/// Copies the `changed` slots of `records` (every slot in use, by slot) to the GPU, or all of
	/// them when the buffer is made again. A frame with nothing changed records nothing.
	public void Upload(ICommandEncoder encoder, uint32 frameIndex, Span<TRecord> records,
		Span<uint32> changed, ref InstanceTableFrameStats stats)
	{
		// Whatever was staged is flushed and unmapped however the upload ends.
		defer mStaging.EndFrame();
		let used = (uint32)records.Length;
		let grow = !mBuffer.IsValid || (used > mCapacity);
		if (grow)
		{
			if (!Grow(used))
				return;
			stats.Grew = true;
		}
		if (!grow && changed.IsEmpty)
			return;
		// The runs to copy: the whole range in use after a growth, else the changed slots in the
		// order they were marked (in slot order they make few runs), neighbours merged, or one
		// span over them all when they scatter too far.
		List<Run> runs = scope .();
		if (grow)
		{
			if (used > 0)
				runs.Add(.(0, used));
		}
		else
		{
			mChanged.Clear();
			for (let slot in changed)
			{
				if (slot < used)
					mChanged.Add(slot);
			}
			AppendRuns(runs);
			if (runs.Count > cMaxCopyRuns)
			{
				mChanged.Sort();
				runs.Clear();
				AppendRuns(runs);
			}
			if (runs.Count > cMaxCopyRuns)
			{
				let first = runs[0].First;
				let end = runs.Back.First + runs.Back.Count;
				runs.Clear();
				runs.Add(.(first, (uint32)(end - first)));
			}
		}
		if (runs.IsEmpty)
			return;
		uint32 total = 0;
		for (var run in ref runs)
		{
			run.Staged = total;
			total += run.Count;
		}
		if (!mStaging.Reserve(Math.Max(total, cInitialSlots)))
			return;
		mStaging.BeginFrame(frameIndex);
		let staged = mStaging.AllocateRange(total);
		if (!staged.Ok)
			return;
		StageRecords(records, runs, (TRecord*)staged.Ptr, total);
		let stride = (uint64)sizeof(TRecord);
		encoder.TransitionBuffer(mBuffer, grow ? .Undefined : .ShaderRead, .CopyDst);
		stats.Transitions++;
		for (let run in runs)
		{
			let bytes = (uint64)run.Count * stride;
			encoder.CopyBufferToBuffer(mStaging.Buffer, (uint64)staged.ByteOffset + (uint64)run.Staged * stride,
				mBuffer, (uint64)run.First * stride, bytes);
			stats.Copies++;
			stats.Bytes += bytes;
		}
		encoder.TransitionBuffer(mBuffer, .CopyDst, .ShaderRead);
		stats.Transitions++;
	}

	public BufferHandle Buffer => mBuffer;
	/// Moves each time the buffer is made again, so a bind group over it is made again too.
	public uint32 Generation => mGeneration;
	public uint32 Capacity => mCapacity;

	private void AppendRuns(List<Run> runs)
	{
		for (let slot in mChanged)
		{
			if (!runs.IsEmpty && ((runs.Back.First + runs.Back.Count) == slot))
				runs.Back.Count++;
			else
				runs.Add(.(slot, 1));
		}
	}

	/// The runs' records into staging, in pieces the job system copies at once when there are
	/// enough of them: a frame where every mesh moved stages megabytes.
	private void StageRecords(Span<TRecord> records, List<Run> runs, TRecord* staged, uint32 total)
	{
		if ((total < 2 * cStagePieceRecords) || !HasGlobalJobSystem())
		{
			for (let run in runs)
				StageRange(records, staged, run);
			return;
		}
		List<Run> pieces = scope .();
		for (let run in runs)
		{
			for (uint32 done = 0; done < run.Count; done += cStagePieceRecords)
			{
				let count = (uint32)Math.Min(run.Count - done, cStagePieceRecords);
				pieces.Add(.((uint32)(run.First + done), count, (uint32)(run.Staged + done)));
			}
		}
		GlobalJobs().ParallelFor((int32)pieces.Count, scope [&] (i) => StageRange(records, staged, pieces[i]), 1);
	}

	private static void StageRange(Span<TRecord> records, TRecord* staged, Run run)
	{
		Internal.MemCpy(staged + run.Staged, records.Ptr + run.First, (int)run.Count * sizeof(TRecord));
	}

	private bool Grow(uint32 used)
	{
		var capacity = Math.Max(mCapacity, cInitialSlots);
		while (capacity < used)
			capacity *= 2;
		if (mBuffer.IsValid)
			mDevice.DestroyBuffer(ref mBuffer); // the device keeps it while frames in flight read it
		var desc = BufferDesc();
		desc.Size = (uint64)capacity * (uint64)sizeof(TRecord);
		desc.Usage = .StorageRead | .CopyDst;
		desc.Memory = .GpuOnly;
		desc.Label = mLabel;
		if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
		{
			mBuffer = .Invalid;
			mCapacity = 0;
			return false;
		}
		mBuffer = buffer;
		mCapacity = capacity;
		mGeneration++;
		return true;
	}
}
