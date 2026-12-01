using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.Render;

/// What a frame's upload did, for tests and measurements.
struct InstanceTableFrameStats
{
	/// Records that changed, each written once.
	public uint32 Written = 0;
	/// Copy commands recorded.
	public uint32 Copies = 0;
	/// Bytes copied into the table.
	public uint64 Bytes = 0;
	/// Buffer transitions recorded.
	public uint32 Transitions = 0;
	/// The table was made again, larger, and filled whole.
	public bool Grew = false;
	/// Copied from the records as they were staged, not from the mirror.
	public bool Staged = false;

	public this() {}
}

/// The persistent instance table: one GPU only buffer of every drawn mesh's per object record
/// (world, last frame's world, tint), kept across frames. A frame writes each mesh's record once,
/// before any pass, and only when it changed; passes read the records by slot. The CPU keeps a
/// mirror of every record, which is also the motion history: a record's previous world is the
/// mirror's world before this frame wrote it.
class InstanceTable
{
	/// A slot no record holds.
	public const uint32 cNoSlot = 0xFFFFFFFF;
	/// A scene not extracted for this many frames drops its slots (an editor page closed, a run's
	/// scene gone); one extracted again later starts over, its first frame without motion.
	public const uint32 cSceneDropFrames = 120;
	/// Above this many runs of changed slots, one copy covers them all, from the first to the
	/// last: scattered changes would otherwise record a copy each.
	public const uint32 cMaxCopyRuns = 64;
	public const uint32 cInitialSlots = 1024;

	private struct Entry
	{
		public uint32 Slot = cNoSlot;
		/// The entity's, so another entity that takes its index gets its own slot.
		public uint32 Generation = 0;
		/// The frame that last wrote it.
		public uint64 SeenFrame = 0;

		public this() {}
	}

	private class SceneSlots
	{
		/// By entity index.
		public List<Entry> Entries = new .() ~ delete _;
		public uint64 WrittenFrame = 0;
	}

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
	private BufferHandle mBuffer = .Invalid;
	private uint32 mCapacity = 0;
	private uint32 mGeneration = 0;
	/// Slots ever handed out; the free ones are in mFreeSlots.
	private uint32 mUsed = 0;
	private uint32 mFrameIndex = 0;
	private uint64 mFrame = 0;
	/// Every slot's record, as the table holds it after Upload.
	private List<MeshInstanceData> mMirror = new .() ~ delete _;
	/// By slot: the frame that last wrote it (nought: never).
	private List<uint64> mChangedFrame = new .() ~ delete _;
	/// By slot: whether its previous world equals its world, so it needs no write until it moves.
	private List<bool> mSettled = new .() ~ delete _;
	private List<uint32> mFreeSlots = new .() ~ delete _;
	/// This frame's slots for items with no entity.
	private List<uint32> mFrameSlots = new .() ~ delete _;
	/// The slots this frame wrote, in the order it wrote them.
	private List<uint32> mChanged = new .() ~ delete _;
	/// This frame's staging, the changed records in that order; null until the first change.
	private MeshInstanceData* mStaged = null;
	private uint64 mStagedOffset = 0;
	/// The room this frame's staging has.
	private uint32 mStagingSlots = 0;
	/// The staging could not take them all: the copy comes from the mirror.
	private bool mStagingOverflow = false;
	/// By scene serial.
	private Dictionary<uint64, SceneSlots> mScenes = new .() ~ DeleteDictionaryAndValues!(_);
	/// The scene the last Write found, kept for the next.
	private uint64 mLastScene = uint64.MaxValue;
	private SceneSlots mLastSceneSlots = null;
	private InstanceTableFrameStats mStats = .();

	public this(IDevice device, uint32 framesInFlight)
	{
		mDevice = device;
		mStaging = new .(device, framesInFlight, (uint64)sizeof(MeshInstanceData), .CopySrc,
			"mesh.instances.staging");
	}

