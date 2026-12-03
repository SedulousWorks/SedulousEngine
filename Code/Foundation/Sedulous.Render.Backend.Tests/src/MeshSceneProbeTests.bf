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

/// The mesh scene's batch path against the item path, on real devices: a few cubes of two meshes
/// and two materials, one behind the camera, drawn once from the view's items and once from a
/// retained mesh scene holding the same meshes (the items it draws left out of the opaque pass and
/// the depth prepass). The two images are the same, and an empty mesh scene draws none of those
/// cubes, so the items really were left out.
class MeshSceneProbeTests
{
	private const uint32 cSize = 128;

	private enum DrawPath
	{
		/// Every cube drawn from the view's items.
		Items,
		/// The same cubes drawn from a mesh scene's batches.
		Batched,
		/// A mesh scene with nothing in it: the cubes' items are still left out.
		Empty
	}

	/// A frame read back: its pixels and how many of them are lit.
	private class ProbeImage
	{
		public List<uint8> Rgba = new .() ~ delete _;
		public uint32 Lit = 0;
	}

	private struct Cube
	{
		public StaticMesh Mesh;
		public Material Material;
		public Float3 At;

		public this(StaticMesh mesh, Material material, Float3 at)
		{
			Mesh = mesh;
			Material = material;
			At = at;
		}
	}

	/// The frame drawn by `path`, or null when it could not be built. THE CALLER OWNS what comes
	/// back.
	private static ProbeImage Render(BackendProbeFixture fixture, DrawPath path)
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
		let frame = scope RenderFrame(device, registry, 2);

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
		Cube[6] cubes = .(
			Cube(small, warm, .(-2.0f, -1.0f, -6.0f)),
			Cube(small, warm, .(0.0f, -1.0f, -6.0f)),
			Cube(small, masked, .(2.0f, -1.0f, -6.0f)),
			Cube(large, warm, .(-1.5f, 1.2f, -8.0f)),
			Cube(large, cool, .(1.5f, 1.2f, -8.0f)),
			Cube(small, warm, .(0.0f, 0.0f, 20.0f))); // behind the camera

		let scene = scope ExtractedScene();
		scene.SetAmbient(.(0.6f, 0.6f, 0.6f));
		let meshes = scope MeshScene();
		var entity = (uint64)1;
		for (int c < cubes.Count)
		{
			let cube = cubes[c];
			let world = Float4x4.Translation(cube.At);
			let data = scene.Add<MeshRenderData>();
			if (data == null)
				return null;
			data.World = world;
			data.Mesh = cube.Mesh;
			data.Material = cube.Material;
			data.RendererId = meshRenderer.RendererId;
			data.Category = RenderCategories.MeshSlotCategory(cube.Material, 0.0f);
			data.WorldCenter = TransformPoint(cube.Mesh.Bounds.Center(), world);
			data.WorldRadius = Length(cube.Mesh.Bounds.Extents());
			data.WorldBounds = TransformAABB(cube.Mesh.Bounds, world);
			data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(cube.Mesh),
				Internal.UnsafeCastToPtr(cube.Material));
			data.EntityId = entity;
			if (path == .Batched)
			{
				Material[1] slots = .(cube.Material);
				var description = MeshObjectDescription();
				description.Mesh = cube.Mesh;
				description.Materials = .(&slots[0], 1);
				description.EntityId = entity;
				description.Category = data.Category;
				if (!meshes.Add(description, world, cube.Mesh.Bounds).IsAssigned)
					return null;
			}
			entity++;
		}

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

		if (!(device.CreateCommandPool(.Graphics) case .Ok(var pool)))
			return null;
		defer device.DestroyCommandPool(ref pool);

		if (!(device.CreateFence(0) case .Ok(var fence)))
			return null;
		defer device.DestroyFence(ref fence);

		let queue = device.GetQueue(.Graphics);
		if (queue == null)
			return null;

		var settings = ViewSettings();
		settings.Clear = ClearColor.Black;
		settings.TargetTexture = target;
		settings.TargetFinalState = .CopySrc;
		settings.Post.TaaEnabled = false;
		settings.Post.BloomEnabled = false;

		// The renderer keeps the scene's buffer by the scene: let go of it before the scene goes.
		defer meshRenderer.ForgetMeshScene(meshes);
		for (uint32 i = 0; i < 2; i++)
		{
			if (!(pool.CreateEncoder() case .Ok(var encoder)))
				return null;

			settings.TargetCurrentState = (i == 0) ? .Undefined : .CopySrc;
			frame.Begin(encoder, i % 2);
			let view = frame.AddView(scene, camera, settings, targetView, .RGBA8Unorm, cSize, cSize);
			if (path != .Items)
				view.SetMeshScene(meshes);
			frame.End();
			meshes.BeginFrame();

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

		let image = RhiTestSupport.Readback(device, target, cSize, cSize);
		defer delete image;
		device.WaitIdle();
		if ((image == null) || !image.Valid)
			return null;

		let result = new ProbeImage();
		result.Rgba.AddRange(Span<uint8>(image.Rgba.Ptr, image.Rgba.Count));
		for (uint32 y < cSize)
		{
			for (uint32 x < cSize)
			{
				if (image.Luma(x, y) > 30)
					result.Lit++;
			}
		}
		return result;
	}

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

		let items = Render(fixture, .Items);
		defer delete items;
		let batched = Render(fixture, .Batched);
		defer delete batched;
		let empty = Render(fixture, .Empty);
		defer delete empty;
		Test.Assert(items != null, scope $"{kind}: the items frame rendered");
		Test.Assert(batched != null, scope $"{kind}: the batched frame rendered");
		Test.Assert(empty != null, scope $"{kind}: the empty scene frame rendered");

		let report = scope $"{kind}: lit items {items.Lit}, batched {batched.Lit}, empty {empty.Lit}";
		// The cubes are on screen.
		Test.Assert(items.Lit > cSize * cSize / 20, report);
		// The same image, pixel for pixel within a step of rounding.
		var differing = 0;
		for (int i < items.Rgba.Count)
		{
			let difference = (int32)items.Rgba[i] - (int32)batched.Rgba[i];
			if ((difference > 2) || (difference < -2))
				differing++;
		}
		Test.Assert(differing == 0, scope $"{report}, {differing} channels differ");
		Test.Assert(batched.Lit == items.Lit, report);
		// The items the batch path draws were left out.
		Test.Assert(empty.Lit == 0, report);
	}
}
