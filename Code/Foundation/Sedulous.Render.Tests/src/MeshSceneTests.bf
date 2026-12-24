using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The mesh scene: objects by handle, batches by exact key, a batch's members packed in a
/// contiguous slot range that grows and shrinks, free ranges merged and compacted, the records and
/// the changed slots, the previous world's catch-up, and hidden objects keeping their place.
class MeshSceneTests
{
	/// A scene, two meshes, two materials and a one slot material list of each.
	private class Fixture
	{
		public MeshScene Scene = new .() ~ delete _;
		public StaticMesh Box = new .() ~ delete _;
		public StaticMesh Ball = new .() ~ delete _;
		public Material Red ~ delete _;
		public Material Blue ~ delete _;
		public Material[] RedSlot = new Material[1] ~ delete _;
		public Material[] BlueSlot = new Material[1] ~ delete _;
		public AABB Unit = .(.(-1, -1, -1), .(1, 1, 1));

		public this()
		{
			Red = scope MaterialBuilder("red")..Shader("forward").Build();
			Blue = scope MaterialBuilder("blue")..Shader("forward").Build();
			RedSlot[0] = Red;
			BlueSlot[0] = Blue;
		}

		public MeshObjectDescription Describe(StaticMesh mesh, Material[] slots, int count = 1)
		{
			var description = MeshObjectDescription();
			description.Mesh = mesh;
			description.Materials = .(slots, 0, count);
			return description;
		}

		public MeshObjectHandle AddAt(float x, StaticMesh mesh, Material[] slots)
		{
			return Scene.Add(Describe(mesh, slots), Float4x4.Translation(.(x, 0, 0)), Unit);
		}

		/// Whether every live batch's members sit inside its range, one member per slot.
		public void CheckPacked()
		{
			for (uint32 b < 64)
			{
				if (!Scene.IsBatch(b))
					continue;
				let view = Scene.Batch(b);
				Test.Assert(view.MemberCount <= view.Capacity, "a batch's members fit its range");
				Test.Assert(view.MemberCount == Scene.BatchMembers(b).Length, "a member per slot");
			}
		}
	}

	private static bool Listed(Span<uint32> slots, uint32 slot)
	{
		for (let listed in slots)
		{
			if (listed == slot)
				return true;
		}
		return false;
	}

	private static bool Near(float a, float b) => Math.Abs(a - b) < 0.0001f;

	[Test]
	public static void ObjectsOfOneKeyShareABatchAndAnythingElseMakesAnother()
	{
		let f = scope Fixture();
		let a = f.AddAt(0, f.Box, f.RedSlot);
		let b = f.AddAt(1, f.Box, f.RedSlot);
		let c = f.AddAt(2, f.Box, f.BlueSlot);
		let d = f.AddAt(3, f.Ball, f.RedSlot);
		var tint = MaterialPropertyOverride();
		tint.Name = scope String("BaseColor");
		tint.Size = sizeof(Float4);
		tint.Value = .(1, 0, 0, 1);
		var alone = f.Describe(f.Box, f.RedSlot);
		alone.Overrides = .(&tint, 1);
		let e = f.Scene.Add(alone, .Identity(), f.Unit);

		Test.Assert(f.Scene.ObjectCount == 5);
		Test.Assert(f.Scene.BatchOf(a) == f.Scene.BatchOf(b), "one key, one batch");
		Test.Assert(f.Scene.BatchOf(a) != f.Scene.BatchOf(c), "another material, another batch");
		Test.Assert(f.Scene.BatchOf(a) != f.Scene.BatchOf(d), "another mesh, another batch");
		Test.Assert(f.Scene.BatchOf(e) != f.Scene.BatchOf(a), "the same key, but its own properties");
		Test.Assert(f.Scene.BatchCount == 4);
		Test.Assert(f.Scene.SlotOf(b) == f.Scene.SlotOf(a) + 1, "packed in the batch's range");

		var skinned = f.Describe(f.Box, f.RedSlot);
		skinned.Skinned = true;
		var masked = f.Describe(f.Box, f.RedSlot);
		masked.Category = RenderCategories.Masked;
		Test.Assert(f.Scene.BatchOf(f.Scene.Add(skinned, .Identity(), f.Unit)) != f.Scene.BatchOf(a), "skinned, another batch");
		Test.Assert(f.Scene.BatchOf(f.Scene.Add(masked, .Identity(), f.Unit)) != f.Scene.BatchOf(a), "another category, another batch");

		Test.Assert(!f.Scene.Add(f.Describe(null, f.RedSlot), .Identity(), f.Unit).IsAssigned, "no mesh is refused");
		Test.Assert(!f.Scene.Add(f.Describe(f.Box, f.RedSlot, 0), .Identity(), f.Unit).IsAssigned, "no material is refused");
	}

	[Test]
	public static void ARemovedObjectsHandleReadsAsGoneAndItsIndexsNextObjectHasItsOwn()
	{
		let f = scope Fixture();
		let a = f.AddAt(0, f.Box, f.RedSlot);
		f.Scene.Remove(a);
		Test.Assert(!f.Scene.IsValid(a));
		Test.Assert(f.Scene.ObjectCount == 0);
		Test.Assert(f.Scene.BatchCount == 0, "its batch went with its last member");
		let b = f.AddAt(1, f.Box, f.RedSlot);
		Test.Assert(b.Index == a.Index, "the index is taken again");
		Test.Assert(!(b == a), "in another generation");
		Test.Assert(f.Scene.IsValid(b));
		f.Scene.SetTransform(a, .Identity(), f.Unit); // a stale handle changes nothing
		f.Scene.Remove(a);
		Test.Assert(f.Scene.IsValid(b));
		Test.Assert(Near(f.Scene.Spheres[b.Index].X, 1.0f));
	}

