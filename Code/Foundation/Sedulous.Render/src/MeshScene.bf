using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;

namespace Sedulous.Render;

/// What a scene's meshes draw, kept between frames and changed by calls, not rebuilt from the
/// scene every frame.
///
/// It holds objects and batches. An object is one mesh at one transform, reached by a handle
/// (index and generation) its feeder keeps; its culling data sits in flat lists by index, apart
/// from the rest. A batch is every object drawing with the same mesh, the same materials, the same
/// category and the same skinned and faded flags, compared exactly. An object with material
/// overrides is a batch of one, and stays in it while it keeps overrides, whatever their values;
/// the scene keeps a copy of them, names and all. A batch keeps its mesh and materials by reference, BORROWED: whoever feeds the
/// scene keeps them alive while an object draws with them. A skinned object's pose (SetPose) is
/// its animator's palettes, BORROWED for the frame: its feeder gives it again every frame the
/// scene is drawn, before the frame's upload reads it.
///
/// Each batch owns a contiguous range of instance slots, its members packed at the front, so a
/// batch whose members are all visible draws its range directly. A batch that fills its range
/// moves to one twice the size, one that falls below a quarter moves to one half the size, and
/// freed ranges merge with their free neighbours; when free ranges pass half the slots in use,
/// Compact moves the batches down. Every record a call changes is listed once for the frame's
/// upload.
///
/// It knows nothing of the scene: its feeder turns scene changes into calls.
class MeshScene
{
	/// No batch.
	public const uint32 cNoBatch = 0xFFFFFFFF;
	/// The smallest range a batch is given.
	public const uint32 cMinRange = 4;
	/// Below this many placements SetTransforms stays on the calling thread.
	public const uint32 cParallelPlacements = 256;

	private struct ObjectState
	{
		public uint32 Generation = 0;
		public bool Alive = false;
		public bool Visible = true;
		public uint32 Batch = cNoBatch;
		/// Its place in the batch's members.
		public uint32 Member = 0;
		public Float4x4 World = .Identity();
		public AABB LocalBounds = .();
		public Color Tint = .(1.0f, 1.0f, 1.0f, 1.0f);
		/// Its materials span is not kept (the batch holds the materials); its overrides span reads
		/// the scene's own copy (mOverrides).
		public MeshObjectDescription Description = .();

		public this() {}
	}

	/// Kept when its batch empties and handed to the next batch made, its lists with it.
	private class BatchState
	{
		public bool Alive = false;
		public StaticMesh Mesh = null;
		public List<Material> Materials = new .() ~ delete _;
		public uint16 Category = RenderCategories.Opaque;
		public bool Skinned = false;
		public bool Faded = false;
		/// An object with overrides: its batch alone.
		public uint32 Alone = MeshObjectHandle.cNone;
		/// The hash of its key, which it is listed under while shared.
		public uint64 Key = 0;
		public uint32 FirstSlot = 0;
		public uint32 Capacity = 0;
		/// Object indices, in slot order.
		public List<uint32> Members = new .() ~ delete _;

		public void Reset()
		{
			Alive = false;
			Mesh = null;
			Materials.Clear();
			Category = RenderCategories.Opaque;
			Skinned = false;
			Faded = false;
			Alone = MeshObjectHandle.cNone;
			Key = 0;
			FirstSlot = 0;
			Capacity = 0;
			Members.Clear();
		}
	}

	/// SetTransforms' per-object state between its parallel and serial halves.
	private struct Placed
	{
		public Float4 Before;
		public uint32 Index;
		public uint32 Slot;
		public bool Live;
		public bool Caster;
		public bool WasMarked;
	}

	private struct SlotRange
	{
		public uint32 First;
		public uint32 Count;

		public this(uint32 first, uint32 count)
		{
			First = first;
			Count = count;
		}
	}

