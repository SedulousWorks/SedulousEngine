using System;
using System.Threading;
using Sedulous.Core;

namespace Sedulous.Core.Tests;

/// Handle and HandlePool: a handle names a pooled value until it is freed, and every copy goes
/// stale with it; another pool's handle fails; a worn slot is retired; values never move.
class HandlePoolTests
{
	struct Thing { }
	struct Other { }
	typealias ThingHandle = Handle<Thing>;
	typealias ThingPool = HandlePool<Thing, int32>;

	[Test]
	public static void AHandleNamesItsValueUntilItIsFreedAndEveryCopyGoesStaleWithIt()
	{
		let pool = scope ThingPool();
		let a = pool.Allocate(7);
		let b = pool.Allocate(9);
		Test.Assert(a.IsValid && b.IsValid);
		Test.Assert(a != b);
		Test.Assert(*pool.Get(a) == 7);
		Test.Assert(*pool.Get(b) == 9);
		Test.Assert(pool.Count == 2);

		let copy = a;
		Test.Assert(pool.Free(a, let freed) && (freed == 7), "Free hands the value back");
		Test.Assert(pool.Get(a) == null);
		Test.Assert(pool.Get(copy) == null);
		Test.Assert(!pool.IsLive(copy));
		Test.Assert(!pool.Free(copy)); // freeing twice does nothing
		Test.Assert(pool.Count == 1);
		Test.Assert(*pool.Get(b) == 9); // the other untouched

		let c = pool.Allocate(11); // the freed slot again, a new generation
		Test.Assert(c.Index == a.Index);
		Test.Assert(c.Generation != a.Generation);
		Test.Assert(pool.Get(a) == null);
		Test.Assert(*pool.Get(c) == 11);

		Test.Assert(pool.Get(ThingHandle.Invalid) == null);
		Test.Assert(pool.Get(ThingHandle()) == null);
		// Zeroed, as a field, an array element or a default is: invalid, though its slot is 0.
		Test.Assert(!default(ThingHandle).IsValid);
		Test.Assert(!ThingHandle.Invalid.IsValid);
		Test.Assert(pool.Get(default(ThingHandle)) == null);
		let first = pool.Allocate(1);
		Test.Assert(pool.Get(.(first.Index, 0)) == null);
		Test.Assert(pool.Get(ThingHandle(c.Index, 0)) == null); // count 0 is never a live one
	}

	[Test]
	public static void AHandleFromAnotherPoolOfItsTypeFailsThereThoughItsSlotAndCountMatch()
	{
		let first = scope ThingPool();
		let second = scope ThingPool();
		Test.Assert((first.PoolId != 0) && (second.PoolId != 0));
		Test.Assert(first.PoolId != second.PoolId);
		let mine = first.Allocate(1);
		let theirs = second.Allocate(2);
		Test.Assert(mine.Index == theirs.Index);
		Test.Assert(mine.Count == theirs.Count);
		Test.Assert(mine.PoolId == first.PoolId);
		Test.Assert(second.Get(mine) == null);
		Test.Assert(first.Get(theirs) == null);
		Test.Assert(!second.Free(mine));
		Test.Assert(*second.Get(theirs) == 2);
	}

	[Test]
	public static void APoolsIdIsFreeAgainOnceItIsGoneAndEachHandleTypeHasItsOwnIds()
	{
		let kept = scope ThingPool();
		uint32 gone;
		{
			let passing = scope ThingPool();
			gone = passing.PoolId;
		}
		let again = scope ThingPool();
		Test.Assert(again.PoolId == gone); // the lowest free id
		Test.Assert(kept.PoolId != gone);
		let other = scope HandlePool<Other, int32>();
		Test.Assert(other.PoolId == 1); // another type's ids are its own
	}

	[Test]
	public static void ASlotWhoseCountWouldWrapIsRetiredNeverReused()
	{
		let pool = scope ThingPool();
		var handle = pool.Allocate(0);
		let index = handle.Index;
		// Free and take the same slot until its count reaches the last one (about 16.7 million
		// times; one assertion at the end, not one per turn).
		bool sameSlot = true;
		while ((handle.Count != HandlePoolIds.cCountMask) && sameSlot)
		{
			sameSlot = pool.Free(handle);
			handle = pool.Allocate(0);
			sameSlot = sameSlot && (handle.Index == index);
		}
		Test.Assert(sameSlot);
		Test.Assert(pool.Free(handle));
		Test.Assert(pool.Get(handle) == null);
		let next = pool.Allocate(1);
		Test.Assert(next.Index != index); // the worn slot is not handed out again
		Test.Assert(*pool.Get(next) == 1);
	}

	[Test]
	public static void ValuesNeverMoveAsThePoolGrowsAndAFullPoolSaysSo()
	{
		let pool = scope ThingPool(600);
		let first = pool.Allocate(42);
		let at = pool.Get(first);
		ThingHandle last = .Invalid;
		for (int32 i < 599)
		{
			last = pool.Allocate(i);
			Test.Assert(last.IsValid);
		}
		Test.Assert(pool.Get(first) == at);
		Test.Assert(*pool.Get(first) == 42);
		Test.Assert(pool.Count == 600);
		// Rounded up to whole pages: the rest of the last page is room too.
		while (pool.Count < 768)
			Test.Assert(pool.Allocate(0).IsValid);
		Test.Assert(!pool.Allocate(0).IsValid);
		Test.Assert(pool.Free(last));
		Test.Assert(pool.Allocate(0).IsValid); // a freed slot is room again
	}

	[Test]
	public static void ForEachVisitsEachStoredValueWithItsHandle()
	{
		let pool = scope ThingPool();
		let a = pool.Allocate(1);
		let b = pool.Allocate(2);
		let c = pool.Allocate(3);
		Test.Assert(pool.Free(b));
		int visits = 0;
		int32 sum = 0;
		pool.ForEach(scope [&] (handle, value) =>
			{
				visits++;
				sum += value;
				Test.Assert(*pool.Get(handle) == value);
			});
		Test.Assert(visits == 2);
		Test.Assert(sum == 4);
		Test.Assert(pool.IsLive(a) && pool.IsLive(c));
	}

	[Test]
	public static void LookupsOnAnotherThreadSeeAStoredValueWhileTheOwnerKeepsAllocating()
	{
		let pool = scope ThingPool(1 << 14);
		let first = pool.Allocate(5);
		bool done = false;
		int32 misses = 0;
		let reader = scope Thread(new [&] () =>
			{
				while (!Interlocked.Load(ref done, .Acquire))
				{
					let value = pool.Get(first);
					if ((value == null) || (*value != 5))
						Interlocked.Increment(ref misses);
				}
			});
		reader.Start(false);
		for (int32 i < (1 << 14) - 1) // every page added while the reader reads
			Test.Assert(pool.Allocate(i).IsValid);
		Interlocked.Store(ref done, true, .Release);
		reader.Join();
		Test.Assert(misses == 0);
	}
}