	[Test]
	public static void AMemberRemovedFromTheMiddleIsFilledByTheLastWithItsRecord()
	{
		let f = scope Fixture();
		MeshObjectHandle[4] h = default;
		for (uint32 i < 4)
			h[i] = f.AddAt((float)i, f.Box, f.RedSlot);
		let first = f.Scene.SlotOf(h[0]);
		f.Scene.BeginFrame();
		f.Scene.Remove(h[1]);
		Test.Assert(f.Scene.SlotOf(h[3]) == first + 1, "the last moved into the hole");
		Test.Assert(Near(f.Scene.Records[first + 1].World.M[3][0], 3.0f), "its record with it");
		Test.Assert(Listed(f.Scene.ChangedSlots, first + 1), "and listed for the upload");
		Test.Assert(f.Scene.Batch(f.Scene.BatchOf(h[0])).MemberCount == 3);
		f.CheckPacked();
	}

	[Test]
	public static void ABatchThatFillsItsRangeDoublesAndOneEmptiedToAQuarterHalves()
	{
		let f = scope Fixture();
		let h = scope List<MeshObjectHandle>();
		for (uint32 i < 4)
			h.Add(f.AddAt((float)i, f.Box, f.RedSlot));
		let batch = f.Scene.BatchOf(h[0]);
		Test.Assert(f.Scene.Batch(batch).Capacity == MeshScene.cMinRange);
		h.Add(f.AddAt(4.0f, f.Box, f.RedSlot)); // the fifth: the range doubles
		Test.Assert(f.Scene.Batch(batch).Capacity == 8);
		for (uint32 i < 5) // every record came along, in its member's place
			Test.Assert(Near(f.Scene.Records[f.Scene.SlotOf(h[i])].World.M[3][0], (float)i), "a record moved with its member");
		Test.Assert(f.Scene.FreeSlots == 4, "the old range, free");

		for (uint32 i = 5; i < 16; i++)
			h.Add(f.AddAt((float)i, f.Box, f.RedSlot));
		Test.Assert(f.Scene.Batch(batch).Capacity == 16);
		while (h.Count > 3)
			f.Scene.Remove(h.PopBack());
		Test.Assert(f.Scene.Batch(batch).Capacity <= 8, "shrunk as it emptied below a quarter");
		for (uint32 i < 3)
			Test.Assert(Near(f.Scene.Records[f.Scene.SlotOf(h[i])].World.M[3][0], (float)i), "a record kept through the shrink");
		f.CheckPacked();
	}

	[Test]
	public static void FreedRangesMergeAndAreTakenAgainAndCompactClosesThemPastHalf()
	{
		let f = scope Fixture();
		let a = f.AddAt(0, f.Box, f.RedSlot); // batch at 0..3
		let b = f.AddAt(1, f.Box, f.BlueSlot); // batch at 4..7
		let c = f.AddAt(2, f.Ball, f.RedSlot); // batch at 8..11
		Test.Assert(f.Scene.SlotSpan == 12);
		f.Scene.Remove(a);
		f.Scene.Remove(b);
		Test.Assert(f.Scene.FreeSlots == 8, "0..7, one merged range");
		let d = f.AddAt(3, f.Ball, f.BlueSlot); // a new batch takes it
		Test.Assert(f.Scene.SlotOf(d) == 0);
		Test.Assert(f.Scene.SlotSpan == 12);
		Test.Assert(!f.Scene.Compact(), "free 4 of 12: below half");

		f.Scene.Remove(d);
		Test.Assert(f.Scene.Compact(), "8 free of 12");
		Test.Assert(f.Scene.SlotSpan == 4);
		Test.Assert(f.Scene.FreeSlots == 0);
		Test.Assert(f.Scene.SlotOf(c) == 0);
		Test.Assert(Near(f.Scene.Records[0].World.M[3][0], 2.0f), "c's record moved with it");
	}

	/// Past half means more free than half of what is in use: 4 free beside 4 in use compacts.
	[Test]
	public static void CompactRunsWhenTheFreeSlotsPassHalfOfThoseInUse()
	{
		let f = scope Fixture();
		let a = f.AddAt(0, f.Box, f.RedSlot); // batch at 0..3
		let b = f.AddAt(1, f.Box, f.BlueSlot); // batch at 4..7
		f.Scene.Remove(a);
		Test.Assert((f.Scene.FreeSlots == 4) && (f.Scene.SlotSpan == 8));
		Test.Assert(f.Scene.Compact(), "4 free beside 4 in use");
		Test.Assert(f.Scene.SlotOf(b) == 0);
	}

