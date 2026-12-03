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
	/// top byte, its view depth below that (24 bits, MemberDepthBits; nought when not sorted by
	/// depth), and its index among the batch's members in the low half. Sorted ascending, a
	/// batch's members come by level and, within a level, nearest first.
	public static uint64 MemberKey(uint32 level, uint32 member, uint32 depthBits = 0) =>
		((uint64)level << 56) | ((uint64)(depthBits & 0xFFFFFF) << 32) | (uint64)member;
	public static uint32 MemberKeyLevel(uint64 key) => (uint32)(key >> 56);
	public static uint32 MemberKeyIndex(uint64 key) => (uint32)key;

	/// A member's view depth as MemberKey sorts it: the depth of its sphere's centre along the
	/// view's forward (-z in right handed view space), nought at or behind the camera. A positive
	/// float's bits order as its value does; the top 24 of its 31 keep 16 bits of mantissa.
	public static uint32 MemberDepthBits(Float4 sphere, Float4x4 view)
	{
		var depth = -TransformPoint(Float3(sphere.X, sphere.Y, sphere.Z), view).Z;
		return (depth > 0.0f) ? (*(uint32*)&depth >> 7) : 0;
	}

	/// Sorts one batch's member keys (MemberKey) by level and, `byDepth`, by the depth within a
	/// level, nearest first, as a camera view's draw list orders an instanced run's items: the GPU
	/// draws a run's instances in order, so near ones fill depth first and hide the rest.
	///
	/// Without it (shadow casters, not sorted by depth as the items' are not) the members keep
	/// their order within a level. STABLE either way. `scratch` is as long as `keys`; what it
	/// holds afterwards is not defined. Touches nothing but `keys` and `scratch`, so batches with
	/// regions of their own sort apart across the job system.
	public static void SortMemberKeys(Span<uint64> keys, Span<uint64> scratch, bool byDepth)
	{
		let count = keys.Length;
		if (count < 2)
			return;

		bool levels = false;
		for (int i < count)
			levels |= MemberKeyLevel(keys[i]) != 0;

		// Least significant digit radix, a byte a pass, over the depth's three bytes (byDepth) and
		// the level's (when any member is past the first level).
		var source = keys.Ptr;
		var destination = scratch.Ptr;
		uint32 first = (uint32)(byDepth ? 32 : 56);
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

	/// Splits items [0, count) into consecutive ranges of about `target` work each, one job a
	/// range: a range closes once its items' weightOf(i) reach `target`, so many light items (a
	/// scene of one member batches) share a job instead of costing one each, and a heavy item has
	/// one to itself. `starts` gets each range's first item, then `count`; empty when there are
	/// none.
	public static void SplitByWeight(uint32 count, uint32 target, delegate uint32(uint32) weightOf, List<uint32> starts)
	{
		starts.Clear();
		if (count == 0)
			return;
		uint32 weight = 0;
		starts.Add(0);
		for (uint32 i < count)
		{
			if (weight >= target)
			{
				starts.Add(i);
				weight = 0;
			}
			weight += weightOf(i);
		}
		starts.Add(count);
	}
}
