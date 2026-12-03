using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.RHI.TestSupport;

namespace Sedulous.Render.Backend.Tests;

/// The mesh scene's batch path against the item path, on real devices: a few cubes of three meshes
/// and five materials on a ground, one behind the camera, two half faded, two split by category
/// (a blended half and an opaque one, an opaque half and a masked one), two with a colour of their
/// own, two of one skinned mesh in poses of their own, under a sun that casts their shadows, drawn once from the view's items and once from a retained mesh scene holding the
/// same meshes (only the items it does not draw, the blended halves, made beside it, as extraction
/// makes them with a mesh scene). The two images are the same, shadows and all; the picks over a grid of pixels name
/// the same entities; and an empty mesh scene draws none of those meshes and picks none of them,
/// so the items really were left out. A second scene, the same cubes moved, draws in the same frames
/// into a target of its own from a mesh scene of its own, and matches its items too.
class MeshSceneProbeTests
{
	private const uint32 cSize = 128;
	/// Picks over a grid of this many pixels a side.
	private const uint32 cPickGrid = 8;
	private const int cCubeCount = 15;

	private enum DrawPath
	{
		/// Every cube drawn from the view's items.
		Items,
		/// The same cubes drawn from a mesh scene's batches.
		Batched,
		/// A mesh scene with nothing in it: the cubes' items are still left out (blended halves,
		/// which stay items, are not added).
		Empty
	}

	/// A frame read back: its pixels, how many of them are lit, and each grid pixel's pick.
	private class ProbeImage
	{
		public List<uint8> Rgba = new .() ~ delete _;
		/// The second scene's view, drawn in the same frames.
		public List<uint8> OtherRgba = new .() ~ delete _;
		public uint32 Lit = 0;
		/// Each grid pixel's nearest entity: its index plus one (nought for none) and generation.
		public uint32[cPickGrid * cPickGrid] PickIndex;
		public uint32[cPickGrid * cPickGrid] PickGeneration;
		public uint32 PicksAnswered = 0;
	}

	private struct Cube
	{
		public StaticMesh Mesh;
		public Material Material;
		public Float3 At;
		/// Above nought: dissolved by the screen door dither, drawn masked.
		public float Fade;
		/// A second slot: the pane's other half.
		public Material Second;
		/// One property of its own, or null.
		public MaterialPropertyOverride* Overrides;
		/// A skinned cube's palette (one bone), and the frame before's, or null.
		public Float4x4* Pose;

		public this(StaticMesh mesh, Material material, Float3 at, float fade = 0.0f, Material second = null,
			MaterialPropertyOverride* overrides = null, Float4x4* pose = null)
		{
			Mesh = mesh;
			Material = material;
			At = at;
			Fade = fade;
			Second = second;
			Overrides = overrides;
			Pose = pose;
		}
	}

	/// A box's world sphere radius, as extraction and the mesh scene measure it.
	private static float WorldBoundsRadiusOf(AABB local, Float4x4 world)
	{
		let sx = Length(Float3(world.M[0][0], world.M[0][1], world.M[0][2]));
		let sy = Length(Float3(world.M[1][0], world.M[1][1], world.M[1][2]));
		let sz = Length(Float3(world.M[2][0], world.M[2][1], world.M[2][2]));
		return Length(local.Extents()) * Max(sx, Max(sy, sz));
	}

	/// A cube whose every vertex follows bone 0: its palette moves it. THE CALLER OWNS it.
	private static SkinnedMesh SkinnedCube(float size)
	{
		let skinned = new SkinnedMesh();
		let cube = Primitives.Cube(size);
		defer delete cube;
		var one = VertexSkinning();
		one.Weights = .(1, 0, 0, 0);
		for (let vertex in cube.Vertices)
		{
			skinned.Vertices.Add(vertex);
			skinned.Skinning.Add(one);
		}
		skinned.Indices.Resize(cube.Indices.Count);
		for (uint32 k < cube.Indices.Count)
			skinned.Indices.Add(cube.Indices.Get(k));
		skinned.Bounds = cube.Bounds;
		skinned.SubMeshes.Add(SubMesh(0, (int32)cube.Indices.Count, 0, .Triangles));
		return skinned;
	}