	[Test]
	public static void AMoveWritesTheWorldItHadAsThePreviousWhichCatchesUpTheNextFrame()
	{
		let f = scope Fixture();
		let a = f.AddAt(0, f.Box, f.RedSlot);
		let slot = f.Scene.SlotOf(a);
		Test.Assert(Near(f.Scene.Records[slot].PrevWorld.M[3][0], 0.0f), "no motion on its first frame");
		f.Scene.BeginFrame();
		Test.Assert(f.Scene.ChangedSlots.IsEmpty);
		f.Scene.SetTransform(a, Float4x4.Translation(.(5, 0, 0)), f.Unit);
		Test.Assert(Near(f.Scene.Records[slot].World.M[3][0], 5.0f));
		Test.Assert(Near(f.Scene.Records[slot].PrevWorld.M[3][0], 0.0f));
		Test.Assert(Near(f.Scene.Spheres[a.Index].X, 5.0f));
		Test.Assert(f.Scene.ChangedSlots.Length == 1);
		f.Scene.BeginFrame(); // at rest: the previous world catches up, written once more
		Test.Assert(Near(f.Scene.Records[slot].PrevWorld.M[3][0], 5.0f));
		Test.Assert(f.Scene.ChangedSlots.Length == 1);
		f.Scene.BeginFrame();
		Test.Assert(f.Scene.ChangedSlots.IsEmpty, "and then nothing");
	}

	[Test]
	public static void SetChangesNothingForTheSameDescriptionRewritesForAColourAndMovesForAMaterial()
	{
		let f = scope Fixture();
		let a = f.AddAt(0, f.Box, f.RedSlot);
		let b = f.AddAt(1, f.Box, f.RedSlot);
		f.Scene.BeginFrame();
		f.Scene.Set(a, f.Describe(f.Box, f.RedSlot));
		Test.Assert(f.Scene.ChangedSlots.IsEmpty, "the same description changes nothing");

		var tinted = f.Describe(f.Box, f.RedSlot);
		tinted.Color = .(0.5f, 0.0f, 0.0f, 1.0f);
		f.Scene.Set(a, tinted);
		Test.Assert(f.Scene.BatchOf(a) == f.Scene.BatchOf(b), "a colour keeps the batch");
		Test.Assert(Near(f.Scene.Records[f.Scene.SlotOf(a)].Tint.R, 0.5f), "and rewrites the record");
		Test.Assert(Listed(f.Scene.ChangedSlots, f.Scene.SlotOf(a)));

		// Moved, then tinted in the same frame: the rewrite keeps the world it had before the move
		// as the previous one.
		f.Scene.BeginFrame();
		f.Scene.SetTransform(a, Float4x4.Translation(.(5, 0, 0)), f.Unit);
		tinted.Color = .(0.25f, 0.0f, 0.0f, 1.0f);
		f.Scene.Set(a, tinted);
		let record = f.Scene.Records[f.Scene.SlotOf(a)];
		Test.Assert(Near(record.World.M[3][0], 5.0f) && Near(record.PrevWorld.M[3][0], 0.0f), "the previous world survives the rewrite");

		f.Scene.Set(a, f.Describe(f.Box, f.BlueSlot));
		Test.Assert(f.Scene.BatchOf(a) != f.Scene.BatchOf(b), "a material moves it");
		Test.Assert(f.Scene.Batch(f.Scene.BatchOf(b)).MemberCount == 1);
		f.CheckPacked();
	}

	[Test]
	public static void AHiddenObjectKeepsItsBatchAndSlotAndIsNeverVisible()
	{
		let f = scope Fixture();
		let a = f.AddAt(0, f.Box, f.RedSlot);
		let slot = f.Scene.SlotOf(a);
		let batch = f.Scene.BatchOf(a);
		f.Scene.SetVisible(a, false);
		Test.Assert(f.Scene.Spheres[a.Index].W < 0.0f, "hidden, never visible");
		Test.Assert(f.Scene.SlotOf(a) == slot);
		Test.Assert(f.Scene.BatchOf(a) == batch);
		f.Scene.SetVisible(a, true);
		Test.Assert(f.Scene.Spheres[a.Index].W > 0.0f, "shown, it is");
	}

	/// The batch keeps its own list of the materials: the description's span is gone after the
	/// call, and the batch still draws with what it named.
	[Test]
	public static void ABatchDrawsWithItsMeshAndMaterialsWhileItHasMembersAndIsGoneAfter()
	{
		let f = scope Fixture();
		let slots = new Material[1];
		slots[0] = f.Red;
		let a = f.AddAt(0, f.Box, slots);
		slots[0] = f.Blue; // the caller's list changes after the call
		let b = f.AddAt(1, f.Box, f.RedSlot);
		delete slots;
		let batch = f.Scene.BatchOf(a);
		Test.Assert(f.Scene.BatchOf(b) == batch, "the batch kept the material it was made with");
		var view = f.Scene.Batch(batch);
		Test.Assert((view.Mesh === f.Box) && (view.Materials.Length == 1) && (view.Materials[0] === f.Red));
		f.Scene.Remove(a);
		view = f.Scene.Batch(batch);
		Test.Assert(view.Materials[0] === f.Red, "b still draws with it");
		f.Scene.Remove(b);
		Test.Assert(!f.Scene.IsBatch(batch));
		Test.Assert(f.Scene.Batch(batch).Mesh == null, "and lets go after");
	}

