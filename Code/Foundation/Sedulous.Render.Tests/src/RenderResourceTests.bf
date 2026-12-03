using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The shared GPU resources: the buffer pool and the per frame ring.
class RenderResourceTests
{
	private class Harness
	{
		public IBackend Backend ~ delete _;
		public IDevice Device;

		public this()
		{
			Backend = NullRhi.CreateBackend();
			Device = Backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		}
	}

	/// A ring that runs out says so once, by its label. A fixed ring that ran out dropped what
	/// did not fit without a word.
	[Test]
	public static void ARingThatRunsOutSaysSoOnceByItsLabel()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 256, .Uniform, "test.objects");
		Test.Assert(ring.Reserve(2));

		let log = scope RingLogger(32, .Warning);
		bool previousOwned = false;
		let previous = DetachGlobalLogger(out previousOwned);
		InitGlobalLogger(log);
		for (uint32 frame < 3)
		{
			ring.BeginFrame(frame);
			Test.Assert(ring.Allocate().Ok);
			Test.Assert(ring.Allocate().Ok);
			// Every frame drops the third.
			Test.Assert(!ring.Allocate().Ok);
			ring.EndFrame();
		}
		bool logOwned = false;
		DetachGlobalLogger(out logOwned);
		InitGlobalLogger(previous, previousOwned);

		// The first time only.
		Test.Assert(log.Count == 1);
		let line = log.GetMessage(0, .. scope String());
		Test.Assert(line.Contains("test.objects"));
	}

	/// One slot per distinct view a frame, and a frame of more views grows the next. A renderer
	/// resolves several runs per view, and a slot per run spent a ring of eight within one view,
	/// after which the view's remaining runs were dropped.
	[Test]
	public static void AViewRingGivesOneSlotPerViewAndGrowsForTheNextFrame()
	{
		let harness = scope Harness();
		let ring = scope ViewUniformRing(harness.Device, 2, 256, 2, "test.view");
		var views = Float4x4[3](Float4x4.Identity(), Float4x4.Translation(.(1, 0, 0)),
			Float4x4.Translation(.(2, 0, 0)));
		let size = (uint32)sizeof(Float4x4);

		Test.Assert(ring.BeginFrame(0));
		Test.Assert(ring.SlotsPerFrame == 2);
		Test.Assert(ring.SlotFor(&views[0], size, let first));
		// Twenty runs of one view: one slot.
		for (int run < 20)
		{
			Test.Assert(ring.SlotFor(&views[0], size, let again));
			Test.Assert(again == first);
		}
		Test.Assert(ring.SlotFor(&views[1], size, let second));
		Test.Assert(second != first);
		Test.Assert(ring.FrameSlots == 2);
		// A third view: none this frame.
		Test.Assert(!ring.SlotFor(&views[2], size, let third));
		ring.EndFrame();

		// The next frame holds the three, in a new buffer (the bind group over it is rebuilt).
		let generation = ring.Generation;
		Test.Assert(ring.BeginFrame(1));
		Test.Assert(ring.SlotsPerFrame == 3);
		Test.Assert(ring.Generation != generation);
		for (int v < 3)
			Test.Assert(ring.SlotFor(&views[v], size, let offset));
		Test.Assert(ring.FrameSlots == 3);
		ring.EndFrame();
	}

	[Test]
	public static void ThePoolSubAllocatesWithinAChunk()
	{
		let harness = scope Harness();
		let pool = scope GpuBufferPool(harness.Device, .Vertex | .CopyDst, 4096, "test");

		let first = pool.Allocate(256, 16);
		let second = pool.Allocate(256, 16);

		Test.Assert(first.Ok && second.Ok);
		Test.Assert(first.Buffer == second.Buffer, "the same chunk");
		Test.Assert(second.Offset >= first.Offset + 256);
		Test.Assert((second.Offset % 16) == 0);
		Test.Assert(pool.ChunkCount == 1);
	}

	/// Growing ADDS a chunk rather than reallocating, so a range already handed out keeps the
	/// buffer it was given.
	[Test]
	public static void GrowingAddsAChunkAndLeavesTheOldRangesAlone()
	{
		let harness = scope Harness();
		let pool = scope GpuBufferPool(harness.Device, .Vertex | .CopyDst, 512, "test");

		let first = pool.Allocate(384, 16);
		let second = pool.Allocate(384, 16);

		Test.Assert(first.Ok && second.Ok);
		Test.Assert(pool.ChunkCount == 2);
		Test.Assert(first.Buffer != second.Buffer);
	}

	/// An allocation LARGER than a chunk gets a chunk sized to it.
	[Test]
	public static void AnOversizedAllocationGetsItsOwnChunk()
	{
		let harness = scope Harness();
		let pool = scope GpuBufferPool(harness.Device, .Vertex | .CopyDst, 256, "test");

		let big = pool.Allocate(8192, 16);
		Test.Assert(big.Ok);
		Test.Assert(big.Offset == 0);
	}

	[Test]
	public static void AllocatingNothingRefuses()
	{
		let harness = scope Harness();
		let pool = scope GpuBufferPool(harness.Device, .Vertex | .CopyDst, 256, "test");
		Test.Assert(!pool.Allocate(0, 16).Ok);
	}

	/// Each frame writes into its OWN region, because the GPU may still be reading the one
	/// two frames back.
	[Test]
	public static void EachFrameGetsItsOwnRegion()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 256);
		Test.Assert(ring.Reserve(4));

		ring.BeginFrame(0);
		let first = ring.Allocate();
		ring.EndFrame();

		ring.BeginFrame(1);
		let second = ring.Allocate();
		ring.EndFrame();

		Test.Assert(first.Ok && second.Ok);
		Test.Assert(first.SlotIndex != second.SlotIndex);
		Test.Assert(second.ByteOffset >= first.ByteOffset + 256 * 4 - 256);
	}

	/// A frame's region is REUSED once the ring comes round, which is what makes it a ring.
	[Test]
	public static void TheRingComesRound()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 256);
		Test.Assert(ring.Reserve(4));

		ring.BeginFrame(0);
		let first = ring.Allocate();
		ring.EndFrame();

		ring.BeginFrame(2);
		let third = ring.Allocate();
		ring.EndFrame();

		Test.Assert(first.SlotIndex == third.SlotIndex);
	}

	/// A region that runs out REFUSES rather than growing mid frame, which would move the
	/// buffer out from under the draws already recorded against it.
	[Test]
	public static void AnExhaustedRegionRefuses()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 256);
		Test.Assert(ring.Reserve(2));

		ring.BeginFrame(0);
		Test.Assert(ring.Allocate().Ok);
		Test.Assert(ring.Allocate().Ok);
		Test.Assert(!ring.Allocate().Ok, "the region held two");
		ring.EndFrame();
	}

	/// A run of slots is contiguous, which is what an instanced draw needs.
	[Test]
	public static void ARunOfSlotsIsContiguous()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 1, 64);
		Test.Assert(ring.Reserve(8));

		ring.BeginFrame(0);
		let run = ring.AllocateRange(3);
		let next = ring.Allocate();
		ring.EndFrame();

		Test.Assert(run.Ok && next.Ok);
		Test.Assert(next.SlotIndex == run.SlotIndex + 3);
	}

	/// A run asked for on an alignment starts on it, the slots skipped to get there unused: an
	/// instanced draw binds its run of offsets as a dynamic storage offset, which must sit on the
	/// device's storage offset alignment. Each frame's region aligns by its absolute offset.
	[Test]
	public static void AnAlignedRunStartsOnItsAlignment()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 16, .StorageRead, "test.offsets");
		Test.Assert(ring.Reserve(40));

		for (uint32 frame < 2)
		{
			ring.BeginFrame(frame);
			let first = ring.AllocateRange(3, 64);
			let second = ring.AllocateRange(2, 64);
			let unaligned = ring.AllocateRange(1);
			let third = ring.AllocateRange(1, 64);
			ring.EndFrame();

			Test.Assert(first.Ok && second.Ok && unaligned.Ok && third.Ok);
			Test.Assert(first.ByteOffset % 64 == 0);
			Test.Assert(second.ByteOffset % 64 == 0);
			Test.Assert(second.ByteOffset == first.ByteOffset + 64, "the run of three skipped one slot");
			Test.Assert(unaligned.ByteOffset == second.ByteOffset + 32, "no alignment asked, none skipped");
			Test.Assert(third.ByteOffset == second.ByteOffset + 64);
		}
	}

	/// A ring bound as a dynamic window has one more region at its end, so a window of a whole
	/// region's bytes fits at any run in the last frame's region; without it, no room is added.
	[Test]
	public static void ADynamicWindowRingHasARegionOfRoomAtItsEnd()
	{
		let harness = scope Harness();
		let plain = scope DynamicUniformRing(harness.Device, 2, 16, .StorageRead, "test.plain");
		Test.Assert(plain.Reserve(8));
		Test.Assert(harness.Device.Describe(plain.Buffer).Size == 2 * 8 * 16);

		let windowed = scope DynamicUniformRing(harness.Device, 2, 16, .StorageRead, "test.windowed");
		windowed.SetDynamicWindow(true);
		Test.Assert(windowed.Reserve(8));
		Test.Assert(windowed.RegionBytes == 8 * 16);
		Test.Assert(harness.Device.Describe(windowed.Buffer).Size == 3 * 8 * 16);

		// The last run of the last region: a window of a region from its offset is in the buffer.
		windowed.BeginFrame(1);
		let run = windowed.AllocateRange(8);
		windowed.EndFrame();
		Test.Assert(run.Ok);
		Test.Assert(run.ByteOffset + windowed.RegionBytes <= harness.Device.Describe(windowed.Buffer).Size);
	}

	/// Reserving MORE reallocates and bumps the generation, which is what a cache over the
	/// buffer keys on; reserving less or the same does not.
	[Test]
	public static void GrowingTheRingBumpsItsGeneration()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 256);

		Test.Assert(ring.Reserve(4));
		let generation = ring.Generation;
		Test.Assert(ring.ByteCapacity == 2 * 4 * 256);

		Test.Assert(ring.Reserve(2));
		Test.Assert(ring.Generation == generation, "it never shrinks");

		Test.Assert(ring.Reserve(16));
		Test.Assert(ring.Generation > generation);
		Test.Assert(ring.ByteCapacity == 2 * 16 * 256);
	}

	/// Allocating outside a frame, or before anything is reserved, refuses rather than
	/// handing back a pointer into nothing.
	[Test]
	public static void AllocatingWithoutAMappedFrameRefuses()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 256);

		Test.Assert(!ring.Allocate().Ok, "nothing is reserved");

		Test.Assert(ring.Reserve(4));
		Test.Assert(!ring.Allocate().Ok, "and no frame has begun");
	}

	/// The ring maps LAZILY: a frame that allocates nothing never maps it, so there is nothing
	/// to flush and, on a mapping a backend emulates with a CPU shadow, nothing to compare.
	[Test]
	public static void AFrameThatWritesNothingNeverMaps()
	{
		let harness = scope Harness();
		let ring = scope DynamicUniformRing(harness.Device, 2, 256);
		Test.Assert(ring.Reserve(4));

		ring.BeginFrame(2);
		Test.Assert(!ring.IsMappedThisFrame, "an untouched frame has not mapped");
		Test.Assert(ring.FrameAllocatedSlots == 0);
		ring.EndFrame(); // and there is nothing to flush

		ring.BeginFrame(2);
		Test.Assert(ring.AllocateRange(2).Ok);
		Test.Assert(ring.IsMappedThisFrame, "the first allocation mapped it");
		Test.Assert(ring.FrameAllocatedSlots == 2, "and EndFrame flushes exactly that much");
		ring.EndFrame();
		Test.Assert(!ring.IsMappedThisFrame);

		// Outside a frame nothing allocates: the region base is undefined.
		Test.Assert(!ring.Allocate().Ok);
		Test.Assert(ring.SlotsPerFrame == 4);
	}
}