	/// Fills `scene` with `cubes` moved by `shift`, their entities numbered from `firstEntity`, under a sun
	/// that casts shadows when `sunShadows`; on the batched path `meshes` holds the same meshes. Each
	/// cube's two slots go in `slotRefs`, which its items point at. False when a record could not be
	/// added.
	private static bool Fill(ExtractedScene scene, MeshScene meshes, Span<Cube> cubes, Material* slotRefs,
		DrawPath path, bool sunShadows, uint16 rendererId, Float3 shift, uint64 firstEntity)
	{
		var entity = firstEntity;
		// A skinned cube's posed bounds: room for the pose.
		let posedBox = AABB(.(-1.4f, -1.4f, -1.4f), .(1.4f, 1.4f, 1.4f));
		scene.SetAmbient(.(0.2f, 0.2f, 0.2f));
		var sun = GpuLight();
		sun.Type = 0.0f;
		sun.DirectionWS = Normalized(Float3(0.6f, -1.0f, 0.3f));
		sun.Intensity = 3.0f;
		sun.ShadowIndex = sunShadows ? 0.0f : -1.0f;
		sun.ShadowStrength = 1.0f;
		scene.AddLight(sun);
		if (sunShadows)
		{
			var shadow = DirectionalShadow();
			shadow.Direction = sun.DirectionWS;
			shadow.Valid = true;
			scene.SetDirectionalShadow(shadow);
		}
		for (int c < cubes.Length)
		{
			let cube = cubes[c];
			let world = Float4x4.Translation(cube.At + shift);
			let entityId = EntityTag.Pack((uint32)entity, 3);
			slotRefs[c * 2] = cube.Material;
			slotRefs[c * 2 + 1] = cube.Second;
			let slotCount = (uint32)((cube.Second != null) ? 2 : 1);
			// An item per category its slots draw in, as extraction splits a mesh.
			let first = RenderCategories.MeshSlotCategory(cube.Material, cube.Fade);
			uint16[2] categories = .(first, first);
			var categoryCount = 1;
			if ((cube.Second != null) && (RenderCategories.MeshSlotCategory(cube.Second, cube.Fade) != first))
				categories[categoryCount++] = RenderCategories.MeshSlotCategory(cube.Second, cube.Fade);
			for (int k < categoryCount)
			{
				if ((path == .Empty) && (categories[k] == RenderCategories.Transparent))
					continue; // a blended half stays an item: only what the batches take is checked gone
				// On the batched path, as extraction does with a mesh scene, only the items it does
				// not draw (a blended half) are made: nothing may lean on the others.
				if ((path == .Batched) && (categories[k] != RenderCategories.Transparent))
					continue;
				let data = scene.Add<MeshRenderData>();
				if (data == null)
					return false;
				data.World = world;
				data.Mesh = cube.Mesh;
				data.Material = cube.Material;
				if (slotCount > 1)
				{
					data.SubmeshMaterials = &slotRefs[c * 2];
					data.SubmeshMaterialCount = slotCount;
				}
				data.CategorySlots = categoryCount > 1;
				data.RendererId = rendererId;
				data.Category = categories[k];
				data.Fade = cube.Fade;
				data.WorldCenter = TransformPoint(cube.Mesh.Bounds.Center(), world);
				data.WorldRadius = Length(cube.Mesh.Bounds.Extents());
				data.WorldBounds = TransformAABB(cube.Mesh.Bounds, world);
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(cube.Mesh),
					Internal.UnsafeCastToPtr(cube.Material), data.SubmeshMaterials, data.SubmeshMaterialCount);
				data.EntityId = entityId;
				if (cube.Pose != null)
				{
					data.BoneMatrices = cube.Pose;
					data.PreviousBoneMatrices = cube.Pose;
					data.BoneCount = 1;
					// Posed bounds, as extraction gives a skinned mesh: room for the pose.
					data.WorldRadius = WorldBoundsRadiusOf(posedBox, world);
					data.WorldBounds = TransformAABB(posedBox, world);
				}
				if (cube.Overrides != null)
				{
					data.Overrides = cube.Overrides;
					data.OverrideCount = 1;
					data.OverrideVersion = 1;
				}
			}
			if (path == .Batched)
			{
				Material[2] slots = .(cube.Material, cube.Second);
				var description = MeshObjectDescription();
				description.Mesh = cube.Mesh;
				description.Materials = .(&slots[0], (int)slotCount);
				description.EntityId = entityId;
				description.Category = first;
				description.Fade = cube.Fade;
				if (cube.Overrides != null)
				{
					description.Overrides = .(cube.Overrides, 1);
					description.OverrideVersion = 1;
				}
				description.Skinned = cube.Pose != null;
				let handle = meshes.Add(description, world, cube.Mesh.Bounds);
				if (!handle.IsAssigned)
					return false;
				if (cube.Pose != null)
				{
					meshes.SetPose(handle, .(cube.Pose, cube.Pose, 1));
					// Posed bounds, as the feeder gives a skinned mesh: room for the pose.
					meshes.SetTransform(handle, world, posedBox);
				}
			}
			entity++;
		}
		return true;
	}

	/// The frame drawn by `path`, the sun casting shadows when `sunShadows`, or null when it could
	/// not be built. THE CALLER OWNS what comes back.
	private static ProbeImage Render(BackendProbeFixture fixture, DrawPath path, bool sunShadows)
	{
		let device = fixture.Device;
		let shaders = fixture.Shaders;

		let psoCache = scope PipelineStateCache(shaders, device);
		let materials = scope MaterialSystem();
		if (materials.Initialize(device) case .Err)
			return null;

		let meshRenderer = scope MeshRenderer(device, shaders, psoCache, materials, 2);
		if (meshRenderer.Initialize() case .Err)
			return null;

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let shadows = scope ShadowSystem(device, 2);
		if (shadows.Initialize() case .Err)
			return null;
		// Declared BEFORE the frame, so destroyed after it: the readback buffers outlive the
		// graph.
		let pick = scope PickSystem(device);
		let frame = scope RenderFrame(device, registry, 2, null, null, shadows);
		frame.SetPick(pick);

		let small = Primitives.Cube(0.8f);
		defer delete small;
		let large = Primitives.Cube(1.4f);
		defer delete large;
		let warm = MaterialPresets.CreatePbr("scene.warm", .(0.9f, 0.5f, 0.2f, 1), 0.0f, 0.8f);
		defer delete warm;
		let cool = MaterialPresets.CreatePbr("scene.cool", .(0.2f, 0.5f, 0.9f, 1), 0.0f, 0.8f);
		defer delete cool;
		// Masked, fully opaque: it draws whole, in the masked category.
		let masked = MaterialPresets.CreatePbr("scene.masked", .(0.3f, 0.8f, 0.3f, 1), 0.0f, 0.8f);
		defer delete masked;
		masked.Pipeline.BlendMode = .Masked;
		let ground = Primitives.Plane(30.0f, 30.0f);
		defer delete ground;
		let grey = MaterialPresets.CreatePbr("scene.ground", .(0.7f, 0.7f, 0.7f, 1), 0.0f, 0.9f);
		defer delete grey;
		// A cube of two submeshes, half each, for meshes whose slots draw in two categories.
		let pane = Primitives.Cube(0.9f);
		defer delete pane;
		pane.SubMeshes.Clear();
		pane.SubMeshes.Add(SubMesh(0, 18, 0, .Triangles));
		pane.SubMeshes.Add(SubMesh(18, 18, 1, .Triangles));
		let glass = MaterialPresets.CreatePbr("scene.glass", .(0.3f, 0.9f, 0.4f, 0.5f), 0.0f, 0.3f);
		defer delete glass;
		glass.Pipeline.BlendMode = .AlphaBlend;
		glass.Pipeline.DepthMode = .ReadOnly;
		let cutout = MaterialPresets.CreatePbr("scene.cutout", .(0.9f, 0.9f, 0.3f, 1), 0.0f, 0.6f);
		defer delete cutout;
		cutout.Pipeline.BlendMode = .Masked;
		var reddish = MaterialPropertyOverride();
		reddish.Size = sizeof(Float4);
		reddish.Name = scope String("BaseColor");
		reddish.Value = .(0.9f, 0.1f, 0.1f, 1.0f);
		var greenish = reddish;
		greenish.Value = .(0.1f, 0.9f, 0.1f, 1.0f);
		let skinnedCube = SkinnedCube(0.7f);
		defer delete skinnedCube;
		// Two poses of one skinned mesh: one lifted and turned, one pushed aside.
		Float4x4[2] poses = .(Float4x4.RotationY(0.6f) * Float4x4.Translation(.(0.0f, 0.5f, 0.0f)),
			Float4x4.Translation(.(0.4f, 0.0f, 0.0f)));
		Cube[cCubeCount] cubes = .(
			Cube(small, warm, .(-2.0f, -1.0f, -6.0f)),
			Cube(small, warm, .(0.0f, -1.0f, -6.0f)),
			Cube(small, masked, .(2.0f, -1.0f, -6.0f)),
			Cube(large, warm, .(-1.5f, 1.2f, -8.0f)),
			Cube(large, cool, .(1.5f, 1.2f, -8.0f)),
			Cube(small, warm, .(0.0f, 0.0f, 20.0f)), // behind the camera
			Cube(ground, grey, .(0.0f, -1.6f, -8.0f)),
			Cube(small, cool, .(-0.6f, 0.6f, -5.0f), 0.5f), // half faded
			Cube(small, cool, .(0.9f, 0.4f, -5.0f), 0.25f), // the same batch, its own fade
			Cube(pane, glass, .(-2.4f, 0.8f, -6.0f), 0.0f, warm), // blended and opaque
			Cube(pane, cool, .(2.4f, 0.8f, -6.0f), 0.0f, cutout), // opaque and masked
			Cube(small, warm, .(-1.0f, -0.2f, -4.5f), 0.0f, null, &reddish), // its own colour
			Cube(small, warm, .(1.0f, -0.2f, -4.5f), 0.0f, null, &greenish), // another
			Cube(skinnedCube, cool, .(-3.0f, -0.6f, -7.0f), 0.0f, null, null, &poses[0]), // skinned
			Cube(skinnedCube, cool, .(3.0f, -0.6f, -7.0f), 0.0f, null, null, &poses[1])); // its own pose
		// Each cube's slots, two apiece, which its items point at.
		Material[cCubeCount * 2] slotRefs = default;

		// Two scenes in one frame, each with its own mesh scene, drawn into targets of their own: the
		// second is the same cubes moved, less the first, so its objects' indices are not the first
		// scene's and a grouping one scene's view made cannot draw the other's.
		let scene = scope ExtractedScene();
		let meshes = scope MeshScene();
		if (!Fill(scene, meshes, .(&cubes[0], cubes.Count), &slotRefs[0], path, sunShadows, meshRenderer.RendererId, .(0, 0, 0), 1))
			return null;
		let otherScene = scope ExtractedScene();
		let otherMeshes = scope MeshScene();
		if (!Fill(otherScene, otherMeshes, .(&cubes[1], cubes.Count - 1), &slotRefs[2], path, sunShadows, meshRenderer.RendererId, .(0.7f, 0.3f, -1.0f), 100))
			return null;

		var camera = ViewCamera();
		camera.View = Float4x4.LookAtRH(.(0, 0, 0), .(0, 0, -1), .(0, 1, 0));
		camera.Projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		camera.Position = .(0, 0, 0);
		camera.FarZ = 100.0f;

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8Unorm;
		textureDesc.Width = cSize;
		textureDesc.Height = cSize;
		textureDesc.Usage = .RenderTarget | .CopySrc;
		textureDesc.Label = "meshscene.target";
		if (!(device.CreateTexture(textureDesc) case .Ok(var target)))
			return null;
		defer device.DestroyTexture(ref target);

		var viewDesc = TextureViewDesc();
		viewDesc.Format = .RGBA8Unorm;
		if (!(device.CreateTextureView(target, viewDesc) case .Ok(var targetView)))
			return null;
		defer device.DestroyTextureView(ref targetView);

		textureDesc.Label = "meshscene.other";
		if (!(device.CreateTexture(textureDesc) case .Ok(var otherTarget)))
			return null;
		defer device.DestroyTexture(ref otherTarget);

		if (!(device.CreateTextureView(otherTarget, viewDesc) case .Ok(var otherView)))
			return null;
		defer device.DestroyTextureView(ref otherView);

		if (!(device.CreateCommandPool(.Graphics) case .Ok(var pool)))
			return null;
		defer device.DestroyCommandPool(ref pool);

		if (!(device.CreateFence(0) case .Ok(var fence)))
			return null;
		defer device.DestroyFence(ref fence);

		let queue = device.GetQueue(.Graphics);
		if (queue == null)
			return null;

		int viewportKey = 0;
		var settings = ViewSettings();
		settings.ViewportKey = &viewportKey;
		settings.Clear = ClearColor.Black;
		settings.TargetTexture = target;
		settings.TargetFinalState = .CopySrc;
		settings.Post.TaaEnabled = false;
		settings.Post.BloomEnabled = false;
		int otherKey = 0;
		var otherSettings = settings;
		otherSettings.ViewportKey = &otherKey;
		otherSettings.TargetTexture = otherTarget;

		let result = new ProbeImage();
		bool success = false;
		defer { if (!success) delete result; }

		uint32[cPickGrid * cPickGrid] picks = default;
		bool[cPickGrid * cPickGrid] answered = default;
		let pickResult = scope PickResult();
		for (uint32 p < cPickGrid * cPickGrid)
		{
			let x = (int32)((p % cPickGrid) * (cSize / cPickGrid) + cSize / cPickGrid / 2);
			let y = (int32)((p / cPickGrid) * (cSize / cPickGrid) + cSize / cPickGrid / 2);
			picks[p] = pick.Request(&viewportKey, .(x, y, 1, 1));
			if (picks[p] == PickSystem.cInvalidRequest)
				return null;
		}

		// The renderer keeps the scene's buffer by the scene: let go of it before the scene goes.
		defer meshRenderer.ForgetMeshScene(meshes);
		defer meshRenderer.ForgetMeshScene(otherMeshes);
		// Frame nought declares the pick passes and frame two's Begin retires them: four frames
		// in all.
		for (uint32 i = 0; i < 4; i++)
		{
			if (!(pool.CreateEncoder() case .Ok(var encoder)))
				return null;

			settings.TargetCurrentState = (i == 0) ? .Undefined : .CopySrc;
			otherSettings.TargetCurrentState = settings.TargetCurrentState;
			frame.Begin(encoder, i % 2);
			for (uint32 p < cPickGrid * cPickGrid)
			{
				if (answered[p] || !pick.TryTakeResult(picks[p], pickResult))
					continue;
				answered[p] = true;
				result.PicksAnswered++;
				if (!pickResult.Hits.IsEmpty)
				{
					result.PickIndex[p] = pickResult.Hits[0].EntityIndex + 1;
					result.PickGeneration[p] = pickResult.Hits[0].Generation;
				}
			}
			let view = frame.AddView(scene, camera, settings, targetView, .RGBA8Unorm, cSize, cSize);
			let other = frame.AddView(otherScene, camera, otherSettings, otherView, .RGBA8Unorm, cSize, cSize);
			if (path != .Items)
			{
				view.SetMeshScene(meshes);
				other.SetMeshScene(otherMeshes);
			}
			frame.End();
			meshes.BeginFrame();
			otherMeshes.BeginFrame();

			let commandBuffer = encoder.Finish();
			if (commandBuffer == null)
			{
				pool.DestroyEncoder(ref encoder);
				return null;
			}

			var buffers = ICommandBuffer[1](commandBuffer);
			queue.Submit(.(&buffers[0], 1), fence, (uint64)i + 1);
			fence.Wait((uint64)i + 1);
			pool.DestroyEncoder(ref encoder);
		}

		let otherImage = RhiTestSupport.Readback(device, otherTarget, cSize, cSize);
		defer delete otherImage;
		let image = RhiTestSupport.Readback(device, target, cSize, cSize);
		defer delete image;
		device.WaitIdle();
		if ((otherImage == null) || !otherImage.Valid || (image == null) || !image.Valid)
			return null;

		result.OtherRgba.AddRange(Span<uint8>(otherImage.Rgba.Ptr, otherImage.Rgba.Count));

		result.Rgba.AddRange(Span<uint8>(image.Rgba.Ptr, image.Rgba.Count));
		for (uint32 y < cSize)
		{
			for (uint32 x < cSize)
			{
				if (image.Luma(x, y) > 30)
					result.Lit++;
			}
		}
		success = true;
		return result;
	}

	/// How many channels of the two images differ by more than a step of rounding.
	private static int Differing(List<uint8> a, List<uint8> b)
	{
		var differing = 0;
		for (int i < a.Count)
		{
			let difference = (int32)a[i] - (int32)b[i];
			if ((difference > 2) || (difference < -2))
				differing++;
		}
		return differing;
	}

	/// How many channels of the two frames' first views differ by more than a step of rounding.
	private static int Differing(ProbeImage a, ProbeImage b) => Differing(a.Rgba, b.Rgba);

	[Test]
	public static void AViewDrawnFromAMeshScenesBatchesMatchesTheViewDrawnFromItsItems()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			ProbeOn(kind);
	}

	private static void ProbeOn(ProbeBackend kind)
	{
		let fixture = scope BackendProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let items = Render(fixture, .Items, true);
		defer delete items;
		let batched = Render(fixture, .Batched, true);
		defer delete batched;
		let empty = Render(fixture, .Empty, true);
		defer delete empty;
		let unshadowed = Render(fixture, .Items, false);
		defer delete unshadowed;
		Test.Assert(items != null, scope $"{kind}: the items frame rendered");
		Test.Assert(batched != null, scope $"{kind}: the batched frame rendered");
		Test.Assert(empty != null, scope $"{kind}: the empty scene frame rendered");
		Test.Assert(unshadowed != null, scope $"{kind}: the unshadowed frame rendered");

		let report = scope $"{kind}: lit items {items.Lit}, batched {batched.Lit}, empty {empty.Lit}";
		// The cubes are on screen.
		Test.Assert(items.Lit > cSize * cSize / 20, report);
		// The cubes' shadows show on the ground.
		let shadowed = Differing(items, unshadowed);
		Test.Assert(shadowed > 100, scope $"{report}, {shadowed} channels differ from the unshadowed frame");
		// Every pick answered, the same entity under each pixel either way, and some cubes hit.
		Test.Assert(items.PicksAnswered == cPickGrid * cPickGrid, scope $"{report}, {items.PicksAnswered} item picks answered");
		Test.Assert(batched.PicksAnswered == cPickGrid * cPickGrid, scope $"{report}, {batched.PicksAnswered} batched picks answered");
		var hits = 0;
		for (uint32 p < cPickGrid * cPickGrid)
		{
			Test.Assert(batched.PickIndex[p] == items.PickIndex[p],
				scope $"{report}, pick {p}: batched index {batched.PickIndex[p]}, items {items.PickIndex[p]}");
			Test.Assert(batched.PickGeneration[p] == items.PickGeneration[p],
				scope $"{report}, pick {p}: batched generation {batched.PickGeneration[p]}, items {items.PickGeneration[p]}");
			if (items.PickIndex[p] != 0)
				hits++;
		}
		Test.Assert(hits > 10, scope $"{report}, {hits} picks hit");
		// The same image, pixel for pixel within a step of rounding, shadows included.
		let differing = Differing(items, batched);
		Test.Assert(differing == 0, scope $"{report}, {differing} channels differ");
		// The second scene, drawn in the same frames from its own mesh scene: its own image, the
		// same both ways.
		let otherDiffering = Differing(items.OtherRgba, batched.OtherRgba);
		Test.Assert(otherDiffering == 0, scope $"{report}, {otherDiffering} channels of the second scene differ");
		let moved = Differing(items.Rgba, items.OtherRgba);
		Test.Assert(moved > 100, scope $"{report}, {moved} channels differ between the two scenes");
		Test.Assert(batched.Lit == items.Lit, report);
		// The items the batch path draws were left out, and out of the pick pass too.
		Test.Assert(empty.Lit == 0, report);
		var emptyHits = 0;
		for (uint32 p < cPickGrid * cPickGrid)
		{
			if (empty.PickIndex[p] != 0)
				emptyHits++;
		}
		Test.Assert(emptyHits == 0, scope $"{report}, {emptyHits} picks hit an empty mesh scene");
	}
}
