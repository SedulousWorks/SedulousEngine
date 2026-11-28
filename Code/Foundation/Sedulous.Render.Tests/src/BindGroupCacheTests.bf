using System;
using System.Collections;
using Sedulous.RHI;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The passes' bind group cache keeps a group only while every view it binds is the same view
/// of the same texture. TAA once checked only its jittered colour: on the player's first frame
/// the motion texture differed from every later frame's while the colour did not, so the group
/// built for one of its two history textures kept frame 0's motion vectors, and every other
/// frame's edges flickered. These replay that sequence on stand-ins; no device.
class BindGroupCacheTests
{
	/// A view stand-in, never bound: a distinct handle each time, as a device's are.
	private static uint32 sNextStub = 0;
	private static TextureViewHandle StubView() => .(sNextStub++, (1 << 24) | 1);

	private class StubGroup : IBindGroup
	{
		public IBindGroupLayout Layout => null;
		public void UpdateBindless(Span<BindlessUpdateEntry> entries) {}
	}


	/// TAA's inputs: jittered colour, motion, depth.
	private static BindGroupInputs<3> Inputs(TextureViewHandle colour, uint64 colourGeneration,
		TextureViewHandle motion, uint64 motionGeneration, TextureViewHandle depth, uint64 depthGeneration)
	{
		var inputs = BindGroupInputs<3>();
		inputs.Set(0, colour, colourGeneration);
		inputs.Set(1, motion, motionGeneration);
		inputs.Set(2, depth, depthGeneration);
		return inputs;
	}

	[Test]
	public static void AGroupIsRebuiltWhenAnyInputChangedNotOnlyTheFirst()
	{
		let colour = StubView();
		let motionFirst = StubView();
		let motion = StubView();
		let depth = StubView();
		let historyA = StubView();
		let historyB = StubView();
		let group0 = scope StubGroup();
		let group1 = scope StubGroup();
		let group2 = scope StubGroup();
		let cache = scope BindGroupCache<3>();

		// Frame 0 reads history A: the colour, the first frame's motion, the depth.
		let frame0 = Inputs(colour, 9, motionFirst, 3, depth, 1);
		Test.Assert(cache.Find(historyA, frame0, var stale) == null);
		Test.Assert(stale == null);
		cache.Store(historyA, frame0, group0);
		// Frame 1 reads history B with this frame's motion texture: a group of its own.
		let steady = Inputs(colour, 9, motion, 2, depth, 1);
		Test.Assert(cache.Find(historyB, steady, out stale) == null);
		cache.Store(historyB, steady, group1);

		// Frame 2 reads history A again: the same colour and depth, but this frame's motion. The
		// frame 0 group binds the wrong motion vectors, so it is handed back, not returned.
		Test.Assert(cache.Find(historyA, steady, out stale) == null);
		Test.Assert(stale == group0);
		Test.Assert(cache.Count == 1);
		cache.Store(historyA, steady, group2);

		// Steady state: both history textures hit with this frame's inputs.
		Test.Assert(cache.Find(historyA, steady, out stale) == group2);
		Test.Assert(stale == null);
		Test.Assert(cache.Find(historyB, steady, out stale) == group1);

		// The same view back over another texture (a new generation) is a different input.
		Test.Assert(cache.Find(historyB, Inputs(colour, 9, motion, 2, depth, 2), out stale) == null);
		Test.Assert(stale == group1);
		// History A is untouched by B's miss.
		Test.Assert(cache.Find(historyA, steady, out stale) == group2);

		// An input missing: no group can be built.
		var missing = steady;
		missing.Set(1, .Invalid, 0);
		Test.Assert(!missing.Complete);
		Test.Assert(steady.Complete);

		// Teardown hands every held group to the owner: A's (B's was handed back as stale).
		int released = 0;
		cache.Release(scope [&] (group) => { released++; });
		Test.Assert(released == 1);
		Test.Assert(cache.Count == 0);
	}

	/// A view made in a destroyed one's slot is another handle (its count moved on): a key or an
	/// input that is such a view is a miss, though its slot is the same.
	[Test]
	public static void AViewInADestroyedOnesSlotIsANewView()
	{
		let colour = StubView();
		let history = StubView();
		let group = scope StubGroup();
		let cache = scope BindGroupCache<3>();
		let inputs = Inputs(colour, 1, colour, 1, colour, 1);
		cache.Store(history, inputs, group);
		Test.Assert(cache.Find(history, inputs, var stale) == group);

		// The history key reborn in the same slot.
		let rebornHistory = TextureViewHandle(history.Index, history.Generation + 1);
		Test.Assert(cache.Find(rebornHistory, inputs, out stale) == null);

		// An input reborn in the same slot.
		let rebornColour = TextureViewHandle(colour.Index, colour.Generation + 1);
		Test.Assert(cache.Find(history, Inputs(rebornColour, 1, rebornColour, 1, rebornColour, 1), out stale) == null);
		Test.Assert(stale == group);
	}

	/// SSGI's composite also binds a scene's sky lighting buffer: two views of different scenes
	/// share one history texture when they take turns, so the buffer (and its context's
	/// generation) is an input like the views, and a group built with another scene's sky is not
	/// handed back.
	[Test]
	public static void TheBoundBufferAndItsGenerationAreInputsToo()
	{
		let colour = StubView();
		let history = StubView();
		// Two buffers' handles: plain values, no device needed.
		let skyA = BufferHandle(0, (1 << 24) | 1);
		let skyB = BufferHandle(1, (1 << 24) | 1);
		let group0 = scope StubGroup();
		let group1 = scope StubGroup();
		let cache = scope BindGroupCache<3>();

		var withA = Inputs(colour, 1, colour, 1, colour, 1);
		withA.SetBuffer(skyA, 7);
		cache.Store(history, withA, group0);
		Test.Assert(cache.Find(history, withA, var stale) == group0);

		// Another scene's sky.
		var withB = withA;
		withB.SetBuffer(skyB, 8);
		Test.Assert(cache.Find(history, withB, out stale) == null);
		Test.Assert(stale == group0);

		// The same buffer, rebuilt: a new context generation.
		cache.Store(history, withB, group1);
		var regenerated = withB;
		regenerated.SetBuffer(skyB, 9);
		Test.Assert(cache.Find(history, regenerated, out stale) == null);
		Test.Assert(stale == group1);
	}

	/// A pass keeps one entry per (view, frame in flight). A fixed table shared a slot between view
	/// 0 and view 8, so a ninth view rebuilt the first view's group under it every frame.
	[Test]
	public static void EveryViewAFrameDrawsHasSlotsOfItsOwnHoweverManyViews()
	{
		let slots = scope ViewSlots<int32>();
		slots.SetFramesInFlight(2);
		const uint32 cViews = 20;
		for (uint32 v < cViews)
		{
			for (uint32 f < 2)
				slots.At(v, f) = (int32)(v * 2 + f + 1);
		}
		Test.Assert(slots.Views == cViews);
		for (uint32 v < cViews)
		{
			for (uint32 f < 2)
				Test.Assert(slots.At(v, f) == (int32)(v * 2 + f + 1));
		}
		// The device's frame index wraps to the frames in flight.
		Test.Assert(slots.At(3, 4) == slots.At(3, 0));
		Test.Assert(slots.All.Length == cViews * 2);
	}
}