	private List<ObjectState> mObjects = new .() ~ delete _;
	private List<uint32> mFreeObjects = new .() ~ delete _;
	private List<Float4> mSpheres = new .() ~ delete _;
	private List<BatchState> mBatches = new .() ~ DeleteContainerAndItems!(_);
	private List<uint32> mFreeBatches = new .() ~ delete _;
	/// Shared batches by a hash of their key, each hash's batches compared exactly: finding an
	/// object's batch costs the few that share its hash, not every batch.
	private Dictionary<uint64, List<uint32>> mBatchesByKey = new .() ~ DeleteDictionaryAndValues!(_);
	/// By first slot, none adjacent.
	private List<SlotRange> mFreeRanges = new .() ~ delete _;
	private List<MeshInstanceData> mRecords = new .() ~ delete _;
	private List<bool> mSlotChanged = new .() ~ delete _;
	private List<uint32> mChanged = new .() ~ delete _;
	/// Object indices whose previous world catches up next frame.
	private List<uint32> mMovedThisFrame = new .() ~ delete _;
	private List<uint32> mMovedLastFrame = new .() ~ delete _;
	/// By object index, the few that have them: copies of their overrides, the names owned here.
	private Dictionary<uint32, List<MaterialPropertyOverride>> mOverrides = new .() ~ delete _;
	/// By object index.
	private List<MeshPose> mPoses = new .() ~ delete _;
	/// The object indices with a pose.
	private List<uint32> mPosed = new .() ~ delete _;
	/// CasterChanges.
	private List<Float4> mCasterChanges = new .() ~ delete _;
	/// WorldBoxes, by object index.
	private List<AABB> mBoxes = new .() ~ delete _;
	/// Casters, by object index.
	private List<uint8> mCasters = new .() ~ delete _;
	/// SetTransforms' scratch.
	private List<Placed> mPlaced = new .() ~ delete _;
	private uint32 mSpan = 0;
	private uint32 mLiveObjects = 0;
	private uint32 mLiveBatches = 0;

	public ~this()
	{
		for (let kept in mOverrides.Values)
			FreeOverrides(kept);
	}

	/// Whether any of a batch's slots draws in `category` (an unset slot draws as slot 0), as
	/// extraction splits a mesh into an item per category its slots draw in.
	public static bool BatchDrawsIn(MeshBatchView batch, uint16 category)
	{
		let first = batch.Materials.IsEmpty ? null : batch.Materials[0];
		let fade = batch.Faded ? 1.0f : 0.0f;
		for (let slot in batch.Materials)
		{
			if (RenderCategories.MeshSlotCategory((slot != null) ? slot : first, fade) == category)
				return true;
		}
		return batch.Materials.IsEmpty && (category == batch.Category);
	}

	/// Whether a batch's slots draw in more than one category (a pane's glass blended, its frame
	/// opaque): each category's draw then takes only its own slots' submeshes.
	public static bool BatchSplitsCategories(MeshBatchView batch)
	{
		let first = batch.Materials.IsEmpty ? null : batch.Materials[0];
		let fade = batch.Faded ? 1.0f : 0.0f;
		for (let slot in batch.Materials)
		{
			if (RenderCategories.MeshSlotCategory((slot != null) ? slot : first, fade) != batch.Category)
				return true;
		}
		return false;
	}

	/// Whether the batch path draws a batch's members (the camera views' opaque and masked plain
	/// meshes, faded or not, with overrides of their own or not, and the opaque and masked slots of
	/// a mesh split by category), skinned or not. The item path draws everything else (a split
	/// mesh's blended slots among it), and leaves out exactly the items DrawnFromMeshScene names, so
	/// nothing is drawn twice or missed.
	public static bool BatchPathDraws(MeshBatchView batch)
	{
		return BatchDrawsIn(batch, RenderCategories.Opaque) || BatchDrawsIn(batch, RenderCategories.Masked);
	}

	/// The same, asked of an extracted item: a plain mesh's item (or one category's item of a split
	/// mesh) drawn opaque or masked.
	public static bool DrawnFromMeshScene(RenderData item)
	{
		if (item.Kind != .Mesh)
			return false;
		let mesh = (MeshRenderData)item;
		return !mesh.MultiMesh
			&& ((mesh.Category == RenderCategories.Opaque) || (mesh.Category == RenderCategories.Masked));
	}

	// ---- changes ----

