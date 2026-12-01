using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The instance table: each mesh's record written once per frame at most, and only when it
/// changed; slots found by scene and entity, freed when the entity is no longer drawn; the copy
/// into the table recorded between two transitions.
class InstanceTableTests
{
	private const uint64 cSceneA = 11;
	private const uint64 cSceneB = 12;
	private static readonly Color cWhite = .(1, 1, 1, 1);

	private static uint64 Entity(uint32 index, uint32 generation) => ((uint64)generation << 32) | index;

	private static Float4x4 At(float x) => Float4x4.Translation(.(x, 0, 0));

	private static bool Same(Float4x4 a, Float4x4 b)
	{
		var a, b;
		return Internal.MemCmp(&a, &b, sizeof(Float4x4)) == 0;
	}

	/// A Null encoder whose buffer copies happen as they are recorded, on the Null device's CPU
	/// memory, so a test reads back what reached the table.
	private class CopyingEncoder : NullCommandEncoder, ICommandEncoder
	{
		private NullDevice mDevice;

		public this(NullDevice device)
		{
			mDevice = device;
		}

		public new void CopyBufferToBuffer(BufferHandle src, uint64 srcOffset, BufferHandle dst, uint64 dstOffset,
			uint64 size)
		{
			let from = (uint8*)mDevice.Map(src);
			let to = (uint8*)mDevice.Map(dst);
			Test.Assert((from != null) && (to != null));
			Test.Assert((srcOffset + size) <= mDevice.Describe(src).Size);
			Test.Assert((dstOffset + size) <= mDevice.Describe(dst).Size);
			Internal.MemCpy(to + (int)dstOffset, from + (int)srcOffset, (int)size);
		}
	}

	/// What the table's buffer holds at `slot`, after the copies.
	private static MeshInstanceData Uploaded(Bed bed, uint32 slot)
	{
		let records = (MeshInstanceData*)bed.Device.Map(bed.Table.Buffer);
		return records[slot];
	}

	/// Whether the table's buffer holds the mirror's record for each of the first `count` slots.
	private static bool TableHoldsTheMirror(Bed bed, uint32 count)
	{
		for (uint32 slot < count)
		{
			var held = Uploaded(bed, slot);
			var kept = bed.Table.Record(slot);
			if (Internal.MemCmp(&held, &kept, sizeof(MeshInstanceData)) != 0)
				return false;
		}
		return true;
	}

	/// A Null device, the table, and one encoder each frame records into: a copying one when
	/// `Copying` is set.
	private class Bed
	{
		public bool Copying = false;
		public NullDevice Device = new .() ~ delete _;
		public InstanceTable Table;
		private ICommandPool mPool;
		private ICommandEncoder mEncoder;
		private uint32 mFrame = 0;

		public this()
		{
			Table = new .(Device, 2);
			mPool = Device.CreateCommandPool(.Graphics).Value;
		}

		public ~this()
		{
			delete Table;
			Table = null;
			Device.DestroyCommandPool(ref mPool);
		}

		public void Begin()
		{
			mEncoder = Copying ? new CopyingEncoder(Device) : mPool.CreateEncoder().Value;
			Table.BeginFrame(mFrame % 2);
		}

		/// Ends the frame's writes and records the upload.
		public InstanceTableFrameStats End()
		{
			Table.EndScenes();
			Table.Upload(mEncoder);
			if (Copying)
			{
				delete mEncoder;
				mEncoder = null;
			}
			else
				mPool.DestroyEncoder(ref mEncoder);
			mFrame++;
			return Table.FrameStats;
		}
	}

