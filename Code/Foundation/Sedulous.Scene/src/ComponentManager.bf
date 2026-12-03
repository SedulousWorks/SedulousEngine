using System;
using System.Collections;
using System.Diagnostics;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Resource;

namespace Sedulous.Scene;

/// A typed component pool, stored as a SPARSE SET. T is plain value data.
///
///   Dense    a truly contiguous list with no holes, for cache friendly iteration and
///            straight extraction into a system or the GPU.
///   Owners   the owning entity per dense slot, parallel to it.
///   Sparse   entity index to dense index, for O(1) has, get and remove by entity.
///
/// Removal SWAPS THE LAST element into the hole, which is what keeps the dense list
/// packed. A component is referenced by its owning entity and never by a stashed pointer,
/// because the pool moves under one. At most one component of type T per entity.
///
/// A manager needing stable addresses or polymorphism in the pool can swap the storage
/// behind this same surface with no consumer noticing.
class ComponentManager<T> : ComponentManagerBase where T : struct, new
{
	private const uint32 cInvalid = 0xFFFFFFFF;

	/// Packed component data, no holes.
	private List<T> mDense = new .() ~ delete _;
	/// The owning entity per dense slot.
	private List<EntityHandle> mOwners = new .() ~ delete _;
	/// entity index to dense index.
	private Dictionary<uint32, uint32> mSparse = new .() ~ delete _;
	/// Entities awaiting their initialisation hook.
	private List<EntityHandle> mPendingInit = new .() ~ delete _;
	/// Components marked leaving (MarkLeaving), removed by RemoveLeaving. Few, and only within
	/// a step.
	private List<EntityHandle> mLeaving = new .() ~ delete _;
	/// Per dense slot: listed in mMarked. Moves with its component in a removal's swap.
	private List<bool> mMarkBits = new .() ~ delete _;
	/// Written since ClearMarked, for the consumer.
	private List<EntityHandle> mMarked = new .() ~ delete _;
	/// Removed since ClearMarked, for the consumer.
	private List<EntityHandle> mRemoved = new .() ~ delete _;
	private bool mMarking = false;
	/// The consumer's Debug check (SetMarkCheck). Owned.
	private delegate bool(T* component, EntityHandle owner) mMarkCheck ~ delete _;
	private int mCheckCursor = 0;

	/// Adds a component for `entity`, one per type per entity.
	///
	/// Returns a POINTER into the pool, which is transient: do not keep it across a
	/// structural change, re-resolve through Get. Initialisation is DEFERRED to the next
	/// InitializePendingComponents, so a component can see its siblings before it runs.
	public T* Add(EntityHandle entity)
	{
		// Taken off and given back before it left (a script's removeFrom, then addTo, in one
		// step): it was never taken off, so it keeps its values and is not destroyed.
		if (!mLeaving.IsEmpty && Unmark(entity))
		{
			let kept = RawIndex(entity);
			MarkIndex(kept); // no hook tells of it, and its caller may write it
			return &mDense[(int)kept];
		}
		Debug.Assert(!HasComponent(entity), "one component of a type per entity");

		let slot = mDense.Count;
		// CONSTRUCTED, not zeroed: a component's field initialisers are its defaults, and
		// `default` would silently replace them with zero.
		mDense.Add(T());
		mOwners.Add(entity);
		mMarkBits.Add(false);
		mSparse[entity.Index] = (uint32)slot;
		mPendingInit.Add(entity);
		OnComponentCreated(&mDense[slot], entity);
		// Marked after the hook: the hook runs on the default value, and the caller fills the
		// component in after this returns, so its consumer reads it at its next sync. The hook may
		// have moved the pool, so the slot is found again.
		let added = RawIndex(entity);
		MarkIndex(added);
		return &mDense[(int)added];
	}

	public override bool HasComponent(EntityHandle entity) => DenseIndex(entity) != cInvalid;
	public bool Has(EntityHandle entity) => HasComponent(entity);

	public override bool AddDefaultComponent(EntityHandle entity)
	{
		if (HasComponent(entity))
			return false;
		Add(entity);
		return true;
	}

	/// The live component for `entity` TO READ, or null when it is absent or the handle is stale.
	/// A write goes through Edit, so every write is one the manager can see: the pointer is
	/// writable only because Beef has no read-only one, and a write through it goes unseen.
	public T* Get(EntityHandle entity) => Find(entity);

	/// The live component for `entity` TO WRITE, or null when it is absent or the handle is stale.
	/// Marks it, when marking is on.
	public T* Edit(EntityHandle entity)
	{
		let index = DenseIndex(entity);
		if (index == cInvalid)
			return null;
		MarkIndex(index);
		return &mDense[(int)index];
	}

	/// `entity`'s component, unseen as a write: the manager's own paths (initialisation, a save).
	protected T* Find(EntityHandle entity)
	{
		let index = DenseIndex(entity);
		return (index != cInvalid) ? &mDense[(int)index] : null;
	}