	/// Adds an object; a null mesh or no material is refused (an unassigned handle).
	public MeshObjectHandle Add(MeshObjectDescription description, Float4x4 world, AABB localBounds)
	{
		if ((description.Mesh == null) || description.Materials.IsEmpty)
			return .();
		uint32 index;
		if (!mFreeObjects.IsEmpty)
		{
			index = mFreeObjects.PopBack();
		}
		else
		{
			index = (uint32)mObjects.Count;
			mObjects.Add(.());
			mSpheres.Add(.(0.0f, 0.0f, 0.0f, -1.0f));
			mPoses.Add(.());
			mBoxes.Add(AABB.Empty());
			mCasters.Add(0);
		}
		var state = ref mObjects[(int)index];
		state.Alive = true;
		state.Visible = true;
		state.World = world;
		state.LocalBounds = localBounds;
		KeepDescription(index, description);
		state.Tint = description.Color;
		mLiveObjects++;
		Join(index, FindOrMakeBatch(description, index));
		UpdateSphere(index);
		return .(index, mObjects[(int)index].Generation);
	}

	/// Moves an object: its culling data and its record. The record's previous world is the world
	/// it had, and catches up at the next BeginFrame.
	public void SetTransform(MeshObjectHandle handle, Float4x4 world, AABB localBounds)
	{
		if (!Live(handle))
			return;
		var state = ref mObjects[(int)handle.Index];
		let previous = state.World;
		state.World = world;
		state.LocalBounds = localBounds;
		UpdateSphere(handle.Index);
		WriteRecord(handle.Index, previous);
		mMovedThisFrame.Add(handle.Index); // its previous world catches up next frame
	}

	/// The same for many objects at once (a frame's moved and skinned meshes), each object at most
	/// once: the per-object work runs across the job system when there is enough of it. Each job
	/// writes only its own object's state, sphere, box, caster flag, record and changed mark (an
	/// object's slot is its own); the lists every object shares (the changed slots, the caster
	/// changes, the moved) are appended afterwards on the calling thread, in placement order.
	public void SetTransforms(Span<MeshPlacement> placements)
	{
		let count = (int32)placements.Length;
		mPlaced.Count = count;
		if ((count >= (int32)cParallelPlacements) && HasGlobalJobSystem())
		{
			GlobalJobs().ParallelFor(count, scope [&] (k) => PlaceOne(placements[k], ref mPlaced[k]));
		}
		else
		{
			for (int32 k < count)
				PlaceOne(placements[k], ref mPlaced[k]);
		}
		for (let placed in mPlaced)
		{
			if (!placed.Live)
				continue;
			if (!placed.WasMarked)
				mChanged.Add(placed.Slot);
			NoteCasterChange(placed.Caster, placed.Before, mSpheres[(int)placed.Index]);
			mMovedThisFrame.Add(placed.Index);
		}
	}

	/// Anything but the transform; may move the object to another batch. A description that
	/// changes nothing does nothing.
	public void Set(MeshObjectHandle handle, MeshObjectDescription description)
	{
		if (!Live(handle) || (description.Mesh == null) || description.Materials.IsEmpty)
			return;
		var state = ref mObjects[(int)handle.Index];
		let current = mBatches[(int)state.Batch];
		// An object with overrides stays in its own batch while it keeps them; one without stays in
		// its shared one.
		let alone = !description.Overrides.IsEmpty;
		let sameBatch = (alone ? (current.Alone == handle.Index) : (current.Alone == MeshObjectHandle.cNone)) &&
			SameKey(current, description);
		let sameRecord = state.Tint == description.Color;
		let wasCaster = CastsFromBatches(handle.Index);
		KeepDescription(handle.Index, description);
		state.Tint = description.Color;
		if (!sameBatch)
		{
			Leave(handle.Index);
			Join(handle.Index, FindOrMakeBatch(description, handle.Index)); // writes its record in its new slot
		}
		else if (!sameRecord)
		{
			WriteRecord(handle.Index, mRecords[(int)current.FirstSlot + (int)state.Member].PrevWorld);
		}
		// A caster no longer (a material gone to glass, shadows turned off), or newly one: its
		// shadow leaves or comes.
		let isCaster = CastsFromBatches(handle.Index);
		mCasters[(int)handle.Index] = (uint8)(isCaster ? 1 : 0);
		if (wasCaster != isCaster)
		{
			let none = Float4(0.0f, 0.0f, 0.0f, -1.0f);
			NoteCasterChange(true, wasCaster ? mSpheres[(int)handle.Index] : none, isCaster ? mSpheres[(int)handle.Index] : none);
		}
	}