	public ~this()
	{
		if (mBuffer.IsValid)
			mDevice.DestroyBuffer(ref mBuffer);
	}

	/// A frame begins: the slots last frame gave items with no entity are free again.
	public void BeginFrame(uint32 frameIndex)
	{
		mFrame++;
		mFrameIndex = frameIndex;
		for (let slot in mFrameSlots)
			FreeSlot(slot);
		mFrameSlots.Clear();
		mChanged.Clear();
		mStats = .();
		// This frame's staging: room for every live slot to change, and some new ones. It is
		// mapped on the first change, so a frame at rest maps nothing.
		mStagingSlots = Math.Max(mUsed + mUsed / 8 + 64, cInitialSlots);
		mStaged = null;
		mStagedOffset = 0;
		mStagingOverflow = !mStaging.Reserve(mStagingSlots);
		mStaging.BeginFrame(frameIndex);
	}

	/// The slot of the item's entity in `scene`, its record brought up to date: written when its
	/// world or tint moved, or when its previous world catches up the frame after. An entity
	/// written once already this frame (a mesh split into items by category) keeps what the first
	/// write made. An item with no entity (`entityId` nought) takes a slot for this frame alone.
	public uint32 Write(uint64 scene, uint64 entityId, Float4x4 world, Color tint)
	{
		if (entityId == 0)
		{
			let slot = AllocateSlot();
			mFrameSlots.Add(slot);
			Put(slot, .(world, world, tint), true);
			return slot;
		}
		let slots = SceneOf(scene);
		// The identifier is a generation and an index; the index is the low half.
		let index = (int)(uint32)entityId;
		let generation = (uint32)(entityId >> 32);
		while (slots.Entries.Count <= index)
			slots.Entries.Add(.());
		var entry = ref slots.Entries[index];
		if ((entry.Slot != cNoSlot) && (entry.Generation == generation) && (entry.SeenFrame == mFrame))
			return entry.Slot;
		entry.SeenFrame = mFrame;
		if ((entry.Slot == cNoSlot) || (entry.Generation != generation))
		{
			if (entry.Slot != cNoSlot)
				FreeSlot(entry.Slot); // another entity held this index
			entry.Slot = AllocateSlot();
			entry.Generation = generation;
			Put(entry.Slot, .(world, world, tint), true); // no motion on its first frame
			return entry.Slot;
		}
		// The common case, a mesh at rest, costs one compare of what the item carries: nothing is
		// built. A mesh that stopped writes once more, as its previous world catches up.
		let kept = &mMirror[entry.Slot];
		var newWorld = world;
		var newTint = tint;
		let sameWorld = Internal.MemCmp(&kept.World, &newWorld, sizeof(Float4x4)) == 0;
		if (sameWorld && (Internal.MemCmp(&kept.Tint, &newTint, sizeof(Color)) == 0))
		{
			if (!mSettled[entry.Slot])
				Put(entry.Slot, .(world, world, tint), true);
			return entry.Slot;
		}
		Put(entry.Slot, .(world, kept.World, tint), sameWorld);
		return entry.Slot;
	}

	/// Once every scene of the frame is written: frees the slots of entities a written scene no
	/// longer drew (destroyed, hidden, inactive), and drops the scenes not written for
	/// cSceneDropFrames. A scene not written this frame (a hidden editor page) keeps its slots.
	public void EndScenes()
	{
		List<uint64> dropped = scope .();
		for (let (scene, slots) in mScenes)
		{
			if (slots.WrittenFrame == mFrame)
			{
				for (var entry in ref slots.Entries)
				{
					if ((entry.Slot != cNoSlot) && (entry.SeenFrame != mFrame))
					{
						FreeSlot(entry.Slot);
						entry = .();
					}
				}
			}
			else if ((mFrame - slots.WrittenFrame) > cSceneDropFrames)
			{
				for (let entry in slots.Entries)
				{
					if (entry.Slot != cNoSlot)
						FreeSlot(entry.Slot);
				}
				dropped.Add(scene);
			}
		}
		for (let scene in dropped)
		{
			if (mScenes.GetAndRemove(scene) case .Ok(let pair))
				delete pair.value;
		}
		mLastScene = uint64.MaxValue;
		mLastSceneSlots = null;
	}

