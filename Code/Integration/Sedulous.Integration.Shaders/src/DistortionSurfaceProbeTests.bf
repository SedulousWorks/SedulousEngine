using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.RHI.TestSupport;
using Sedulous.RHI.Vulkan;
using Sedulous.Shaders;
using Sedulous.Shaders.Pipeline;
using Sedulous.VFS;

namespace Sedulous.Integration.Shaders;

/// A mesh whose material has the Distortion blend, drawn with a distortion surface shader cooked
/// by the shader pipeline, moves the picture behind it on a real device. The scene is a wall split
/// red on the left and green on the right, seen straight on; a quad a world unit in front of it,
/// facing the camera, writes an offset along its tangent (to the right) of the material's
/// DistortionStrength in world units. A probe pixel on the red half reads green when the offset
/// carries it past the split, and stays red when the strength is nought. Vulkan.
class DistortionSurfaceProbeTests
{
	private const String cShaderName = "probe_shimmer";
	private const String cShimmer = """
		// surface: distortion
		properties
		{
		    float DistortionStrength = 1 [0, 4];
		}
		void Surface(SurfaceInput input, inout SurfaceOutput surface) {
		    surface.distortion = float2(1.0, 0.0);
		}
		""";
	private const uint32 cSize = 64;
	private const float cCameraZ = 5.0f;
	/// A pixel left of the middle, on the red half.
	private const uint32 cProbeX = 24;

	/// The shimmer's programs, checked as the shader cook proves them: every variant. THE CALLER
	/// OWNS it.
	private static ShaderCheck Cook()
	{
		let dataRoot = FindDataRoot(.. scope String());
		Test.Assert(!dataRoot.IsEmpty);
		var options = ShaderCheckOptions();
		options.ShaderLibrary = DataPath(dataRoot, "Engine/Shaders", .. scope String());
		let check = new ShaderCheck();
		check.Run(cShimmer, "probe_shimmer.hlsl", options);
		let errors = scope String();
		for (let error in check.Errors)
			error.Format(errors..Append('\n'));
		Test.Assert(check.IsOk, errors);
		return check;
	}

	/// A 2 x 2 white texture. The caller destroys both.
	private static void MakeWhiteTexture(IDevice device, out TextureHandle texture, out TextureViewHandle view)
	{
		var desc = TextureDesc();
		desc.Format = .RGBA8UnormSrgb;
		desc.Width = 2;
		desc.Height = 2;
		desc.Usage = .Sampled | .CopyDst;
		desc.Label = "probe.white";
		texture = device.CreateTexture(desc).Value;
		uint8[2 * 2 * 4] pixels = .();
		for (int i < pixels.Count)
			pixels[i] = 255;
		let queue = device.GetQueue(.Graphics);
		var batch = queue.CreateTransferBatch().Value;
		var layout = TextureDataLayout();
		layout.BytesPerRow = 2 * 4;
		layout.RowsPerImage = 2;
		batch.WriteTexture(texture, .(&pixels[0], pixels.Count), layout, .(2, 2, 1));
		Test.Assert(batch.Submit() case .Ok);
		queue.DestroyTransferBatch(ref batch);
		var viewDesc = TextureViewDesc();
		viewDesc.Format = .RGBA8UnormSrgb;
		view = device.CreateTextureView(texture, viewDesc).Value;
	}