	/// Its entity's effective activity: a hidden object keeps its batch and its slot, and is
	/// culled always.
	public void SetVisible(MeshObjectHandle handle, bool visible)
	{
		if (!Live(handle) || (mObjects[(int)handle.Index].Visible == visible))
			return;
		mObjects[(int)handle.Index].Visible = visible;
		UpdateSphere(handle.Index);
	}

	/// A skinned object's pose, given every frame it is drawn (its palettes are the frame's); an
	/// empty pose takes it off the posed list. A stale handle poses nothing.
	public void SetPose(MeshObjectHandle handle, MeshPose pose)
	{
		if (!Live(handle))
			return;
		var kept = ref mPoses[(int)handle.Index];
		let was = kept.Current != null;
		let posed = (pose.Current != null) && (pose.BoneCount > 0);
		kept = posed ? pose : .();
		if (posed && !was)
		{
			mPosed.Add(handle.Index);
		}
		else if (!posed && was)
		{
			let at = mPosed.IndexOf(handle.Index);
			if (at >= 0)
				mPosed.RemoveAtFast(at);
		}
	}

	public void Remove(MeshObjectHandle handle)
	{
		if (!Live(handle))
			return;
		let caster = CastsFromBatches(handle.Index);
		let before = mSpheres[(int)handle.Index];
		Leave(handle.Index);
		SetPose(handle, .()); // off the posed list, while the handle still names it
		var state = ref mObjects[(int)handle.Index];
		state.Alive = false;
		state.Generation++;
		state.Description = .();
		if (mOverrides.GetAndRemove(handle.Index) case .Ok(let pair))
			FreeOverrides(pair.value);
		mSpheres[(int)handle.Index] = .(0.0f, 0.0f, 0.0f, -1.0f);
		mBoxes[(int)handle.Index] = AABB.Empty();
		mCasters[(int)handle.Index] = 0;
		NoteCasterChange(caster, before, mSpheres[(int)handle.Index]); // its shadow leaves
		mFreeObjects.Add(handle.Index);
		mLiveObjects--;
	}

	/// A frame begins: the objects moved in the last one have their previous world caught up
	/// (their records are listed once more), and the changed list starts empty.
	public void BeginFrame()
	{
		mCasterChanges.Clear(); // last frame's, read by last frame's shadows
		for (let slot in mChanged)
		{
			if (slot < (uint32)mSlotChanged.Count)
				mSlotChanged[(int)slot] = false;
		}
		mChanged.Clear();
		let emptied = mMovedLastFrame;
		mMovedLastFrame = mMovedThisFrame;
		mMovedThisFrame = emptied;
		mMovedThisFrame.Clear();
		// Last frame's moves: the record's previous world catches up to its world, so the motion
		// vector is nought again once the object rests.
		for (let index in mMovedLastFrame)
		{
			if ((index < (uint32)mObjects.Count) && mObjects[(int)index].Alive)
				WriteRecord(index, mObjects[(int)index].World);
		}
	}

	// ---- reads ----

	public bool IsValid(MeshObjectHandle handle) => Live(handle);

	public uint32 ObjectCount => mLiveObjects;
	public uint32 BatchCount => mLiveBatches;

	/// Per object index: xyz the world centre, w the radius, negative for no object or a hidden
	/// one (never visible).
	public Span<Float4> Spheres => .(mSpheres.Ptr, mSpheres.Count);

	/// Each object's world box by index, as extraction gives an item (empty when hidden or none):
	/// what shadows land on, which the cascades fit to.
	public Span<AABB> WorldBoxes => .(mBoxes.Ptr, mBoxes.Count);

	/// Whether each object (by index) casts a shadow from the batches: shadows on, and a batch the
	/// batch path draws (a mesh all blended casts none). 1 or 0.
	public Span<uint8> Casters => .(mCasters.Ptr, mCasters.Count);

	/// This frame's shadow casters that appeared, moved or went (since BeginFrame): each one's
	/// sphere before and after, whichever it had. Cached shadows redraw what these touch.
	public Span<Float4> CasterChanges => .(mCasterChanges.Ptr, mCasterChanges.Count);