	[Test]
	public static void ARecordAtRestUploadsNothingAndRecordsNoTransition()
	{
		let bed = scope Bed();
		bed.Begin();
		let slot = bed.Table.Write(cSceneA, Entity(0, 1), At(1), cWhite);
		let first = bed.End();
		Test.Assert(first.Written == 1);
		Test.Assert(first.Copies == 1);
		Test.Assert(first.Transitions == 2);
		Test.Assert(Same(bed.Table.Record(slot).PrevWorld, At(1)), "a new slot: no motion on its first frame");

		for (int i < 3)
		{
			bed.Begin();
			Test.Assert(bed.Table.Write(cSceneA, Entity(0, 1), At(1), cWhite) == slot);
			let rest = bed.End();
			Test.Assert(rest.Written == 0);
			Test.Assert(rest.Copies == 0);
			Test.Assert(rest.Transitions == 0);
		}
	}

	[Test]
	public static void AMovedRecordUploadsOnItsFrameAndOnceMoreAsItsPreviousCatchesUp()
	{
		let bed = scope Bed();
		bed.Begin();
		let slot = bed.Table.Write(cSceneA, Entity(3, 1), At(1), cWhite);
		bed.End();

		bed.Begin();
		bed.Table.Write(cSceneA, Entity(3, 1), At(2), cWhite);
		Test.Assert(bed.End().Written == 1);
		Test.Assert(Same(bed.Table.Record(slot).World, At(2)));
		Test.Assert(Same(bed.Table.Record(slot).PrevWorld, At(1)));

		bed.Begin();
		bed.Table.Write(cSceneA, Entity(3, 1), At(2), cWhite);
		Test.Assert(bed.End().Written == 1, "its previous world catches up");
		Test.Assert(Same(bed.Table.Record(slot).PrevWorld, At(2)));

		bed.Begin();
		bed.Table.Write(cSceneA, Entity(3, 1), At(2), cWhite);
		Test.Assert(bed.End().Written == 0, "at rest");
	}

	[Test]
	public static void TheSlotOfAnEntityNoLongerDrawnIsFreedAndReused()
	{
		let bed = scope Bed();
		bed.Begin();
		let gone = bed.Table.Write(cSceneA, Entity(0, 1), At(1), cWhite);
		bed.Table.Write(cSceneA, Entity(1, 1), At(2), cWhite);
		bed.End();
		Test.Assert(bed.Table.LiveSlots == 2);

		bed.Begin();
		bed.Table.Write(cSceneA, Entity(1, 1), At(2), cWhite); // entity 0 not drawn
		bed.End();
		Test.Assert(bed.Table.LiveSlots == 1);

		bed.Begin();
		bed.Table.Write(cSceneA, Entity(1, 1), At(2), cWhite);
		Test.Assert(bed.Table.Write(cSceneA, Entity(5, 1), At(3), cWhite) == gone);
		bed.End();
	}

	[Test]
	public static void AnEntityTakingAFreedIndexGetsItsOwnSlotWithoutTheOldMotion()
	{
		let bed = scope Bed();
		bed.Begin();
		bed.Table.Write(cSceneA, Entity(4, 1), At(1), cWhite);
		bed.End();

		// The same frame destroyed the entity and made another at its index (a new generation).
		bed.Begin();
		let fresh = bed.Table.Write(cSceneA, Entity(4, 2), At(9), cWhite);
		bed.End();
		Test.Assert(Same(bed.Table.Record(fresh).PrevWorld, At(9)), "not the old entity's matrix");
		Test.Assert(bed.Table.LiveSlots == 1);
	}

	[Test]
	public static void TheItemsOneEntityIsSplitIntoShareItsSlotAndFirstWrite()
	{
		let bed = scope Bed();
		bed.Begin();
		bed.Table.Write(cSceneA, Entity(2, 1), At(1), cWhite);
		bed.End();

		bed.Begin();
		let frame = bed.Table.Write(cSceneA, Entity(2, 1), At(2), cWhite);
		let glass = bed.Table.Write(cSceneA, Entity(2, 1), At(2), cWhite);
		Test.Assert(glass == frame);
		bed.End();
		Test.Assert(Same(bed.Table.Record(frame).PrevWorld, At(1)), "the second write kept the true previous");
	}

