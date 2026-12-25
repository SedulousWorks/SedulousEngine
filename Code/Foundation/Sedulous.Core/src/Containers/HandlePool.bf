using System;
using System.Collections;
using System.Threading;

namespace Sedulous.Core;

/// Names a value in a HandlePool by its slot and the slot's generation. Plain data: copied,
/// compared and hashed as two integers. The tag makes a buffer's handle a different type from a
/// texture's.
///
/// The generation's top 8 bits are the id of the pool that made the handle, its low 24 bits the
/// slot's count. A pool bumps a slot's count when it frees the slot, so every copy of the handle
/// goes stale at once, and a handle from another pool of its type fails on the id.
struct Handle<TTag> : IHashable, IEquatable<Handle<TTag>>
{
	public const uint32 cInvalidIndex = 0xFFFFFFFF;

	public uint32 Index = cInvalidIndex;
	public uint32 Generation = 0;

	public this()
	{
	}

	public this(uint32 index, uint32 generation)
	{
		Index = index;
		Generation = generation;
	}

	public static Self Invalid => .();

	/// Assigned by a pool once; says nothing of whether its value is still there (the pool's Get
	/// and IsLive answer that). By the generation, which a pool never makes 0 (its id is 1 to
	/// 255): a handle zeroed as a field, an array element or a `default` is invalid too.
	public bool IsValid => Generation != 0;
	/// The id of the pool that made it (1 to 255).
	public uint32 PoolId => Generation >> HandlePoolIds.cPoolIdShift;
	/// Its slot's count when it was made.
	public uint32 Count => Generation & HandlePoolIds.cCountMask;
	/// The index and generation as one number: what tells two handles apart.
	public uint64 Key => ((uint64)Generation << 32) | Index;

	public bool Equals(Self other) => (Index == other.Index) && (Generation == other.Generation);
	[Commutable]
	public static bool operator ==(Self a, Self b) => a.Equals(b);
	public int GetHashCode() => (int)(((uint64)Generation << 32) | Index);
}

/// The ids of the live pools of each handle type: a pool stamps its id into its handles, so a
/// handle used on another pool of its type fails there.
static class HandlePoolIds
{
	public const uint32 cPoolIdShift = 24;
	public const uint32 cCountMask = (1 << cPoolIdShift) - 1;
	/// Ids 1 to 255; 0 is never a pool's.
	public const uint32 cPoolIdCount = 256;

	private static Monitor sLock = new .() ~ delete _;
	private static Dictionary<Type, List<bool>> sTaken = new .() ~ DeleteDictionaryAndValues!(_);

	/// The lowest id free for handles of `tag`; 0 when all 255 are taken.
	public static uint32 Claim(Type tag)
	{
		using (sLock.Enter())
		{
			if (!sTaken.TryGetValue(tag, var taken))
			{
				taken = new List<bool>();
				taken.Resize(cPoolIdCount);
				sTaken[tag] = taken;
			}
			for (uint32 id = 1; id < cPoolIdCount; id++)
			{
				if (!taken[(int)id])
				{
					taken[(int)id] = true;
					return id;
				}
			}
			return 0;
		}
	}

	/// Frees `id` for the next pool of `tag`'s handles.
	public static void Release(Type tag, uint32 id)
	{
		using (sLock.Enter())
		{
			if (sTaken.TryGetValue(tag, let taken) && (id < cPoolIdCount))
				taken[(int)id] = false;
		}
	}
}

/// Values of T in slots, named by Handle<TTag>.
///
/// Allocate stores a value and names it; Free takes it out and makes every copy of its handle
/// stale; Get answers the value, or null for a handle that is invalid, freed, or another pool's. A
/// slot whose count would wrap is retired, never reused. The pool holds its values and never
/// deletes one: Free hands a value back for its owner to dispose of, and values left when the pool
/// goes are the owner's to have taken out first (ForEach).
///
/// Threads: Allocate and Free are the owner's to serialize. Get and IsLive may run on other
/// threads at the same time as Allocate: slots live in fixed pages that never move, each page
/// published once, and a slot's count is read with acquire ordering. Freeing a handle another
/// thread is still reading is the owner's mistake, as with any value it destroys.
class HandlePool<TTag, T>
{
	public const uint32 cPageSize = 256;
	public const uint32 cDefaultMaxSlots = 1 << 18; // 262,144

	private struct Slot
	{
		/// The count a live handle of this slot carries; the next one to hand out while the slot
		/// is free; 0 before its first use and once retired.
		public uint32 Count;
		public uint32 NextFree;
		/// The owner's (Allocate, Free, ForEach), never read by a lookup.
		public bool Live;
		public T Value;
	}

	private Slot*[] mPages;
	private uint32 mPageCount;
	private uint32 mSlotCount = 0; // slots ever used: the high-water mark
	private uint32 mFreeHead = Handle<TTag>.cInvalidIndex;
	private uint32 mLive = 0;
	private uint32 mPoolId;