	public uint32 BatchOf(MeshObjectHandle handle) => Live(handle) ? mObjects[(int)handle.Index].Batch : cNoBatch;

	public uint32 SlotOf(MeshObjectHandle handle)
	{
		if (!Live(handle))
			return InstanceTable.cNoSlot;
		let state = mObjects[(int)handle.Index];
		return mBatches[(int)state.Batch].FirstSlot + state.Member;
	}

	public bool IsBatch(uint32 batch) => (batch < (uint32)mBatches.Count) && mBatches[(int)batch].Alive;

	/// One past the highest batch index (some below it may be free: IsBatch).
	public uint32 BatchIndexEnd => (uint32)mBatches.Count;

	/// An object's pose this frame (SetPose): empty when it has none.
	public MeshPose Pose(uint32 objectIndex) => mPoses[(int)objectIndex];

	/// The objects with a pose, whose bones the frame uploads.
	public Span<uint32> Posed => .(mPosed.Ptr, mPosed.Count);

	/// What an object was described with (its materials span is not kept: see the batch; its
	/// overrides span reads the scene's own copy, valid until the object is next set or removed).
	public MeshObjectDescription Description(uint32 objectIndex) => mObjects[(int)objectIndex].Description;

	public MeshBatchView Batch(uint32 batch)
	{
		if (!IsBatch(batch))
			return .();
		let state = mBatches[(int)batch];
		return .(state.Mesh, .(state.Materials.Ptr, state.Materials.Count), state.Category, state.Skinned,
			state.Faded, state.Alone != MeshObjectHandle.cNone, state.FirstSlot, (uint32)state.Members.Count, state.Capacity);
	}

	/// The object index at each of a batch's member slots, in slot order.
	public Span<uint32> BatchMembers(uint32 batch)
	{
		if (!IsBatch(batch))
			return .();
		let members = mBatches[(int)batch].Members;
		return .(members.Ptr, members.Count);
	}

	/// The instance records by slot.
	public Span<MeshInstanceData> Records => .(mRecords.Ptr, mRecords.Count);
	/// The slots changed since BeginFrame, each once.
	public Span<uint32> ChangedSlots => .(mChanged.Ptr, mChanged.Count);
	/// The slots the ranges span (in use and free).
	public uint32 SlotSpan => mSpan;

	/// Free slots inside the span, in ranges no batch holds.
	public uint32 FreeSlots
	{
		get
		{
			uint32 free = 0;
			for (let range in mFreeRanges)
				free += range.Count;
			return free;
		}
	}

	/// Moves every batch down to close the free ranges, in slot order, when the free slots pass
	/// half the slots in use. True when it moved any.
	public bool Compact()
	{
		let free = FreeSlots;
		if ((free == 0) || ((free * 2) <= (mSpan - free)))
			return false;
		// The live batches in slot order, each moved down to the end of the one before it: a move
		// goes only down, so the records are copied front to back without overwriting one not yet
		// read.
		let order = scope List<uint32>();
		for (uint32 b < (uint32)mBatches.Count)
		{
			if (mBatches[(int)b].Alive)
				order.Add(b);
		}
		order.Sort(scope (lhs, rhs) => mBatches[(int)lhs].FirstSlot <=> mBatches[(int)rhs].FirstSlot);
		uint32 cursor = 0;
		for (let b in order)
		{
			let batch = mBatches[(int)b];
			if (batch.FirstSlot != cursor)
			{
				for (uint32 k < (uint32)batch.Members.Count)
				{
					mRecords[(int)cursor + (int)k] = mRecords[(int)batch.FirstSlot + (int)k];
					MarkSlot(cursor + k);
				}
				batch.FirstSlot = cursor;
			}
			cursor += batch.Capacity;
		}
		mFreeRanges.Clear();
		mSpan = cursor;
		mRecords.Count = (int)mSpan;
		mSlotChanged.Count = (int)mSpan;
		// A slot listed as changed past the new span names nothing now.
		int kept = 0;
		for (int i < mChanged.Count)
		{
			if (mChanged[i] < mSpan)
				mChanged[kept++] = mChanged[i];
		}
		mChanged.Count = kept;
		return true;
	}

	// ---- inside ----

