using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.RHI.Null;

namespace Sedulous.Render.Tests;

/// The instanced set pool's lifecycle: eviction once a set stops being extracted, the caster
/// opt out, and the region alignment every backend needs.
class MultiMeshLifecycleTests
{
	// A frame drawing the one scene (the upload takes every scene a frame draws).
	private static void UploadOne(MeshRenderer renderer, ExtractedScene scene)
	{
		ExtractedScene[1] one = .(scene);
		renderer.UploadMultiMeshes(one);
	}

	private static void AddSet(ExtractedScene scene, uint64 key, StaticMesh mesh, Material material,
		Float4x4* transforms, uint32 count, uint16 rendererId, uint32 version = 1,
		uint32 uploadCount = 0)
	{
		let rd = scene.Add<MultiMeshRenderData>();
		Test.Assert(rd != null);
		rd.MultiMesh = true;
		rd.Key = key;
		rd.Transforms = transforms;
		rd.InstanceCount = count;
		rd.UploadCount = uploadCount;
		rd.Version = version;
		rd.Mesh = mesh;
		rd.Material = material;
		rd.Category = RenderCategories.Opaque;
		rd.RendererId = rendererId;
	}

	/// A set the camera stopped seeing must not pin its buffer for the rest of the run: per
	/// chunk vegetation sets come and go, so the pool ages them out and destroys their GPU
	/// objects (the device keeps them while frames in flight use them).
	[Test]
	public static void ASetUnseenForTheWindowLeavesThePoolItsGpuObjectsDestroyed()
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

		let transforms = scope Float4x4[3](.Identity(), .Identity(), .Identity());

		let seen = scope ExtractedScene();
		AddSet(seen, 0x11, cube, material, &transforms[0], 3, renderer.RendererId);
		AddSet(seen, 0x22, cube, material, &transforms[0], 3, renderer.RendererId);
		renderer.PrepareFrame(2, 0);
		UploadOne(renderer, seen);
		Test.Assert(renderer.MultiMeshSetCount == 2);
		let device = (NullDevice)fixture.Device;
		let buffersAfterUpload = device.LiveBufferCount;
		let groupsAfterUpload = device.LiveBindGroupCount;

		// One set keeps being extracted while the other vanishes, its chunk having left the
		// camera's range.
		let partial = scope ExtractedScene();
		AddSet(partial, 0x22, cube, material, &transforms[0], 3, renderer.RendererId);
		for (uint32 f = 0; f < MeshRenderer.cMultiMeshEvictFrames; f++)
		{
			renderer.PrepareFrame(2, f % 2);
			UploadOne(renderer, partial);
			Test.Assert(renderer.MultiMeshSetCount == 2); // not yet: exactly the window
		}
		renderer.PrepareFrame(2, 0);
		UploadOne(renderer, partial); // one past the window
		Test.Assert(renderer.MultiMeshSetCount == 1);
		// Its buffer and both region bind groups left the device's tables (destroyed, not leaked).
		Test.Assert(device.LiveBufferCount < buffersAfterUpload);
		Test.Assert(device.LiveBindGroupCount + 2 <= groupsAfterUpload);

		// An empty frame still ages, so the survivor goes once unseen long enough.
		let empty = scope ExtractedScene();
		for (uint32 f = 0; f <= MeshRenderer.cMultiMeshEvictFrames; f++)
		{
			renderer.PrepareFrame(2, f % 2);
			UploadOne(renderer, empty);
		}
		Test.Assert(renderer.MultiMeshSetCount == 0);