	public override void RemoveComponent(EntityHandle entity)
	{
		let index = RawIndex(entity); // a leaving one too: this is how it leaves
		if (index == cInvalid)
			return;
		if (!mLeaving.IsEmpty)
			Unmark(entity);

		// Narrowed ONCE, past the sentinel check: the sparse map stores uint32 while a pool
		// index is an int, and those are only the same width on a 64 bit target.
		let slot = (int)index;

		// Unlinked first, then the hook is told, on the value copied out: a hook (a
		// behaviour's onDestroy) may add or remove components of this manager, which moves
		// the pool, so the index found above and any address into the pool are only good
		// until it runs.
		T removed = mDense[slot];

		// Swap the last element into the hole, which is what keeps the pool packed.
		let last = mDense.Count - 1;
		if (slot != last)
		{
			mDense[slot] = mDense[last];
			mOwners[slot] = mOwners[last];
			mMarkBits[slot] = mMarkBits[last]; // its mark moves with it
			mSparse[mOwners[slot].Index] = (uint32)slot;
		}
		mDense.PopBack();
		mOwners.PopBack();
		mMarkBits.PopBack(); // a listed entry for the removed one is dropped at the next Marked
		if (mMarking)
			mRemoved.Add(entity);
		mSparse.Remove(entity.Index);

		OnComponentDestroyed(&removed, entity);
	}

	public void Remove(EntityHandle entity) => RemoveComponent(entity);

	public override bool MarkLeaving(EntityHandle entity)
	{
		if (RawIndex(entity) == cInvalid)
			return false;
		if (!IsLeaving(entity))
			mLeaving.Add(entity);
		return true;
	}

	public override void RemoveLeaving()
	{
		// Taken out first: a destroy hook may mark more, which a later call removes.
		let leaving = scope List<EntityHandle>();
		leaving.AddRange(mLeaving);
		mLeaving.Clear();
		for (let entity in leaving)
			RemoveComponent(entity);
	}

	public override void* GetComponentAddress(EntityHandle entity) => (void*)Find(entity);
	public override void* EditComponentAddress(EntityHandle entity) => (void*)Edit(entity);

	public override uint32 ComponentCount => (uint32)mDense.Count;
	public uint32 Count => (uint32)mDense.Count;

	/// The contiguous fast path: the packed components TO READ, and the owners parallel to them.
	/// The raw pool: a component marked leaving is in it until the step ends.
	public Span<T> Dense => mDense;
	/// The packed components TO WRITE, for a system that writes every one every frame (an animator
	/// advancing time): its writes are not seen, and a consumer of the manager reads it as
	/// changing every frame. Named so the choice shows where it is made.
	public Span<T> DenseUnmarked => mDense;
	public Span<EntityHandle> Owners => mOwners;

	/// Visits every component TO READ with its owning entity, dense and with no holes, passing by
	/// those leaving (MarkLeaving), one marked during the walk included.
	public void ForEach(delegate void(T* component, EntityHandle owner) fn) => VisitEach(fn, false);

	/// Visits every component TO WRITE, as ForEach does; each visited counts as written.
	public void ForEachEdit(delegate void(T* component, EntityHandle owner) fn) => VisitEach(fn, mMarking);

	/// Visits every component to write, as ForEachEdit does, its writes unseen: for a system
	/// rebuilding runtime state derived from the component every frame, whose writes no consumer
	/// needs to hear. Named so the choice shows where it is made.
	public void ForEachUnmarked(delegate void(T* component, EntityHandle owner) fn) => VisitEach(fn, false);

	/// The visit the ForEach forms share; `mark` lists each visited as written.
	private void VisitEach(delegate void(T* component, EntityHandle owner) fn, bool mark)
	{
		for (int i = 0; i < mDense.Count; i++)
		{
			if (mLeaving.IsEmpty || !IsLeaving(mOwners[i]))
			{
				if (mark)
					MarkIndex((uint32)i);
				fn(&mDense[i], mOwners[i]);
			}
		}
	}

	// ---- marking: which components were written, for one consumer that mirrors them ----

	public override void SetMarking(bool on)
	{
		if (!on)
			ClearMarked();
		mMarking = on;
	}

	public override bool IsMarking => mMarking;

	public override void Mark(EntityHandle entity)
	{
		let index = DenseIndex(entity);
		if (index != cInvalid)
			MarkIndex(index);
	}

	public override Span<EntityHandle> Marked()
	{
		// Entries whose component left since (removed, or its slot now another's) are dropped
		// here, so a removal costs no search.
		int kept = 0;
		for (int k < mMarked.Count)
		{
			let index = DenseIndex(mMarked[k]);
			if ((index != cInvalid) && mMarkBits[(int)index])
			{
				mMarkBits[(int)index] = false; // seen: a second entry for it is a duplicate
				mMarked[kept++] = mMarked[k];
			}
		}
		if (kept < mMarked.Count)
			mMarked.RemoveRange(kept, mMarked.Count - kept); // asserts its index even for none
		for (let entity in mMarked)
			mMarkBits[(int)DenseIndex(entity)] = true;
#if DEBUG
		CheckUnmarked();
#endif
		return mMarked;
	}