	private bool Live(MeshObjectHandle handle) =>
		(handle.Index < (uint32)mObjects.Count) && mObjects[(int)handle.Index].Alive &&
		(mObjects[(int)handle.Index].Generation == handle.Generation);

	/// Whether `description` draws in `batch`: the same mesh, the same material in every slot, the
	/// same category and the same skinned and faded flags, compared exactly.
	private static bool SameKey(BatchState batch, MeshObjectDescription description)
	{
		if ((batch.Mesh !== description.Mesh) || (batch.Category != description.Category) ||
			(batch.Skinned != description.Skinned) || (batch.Faded != (description.Fade > 0.0f)) ||
			(batch.Materials.Count != description.Materials.Length))
			return false;
		for (int i < batch.Materials.Count)
		{
			if (batch.Materials[i] !== description.Materials[i])
				return false;
		}
		return true;
	}

	/// A hash of what a batch is chosen by, over the mesh's and the materials' Uids: an address
	/// can be handed to another mesh once its own is freed.
	private static uint64 HashKey(MeshObjectDescription description)
	{
		var meshUid = description.Mesh.Uid;
		var hash = HashBytes(&meshUid, sizeof(uint64));
		uint64[3] rest = .((uint64)description.Category, description.Skinned ? 1UL : 0UL,
			(description.Fade > 0.0f) ? 1UL : 0UL);
		hash = HashBytes(&rest[0], 3 * sizeof(uint64), hash);
		for (let material in description.Materials)
		{
			uint64 materialUid = (material != null) ? material.Uid : 0UL;
			hash = HashBytes(&materialUid, sizeof(uint64), hash);
		}
		return hash;
	}

	private uint32 FindOrMakeBatch(MeshObjectDescription description, uint32 objectIndex)
	{
		let hash = HashKey(description);
		if (description.Overrides.IsEmpty)
		{
			if (mBatchesByKey.TryGetValue(hash, let candidates))
			{
				for (let candidate in candidates)
				{
					if (SameKey(mBatches[(int)candidate], description))
						return candidate;
				}
			}
		}
		uint32 b;
		BatchState batch;
		if (!mFreeBatches.IsEmpty)
		{
			b = mFreeBatches.PopBack();
			batch = mBatches[(int)b];
		}
		else
		{
			b = (uint32)mBatches.Count;
			batch = new BatchState();
			mBatches.Add(batch);
		}
		batch.Alive = true;
		batch.Mesh = description.Mesh;
		batch.Materials.Clear();
		batch.Materials.AddRange(description.Materials);
		batch.Category = description.Category;
		batch.Skinned = description.Skinned;
		batch.Faded = description.Fade > 0.0f;
		batch.Alone = !description.Overrides.IsEmpty ? objectIndex : MeshObjectHandle.cNone;
		batch.Key = hash;
		batch.FirstSlot = 0;
		batch.Capacity = 0;
		batch.Members.Clear();
		mLiveBatches++;
		if (batch.Alone == MeshObjectHandle.cNone)
		{
			if (mBatchesByKey.TryGetValue(hash, let listed))
			{
				listed.Add(b);
			}
			else
			{
				let one = new List<uint32>();
				one.Add(b);
				mBatchesByKey[hash] = one;
			}
		}
		return b;
	}

	/// Keeps an object's description: not its materials span (the batch holds the materials), and
	/// its overrides as a copy of its own, since the caller's span is borrowed (a component's list
	/// can move, and frees its names).
	private void KeepDescription(uint32 objectIndex, MeshObjectDescription description)
	{
		var state = ref mObjects[(int)objectIndex];
		state.Description = description;
		state.Description.Materials = .();
		state.Description.Overrides = .();
		// The copy is made before the old one is freed: the span may be the scene's own.
		List<MaterialPropertyOverride> copy = null;
		if (!description.Overrides.IsEmpty)
		{
			copy = new List<MaterialPropertyOverride>(description.Overrides.Length);
			for (let o in description.Overrides)
			{
				var kept = o;
				kept.Name = (o.Name != null) ? new String(o.Name) : null;
				copy.Add(kept);
			}
		}
		if (mOverrides.GetAndRemove(objectIndex) case .Ok(let pair))
			FreeOverrides(pair.value);
		if (copy != null)
		{
			mOverrides[objectIndex] = copy;
			state.Description.Overrides = .(copy.Ptr, copy.Count);
		}
	}