	[Test]
	public static void TwoScenesWithTheSameEntityIndexStayApart()
	{
		let bed = scope Bed();
		bed.Begin();
		let a = bed.Table.Write(cSceneA, Entity(0, 1), At(1), cWhite);
		let b = bed.Table.Write(cSceneB, Entity(0, 1), At(2), cWhite);
		bed.End();
		Test.Assert(a != b);
		Test.Assert(Same(bed.Table.Record(a).World, At(1)));
		Test.Assert(Same(bed.Table.Record(b).World, At(2)));
	}

	[Test]
	public static void ASceneNotDrawnKeepsItsSlotsAndOneGoneLongEnoughDropsThem()
	{
		let bed = scope Bed();
		bed.Begin();
		bed.Table.Write(cSceneA, Entity(0, 1), At(1), cWhite);
		let hidden = bed.Table.Write(cSceneB, Entity(0, 1), At(2), cWhite);
		bed.End();

		// Scene B is a hidden editor page: frames go by without it.
		for (int i < 3)
		{
			bed.Begin();
			bed.Table.Write(cSceneA, Entity(0, 1), At(1), cWhite);
			bed.End();
		}
		Test.Assert(bed.Table.LiveSlots == 2);
		bed.Begin();
		Test.Assert(bed.Table.Write(cSceneB, Entity(0, 1), At(2), cWhite) == hidden);
		Test.Assert(bed.End().Written == 0, "back as it was left");

		for (uint32 i <= InstanceTable.cSceneDropFrames + 1)
		{
			bed.Begin();
			bed.Table.Write(cSceneA, Entity(0, 1), At(1), cWhite);
			bed.End();
		}
		Test.Assert(bed.Table.LiveSlots == 1);
	}

	[Test]
	public static void GrowthMakesTheTableAgainAndFillsItWhole()
	{
		let bed = scope Bed();
		bed.Copying = true;
		let count = InstanceTable.cInitialSlots + 10;
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(i), cWhite);
		let grown = bed.End();
		Test.Assert(grown.Grew);
		Test.Assert(bed.Table.Capacity >= count);
		Test.Assert(grown.Bytes == (uint64)count * (uint64)sizeof(MeshInstanceData));
		Test.Assert(TableHoldsTheMirror(bed, count));
		let generation = bed.Table.Generation;