	public override Span<EntityHandle> Removed() => mRemoved;

	public override void ClearMarked()
	{
		mRemoved.Clear();
		for (let entity in mMarked)
		{
			let index = RawIndex(entity);
			if (index != cInvalid)
				mMarkBits[(int)index] = false;
		}
		mMarked.Clear();
	}

	/// In Debug builds, Marked runs `stillMatches` over a slice of the unmarked components and
	/// logs one that no longer matches what the consumer holds: a write that went round Edit. It
	/// reports, never repairs, since a repair would hide the missing mark. TAKES OWNERSHIP.
	public void SetMarkCheck(delegate bool(T* component, EntityHandle owner) stillMatches)
	{
		delete mMarkCheck;
		mMarkCheck = stillMatches;
	}

	/// Whether Marked runs the consumer's check: in Debug builds of this library.
	public static bool ChecksMarks
	{
		get
		{
#if DEBUG
			return true;
#else
			return false;
#endif
		}
	}

	/// Lists the component at dense index `index` as written, once, when marking is on.
	private void MarkIndex(uint32 index)
	{
		if (mMarking && !mMarkBits[(int)index])
		{
			mMarkBits[(int)index] = true;
			mMarked.Add(mOwners[(int)index]);
		}
	}

	private void CheckUnmarked()
	{
		if ((mMarkCheck == null) || mDense.IsEmpty)
			return;
		const int cSlice = 64; // a pass over the pool every few calls, not all at once
		for (int n = 0; (n < cSlice) && (n < mDense.Count); n++)
		{
			if (mCheckCursor >= mDense.Count)
				mCheckCursor = 0;
			let index = mCheckCursor++;
			if (!mMarkBits[index] && !mMarkCheck(&mDense[index], mOwners[index]))
				GlobalLog(.Error, "Scene: {} on entity {} changed without a mark: a write went round Edit", typeof(T).GetName(.. scope .()), mOwners[index].Index);
		}
	}

	public override Span<EntityHandle> OwnerHandles => Owners;
	public override Type ComponentType => typeof(T);

	/// The settings block's ids, and every component's: each one's Ref<T> fields, read by
	/// reflection, so whatever re-pointed one since it was bound is seen.
	public override void CollectResourceIds(HashSet<Guid> outIds)
	{
		base.CollectResourceIds(outIds);
		let type = typeof(T);
		for (int i = 0; i < mDense.Count; i++)
			ReferenceIds.Collect(type, &mDense[i], outIds);
	}

	/// Runs the initialisation hook for everything added since the last call, skipping
	/// anything already removed again.
	public override void InitializePendingComponents()
	{
		for (let entity in mPendingInit)
		{
			let component = Find(entity);
			if (component != null)
				OnComponentInitialized(component, entity);
		}
		mPendingInit.Clear();
	}

	/// Sweeps whatever is still held, so a component that owns heap data is torn down by the
	/// same hook a removal uses.
	///
	/// A Beef List of structs frees only the storage, so a manager that never had its
	/// components removed would otherwise leak whatever they own.
	public ~this()
	{
		for (int i = 0; i < mDense.Count; i++)
			OnComponentDestroyed(&mDense[i], mOwners[i]);
	}

	// ---- lifecycle hooks, on the MANAGER rather than the component ----

	protected virtual void OnComponentCreated(T* component, EntityHandle entity) {}
	protected virtual void OnComponentInitialized(T* component, EntityHandle entity) {}
	/// Told after a removed component left the pool, with its value: the manager no longer
	/// finds it, and the pointer is to that value, not into the pool.
	protected virtual void OnComponentDestroyed(T* component, EntityHandle entity) {}

	/// The dense index of a live, generation matching component not leaving, or cInvalid.
	private uint32 DenseIndex(EntityHandle entity)
	{
		let dense = RawIndex(entity);
		return ((dense != cInvalid) && !mLeaving.IsEmpty && IsLeaving(entity)) ? cInvalid : dense;
	}

	/// Whether `entity`'s component is marked leaving.
	private bool IsLeaving(EntityHandle entity)
	{
		for (let leaving in mLeaving)
		{
			if (leaving == entity)
				return true;
		}
		return false;
	}

	private bool Unmark(EntityHandle entity)
	{
		for (int i < mLeaving.Count)
		{
			if (mLeaving[i] == entity)
			{
				mLeaving.RemoveAt(i);
				return true;
			}
		}
		return false;
	}

	/// The dense index of a live, generation matching component, leaving or not, or cInvalid.
	private uint32 RawIndex(EntityHandle entity)
	{
		if (!mSparse.TryGetValue(entity.Index, let dense))
			return cInvalid;

		// The stored owner carries the WHOLE handle, so a stale one, whose slot was reused,
		// fails the generation check and reads as absent.
		return (mOwners[(int)dense] == entity) ? dense : cInvalid;
	}
}