		// A returning key rebuilds a fresh set.
		renderer.PrepareFrame(2, 0);
		UploadOne(renderer, seen);
		Test.Assert(renderer.MultiMeshSetCount == 2);
	}

	/// A dense filler, which is what a grass layer is, opts out of casting: it stays in the
	/// forward list and out of the sun's caster list.
	[Test]
	public static void CastShadowsFalseKeepsAnOpaqueItemOutOfTheCasterList()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;

		let scene = scope ExtractedScene();
		let caster = scene.Add<MeshRenderData>();
		caster.Category = RenderCategories.Opaque;
		caster.WorldRadius = 1.0f;
		let filler = scene.Add<MeshRenderData>();
		filler.Category = RenderCategories.Opaque;
		filler.WorldRadius = 1.0f;
		filler.CastShadows = false;

		// The default casts and the opt out does not, which is the whole contract the caster
		// list reads.
		Test.Assert(caster.CastShadows);
		Test.Assert(!filler.CastShadows);

		var casters = 0;
		for (let item in scene.Items)
		{
			if (item.CastShadows)
				casters++;
		}
		Test.Assert(casters == 1);
	}

	/// A region's byte offset is its capacity times the instance stride, and a backend
	/// validates that offset against its own storage buffer alignment. An odd instance count
	/// bound the second region unaligned and WebGPU refused the bind group where Vulkan had
	/// accepted it, so the capacity rounds up.
	[Test]
	public static void ARegionCapacityKeepsEveryRegionOffsetStorageAligned()
	{
		// The rounding itself.
		Test.Assert(MeshRenderer.MultiMeshRegionCapacity(0) == 0);
		Test.Assert(MeshRenderer.MultiMeshRegionCapacity(1) == 16);
		Test.Assert(MeshRenderer.MultiMeshRegionCapacity(16) == 16);
		Test.Assert(MeshRenderer.MultiMeshRegionCapacity(17) == 32);
		Test.Assert(MeshRenderer.MultiMeshRegionCapacity(941) == 944);
		Test.Assert(MeshRenderer.MultiMeshRegionCapacity(4096) == 4096);

		// Every rounded capacity puts a region boundary on a multiple of 256 bytes, which is
		// the strictest offset alignment any backend asks of a storage buffer.
		let stride = (uint64)sizeof(MeshInstanceData);
		for (uint32 count in scope uint32[](1, 3, 17, 100, 941, 1023, 4095))
		{
			let capacity = MeshRenderer.MultiMeshRegionCapacity(count);
			Test.Assert(capacity >= count);
			Test.Assert(((uint64)capacity * stride) % 256 == 0,
				scope $"count {count} leaves region one unaligned");
		}
	}

	/// A draw count that grows within the capacity rewrites the region it outgrew.
	///
	/// The vegetation fade draws a PREFIX of a set's instances that moves with the camera
	/// under one unchanged version. A region written with a short prefix and then drawn with
	/// a longer one showed stale bytes for the tail, and stale differently per region, so the
	/// tail blinked between frames in flight.
	[Test]
	public static void ADrawCountThatGrowsRewritesTheRegionItOutgrew()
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

		// Eight distinct translations, one set.
		let transforms = scope List<Float4x4>();
		for (uint32 i < 8)
			transforms.Add(Float4x4.Translation(.((float)i, 0.0f, 0.0f)));

		void Frame(uint32 index, uint32 count, uint32 version)
		{
			let scene = scope ExtractedScene();
			AddSet(scene, 0x77, cube, material, transforms.Ptr, count, renderer.RendererId,
				version);
			renderer.PrepareFrame(2, index % 2);
			UploadOne(renderer, scene);
		}

		// Frame nought draws three, being far away, and frame one all eight, so region one
		// holds them all.
		Frame(0, 3, 1);
		Frame(1, 8, 1);
		Test.Assert(renderer.ReadMultiMeshInstance(0x77, 1, 7, let farWorld));
		Test.Assert(Math.Abs(farWorld.M[3][0] - 7.0f) < 0.001f);

		// And frame two draws eight from region nought, which only ever held three: rewritten.
		Frame(2, 8, 1);
		Test.Assert(renderer.ReadMultiMeshInstance(0x77, 0, 7, let nearWorld));
		Test.Assert(Math.Abs(nearWorld.M[3][0] - 7.0f) < 0.001f);

		// A new version rewrites each region on its next frame, even at the same count.
		for (int i < transforms.Count)
			transforms[i].M[3][2] = 5.0f;
		Frame(3, 8, 2);
		Frame(4, 8, 2);
		Test.Assert(renderer.ReadMultiMeshInstance(0x77, 0, 0, let bumped0));
		Test.Assert(Math.Abs(bumped0.M[3][2] - 5.0f) < 0.001f);
		Test.Assert(renderer.ReadMultiMeshInstance(0x77, 1, 0, let bumped1));
		Test.Assert(Math.Abs(bumped1.M[3][2] - 5.0f) < 0.001f);

		// A shrink under the same version writes nothing: the regions already hold the longer
		// prefix. A change the renderer was not told about stays invisible to it.
		transforms[7].M[3][1] = 9.0f;
		Frame(5, 4, 2);
		Frame(6, 4, 2);
		Test.Assert(renderer.ReadMultiMeshInstance(0x77, 1, 7, let untouched1));
		Test.Assert(Math.Abs(untouched1.M[3][1]) < 0.001f);
		Test.Assert(renderer.ReadMultiMeshInstance(0x77, 0, 7, let untouched0));
		Test.Assert(Math.Abs(untouched0.M[3][1]) < 0.001f);
	}

	/// A set carrying an upload count holds its WHOLE list from the first frame, and the draw
	/// prefix never re-uploads: the GPU buffer holds the full chunk once and only the draw
	/// count moves with distance.
	[Test]
	public static void AnUploadCountHoldsTheWholeListFromTheFirstFrame()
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

		let transforms = scope List<Float4x4>();
		for (uint32 i < 8)
			transforms.Add(Float4x4.Translation(.((float)i, 0.0f, 0.0f)));

		void Frame(uint32 index, uint32 drawCount)
		{
			let scene = scope ExtractedScene();
			AddSet(scene, 0x99, cube, material, transforms.Ptr, drawCount, renderer.RendererId,
				1, 8);
			renderer.PrepareFrame(2, index % 2);
			UploadOne(renderer, scene);
		}

		// Far away: it draws three and holds eight.
		Frame(0, 3);
		Test.Assert(renderer.ReadMultiMeshInstance(0x99, 0, 7, let held));
		Test.Assert(Math.Abs(held.M[3][0] - 7.0f) < 0.001f);
		Frame(1, 3);

		// The camera comes closer, so the prefix grows to eight under the same version.
		// Nothing is rewritten, a change the renderer was not told about being invisible.
		transforms[7].M[3][1] = 9.0f;
		Frame(2, 8);
		Frame(3, 8);
		Test.Assert(renderer.ReadMultiMeshInstance(0x99, 0, 7, let quiet0));
		Test.Assert(Math.Abs(quiet0.M[3][1]) < 0.001f);
		Test.Assert(renderer.ReadMultiMeshInstance(0x99, 1, 7, let quiet1));
		Test.Assert(Math.Abs(quiet1.M[3][1]) < 0.001f);
	}

	/// A faded set's InstanceSet carries its window, the whole list's count and its entity, and
	/// every tint keeps its alpha.
	///
	/// The vertex shaders dissolve an instance whose rank, (index + 0.5) over the count, is above
	/// the density at its own distance (instance_fade.hlsli); the window and the count are the
	/// set's InstanceSet, so no instance's tint carries anything but its colour.
	[Test]
	public static void AFadedSetsInstanceSetCarriesItsWindowTheWholeListsCountAndItsEntity()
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

		let transforms = scope List<Float4x4>();
		for (int i < 4)
			transforms.Add(Float4x4.Identity());

		let scene = scope ExtractedScene();
		AddSet(scene, 0x51, cube, material, transforms.Ptr, 4, renderer.RendererId);

		let faded = scene.Add<MultiMeshRenderData>();
		Test.Assert(faded != null);
		faded.MultiMesh = true;
		faded.Key = 0x52;
		faded.Transforms = transforms.Ptr;
		faded.InstanceCount = 2; // the prefix: the far half is already out
		faded.UploadCount = 4; // the whole list: the count each rank divides by
		faded.Version = 1;
		faded.Mesh = cube;
		faded.Material = material;
		faded.RendererId = renderer.RendererId;
		faded.Category = RenderCategories.Opaque;
		faded.WorldRadius = 2.0f;
		faded.FadeStart = 40.0f;
		faded.FadeEnd = 80.0f;
		faded.EntityId = EntityTag.Pack(6, 3);

		renderer.PrepareFrame(2, 0);
		UploadOne(renderer, scene);

		// Unfaded: the shared colour, its alpha untouched.
		Test.Assert(renderer.ReadMultiMeshInstanceTint(0x51, 0, 0, let plain));
		Test.Assert(Math.Abs(plain.A - 1.0f) < 0.001f);

		for (uint32 i < 4)
		{
			Test.Assert(renderer.ReadMultiMeshInstanceTint(0x52, 0, i, let tint));
			Test.Assert(Math.Abs(tint.A - 1.0f) < 0.001f, scope $"instance {i}: faded too, the colour and not a rank");
		}
		Test.Assert(renderer.ReadMultiMeshInstanceSet(0x52, 0, let block));
		Test.Assert(Math.Abs(block.FadeStart - 40.0f) < 0.001f);
		Test.Assert(Math.Abs(block.FadeEnd - 80.0f) < 0.001f);
		Test.Assert(block.InstanceCount == 4, "the whole list, not the drawn prefix");
		Test.Assert(block.PickIndex == 7, "the entity's index plus one");
		Test.Assert(block.PickGeneration == 3);
		Test.Assert(renderer.ReadMultiMeshInstanceSet(0x51, 0, let plainBlock));
		Test.Assert(Math.Abs(plainBlock.FadeEnd) < 0.001f, "unfaded");
	}

	/// A probe's faces each get a view slot, and a view's runs share one: the view ring was sized
	/// by the frame's draws and took a slot per renderer run, so one mesh and a probe capturing its
	/// six faces asked for seven slots of a ring holding one, the faces past the first drew nothing
	/// and the probe baked empty.
	[Test]
	public static void AProbesFacesEachGetAViewSlotAndAViewsRunsShareOne()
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
		let scene = scope ExtractedScene();
		let rd = scene.Add<MeshRenderData>();
		rd.WorldRadius = 1.0f;
		rd.Mesh = cube;
		rd.Material = material;
		rd.RendererId = renderer.RendererId;
		rd.Category = RenderCategories.Opaque;
		var item = DrawItem(0, rd);
		ExtractedScene[1] scenes = .(scene);

		// A first frame of one view teaches the ring one view.
		renderer.SetCaptureFacePasses(0);
		renderer.PrepareFrame(1, 0);
		renderer.UploadSkinning(scenes, fixture.Encoder);
		let draws = scope List<ResolvedDraw>();
		renderer.Resolve(RenderRecordContext(), .(&item, 1), draws);
		renderer.FinishFrame();
		Test.Assert(draws.Count == 1, scope $"{draws.Count} draws");
		// A lone mesh draws as an instanced draw of one: its record in the instance table at set
		// one, its slot in the draw offsets that set binds at the draw's own run (a dynamic offset,
		// on the device's storage alignment), and no vertex stream beside the mesh's; there is no
		// per object path.
		Test.Assert(draws[0].InstanceCount == 1);
		Test.Assert(draws[0].DrawDynamic);
		Test.Assert(draws[0].DrawOffset % Math.Max((uint32)16, fixture.Device.Features.MinStorageBufferOffsetAlignment) == 0);
		Test.Assert(!draws[0].VertexBuffer1.IsValid);

		// The capture frame: the main view, three runs of it, then six faces, each its own camera.
		const uint32 cFaces = 6;
		renderer.SetCaptureFacePasses(cFaces);
		renderer.PrepareFrame(1, 1);
		renderer.UploadSkinning(scenes, fixture.Encoder);
		draws.Clear();
		for (int run < 3)
			renderer.Resolve(RenderRecordContext(), .(&item, 1), draws);
		for (uint32 face < cFaces)
		{
			var faceContext = RenderRecordContext();
			faceContext.ViewProj = Float4x4.Translation(.((float)(face + 1), 0, 0));
			renderer.Resolve(faceContext, .(&item, 1), draws);
		}
		Test.Assert(renderer.ViewSlotsUsed == 1 + cFaces, scope $"{renderer.ViewSlotsUsed} view slots");
		renderer.FinishFrame();
		Test.Assert(draws.Count == 3 + cFaces, "every face drew");
	}

	/// A skinned crowd picks each instance's pose through its draw offsets: a set that never got
	/// the buffer drew every instance without a pose, standing still. A skinned set makes its draw
	/// offsets, its pick offsets in the same buffer; an unskinned one makes none.
	[Test]
	public static void ASkinnedSetGetsItsPerInstanceDrawOffsetsAnUnskinnedOneNone()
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
		let transforms = scope Float4x4[4](.Identity(), .Identity(), .Identity(), .Identity());
		let poses = scope Float4x4[6](.Identity(), .Identity(), .Identity(), .Identity(),
			.Identity(), .Identity()); // 2 palettes of 3 bones
		let device = (NullDevice)fixture.Device;

		// A first frame makes what the renderer makes once; the sets after it are measured alone.
		renderer.PrepareFrame(2, 0);
		let warm = scope ExtractedScene();
		AddSet(warm, 0x30, cube, material, &transforms[0], 4, renderer.RendererId);
		UploadOne(renderer, warm);

		renderer.PrepareFrame(2, 1);
		let plain = scope ExtractedScene();
		AddSet(plain, 0x30, cube, material, &transforms[0], 4, renderer.RendererId);
		AddSet(plain, 0x31, cube, material, &transforms[0], 4, renderer.RendererId);
		let before = device.LiveBufferCount;
		UploadOne(renderer, plain);
		let plainBuffers = device.LiveBufferCount - before;

		renderer.PrepareFrame(2, 0);
		let crowd = scope ExtractedScene();
		AddSet(crowd, 0x30, cube, material, &transforms[0], 4, renderer.RendererId);
		AddSet(crowd, 0x31, cube, material, &transforms[0], 4, renderer.RendererId);
		AddSet(crowd, 0x32, cube, material, &transforms[0], 4, renderer.RendererId);
		let skinned = (MultiMeshRenderData)crowd.Items[2];
		skinned.PosePool = &poses[0];
		skinned.PreviousPosePool = &poses[0];
		skinned.PoseCount = 2;
		skinned.PoseBoneCount = 3;
		let beforeCrowd = device.LiveBufferCount;
		UploadOne(renderer, crowd);
		// The skinned set: its instances, plus one buffer of draw offsets (each region's forward
		// part, then its pick part).
		Test.Assert(device.LiveBufferCount - beforeCrowd == plainBuffers + 1,
			scope $"{device.LiveBufferCount - beforeCrowd} buffers against {plainBuffers} for the two unskinned");
	}

	/// A set's draw offsets hold the forward's part, then the pick pass's: a pick draw binds the
	/// pick part, past the depth draw's forward part, so its instances pick as the set's entity.
	[Test]
	public static void ASetsPickDrawBindsThePickPartOfItsOffsets()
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
		let transforms = scope Float4x4[4](.Identity(), .Identity(), .Identity(), .Identity());
		renderer.PrepareFrame(1, 0);
		let scene = scope ExtractedScene();
		AddSet(scene, 0x40, cube, material, &transforms[0], 4, renderer.RendererId);
		UploadOne(renderer, scene);

		var item = DrawItem(0, scene.Items[0]);
		let depth = scope List<ResolvedDraw>();
		renderer.ResolveDepthOnly(RenderRecordContext(), .(&item, 1), depth);
		let picks = scope List<ResolvedDraw>();
		renderer.ResolvePickIds(RenderRecordContext(), .(&item, 1), picks);
		renderer.FinishFrame();
		Test.Assert((depth.Count == 1) && (picks.Count == 1), scope $"{depth.Count} depth, {picks.Count} pick draws");
		Test.Assert(depth[0].DrawDynamic && picks[0].DrawDynamic);
		Test.Assert(picks[0].DrawOffset > depth[0].DrawOffset, scope $"pick at {picks[0].DrawOffset}, depth at {depth[0].DrawOffset}");
		Test.Assert(picks[0].DrawOffset % Math.Max((uint32)16, fixture.Device.Features.MinStorageBufferOffsetAlignment) == 0);
	}
}