	/// Copies this frame's changed records into the table through the staging ring, between a
	/// transition from shader reads to the copy and back: the table is one region every frame
	/// writes, and an earlier frame's passes may still be reading it on the GPU. A frame with
	/// nothing changed records nothing. A table outgrown is made again, larger, and filled whole.
	public void Upload(ICommandEncoder encoder)
	{
		// Whatever was staged is flushed and unmapped however the upload ends.
		defer mStaging.EndFrame();
		let grow = !mBuffer.IsValid || (mUsed > mCapacity);
		if (grow)
		{
			if (!Grow())
				return;
			mStats.Grew = true;
		}
		if (!grow && mChanged.IsEmpty)
			return;
		// The changed records were staged in the order they changed, which follows the items and
		// so mostly the slots: consecutive slots copy as one run, straight from staging.
		if (!grow && !mStagingOverflow && (mStaged != null))
		{
			List<Run> runs = scope .();
			for (int k < mChanged.Count)
			{
				let slot = mChanged[k];
				if (!runs.IsEmpty && ((runs.Back.First + runs.Back.Count) == slot))
					runs.Back.Count++;
				else
					runs.Add(.(slot, 1, (uint32)k));
			}
			if (runs.Count <= cMaxCopyRuns)
			{
				BeginCopy(encoder, false);
				for (let run in runs)
					CopyRun(encoder, run, mStagedOffset + (uint64)run.Staged * (uint64)sizeof(MeshInstanceData));
				EndCopy(encoder);
				mStats.Staged = true;
				return;
			}
		}
		CopyFromMirror(encoder, grow);
	}

	/// The table the passes bind (whole, as `Instances`); made again when it grows.
	public BufferHandle Buffer => mBuffer;
	/// Moves each time the table is made again, so a bind group over it is made again too.
	public uint32 Generation => mGeneration;
	public uint32 Capacity => mCapacity;
	/// Slots handed out and not freed.
	public uint32 LiveSlots => mUsed - (uint32)mFreeSlots.Count;
	/// The record a slot holds, as the mirror has it (what the table holds after Upload).
	public MeshInstanceData Record(uint32 slot) => mMirror[slot];
	public InstanceTableFrameStats FrameStats => mStats;

	private SceneSlots SceneOf(uint64 scene)
	{
		if ((scene != mLastScene) || (mLastSceneSlots == null))
		{
			if (!mScenes.TryGetValue(scene, out mLastSceneSlots))
			{
				mLastSceneSlots = new SceneSlots();
				mScenes[scene] = mLastSceneSlots;
			}
			mLastScene = scene;
		}
		mLastSceneSlots.WrittenFrame = mFrame;
		return mLastSceneSlots;
	}

	private uint32 AllocateSlot()
	{
		if (!mFreeSlots.IsEmpty)
			return mFreeSlots.PopBack();
		let slot = mUsed++;
		mMirror.Add(.());
		mChangedFrame.Add(0);
		mSettled.Add(false);
		return slot;
	}

	private void FreeSlot(uint32 slot) => mFreeSlots.Add(slot);