	[Test]
	public static void FadedObjectsBatchApartFromUnfadedOnesTogetherWhateverTheirAmountsAndBackWhenUnfaded()
	{
		let f = scope Fixture();
		let plain = f.AddAt(0, f.Box, f.RedSlot);
		var half = f.Describe(f.Box, f.RedSlot);
		half.Fade = 0.5f;
		let a = f.Scene.Add(half, .Identity(), f.Unit);
		var quarter = half;
		quarter.Fade = 0.25f;
		let b = f.Scene.Add(quarter, .Identity(), f.Unit);
		Test.Assert(f.Scene.BatchOf(a) != f.Scene.BatchOf(plain), "the dithered forward is another pipeline");
		Test.Assert(f.Scene.BatchOf(a) == f.Scene.BatchOf(b), "each draws its own amount");
		Test.Assert(f.Scene.Batch(f.Scene.BatchOf(a)).Faded);
		Test.Assert(!f.Scene.Batch(f.Scene.BatchOf(plain)).Faded);
		Test.Assert(Near(f.Scene.Description(b.Index).Fade, 0.25f));

		quarter.Fade = 0.75f; // another amount: the same batch, the description kept
		f.Scene.Set(b, quarter);
		Test.Assert(f.Scene.BatchOf(b) == f.Scene.BatchOf(a));
		Test.Assert(Near(f.Scene.Description(b.Index).Fade, 0.75f));
		f.Scene.Set(b, f.Describe(f.Box, f.RedSlot)); // unfaded: back with the plain one
		Test.Assert(f.Scene.BatchOf(b) == f.Scene.BatchOf(plain));
		f.CheckPacked();
	}

	[Test]
	public static void ABatchNamesTheCategoriesItsSlotsDrawInAndTheBatchPathTakesItsOpaqueAndMaskedOnes()
	{
		let glass = scope MaterialBuilder("glass")..Shader("forward")..Transparent().Build();
		defer delete glass;
		let cutout = scope MaterialBuilder("cutout")..Shader("forward").Build();
		defer delete cutout;
		cutout.Pipeline.BlendMode = .Masked;
		let f = scope Fixture();

		let plain = f.AddAt(0, f.Box, f.RedSlot);
		let plainBatch = f.Scene.Batch(f.Scene.BatchOf(plain));
		Test.Assert(!MeshScene.BatchSplitsCategories(plainBatch));
		Test.Assert(MeshScene.BatchDrawsIn(plainBatch, RenderCategories.Opaque));
		Test.Assert(MeshScene.BatchPathDraws(plainBatch));

		let paneSlots = scope Material[](glass, f.Red); // blended first, opaque second
		var pane = f.Describe(f.Box, paneSlots, 2);
		pane.Category = RenderCategories.Transparent; // its first slot's
		let paneBatch = f.Scene.Batch(f.Scene.BatchOf(f.Scene.Add(pane, .Identity(), f.Unit)));
		Test.Assert(MeshScene.BatchSplitsCategories(paneBatch));
		Test.Assert(MeshScene.BatchDrawsIn(paneBatch, RenderCategories.Transparent));
		Test.Assert(MeshScene.BatchDrawsIn(paneBatch, RenderCategories.Opaque));
		Test.Assert(!MeshScene.BatchDrawsIn(paneBatch, RenderCategories.Masked));
		Test.Assert(MeshScene.BatchPathDraws(paneBatch), "its opaque half; the blended half is the items'");

		var glassOnly = f.Describe(f.Box, paneSlots, 1);
		glassOnly.Category = RenderCategories.Transparent;
		let glassBatch = f.Scene.Batch(f.Scene.BatchOf(f.Scene.Add(glassOnly, .Identity(), f.Unit)));
		Test.Assert(!MeshScene.BatchPathDraws(glassBatch), "all blended: the items draw it");

		let fenceSlots = scope Material[](f.Red, cutout);
		let fenceBatch = f.Scene.Batch(f.Scene.BatchOf(f.Scene.Add(f.Describe(f.Box, fenceSlots, 2), .Identity(), f.Unit)));
		Test.Assert(MeshScene.BatchSplitsCategories(fenceBatch));
		Test.Assert(MeshScene.BatchDrawsIn(fenceBatch, RenderCategories.Masked));
		Test.Assert(MeshScene.BatchPathDraws(fenceBatch));

		let cutoutSlots = scope Material[](cutout);
		var cutoutOnly = f.Describe(f.Ball, cutoutSlots);
		cutoutOnly.Category = RenderCategories.Masked;
		let cutoutBatch = f.Scene.Batch(f.Scene.BatchOf(f.Scene.Add(cutoutOnly, .Identity(), f.Unit)));
		Test.Assert(MeshScene.BatchPathDraws(cutoutBatch), "all masked: the batch path draws it");

		var skinned = f.Describe(f.Box, f.RedSlot);
		skinned.Skinned = true;
		Test.Assert(MeshScene.BatchPathDraws(f.Scene.Batch(f.Scene.BatchOf(f.Scene.Add(skinned, .Identity(), f.Unit)))),
			"with its bones");
	}