	/// Renders the scene twice into a fresh sRGB target and answers the probe pixel's bytes.
	private static uint8[4] Probe(IDevice device, ShaderCheck cooked, float strength)
	{
		uint8[4] pixel = .();
		let dataMount = scope NativeFileSystem(FindDataRoot(.. scope String()));
		let host = scope ShaderSystemHost();
		Test.Assert(host.Initialize(device, dataMount) case .Ok);
		defer host.Shutdown();
		let shaders = host.System;
		for (let program in cooked.Programs)
		{
			let name = scope String(cShaderName)..Append(program.Suffix);
			shaders.RegisterSource(name, .Vertex, program.Text, program.VertexEntryPoint, program.VertexMask);
			shaders.RegisterSource(name, .Fragment, program.Text, program.FragmentEntryPoint, program.FragmentMask);
		}
		let psoCache = scope PipelineStateCache(shaders, device);
		let materials = scope MaterialSystem();
		Test.Assert(materials.Initialize(device) case .Ok);
		let meshRenderer = scope MeshRenderer(device, shaders, psoCache, materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let tonemap = scope TonemapPass(device, shaders, 2);
		Test.Assert(tonemap.Initialize() case .Ok);
		let distortion = scope DistortionPass(device, shaders, 2);
		Test.Assert(distortion.Initialize() case .Ok);
		let frame = scope RenderFrame(device, registry, 2, null, tonemap);
		frame.SetDistortion(distortion);

		MakeWhiteTexture(device, var white, var whiteView);
		defer
		{
			device.WaitIdle();
			device.DestroyTextureView(ref whiteView);
			device.DestroyTexture(ref white);
		}
		Material Unlit(StringView name, Float4 colour)
		{
			let material = MaterialPresets.CreateUnlit(name, colour);
			material.SetDefaultTexture("AlbedoMap", whiteView);
			return material;
		}
		let red = Unlit("probe.red", .(1, 0, 0, 1));
		defer delete red;
		let green = Unlit("probe.green", .(0, 1, 0, 1));
		defer delete green;
		let builder = scope MaterialBuilder("shimmer");
		builder..Shader(cShaderName)..VertexLayout(.Mesh)..Blend(.Distortion)..Float("DistortionStrength", strength);
		let shimmer = builder.Build();
		defer delete shimmer;
		Test.Assert(RenderCategories.CategoryForMaterial(shimmer) == RenderCategories.Distortion);
		let wallHalf = Primitives.Quad(3.0f, 6.0f);
		defer delete wallHalf;
		let sheet = Primitives.Quad(8.0f, 8.0f);
		defer delete sheet;

		let scene = scope ExtractedScene();
		void Add(StaticMesh mesh, Float3 position, Material material)
		{
			let data = scene.Add<MeshRenderData>();
			data.World = Float4x4.Translation(position);
			data.WorldCenter = position;
			data.WorldRadius = 6.0f;
			data.Mesh = mesh;
			data.Material = material;
			data.RendererId = meshRenderer.RendererId;
			data.Category = RenderCategories.CategoryForMaterial(material);
		}
		Add(wallHalf, .(-1.5f, 0.0f, 0.0f), red);
		Add(wallHalf, .(1.5f, 0.0f, 0.0f), green);
		Add(sheet, .(0.0f, 0.0f, 1.0f), shimmer);

		var camera = ViewCamera();
		camera.View = Float4x4.LookAtRH(.(0, 0, cCameraZ), .(0, 0, 0), .(0, 1, 0));
		camera.Projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		camera.Position = .(0, 0, cCameraZ);
		camera.FarZ = 100.0f;

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8UnormSrgb;
		textureDesc.Width = cSize;
		textureDesc.Height = cSize;
		textureDesc.Usage = .RenderTarget | .CopySrc;
		textureDesc.Label = "probe.target";
		var target = device.CreateTexture(textureDesc).Value;
		defer device.DestroyTexture(ref target);
		var viewDesc = TextureViewDesc();
		viewDesc.Format = .RGBA8UnormSrgb;
		var targetView = device.CreateTextureView(target, viewDesc).Value;
		defer device.DestroyTextureView(ref targetView);
		var pool = device.CreateCommandPool(.Graphics).Value;
		defer device.DestroyCommandPool(ref pool);
		var fence = device.CreateFence(0).Value;
		defer device.DestroyFence(ref fence);
		let queue = device.GetQueue(.Graphics);

		var settings = ViewSettings();
		settings.Clear = .(0.0f, 0.0f, 0.0f, 1.0f);
		settings.TargetTexture = target;
		settings.TargetFinalState = .CopySrc;
		settings.Post.TaaEnabled = false;
		settings.Post.BloomEnabled = false;
		for (uint32 i < 2)
		{
			var encoder = pool.CreateEncoder().Value;
			settings.TargetCurrentState = (i == 0) ? .Undefined : .CopySrc;
			frame.Begin(encoder, i % 2);
			frame.AddView(scene, camera, settings, targetView, .RGBA8UnormSrgb, cSize, cSize);
			frame.End();
			let commandBuffer = encoder.Finish();
			Test.Assert(commandBuffer != null);
			var buffers = ICommandBuffer[1](commandBuffer);
			queue.Submit(.(&buffers[0], 1), fence, (uint64)i + 1);
			fence.Wait((uint64)i + 1);
			pool.DestroyEncoder(ref encoder);
		}
		let image = RhiTestSupport.Readback(device, target, cSize, cSize);
		defer delete image;
		Test.Assert(image.Valid);
		let p = image.At(cProbeX, cSize / 2);
		for (int c < 4)
			pixel[c] = p[c];
		device.WaitIdle();
		return pixel;
	}

	[Test]
	public static void AMeshMovesThePictureBehindItByItsMaterialsStrength()
	{
		{
			let compiler = scope ShaderCompiler();
			if (compiler.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		if (!(VulkanRhi.CreateBackend(false) case .Ok(let backend)))
		{
			Console.WriteLine("SKIP: no Vulkan");
			return;
		}
		defer { backend.Destroy(); delete backend; }
		let device = RhiTestSupport.MakeTestDevice(backend);
		if (device == null)
		{
			Console.WriteLine("SKIP: no Vulkan device");
			return;
		}
		defer device.Destroy();

		let cooked = Cook();
		defer delete cooked;
		// 1.15 world units at four from the camera is more than the probe's distance from the split.
		let bent = Probe(device, cooked, 1.15f);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"moved right {bent[0]}, {bent[1]}"); // green

		let still = Probe(device, cooked, 0.0f);
		Test.Assert((still[0] > 100) && (still[1] < 50), scope $"no strength {still[0]}, {still[1]}"); // red
	}
}