	private static void FreeOverrides(List<MaterialPropertyOverride> overrides)
	{
		for (let o in overrides)
			delete o.Name;
		delete overrides;
	}

	private void Join(uint32 objectIndex, uint32 b)
	{
		let batch = mBatches[(int)b];
		if (batch.Members.Count == (int)batch.Capacity)
			Resize(b, Math.Max(cMinRange, batch.Capacity * 2));
		var state = ref mObjects[(int)objectIndex];
		state.Batch = b;
		state.Member = (uint32)batch.Members.Count;
		batch.Members.Add(objectIndex);
		WriteRecord(objectIndex, state.World); // a new place: no motion on its first frame
	}

	private void Leave(uint32 objectIndex)
	{
		var state = ref mObjects[(int)objectIndex];
		let b = state.Batch;
		if (b == cNoBatch)
			return;
		let batch = mBatches[(int)b];
		let member = state.Member;
		let last = (uint32)(batch.Members.Count - 1);
		if (member != last)
		{
			// The last member fills the hole, its record with it: the members stay packed.
			let moved = batch.Members[(int)last];
			batch.Members[(int)member] = moved;
			mObjects[(int)moved].Member = member;
			mRecords[(int)batch.FirstSlot + (int)member] = mRecords[(int)batch.FirstSlot + (int)last];
			MarkSlot(batch.FirstSlot + member);
		}
		batch.Members.PopBack();
		state.Batch = cNoBatch;
		if (batch.Members.IsEmpty)
		{
			GiveRange(batch.FirstSlot, batch.Capacity);
			if (batch.Alone == MeshObjectHandle.cNone)
			{
				if (mBatchesByKey.TryGetValue(batch.Key, let candidates))
				{
					candidates.Remove(b);
					if (candidates.IsEmpty)
					{
						mBatchesByKey.Remove(batch.Key);
						delete candidates;
					}
				}
			}
			batch.Reset();
			mFreeBatches.Add(b);
			mLiveBatches--;
			return;
		}
		if ((batch.Capacity > cMinRange) && (batch.Members.Count < (int)(batch.Capacity / 4)))
			Resize(b, Math.Max(cMinRange, batch.Capacity / 2));
	}

	private void Resize(uint32 b, uint32 capacity)
	{
		let first = TakeRange(capacity); // before the old range is given back: they never overlap
		let batch = mBatches[(int)b];
		for (uint32 k < (uint32)batch.Members.Count)
		{
			mRecords[(int)first + (int)k] = mRecords[(int)batch.FirstSlot + (int)k];
			MarkSlot(first + k);
		}
		if (batch.Capacity > 0)
			GiveRange(batch.FirstSlot, batch.Capacity);
		batch.FirstSlot = first;
		batch.Capacity = capacity;
	}

	private uint32 TakeRange(uint32 count)
	{
		for (int i < mFreeRanges.Count)
		{
			var range = ref mFreeRanges[i];
			if (range.Count >= count)
			{
				let taken = range.First;
				range.First += count;
				range.Count -= count;
				if (range.Count == 0)
					mFreeRanges.RemoveAt(i);
				return taken;
			}
		}
		let first = mSpan;
		mSpan += count;
		mRecords.Resize((int)mSpan, .());
		mSlotChanged.Resize((int)mSpan, false);
		return first;
	}

	private void GiveRange(uint32 first, uint32 count)
	{
		if (count == 0)
			return;
		// Kept in slot order, merged with a free neighbour on either side.
		int at = 0;
		while ((at < mFreeRanges.Count) && (mFreeRanges[at].First < first))
			at++;
		mFreeRanges.Insert(at, SlotRange(first, count));
		if (((at + 1) < mFreeRanges.Count) && ((mFreeRanges[at].First + mFreeRanges[at].Count) == mFreeRanges[at + 1].First))
		{
			mFreeRanges[at].Count += mFreeRanges[at + 1].Count;
			mFreeRanges.RemoveAt(at + 1);
		}
		if ((at > 0) && ((mFreeRanges[at - 1].First + mFreeRanges[at - 1].Count) == mFreeRanges[at].First))
		{
			mFreeRanges[at - 1].Count += mFreeRanges[at].Count;
			mFreeRanges.RemoveAt(at);
		}
	}