	public this(uint32 maxSlots = cDefaultMaxSlots)
	{
		mPageCount = (Math.Max(maxSlots, 1) + cPageSize - 1) / cPageSize;
		mPages = new Slot*[mPageCount];
		mPoolId = HandlePoolIds.Claim(typeof(TTag));
		Runtime.Assert(mPoolId != 0, "HandlePool: 255 pools of this handle type are alive already");
	}

	public ~this()
	{
		for (uint32 page < mPageCount)
		{
			if (mPages[(int)page] != null)
				delete mPages[(int)page];
		}
		delete mPages;
		if (mPoolId != 0)
			HandlePoolIds.Release(typeof(TTag), mPoolId);
	}

	/// Stores `value` and names it; Invalid when every slot is taken or retired.
	public Handle<TTag> Allocate(T value)
	{
		uint32 index;
		Slot* slot;
		bool fresh = false;
		if (mFreeHead != Handle<TTag>.cInvalidIndex)
		{
			index = mFreeHead;
			slot = SlotAt(index);
			mFreeHead = slot.NextFree;
		}
		else
		{
			if (mSlotCount >= mPageCount * cPageSize)
				return .Invalid;
			index = mSlotCount;
			if ((index % cPageSize) == 0)
				AddPage(index / cPageSize);
			mSlotCount++;
			slot = SlotAt(index);
			fresh = true;
		}
		slot.Value = value;
		slot.Live = true;
		mLive++;
		// A freed slot already holds the count its next handle carries (Free bumped it, and no
		// handle has it yet); a fresh one gets its first, after the value is in place.
		if (fresh)
			Interlocked.Store(ref slot.Count, 1, .Release);
		let count = Interlocked.Load(ref slot.Count, .Relaxed);
		return .(index, (mPoolId << HandlePoolIds.cPoolIdShift) | count);
	}

	/// Takes the value out, handing it back, and makes every copy of `handle` stale. False, with
	/// nothing done, for a handle that is not live here.
	public bool Free(Handle<TTag> handle, out T value)
	{
		value = default;
		let slot = LiveSlot(handle);
		if (slot == null)
			return false;
		let count = Interlocked.Load(ref slot.Count, .Relaxed);
		// Stale first, then emptied: a reader that sees the new count never reads the value.
		Interlocked.Store(ref slot.Count, (count == HandlePoolIds.cCountMask) ? 0 : count + 1, .Release); // 0: retired
		value = slot.Value;
		slot.Value = default;
		slot.Live = false;
		mLive--;
		if (count != HandlePoolIds.cCountMask)
		{
			slot.NextFree = mFreeHead;
			mFreeHead = handle.Index;
		}
		return true;
	}

	/// Free, the value dropped: for values that need nothing done as they go.
	public bool Free(Handle<TTag> handle) => Free(handle, ?);

	/// The value `handle` names, or null when it is invalid, freed, or another pool's.
	public T* Get(Handle<TTag> handle)
	{
		let slot = LiveSlot(handle);
		return (slot != null) ? &slot.Value : null;
	}

	public bool IsLive(Handle<TTag> handle) => LiveSlot(handle) != null;

	/// How many values are stored.
	public uint32 Count => mLive;
	public bool IsEmpty => mLive == 0;
	/// The id this pool stamps into its handles (1 to 255).
	public uint32 PoolId => mPoolId;

	/// Calls `fn` with each stored value and its handle, in slot order. The owner's thread, with no
	/// Allocate or Free from inside it.
	public void ForEach(delegate void(Handle<TTag> handle, T value) fn)
	{
		for (uint32 index < mSlotCount)
		{
			let slot = SlotAt(index);
			if (!slot.Live)
				continue;
			let count = Interlocked.Load(ref slot.Count, .Relaxed);
			fn(.(index, (mPoolId << HandlePoolIds.cPoolIdShift) | count), slot.Value);
		}
	}

	private void AddPage(uint32 page)
	{
		let slots = new Slot[cPageSize]*;
		for (uint32 i < cPageSize)
			slots[i] = .() { NextFree = Handle<TTag>.cInvalidIndex };
		Interlocked.Store(ref mPages[(int)page], slots, .Release);
	}

	private Slot* SlotAt(uint32 index)
	{
		let page = (int)(index / cPageSize);
		let slots = Interlocked.Load(ref mPages[page], .Acquire);
		return (slots != null) ? &slots[index % cPageSize] : null;
	}

	private Slot* LiveSlot(Handle<TTag> handle)
	{
		if (!handle.IsValid || (handle.PoolId != mPoolId) || (handle.Count == 0) || ((handle.Index / cPageSize) >= mPageCount))
			return null;
		let slot = SlotAt(handle.Index);
		// The count alone decides: a free slot holds the count its next handle will carry, which no
		// handle has yet, and a retired one holds 0, which none ever has.
		if ((slot == null) || (Interlocked.Load(ref slot.Count, .Acquire) != handle.Count))
			return null;
		return slot;
	}
}