		bed.Begin();
		uint32 last = 0;
		for (uint32 i < count)
			last = bed.Table.Write(cSceneA, Entity(i, 1), At(i), cWhite);
		let steady = bed.End();
		Test.Assert(!steady.Grew);
		Test.Assert(steady.Written == 0);
		Test.Assert(bed.Table.Generation == generation);
		Test.Assert(Same(bed.Table.Record(last).World, At(count - 1)));
	}

	[Test]
	public static void ScatteredChangesCopyAsOneSpanAndNeighboursAsOneRun()
	{
		let bed = scope Bed();
		uint32 count = 1000;
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(0), cWhite);
		bed.End();
		bed.Begin(); // nothing moved: no writes
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(0), cWhite);
		Test.Assert(bed.End().Written == 0);

		// Ten neighbours move: one run, one copy.
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(((i >= 100) && (i < 110)) ? 1 : 0), cWhite);
		let run = bed.End();
		Test.Assert(run.Written == 10);
		Test.Assert(run.Copies == 1);

		// Every other slot moves: more runs than cMaxCopyRuns, one span.
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(((i % 2) == 0) ? 3 : 0), cWhite);
		let scattered = bed.End();
		Test.Assert(scattered.Copies == 1);
		Test.Assert(scattered.Bytes == 999 * (uint64)sizeof(MeshInstanceData), "first to last changed slot");
	}

	[Test]
	public static void ChangesInSlotOrderCopyAsOneRunAndATintAloneWritesOnce()
	{
		let bed = scope Bed();
		bed.Copying = true;
		uint32 count = 300;
		for (int f < 2) // made, then the previous worlds catch up
		{
			bed.Begin();
			for (uint32 i < count)
				bed.Table.Write(cSceneA, Entity(i, 1), At(0), cWhite);
			bed.End();
		}
		// Everything moves: one run, one copy.
		bed.Begin();
		uint32 last = 0;
		for (uint32 i < count)
			last = bed.Table.Write(cSceneA, Entity(i, 1), At(2), cWhite);
		let moved = bed.End();
		Test.Assert(moved.Written == count);
		Test.Assert(moved.Copies == 1);
		Test.Assert(moved.Bytes == (uint64)count * (uint64)sizeof(MeshInstanceData));
		Test.Assert(Same(bed.Table.Record(last).PrevWorld, At(0)));
		Test.Assert(TableHoldsTheMirror(bed, count));

		// A tint alone changes: written, its previous world already equal to its world.
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(2), cWhite);
		bed.End(); // the catch up
		Color red = .(1, 0, 0, 1);
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(2), (i == 7) ? red : cWhite);
		Test.Assert(bed.End().Written == 1);
		Test.Assert(bed.Table.Record(7).Tint == red);
		Test.Assert(Uploaded(bed, 7).Tint == red);
		Test.Assert(TableHoldsTheMirror(bed, count));
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), At(2), (i == 7) ? red : cWhite);
		Test.Assert(bed.End().Written == 0, "nothing to catch up after a tint");
	}

	/// Changes out of slot order (items arriving in another order than their slots) are copied
	/// in the order they were marked while they make few runs, else sorted into slot order; each
	/// record arrives as the frame left it.
	[Test]
	public static void ChangesOutOfSlotOrderCopyEachRecordAsTheFrameLeftIt()
	{
		let bed = scope Bed();
		bed.Copying = true;
		uint32 count = 200;
		for (int f < 2)
		{
			bed.Begin();
			for (uint32 i < count)
				bed.Table.Write(cSceneA, Entity(i, 1), At(0), cWhite);
			bed.End();
		}
		// Every third mesh moves, written from the last back: more runs than cMaxCopyRuns.
		bed.Begin();
		for (int i = (int)count - 1; i >= 0; i--)
			bed.Table.Write(cSceneA, Entity((uint32)i, 1), At(((i % 3) == 0) ? 5 : 0), cWhite);
		let scattered = bed.End();
		Test.Assert(scattered.Copies == 1);
		Test.Assert(scattered.Bytes == 199 * (uint64)sizeof(MeshInstanceData), "first to last changed slot");
		Test.Assert(Same(bed.Table.Record(198).World, At(5)));
		Test.Assert(TableHoldsTheMirror(bed, count));

		for (int f < 2) // back at rest, then caught up
		{
			bed.Begin();
			for (uint32 i < count)
				bed.Table.Write(cSceneA, Entity(i, 1), At(0), cWhite);
			bed.End();
		}
		// A few out of order: within cMaxCopyRuns, each its own run, copied from its own place in
		// staging. Each moves somewhere of its own, so a run copied from another's record shows.
		bed.Begin();
		for (int i = (int)count - 1; i >= 0; i--)
			bed.Table.Write(cSceneA, Entity((uint32)i, 1), At(((i % 50) == 0) ? (7 + i / 50) : 0), cWhite);
		let few = bed.End();
		Test.Assert(few.Written == 4);
		Test.Assert(few.Copies == 4);
		Test.Assert(Same(Uploaded(bed, 150).World, At(10)));
		Test.Assert(TableHoldsTheMirror(bed, count));
	}

	[Test]
	public static void AnItemWithNoEntityHasASlotForItsFrameAlone()
	{
		let bed = scope Bed();
		bed.Begin();
		let slot = bed.Table.Write(cSceneA, 0, At(5), cWhite);
		Test.Assert(Same(bed.Table.Record(slot).PrevWorld, At(5)));
		bed.End();
		Test.Assert(bed.Table.LiveSlots == 1);

		bed.Begin(); // the next frame frees it before anything is written
		Test.Assert(bed.Table.LiveSlots == 0);
		Test.Assert(bed.Table.Write(cSceneA, 0, At(6), cWhite) == slot);
		bed.End();
	}

	/// One frame of a scene of three meshes, the first at `x`; `outSlots` takes each one's slot.
	private static void MeshFrame(MeshRenderer renderer, RenderFrameFixture fixture, StaticMesh cube,
		Material material, uint32 index, float x, List<uint32> outSlots)
	{
		let scene = scope ExtractedScene();
		for (uint32 i < 3)
		{
			let md = scene.Add<MeshRenderData>();
			md.Mesh = cube;
			md.Material = material;
			md.RendererId = renderer.RendererId;
			md.Category = RenderCategories.Opaque;
			md.Scene = cSceneA;
			md.EntityId = Entity(i, 1);
			md.World = At((i == 0) ? x : i);
		}
		renderer.PrepareFrame(3, index % 2);
		ExtractedScene[1] scenes = .(scene);
		renderer.UploadSkinning(scenes, fixture.Encoder);
		outSlots.Clear();
		for (let data in scene.Items)
			outSlots.Add(((MeshRenderData)data).InstanceSlot);
		renderer.FinishFrame();
	}

	[Test]
	public static void TheMeshRenderersFrameGivesEachMeshItsRecordWrittenOnlyWhenItMoves()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;
		let renderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		if (renderer.Initialize() case .Err)
			return;
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MaterialPresets.CreatePbr("lit", .(1, 1, 1, 1), 0.0f, 0.5f);
		defer delete material;

		let slots = scope List<uint32>();
		MeshFrame(renderer, fixture, cube, material, 0, 0, slots);
		Test.Assert(slots.Count == 3);
		for (let slot in slots)
			Test.Assert(slot != MeshRenderData.cNoInstanceSlot);
		Test.Assert(renderer.InstanceRecords.FrameStats.Written == 3);
		let first = slots[0];

		MeshFrame(renderer, fixture, cube, material, 1, 0, slots);
		Test.Assert(slots[0] == first);
		Test.Assert(renderer.InstanceRecords.FrameStats.Written == 0, "at rest: nothing written");

		MeshFrame(renderer, fixture, cube, material, 2, 4, slots); // the first moves
		Test.Assert(renderer.InstanceRecords.FrameStats.Written == 1);
		Test.Assert(Same(renderer.InstanceRecords.Record(first).World, At(4)));
		Test.Assert(Same(renderer.InstanceRecords.Record(first).PrevWorld, At(0)));
	}

	/// A run whose item was never given a slot (resolved with no upload this frame) is not drawn,
	/// though the table and its bind group are there from an earlier frame.
	[Test]
	public static void AMeshResolvedWithNoUploadIsNotDrawn()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;
		let renderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		if (renderer.Initialize() case .Err)
			return;
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MaterialPresets.CreatePbr("lit", .(1, 1, 1, 1), 0.0f, 0.5f);
		defer delete material;
		let rd = scope MeshRenderData();
		rd.WorldRadius = 1.0f;
		rd.Mesh = cube;
		rd.Material = material;
		rd.RendererId = renderer.RendererId;
		rd.Category = RenderCategories.Opaque;
		var item = DrawItem(0, rd);
		let slots = scope List<uint32>();
		MeshFrame(renderer, fixture, cube, material, 0, 0, slots); // the table made and bound
		Test.Assert(renderer.InstanceRecords.Buffer.IsValid);
		renderer.PrepareFrame(1, 1);
		let draws = scope List<ResolvedDraw>();
		renderer.Resolve(RenderRecordContext(), .(&item, 1), draws);
		renderer.FinishFrame();
		Test.Assert(draws.IsEmpty);
	}

	/// A frame that changes enough records stages them in pieces across the job system; every
	/// record still reaches its own slot.
	[Test]
	public static void ManyChangesStagedInPiecesEachReachTheirSlot()
	{
		InitGlobalJobSystem(4);
		defer ShutdownGlobalJobSystem();
		let bed = scope Bed();
		bed.Copying = true;
		uint32 count = 20000;
		for (int f < 2)
		{
			bed.Begin();
			for (uint32 i < count)
				bed.Table.Write(cSceneA, Entity(i, 1), At(0), cWhite);
			bed.End();
		}
		// Two runs, so the second's pieces start part way into the staging.
		bed.Begin();
		for (uint32 i < count)
			bed.Table.Write(cSceneA, Entity(i, 1), (i == 9000) ? At(0) : At(i + 1), cWhite);
		let moved = bed.End();
		Test.Assert(moved.Written == count - 1);
		Test.Assert(moved.Copies == 2);
		Test.Assert(Same(Uploaded(bed, 19999).World, At(20000)));
		Test.Assert(TableHoldsTheMirror(bed, count));
	}

	private static void ManyMeshesFrame(MeshRenderer renderer, RenderFrameFixture fixture, StaticMesh cube,
		Material material, uint32 count, uint32 index, float offset, List<uint32> outSlots)
	{
		let scene = scope ExtractedScene();
		for (uint32 i < count)
		{
			let md = scene.Add<MeshRenderData>();
			md.Mesh = cube;
			md.Material = material;
			md.RendererId = renderer.RendererId;
			md.Category = RenderCategories.Opaque;
			md.Scene = cSceneA;
			md.EntityId = Entity(i, 1);
			md.World = At(i + offset);
		}
		renderer.PrepareFrame(count, index % 2);
		ExtractedScene[1] scenes = .(scene);
		renderer.UploadSkinning(scenes, fixture.Encoder);
		outSlots.Clear();
		for (let data in scene.Items)
			outSlots.Add(((MeshRenderData)data).InstanceSlot);
		renderer.FinishFrame();
	}

	/// Enough meshes to refresh across the job system and to stage in pieces at once: every
	/// record is still the one its mesh carries.
	[Test]
	public static void RefreshedAcrossTheJobSystemEveryRecordIsTheOneItsMeshCarries()
	{
		InitGlobalJobSystem(4);
		defer ShutdownGlobalJobSystem();
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;
		let renderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		if (renderer.Initialize() case .Err)
			return;
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MaterialPresets.CreatePbr("lit", .(1, 1, 1, 1), 0.0f, 0.5f);
		defer delete material;

		const uint32 cMeshes = 10000;
		let slots = scope List<uint32>();
		ManyMeshesFrame(renderer, fixture, cube, material, cMeshes, 0, 0, slots);
		ManyMeshesFrame(renderer, fixture, cube, material, cMeshes, 1, 0, slots); // previous worlds catch up
		Test.Assert(renderer.InstanceRecords.FrameStats.Written == 0);
		ManyMeshesFrame(renderer, fixture, cube, material, cMeshes, 2, 0.5f, slots); // every mesh moves
		let moved = renderer.InstanceRecords.FrameStats;
		Test.Assert(moved.Written == cMeshes);
		Test.Assert(moved.Bytes == (uint64)cMeshes * (uint64)sizeof(MeshInstanceData));
		Test.Assert(slots.Count == cMeshes);
		uint32 wrong = 0;
		for (uint32 i < cMeshes)
		{
			let record = renderer.InstanceRecords.Record(slots[i]);
			if (!Same(record.World, At(i + 0.5f)) || !Same(record.PrevWorld, At(i)))
				wrong++;
		}
		Test.Assert(wrong == 0);
	}
}