	private void WriteRecord(uint32 objectIndex, Float4x4 previousWorld)
	{
		let state = mObjects[(int)objectIndex];
		let slot = mBatches[(int)state.Batch].FirstSlot + state.Member;
		mRecords[(int)slot] = .(state.World, previousWorld, state.Tint);
		MarkSlot(slot);
	}

	/// SetTransforms' work for one placement: the object's world, bounds and record, and what the
	/// shared lists need of it after.
	private void PlaceOne(MeshPlacement placement, ref Placed placed)
	{
		placed.Live = Live(placement.Object);
		if (!placed.Live)
			return;
		let index = placement.Object.Index;
		var state = ref mObjects[(int)index];
		let previous = state.World;
		state.World = placement.World;
		state.LocalBounds = placement.LocalBounds;
		placed.Index = index;
		placed.Before = mSpheres[(int)index];
		placed.Caster = ComputeBounds(index);
		placed.Slot = mBatches[(int)state.Batch].FirstSlot + state.Member;
		mRecords[(int)placed.Slot] = .(state.World, previous, state.Tint);
		placed.WasMarked = mSlotChanged[(int)placed.Slot];
		mSlotChanged[(int)placed.Slot] = true;
	}

	private void MarkSlot(uint32 slot)
	{
		if (!mSlotChanged[(int)slot])
		{
			mSlotChanged[(int)slot] = true;
			mChanged.Add(slot);
		}
	}

	/// The world sphere's radius, as extraction measures it: the local box's half diagonal by the
	/// world's largest axis scale.
	private static float SphereRadius(AABB local, Float4x4 world)
	{
		let sx = Length(Float3(world.M[0][0], world.M[0][1], world.M[0][2]));
		let sy = Length(Float3(world.M[1][0], world.M[1][1], world.M[1][2]));
		let sz = Length(Float3(world.M[2][0], world.M[2][1], world.M[2][2]));
		return Length(local.Extents()) * Max(sx, Max(sy, sz));
	}

	private void UpdateSphere(uint32 objectIndex)
	{
		let before = mSpheres[(int)objectIndex];
		let caster = ComputeBounds(objectIndex);
		NoteCasterChange(caster, before, mSpheres[(int)objectIndex]);
	}

	/// An object's sphere, box and caster flag from its world and bounds; whether it casts. It
	/// writes the object's own entries alone, so objects apart may be computed at once.
	private bool ComputeBounds(uint32 objectIndex)
	{
		let state = mObjects[(int)objectIndex];
		if (!state.Alive || !state.Visible)
		{
			mSpheres[(int)objectIndex] = .(0.0f, 0.0f, 0.0f, -1.0f);
			mBoxes[(int)objectIndex] = AABB.Empty();
		}
		else
		{
			let center = TransformPoint(state.LocalBounds.Center(), state.World);
			mSpheres[(int)objectIndex] = .(center, SphereRadius(state.LocalBounds, state.World));
			mBoxes[(int)objectIndex] = TransformAABB(state.LocalBounds, state.World);
		}
		let caster = CastsFromBatches(objectIndex);
		mCasters[(int)objectIndex] = (uint8)(caster ? 1 : 0);
		return caster;
	}

	/// Whether an object casts a shadow from the batches: alive, in a batch the batch path draws,
	/// and described as a caster.
	private bool CastsFromBatches(uint32 objectIndex)
	{
		let state = mObjects[(int)objectIndex];
		return state.Alive && (state.Batch != cNoBatch) && state.Description.CastShadows &&
			BatchPathDraws(Batch(state.Batch));
	}

	/// Lists a caster's sphere before and after a change, whichever it had, when they differ.
	private void NoteCasterChange(bool caster, Float4 before, Float4 after)
	{
		if (!caster || ((before.X == after.X) && (before.Y == after.Y) && (before.Z == after.Z) && (before.W == after.W)))
			return;
		if (before.W >= 0.0f)
			mCasterChanges.Add(before); // where it was: its old shadow leaves the cache
		if (after.W >= 0.0f)
			mCasterChanges.Add(after);
	}
}