	/// A mesh scene's records go to a buffer of its own, only what changed after the first frame.
	/// A frame's passes share the batches the first of them found, and the next frame finds them
	/// again: an object added in a batch of its own between two frames draws in the second.
	[Test]
	public static void ABatchAddedBetweenFramesDrawsInTheNextFramesPasses()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;
		let renderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache, fixture.Materials, 2);
		if (renderer.Initialize() case .Err)
			return;

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let red = MaterialPresets.CreatePbr("red", .(1, 0, 0, 1), 0.0f, 0.5f);
		defer delete red;
		let blue = MaterialPresets.CreatePbr("blue", .(0, 0, 1, 1), 0.0f, 0.5f);
		defer delete blue;
		Material[1] redSlot = .(red);
		Material[1] blueSlot = .(blue);
		let meshes = scope MeshScene();
		defer renderer.ForgetMeshScene(meshes);
		var description = MeshObjectDescription();
		description.Mesh = cube;
		description.Materials = .(&redSlot[0], 1);
		meshes.Add(description, .Identity(), cube.Bounds);

		let first = scope List<ResolvedDraw>();
		renderer.PrepareFrame(1, 0);
		renderer.UploadMeshScene(meshes, fixture.Encoder);
		renderer.ResolveMeshSceneDepth(RenderRecordContext(), meshes, .Shadow, first);
		renderer.FinishFrame();
		Test.Assert(first.Count == 1, scope $"{first.Count} draws for one batch");

		meshes.BeginFrame();
		description.Materials = .(&blueSlot[0], 1);
		meshes.Add(description, .Identity(), cube.Bounds); // where the first stands: both in view
		let second = scope List<ResolvedDraw>();
		renderer.PrepareFrame(1, 1);
		renderer.UploadMeshScene(meshes, fixture.Encoder);
		renderer.ResolveMeshSceneDepth(RenderRecordContext(), meshes, .Shadow, second);
		renderer.FinishFrame();
		// The two materials draw alike in a shadow, so their batches join in one draw: what shows
		// the new batch found is its instance in it.
		uint32 instances = 0;
		for (let draw in second)
			instances += draw.InstanceCount;
		Test.Assert(instances == 2, scope $"{instances} instances drawn for two batches: the new one found");
	}

	[Test]
	public static void AMeshScenesRecordsGoToABufferOfItsOwnOnlyWhatChangedAfterTheFirstFrame()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;
		let renderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache, fixture.Materials, 2);
		if (renderer.Initialize() case .Err)
			return;

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MaterialPresets.CreatePbr("lit", .(1, 1, 1, 1), 0.0f, 0.5f);
		defer delete material;
		Material[1] slots = .(material);
		let meshes = scope MeshScene();
		var description = MeshObjectDescription();
		description.Mesh = cube;
		description.Materials = .(&slots[0], 1);
		MeshObjectHandle[3] objects = default;
		for (int i < 3)
			objects[i] = meshes.Add(description, Float4x4.Translation(.((float)i, 0, 0)), cube.Bounds);

		Test.Assert(!renderer.MeshSceneInstances(meshes).IsValid, "nothing before its first upload");
		renderer.PrepareFrame(1, 0);
		renderer.UploadMeshScene(meshes, fixture.Encoder);
		Test.Assert(renderer.MeshSceneInstances(meshes).IsValid);
		Test.Assert(renderer.MeshSceneUploadStats(meshes).Grew, "made, and filled whole");
		Test.Assert(renderer.MeshSceneUploadStats(meshes).Bytes == (uint64)meshes.SlotSpan * (uint64)sizeof(MeshInstanceData));
		let first = renderer.MeshSceneInstances(meshes);

		meshes.BeginFrame();
		renderer.PrepareFrame(1, 1);
		renderer.UploadMeshScene(meshes, fixture.Encoder);
		Test.Assert(renderer.MeshSceneUploadStats(meshes).Copies == 0, "at rest: nothing copied");
		Test.Assert(renderer.MeshSceneInstances(meshes) == first, "the same buffer, the same group");

		meshes.BeginFrame();
		meshes.SetTransform(objects[1], Float4x4.Translation(.(9, 0, 0)), cube.Bounds);
		renderer.PrepareFrame(1, 0);
		renderer.UploadMeshScene(meshes, fixture.Encoder);
		Test.Assert(renderer.MeshSceneUploadStats(meshes).Copies == 1, "the one moved record");
		Test.Assert(renderer.MeshSceneUploadStats(meshes).Bytes == (uint64)sizeof(MeshInstanceData));

		renderer.ForgetMeshScene(meshes);
		Test.Assert(!renderer.MeshSceneInstances(meshes).IsValid);
		renderer.FinishFrame();
	}

	/// An object with overrides keeps a copy of them, names and all, and its own batch while it has
	/// them, whatever their values; without them it is back in the shared batch.
	[Test]
	public static void AnObjectWithOverridesKeepsACopyOfThemAndItsOwnBatchWhileItHasThem()
	{
		let f = scope Fixture();
		let shared = f.AddAt(0, f.Box, f.RedSlot);
		MeshObjectHandle own;
		{
			let borrowed = scope List<MaterialPropertyOverride>();
			var o = MaterialPropertyOverride();
			o.Name = scope String("Roughness");
			o.Value = .(0.25f, 0, 0, 0);
			borrowed.Add(o);
			var d = f.Describe(f.Box, f.RedSlot);
			d.Overrides = .(borrowed.Ptr, borrowed.Count);
			d.OverrideVersion = 4;
			own = f.Scene.Add(d, .Identity(), f.Unit);
		} // the caller's list and name are gone: the scene reads its own copy
		let kept = f.Scene.Description(own.Index);
		Test.Assert(kept.Overrides.Length == 1);
		Test.Assert(kept.Overrides[0].Name == "Roughness");
		Test.Assert(Near(kept.Overrides[0].Value.X, 0.25f));
		Test.Assert(kept.OverrideVersion == 4);
		let ownBatch = f.Scene.BatchOf(own);
		Test.Assert(ownBatch != f.Scene.BatchOf(shared));
		Test.Assert(f.Scene.Batch(ownBatch).Alone);

		// New values: the same batch of its own. No overrides: back with the shared one.
		var rougher = MaterialPropertyOverride();
		rougher.Name = scope String("Roughness");
		rougher.Value = .(0.75f, 0, 0, 0);
		var changed = f.Describe(f.Box, f.RedSlot);
		changed.Overrides = .(&rougher, 1);
		changed.OverrideVersion = 5;
		f.Scene.Set(own, changed);
		Test.Assert(f.Scene.BatchOf(own) == ownBatch);
		Test.Assert(Near(f.Scene.Description(own.Index).Overrides[0].Value.X, 0.75f));
		f.Scene.Set(own, f.Describe(f.Box, f.RedSlot));
		Test.Assert(f.Scene.BatchOf(own) == f.Scene.BatchOf(shared));
		Test.Assert(f.Scene.Description(own.Index).Overrides.IsEmpty);
		f.CheckPacked();

		// Removed with overrides: its copy goes with it.
		f.Scene.Set(own, changed);
		f.Scene.Remove(own);
		Test.Assert(!f.Scene.IsValid(own));
		Test.Assert(f.Scene.BatchCount == 1);
	}

	/// A posed object is listed once while it has a pose, and leaves the list when unposed or
	/// removed; a stale handle poses nothing.
	[Test]
	public static void APosedObjectIsListedOnceWhileItHasAPoseAndLeavesTheListWhenUnposedOrRemoved()
	{
		let f = scope Fixture();
		Float4x4[2] palette = .(.Identity(), .Identity());
		let a = f.AddAt(0, f.Box, f.RedSlot);
		let b = f.AddAt(1, f.Box, f.RedSlot);
		Test.Assert(f.Scene.Posed.IsEmpty);
		f.Scene.SetPose(a, .(&palette[0], &palette[0], 2));
		f.Scene.SetPose(a, .(&palette[0], null, 2)); // the next frame's: still listed once
		f.Scene.SetPose(b, .(&palette[0], &palette[0], 2));
		Test.Assert(f.Scene.Posed.Length == 2);
		Test.Assert(f.Scene.Pose(a.Index).Previous == null);
		Test.Assert(f.Scene.Pose(a.Index).BoneCount == 2);
		f.Scene.SetPose(a, .()); // unposed
		Test.Assert(f.Scene.Posed.Length == 1);
		Test.Assert(f.Scene.Posed[0] == b.Index);
		Test.Assert(f.Scene.Pose(a.Index).Current == null);
		f.Scene.Remove(b); // removed while posed
		Test.Assert(f.Scene.Posed.IsEmpty);
		f.Scene.SetPose(b, .(&palette[0], &palette[0], 2)); // a stale handle poses nothing
		Test.Assert(f.Scene.Posed.IsEmpty);
	}

	[Test]
	public static void CastersThatAppearMoveHideGoOrStopCastingAreListedWithWhereTheyWereAndAreUntilTheNextFrame()
	{
		let f = scope Fixture();
		let glassBuilder = scope MaterialBuilder("glass");
		let glass = glassBuilder..Shader("forward")..Transparent().Build();
		defer delete glass;
		let glassSlot = scope Material[1];
		glassSlot[0] = glass;
		let a = f.AddAt(0, f.Box, f.RedSlot);
		Test.Assert(f.Scene.CasterChanges.Length == 1); // appeared: where it is
		f.Scene.Add(f.Describe(f.Box, glassSlot), .Identity(), f.Unit);
		Test.Assert(f.Scene.CasterChanges.Length == 1); // a blended mesh casts nothing
		f.Scene.BeginFrame();
		Test.Assert(f.Scene.CasterChanges.IsEmpty);

		f.Scene.SetTransform(a, Float4x4.Translation(.(5, 0, 0)), f.Unit);
		Test.Assert(f.Scene.CasterChanges.Length == 2); // where it was, where it is
		Test.Assert(Near(f.Scene.CasterChanges[0].X, 0.0f));
		Test.Assert(Near(f.Scene.CasterChanges[1].X, 5.0f));
		f.Scene.BeginFrame();
		f.Scene.SetTransform(a, Float4x4.Translation(.(5, 0, 0)), f.Unit);
		Test.Assert(f.Scene.CasterChanges.IsEmpty); // placed where it was: nothing moved

		f.Scene.SetVisible(a, false);
		Test.Assert(f.Scene.CasterChanges.Length == 1); // hidden: where it was
		f.Scene.SetVisible(a, true);
		Test.Assert(f.Scene.CasterChanges.Length == 2);
		f.Scene.BeginFrame();

		f.Scene.Set(a, f.Describe(f.Box, glassSlot)); // gone to glass: its shadow leaves
		Test.Assert(f.Scene.CasterChanges.Length == 1);
		f.Scene.Set(a, f.Describe(f.Box, f.RedSlot)); // and comes back
		Test.Assert(f.Scene.CasterChanges.Length == 2);
		f.Scene.BeginFrame();
		f.Scene.Remove(a);
		Test.Assert(f.Scene.CasterChanges.Length == 1); // gone: where it was
		Test.Assert(!f.Scene.WorldBoxes[(int)a.Index].IsValid());
	}

	[Test]
	public static void EachObjectsWorldBoxIsItsBoundsWhereItStandsEmptyWhenHidden()
	{
		let f = scope Fixture();
		let a = f.AddAt(3, f.Box, f.RedSlot);
		let worldBox = f.Scene.WorldBoxes[(int)a.Index];
		Test.Assert(worldBox.IsValid());
		Test.Assert(Near(worldBox.Min.X, 2.0f));
		Test.Assert(Near(worldBox.Max.X, 4.0f));
		f.Scene.SetVisible(a, false);
		Test.Assert(!f.Scene.WorldBoxes[(int)a.Index].IsValid());
	}

	[Test]
	public static void PlacingManyObjectsAtOnceLeavesWhatPlacingThemOneByOneDoes()
	{
		let one = scope Fixture();
		let many = scope Fixture();
		let a = scope List<MeshObjectHandle>();
		let b = scope List<MeshObjectHandle>();
		for (int i < 600) // past the parallel threshold
		{
			a.Add(one.AddAt((float)i, one.Box, ((i % 3) == 0) ? one.BlueSlot : one.RedSlot));
			b.Add(many.AddAt((float)i, many.Box, ((i % 3) == 0) ? many.BlueSlot : many.RedSlot));
		}
		one.Scene.BeginFrame();
		many.Scene.BeginFrame();
		let placements = scope List<MeshPlacement>();
		for (int i = 0; i < 600; i += 2) // every other one moves
		{
			let world = Float4x4.Translation(.((float)i, 2.0f, -1.0f));
			one.Scene.SetTransform(a[i], world, one.Unit);
			placements.Add(.(b[i], world, many.Unit));
		}
		placements.Add(.(.(), .Identity(), many.Unit)); // no object: skipped
		many.Scene.SetTransforms(.(placements.Ptr, placements.Count));

		Test.Assert(one.Scene.Records.Length == many.Scene.Records.Length);
		for (int s < one.Scene.Records.Length)
		{
			Test.Assert(one.Scene.Records[s].World.M[3][1] == many.Scene.Records[s].World.M[3][1]);
			Test.Assert(one.Scene.Records[s].PrevWorld.M[3][1] == many.Scene.Records[s].PrevWorld.M[3][1]);
		}
		for (int i < 600)
			Test.Assert(one.Scene.Spheres[(int)a[i].Index].Y == many.Scene.Spheres[(int)b[i].Index].Y);
		Test.Assert(one.Scene.ChangedSlots.Length == many.Scene.ChangedSlots.Length);
		Test.Assert(one.Scene.CasterChanges.Length == many.Scene.CasterChanges.Length);
		Test.Assert(many.Scene.CasterChanges.Length == 600); // 300 moved: where each was and is
		// The previous worlds catch up the next frame, the same way.
		one.Scene.BeginFrame();
		many.Scene.BeginFrame();
		Test.Assert(Near(many.Scene.Records[(int)many.Scene.SlotOf(b[0])].PrevWorld.M[3][1], 2.0f));
		Test.Assert(one.Scene.ChangedSlots.Length == many.Scene.ChangedSlots.Length);
	}

	[Test]
	public static void EachObjectsCasterFlagFollowsWhetherTheBatchesDrawItsShadow()
	{
		let f = scope Fixture();
		let glassBuilder = scope MaterialBuilder("glass");
		let glass = glassBuilder..Shader("forward")..Transparent().Build();
		defer delete glass;
		let glassSlot = scope Material[1];
		glassSlot[0] = glass;
		let a = f.AddAt(0, f.Box, f.RedSlot);
		let pane = f.Scene.Add(f.Describe(f.Box, glassSlot), .Identity(), f.Unit);
		var unshadowed = f.Describe(f.Box, f.RedSlot);
		unshadowed.CastShadows = false;
		let c = f.Scene.Add(unshadowed, .Identity(), f.Unit);
		Test.Assert(f.Scene.Casters.Length == f.Scene.Spheres.Length);
		Test.Assert(f.Scene.Casters[(int)a.Index] == 1);
		Test.Assert(f.Scene.Casters[(int)pane.Index] == 0, "a blended mesh casts nothing");
		Test.Assert(f.Scene.Casters[(int)c.Index] == 0, "shadows off");

		f.Scene.Set(a, f.Describe(f.Box, glassSlot)); // gone to glass
		Test.Assert(f.Scene.Casters[(int)a.Index] == 0);
		f.Scene.Set(a, f.Describe(f.Box, f.RedSlot));
		Test.Assert(f.Scene.Casters[(int)a.Index] == 1);
		f.Scene.SetVisible(a, false); // hidden: its sphere is gone, its flag stays
		Test.Assert(f.Scene.Spheres[(int)a.Index].W < 0.0f);
		f.Scene.SetVisible(a, true);
		Test.Assert(f.Scene.Casters[(int)a.Index] == 1);
		f.Scene.Remove(a);
		Test.Assert(f.Scene.Casters[(int)a.Index] == 0, "gone");
	}

	[Test]
	public static void ACameraPassesMembersSortByLevelThenNearestFirstByViewDepthStable()
	{
		// A camera at z = 10 looking down -z: an object's view depth is 10 minus its z.
		var view = Float4x4.LookAtRH(.(0.0f, 0.0f, 10.0f), .(0.0f, 0.0f, 0.0f), .(0.0f, 1.0f, 0.0f));
		Float4[6] spheres = .(
			.(0.0f, 0.0f, 0.0f, 1.0f), // object 0: depth 10
			.(0.0f, 0.0f, 8.0f, 1.0f), // object 1: depth 2
			.(0.0f, 0.0f, -20.0f, 1.0f), // object 2: depth 30
			.(5.0f, 0.0f, 8.0f, 1.0f), // object 3: depth 2, after object 1 (stable)
			.(0.0f, 0.0f, 12.0f, 1.0f), // object 4: behind the camera, first
			.(0.0f, 0.0f, 9.0f, 1.0f)); // object 5: depth 1, but at level 1, after every level 0 member
		// The batch's members (its member index k names object members[k]), in the order culled.
		uint32[6] members = .(2, 0, 1, 4, 3, 5);
		uint64[6] keys = default;
		for (uint32 k < 6)
			keys[(int)k] = DrawItemSorter.MemberKey((uint32)((k == 5) ? 1 : 0), k,
				DrawItemSorter.MemberDepthBits(spheres[(int)members[(int)k]], view));
		uint64[6] scratch = default;
		DrawItemSorter.SortMemberKeys(.(&keys[0], 6), .(&scratch[0], 6), true);
		uint32[6] expected = .(4, 1, 3, 0, 2, 5);
		for (int i < 6)
		{
			Test.Assert(members[(int)DrawItemSorter.MemberKeyIndex(keys[i])] == expected[i]);
			Test.Assert(DrawItemSorter.MemberKeyLevel(keys[i]) == (uint32)((i == 5) ? 1 : 0));
		}
	}

	[Test]
	public static void AShadowPassesMembersSortByLevelAloneKeepingTheirOrderWithinIt()
	{
		// Keys with no depth, as a shadow pass makes them.
		uint64[4] keys = .(DrawItemSorter.MemberKey(2, 0), DrawItemSorter.MemberKey(0, 1), DrawItemSorter.MemberKey(2, 2),
			DrawItemSorter.MemberKey(0, 3));
		uint64[4] scratch = default;
		DrawItemSorter.SortMemberKeys(.(&keys[0], 4), .(&scratch[0], 4), false);
		uint32[4] expected = .(1, 3, 0, 2);
		for (int i < 4)
			Test.Assert(DrawItemSorter.MemberKeyIndex(keys[i]) == expected[i]);
	}

	[Test]
	public static void GroupingJobsPackLightBatchesTogetherAndGiveAHeavyOneItsOwn()
	{
		let starts = scope List<uint32>();
		// Ten thousand one member batches, as a scene where every object has its own material:
		// three jobs of 4096, 4096 and the 1808 left, not ten thousand.
		DrawItemSorter.SplitByWeight(10000, 4096, scope (i) => 1, starts);
		Test.Assert(starts.Count == 4);
		Test.Assert(starts[0] == 0);
		Test.Assert(starts[1] == 4096);
		Test.Assert(starts[2] == 8192);
		Test.Assert(starts[3] == 10000);

		// Full chunks each get a job, and the small ones after them share one.
		uint32[5] weights = .(4096, 4096, 10, 20, 30);
		DrawItemSorter.SplitByWeight(5, 4096, scope [&] (i) => weights[(int)i], starts);
		Test.Assert(starts.Count == 4);
		Test.Assert(starts[0] == 0);
		Test.Assert(starts[1] == 1);
		Test.Assert(starts[2] == 2);
		Test.Assert(starts[3] == 5);

		// Nothing to split, no jobs; items that weigh nothing (runs with no visible members) share
		// one.
		DrawItemSorter.SplitByWeight(0, 4096, scope (i) => 1, starts);
		Test.Assert(starts.IsEmpty);
		DrawItemSorter.SplitByWeight(7, 4096, scope (i) => 0, starts);
		Test.Assert(starts.Count == 2);
		Test.Assert(starts[1] == 7);
	}

	/// A float3 written as a Float4 was refused as wider than the property, and the mesh kept the
	/// material's value: each width of property takes a mesh's own value.
	[Test]
	public static void EachWidthOfPropertyTakesAMeshsOwnValue()
	{
		let material = scope MaterialBuilder("widths")..Shader("forward")..Float("One")..Float2("Two")..Float3("Three")
			..Float4("Four").Build();
		defer delete material;
		let instance = scope MaterialInstance(material);
		let value = Float4(0.25f, 0.5f, 0.75f, 1.0f);
		StringView[4] names = .("One", "Two", "Three", "Four");
		for (uint32 i < 4)
		{
			var o = MaterialPropertyOverride();
			o.Name = scope:: String(names[i]);
			o.Size = (i + 1) * (uint32)sizeof(float);
			o.Value = value;
			o.ApplyTo(instance);
		}
		let written = (float*)instance.UniformData.Ptr;
		float[4] expected = .(value.X, value.Y, value.Z, value.W);
		for (int i < 4)
		{
			Test.Assert(material.FindProperty(names[i], let def));
			for (int c <= i)
				Test.Assert(written[def.Offset / sizeof(float) + c] == expected[c], scope $"{names[i]}[{c}]");
		}
	}
}
