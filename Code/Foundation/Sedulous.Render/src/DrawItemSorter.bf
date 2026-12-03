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

	/// Orders a mesh scene batch's visible members nearest first, by the view space depth of
	/// their bounding spheres' centres, as a camera view's draw list orders an instanced run's
	/// items: the GPU draws a run's instances in order, so near ones fill depth first and hide
	/// the rest.
	///
	/// `slots` and `objects` are parallel (a member's record slot and its object index, which
	/// indexes `spheres`); both are reordered. STABLE: members at one depth keep their order. A
	/// centre at or behind the camera sorts first. `keys`, `scratch` and `reordered` are the
	/// caller's, reused between frames rather than allocated per frame.
	public static void SortNearestFirst(List<uint32> slots, List<uint32> objects, Span<Float4> spheres,
		Float4x4 view, List<uint64> keys, List<uint64> scratch, List<uint32> reordered)
	{
		let count = slots.Count;
		if (count < 2)
			return;

		keys.Resize(count);
		scratch.Resize(count);
		for (int k < count)
		{
			let sphere = spheres[(int)objects[k]];
			// Forward is -z in right handed view space. A positive float's bits order as its
			// value does, so they sort as an unsigned key.
			var depth = -TransformPoint(Float3(sphere.X, sphere.Y, sphere.Z), view).Z;
			let bits = (depth > 0.0f) ? *(uint32*)&depth : 0;
			keys[k] = ((uint64)bits << 32) | (uint64)k;
		}

		// Least significant digit radix over the depth's four bytes (the key's high half); four
		// passes, an even number, end back in `keys`.
		var source = keys;
		var destination = scratch;
		for (uint32 shift = 32; shift < 64; shift += 8)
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

		reordered.Resize(count);
		for (int k < count)
			reordered[k] = slots[(int)(uint32)keys[k]];
		for (int k < count)
			slots[k] = reordered[k];
		for (int k < count)
			reordered[k] = objects[(int)(uint32)keys[k]];
		for (int k < count)
			objects[k] = reordered[k];
	}
}
