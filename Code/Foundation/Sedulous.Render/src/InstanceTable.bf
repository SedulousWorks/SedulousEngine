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
	/// Staging records copied per job when a frame stages enough to split.
	private const uint32 cStagePieceRecords = 4096;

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
	}

	/// What Claim found for an item: its slot, and whether its record is still to be brought up
	/// to date (Refresh). A new slot's record is written by Claim; an entity met already this
	/// frame (a mesh split into items by category) keeps what its first item made.
	public struct Claimed
	{
		public uint32 Slot;
		public bool Refresh;

		public this(uint32 slot, bool refresh)
		{
			Slot = slot;
			Refresh = refresh;
		}
	}

	/// The slot of the item's entity in `scene`: a new one when the entity has none or another
	/// entity held its index, written at once with no motion on its first frame. An item with no
	/// entity (`entityId` nought) takes a slot for this frame alone. Serial: it hands out slots.
	public Claimed Claim(uint64 scene, uint64 entityId, Float4x4 world, Color tint)
	{
		if (entityId == 0)
		{
			let slot = AllocateSlot();
			mFrameSlots.Add(slot);
			Set(slot, .(world, world, tint), true);
			MarkChanged(slot);
			return .(slot, false);
		}
		let slots = SceneOf(scene);
		// The identifier is a generation and an index; the index is the low half.
		let index = (int)(uint32)entityId;
		let generation = (uint32)(entityId >> 32);
		while (slots.Entries.Count <= index)
			slots.Entries.Add(.());
		var entry = ref slots.Entries[index];
		if ((entry.Slot != cNoSlot) && (entry.Generation == generation) && (entry.SeenFrame == mFrame))
			return .(entry.Slot, false);
		entry.SeenFrame = mFrame;
		if ((entry.Slot == cNoSlot) || (entry.Generation != generation))
		{
			if (entry.Slot != cNoSlot)
				FreeSlot(entry.Slot); // another entity held this index
			entry.Slot = AllocateSlot();
			entry.Generation = generation;
			Set(entry.Slot, .(world, world, tint), true); // no motion on its first frame
			MarkChanged(entry.Slot);
			return .(entry.Slot, false);
		}
		return .(entry.Slot, true);
	}

	/// Brings a claimed slot's record up to date: written when its world or tint moved, or once
	/// more as its previous world catches up; true when it was written (MarkChanged it, in item
	/// order). A mesh at rest costs one compare of what it carries, and nothing is built. Touches
	/// only that slot's record, so distinct slots refresh on any threads at once.
	public bool Refresh(uint32 slot, Float4x4 world, Color tint)
	{
		let kept = &mMirror[slot];
		var newWorld = world;
		var newTint = tint;
		let sameWorld = Internal.MemCmp(&kept.World, &newWorld, sizeof(Float4x4)) == 0;
		if (sameWorld && (Internal.MemCmp(&kept.Tint, &newTint, sizeof(Color)) == 0))
		{
			if (mSettled[slot])
				return false;
			Set(slot, .(world, world, tint), true);
			return true;
		}
		Set(slot, .(world, kept.World, tint), sameWorld);
		return true;
	}

	/// Adds a written slot to this frame's copy, once. Serial; the order given is the order the
	/// slots are copied in, so items in slot order make few runs.
	public void MarkChanged(uint32 slot)
	{
		if (mChangedFrame[slot] == mFrame)
			return;
		mChangedFrame[slot] = mFrame;
		mChanged.Add(slot);
		mStats.Written++;
	}

	/// Claim, Refresh and MarkChanged in one, for one item at a time.
	public uint32 Write(uint64 scene, uint64 entityId, Float4x4 world, Color tint)
	{
		let claimed = Claim(scene, entityId, world, tint);
		if (claimed.Refresh && Refresh(claimed.Slot, world, tint))
			MarkChanged(claimed.Slot);
		return claimed.Slot;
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
		// The runs to copy: the whole used range after a growth, else the changed slots in the
		// order they were marked (items in slot order make few runs), neighbours merged, or one
		// span over them all when they scatter too far.
		List<Run> runs = scope .();
		if (grow)
		{
			if (mUsed > 0)
				runs.Add(.(0, mUsed));
		}
		else
		{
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
		mStaging.BeginFrame(mFrameIndex);
		let staged = mStaging.AllocateRange(total);
		if (!staged.Ok)
			return;
		StageRecords(runs, (MeshInstanceData*)staged.Ptr, total);
		let stride = (uint64)sizeof(MeshInstanceData);
		encoder.TransitionBuffer(mBuffer, grow ? .Undefined : .ShaderRead, .CopyDst);
		mStats.Transitions++;
		for (let run in runs)
		{
			let bytes = (uint64)run.Count * stride;
			encoder.CopyBufferToBuffer(mStaging.Buffer, (uint64)staged.ByteOffset + (uint64)run.Staged * stride,
				mBuffer, (uint64)run.First * stride, bytes);
			mStats.Copies++;
			mStats.Bytes += bytes;
		}
		encoder.TransitionBuffer(mBuffer, .CopyDst, .ShaderRead);
		mStats.Transitions++;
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

	/// A record into the mirror. `settled`: its previous world equals its world, so it needs no
	/// write until it moves again.
	private void Set(uint32 slot, MeshInstanceData record, bool settled)
	{
		mMirror[slot] = record;
		mSettled[slot] = settled;
	}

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

	/// The runs' records from the mirror into staging, in pieces the job system copies at once
	/// when there are enough of them: a frame where every mesh moved stages megabytes.
	private void StageRecords(List<Run> runs, MeshInstanceData* staged, uint32 total)
	{
		if ((total < 2 * cStagePieceRecords) || !HasGlobalJobSystem())
		{
			for (let run in runs)
				StageRange(staged, run);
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
		GlobalJobs().ParallelFor((int32)pieces.Count, scope [&] (i) => StageRange(staged, pieces[i]), 1);
	}

	private void StageRange(MeshInstanceData* staged, Run run)
	{
		Internal.MemCpy(staged + run.Staged, &mMirror[run.First], (int)run.Count * sizeof(MeshInstanceData));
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