	/// Writes a changed record into the mirror and stages it for this frame's copy. `settled`:
	/// its previous world equals its world, so it needs no write until it moves again.
	private void Put(uint32 slot, MeshInstanceData record, bool settled)
	{
		mMirror[slot] = record;
		mSettled[slot] = settled;
		if (mChangedFrame[slot] == mFrame)
		{
			mStagingOverflow = true; // a second write to one slot this frame: copy from the mirror
			return;
		}
		mChangedFrame[slot] = mFrame;
		let order = (uint32)mChanged.Count;
		mChanged.Add(slot);
		mStats.Written++;
		if (mStagingOverflow)
			return;
		if (mStaged == null)
		{
			let range = mStaging.AllocateRange(mStagingSlots);
			if (!range.Ok)
			{
				mStagingOverflow = true;
				return;
			}
			mStaged = (MeshInstanceData*)range.Ptr;
			mStagedOffset = range.ByteOffset;
		}
		if (order >= mStagingSlots)
		{
			mStagingOverflow = true; // more changed than staged room: copy from the mirror
			return;
		}
		mStaged[order] = record;
	}

	private void BeginCopy(ICommandEncoder encoder, bool fresh)
	{
		encoder.TransitionBuffer(mBuffer, fresh ? .Undefined : .ShaderRead, .CopyDst);
		mStats.Transitions++;
	}

	private void EndCopy(ICommandEncoder encoder)
	{
		encoder.TransitionBuffer(mBuffer, .CopyDst, .ShaderRead);
		mStats.Transitions++;
	}

	private void CopyRun(ICommandEncoder encoder, Run run, uint64 stagingOffset)
	{
		let bytes = (uint64)run.Count * (uint64)sizeof(MeshInstanceData);
		encoder.CopyBufferToBuffer(mStaging.Buffer, stagingOffset, mBuffer,
			(uint64)run.First * (uint64)sizeof(MeshInstanceData), bytes);
		mStats.Copies++;
		mStats.Bytes += bytes;
	}

	/// The fallback: the runs (the whole used range after a growth, else the changed slots in
	/// order, neighbours merged, or one span over them when they scatter) staged again from the
	/// mirror, in a region of their own.
	private void CopyFromMirror(ICommandEncoder encoder, bool grow)
	{
		List<Run> runs = scope .();
		if (grow)
		{
			if (mUsed > 0)
				runs.Add(.(0, mUsed));
		}
		else
		{
			mChanged.Sort();
			for (let slot in mChanged)
			{
				if (!runs.IsEmpty && ((runs.Back.First + runs.Back.Count) == slot))
					runs.Back.Count++;
				else if (runs.IsEmpty || ((runs.Back.First + runs.Back.Count) < slot))
					runs.Add(.(slot, 1));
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
		for (let run in runs)
			total += run.Count;
		// A new region: what was staged as it changed is not used. The ring is closed first, as
		// growing it remakes its buffer.
		mStaging.EndFrame();
		if (!mStaging.Reserve(Math.Max(total, cInitialSlots)))
			return;
		mStaging.BeginFrame(mFrameIndex);
		let staged = mStaging.AllocateRange(total);
		if (!staged.Ok)
			return;
		let stride = (uint64)sizeof(MeshInstanceData);
		BeginCopy(encoder, grow);
		uint32 cursor = 0;
		for (let run in runs)
		{
			Internal.MemCpy((uint8*)staged.Ptr + (int)((uint64)cursor * stride), &mMirror[run.First],
				(int)((uint64)run.Count * stride));
			CopyRun(encoder, run, (uint64)staged.ByteOffset + (uint64)cursor * stride);
			cursor += run.Count;
		}
		EndCopy(encoder);
	}

	private bool Grow()
	{
		var capacity = Math.Max(mCapacity, cInitialSlots);
		while (capacity < mUsed)
			capacity *= 2;
		if (mBuffer.IsValid)
			mDevice.DestroyBuffer(ref mBuffer); // the device keeps it while frames in flight read it
		var desc = BufferDesc();
		desc.Size = (uint64)capacity * (uint64)sizeof(MeshInstanceData);
		desc.Usage = .StorageRead | .CopyDst;
		desc.Memory = .GpuOnly;
		desc.Label = "mesh.instances";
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
