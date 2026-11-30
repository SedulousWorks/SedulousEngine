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
		public uint32 First;
		public uint32 Count;

		public this(uint32 first, uint32 count)
		{
			First = first;
			Count = count;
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
	private List<uint32> mFreeSlots = new .() ~ delete _;
	/// This frame's slots for items with no entity.
	private List<uint32> mFrameSlots = new .() ~ delete _;
	/// The slots this frame wrote.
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
			Store(slot, .(world, world, tint));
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
		bool fresh = false;
		if ((entry.Slot == cNoSlot) || (entry.Generation != generation))
		{
			if (entry.Slot != cNoSlot)
				FreeSlot(entry.Slot); // another entity held this index
			entry.Slot = AllocateSlot();
			entry.Generation = generation;
			fresh = true;
		}
		entry.SeenFrame = mFrame;
		let previous = fresh ? world : mMirror[entry.Slot].World;
		Store(entry.Slot, .(world, previous, tint));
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
		let grow = !mBuffer.IsValid || (mUsed > mCapacity);
		if (grow)
		{
			if (!Grow())
				return;
			mStats.Grew = true;
		}
		if (!grow && mChanged.IsEmpty)
			return;
		// The runs to copy: the whole used range after a growth, else the changed slots in
		// order, neighbours merged, or one span over them all when they scatter too far.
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
				else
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
		if (!mStaging.Reserve(Math.Max(total, cInitialSlots)))
			return;
		mStaging.BeginFrame(mFrameIndex);
		let staged = mStaging.AllocateRange(total);
		if (!staged.Ok)
		{
			mStaging.EndFrame();
			return;
		}
		let stride = (uint64)sizeof(MeshInstanceData);
		encoder.TransitionBuffer(mBuffer, grow ? .Undefined : .ShaderRead, .CopyDst);
		mStats.Transitions++;
		uint32 cursor = 0;
		for (let run in runs)
		{
			let bytes = (uint64)run.Count * stride;
			Internal.MemCpy((uint8*)staged.Ptr + (int)((uint64)cursor * stride), &mMirror[run.First], (int)bytes);
			encoder.CopyBufferToBuffer(mStaging.Buffer, staged.ByteOffset + (uint64)cursor * stride, mBuffer,
				(uint64)run.First * stride, bytes);
			cursor += run.Count;
			mStats.Copies++;
			mStats.Bytes += bytes;
		}
		mStaging.EndFrame();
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
		return slot;
	}

	private void FreeSlot(uint32 slot) => mFreeSlots.Add(slot);

	/// Writes the record into the mirror and marks the slot for this frame's copy, when it
	/// changed.
	private void Store(uint32 slot, MeshInstanceData record)
	{
		var record;
		if ((mChangedFrame[slot] != 0) && (Internal.MemCmp(&mMirror[slot], &record, sizeof(MeshInstanceData)) == 0))
			return;
		mMirror[slot] = record;
		if (mChangedFrame[slot] != mFrame)
		{
			mChangedFrame[slot] = mFrame;
			mChanged.Add(slot);
			mStats.Written++;
		}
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
