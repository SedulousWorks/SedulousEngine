using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Render;

/// Sorting a view's draw list by its keys.
static class DrawItemSorter
{
	/// A least significant digit radix sort, ascending, in eight passes of eight bits.
	///
	/// Linear and STABLE, which matters: two draws with equal keys keep the order extraction
	/// gave them, so a frame does not flicker between two orderings of the same scene. The
	/// scratch buffer is the caller's and is reused between frames rather than allocated per
	/// frame; what it holds afterwards is not defined.
	public static void RadixSortDrawItems(List<DrawItem> items, List<DrawItem> scratch)
	{
		let count = items.Count;
		if (count < 2)
			return;

		scratch.Resize(count);

		var source = items;
		var destination = scratch;

		for (uint32 shift = 0; shift < 64; shift += 8)
		{
			int[256] counts = default;
			for (int i < count)
				counts[(int)((source[i].Key >> shift) & 0xFF)]++;

			var total = 0;
			for (int bucket < 256)
			{
				let inBucket = counts[bucket];
				counts[bucket] = total;
				total += inBucket;
			}

			for (int i < count)
			{
				let bucket = (int)((source[i].Key >> shift) & 0xFF);
				destination[counts[bucket]++] = source[i];
			}

			Swap!(source, destination);
		}

		// Eight passes is an even number, so the result is back in the caller's list and
		// there is nothing to copy.
	}

	/// A mesh scene batch's visible member, as MeshRenderer groups it: its level of detail in the
	/// top byte, its view depth below that (24 bits), and its index among the batch's members in
	/// the low half. Sorted ascending, a batch's members come by level and, within a level,
	/// nearest first.
	public static uint64 MemberKey(uint32 level, uint32 member) => ((uint64)level << 56) | (uint64)member;
	public static uint32 MemberKeyLevel(uint64 key) => (uint32)(key >> 56);
	public static uint32 MemberKeyIndex(uint64 key) => (uint32)key;

	/// Sorts one batch's member keys (MemberKey) by level and, given `view`, by the view space
	/// depth of each member's sphere centre, nearest first, as a camera view's draw list orders an
	/// instanced run's items: the GPU draws a run's instances in order, so near ones fill depth
	/// first and hide the rest.
	///
	/// Without `view` (shadow casters, not sorted by depth as the items' are not) the members keep
	/// their order within a level. STABLE either way. A centre at or behind the camera sorts first.
	/// `members` maps a key's index to its object, which indexes `spheres`. `scratch` is as long as
	/// `keys`; what it holds afterwards is not defined. Touches nothing but `keys` and `scratch`, so
	/// batches with regions of their own sort apart across the job system.
	public static void SortBatchMembers(Span<uint64> keys, Span<uint64> scratch, Span<uint32> members,
		Span<Float4> spheres, Float4x4* view)
	{
		let count = keys.Length;
		if (count < 2)
			return;

		bool levels = false;
		for (int i < count)
		{
			let key = keys[i];
			levels |= MemberKeyLevel(key) != 0;
			if (view != null)
			{
				let sphere = spheres[(int)members[(int)MemberKeyIndex(key)]];
				// Forward is -z in right handed view space. A positive float's bits order as its
				// value does; the top 24 of its 31 keep 16 bits of mantissa.
				var depth = -TransformPoint(Float3(sphere.X, sphere.Y, sphere.Z), *view).Z;
				let bits = (depth > 0.0f) ? (*(uint32*)&depth >> 7) : 0;
				keys[i] = (key & ~((uint64)0xFFFFFF << 32)) | ((uint64)bits << 32);
			}
		}

		// Least significant digit radix, a byte a pass, over the depth's three bytes (with a view)
		// and the level's (when any member is past the first level).
		var source = keys.Ptr;
		var destination = scratch.Ptr;
		uint32 first = (uint32)((view != null) ? 32 : 56);
		uint32 end = (uint32)(levels ? 64 : 56);
		for (uint32 shift = first; shift < end; shift += 8)
		{
			int[256] counts = default;
			for (int i < count)
				counts[(int)((source[i] >> shift) & 0xFF)]++;

			var total = 0;
			for (int bucket < 256)
			{
				let inBucket = counts[bucket];
				counts[bucket] = total;
				total += inBucket;
			}

			for (int i < count)
			{
				let key = source[i];
				destination[counts[(int)((key >> shift) & 0xFF)]++] = key;
			}

			Swap!(source, destination);
		}

		// An odd number of passes ends in `scratch`.
		if (source != keys.Ptr)
			Internal.MemCpy(keys.Ptr, source, count * sizeof(uint64));
	}
}
