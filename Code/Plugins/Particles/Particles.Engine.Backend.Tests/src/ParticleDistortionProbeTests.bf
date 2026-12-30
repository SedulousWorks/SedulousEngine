using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.RHI.TestSupport;

namespace Particles.Tests;

/// Distorting particles on a real device. The scene is a ground split red to the west and green
/// to the east, seen from straight above; a particle lies a world unit over it. A probe pixel on
/// the red half reads green when the particle moves the picture east by more than the probe's
/// distance from the split. Only east-west offsets are used, so the answer does not depend on
/// which way a backend stores its rows. Vulkan.
///
/// Also two plain billboards in the same frame, one drawn before tonemap and one after it, each
/// probed over its own half: the one after keeps its authored colour, and fades into the ground
/// when it is soft, so it reads the scene's depth.
class ParticleDistortionProbeTests
{
	private const uint32 cSize = 64;
	private const float cCameraHeight = 5.0f;
	/// A pixel west of the middle, on the red half.
	private const uint32 cProbeX = 24;
	/// The probe's point on the plane a world unit over the ground: four units from the camera the
	/// view's half width is 4 tan 30 degrees, and the probe is 0.22 of it west of the middle.
	private const float cProbeWorldX = -0.508f;
	/// More than the probe's distance from the split, measured a world unit over the ground.
	private const float cStrength = 1.15f;

	private enum Draw
	{
		case None;
		/// A horizontal billboard ring, its centre west of the probe and the probe on its ring.
		case Ring;
		/// A ribbon over the probe reading an eastward offset map along its length.
		case Ribbon;
		/// Two half-red billboards flat over the ground: one over the probe drawn before tonemap,
		/// one over its mirror east of the split drawn after it.
		case Colours;
	}

	/// The probe's mirror east of the split, on the green half.
	private const uint32 cEastProbeX = cSize - cProbeX;

	/// A 2 x 2 texture of one colour: red and green as given, blue full with both full, else
	/// nought, and alpha full. The caller destroys both.
	private static void MakeTexture(IDevice device, TextureFormat format, uint8 red, uint8 green,
		out TextureHandle texture, out TextureViewHandle view)
	{
		var desc = TextureDesc();
		desc.Format = format;
		desc.Width = 2;
		desc.Height = 2;
		desc.Usage = .Sampled | .CopyDst;
		desc.Label = "probe.texture";
		texture = device.CreateTexture(desc).Value;
		let blue = ((red == 255) && (green == 255)) ? (uint8)255 : (uint8)0;
		uint8[2 * 2 * 4] pixels = .();
		for (int i < 4)
		{
			pixels[i * 4 + 0] = red;
			pixels[i * 4 + 1] = green;
			pixels[i * 4 + 2] = blue;
			pixels[i * 4 + 3] = 255;
		}
		let queue = device.GetQueue(.Graphics);
		var batch = queue.CreateTransferBatch().Value;
		var layout = TextureDataLayout();
		layout.BytesPerRow = 2 * 4;
		layout.RowsPerImage = 2;
		batch.WriteTexture(texture, .(&pixels[0], pixels.Count), layout, .(2, 2, 1));
		Test.Assert(batch.Submit() case .Ok);
		queue.DestroyTransferBatch(ref batch);
		var viewDesc = TextureViewDesc();
		viewDesc.Format = format;
		view = device.CreateTextureView(texture, viewDesc).Value;
	}

	private static TrailVertex Corner(float x, float z, float u, float v)
	{
		var vertex = TrailVertex();
		vertex.Position = .(x, 1.0f, z);
		vertex.TexCoord = .(u, v);
		return vertex;
	}

	/// Renders the scene twice into a fresh sRGB target and answers the probe pixel's bytes;
	/// zeros when the box has no Vulkan device. `probeX` picks the pixel; `softDistance` softens
	/// the billboard drawn after tonemap.
	private static uint8[4] Render(Draw drawn, uint32 probeX = cProbeX, float softDistance = 0.0f)
	{
		uint8[4] pixel = .();
		let fixture = scope ParticleProbeFixture();
		if (!fixture.Ready)
			return pixel;
		let device = fixture.Device;
		let shaders = fixture.Shaders;

		let psoCache = scope PipelineStateCache(shaders, device);
		let materials = scope MaterialSystem();
		Test.Assert(materials.Initialize(device) case .Ok);
		let meshRenderer = scope MeshRenderer(device, shaders, psoCache, materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let particleRenderer = scope ParticleRenderer(device, shaders, 2);
		Test.Assert(particleRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		registry.Register(particleRenderer);
		let tonemap = scope TonemapPass(device, shaders, 2);
		Test.Assert(tonemap.Initialize() case .Ok);
		let distortion = scope DistortionPass(device, shaders, 2);
		Test.Assert(distortion.Initialize() case .Ok);
		let frame = scope RenderFrame(device, registry, 2, null, tonemap);
		frame.SetDistortion(distortion);

		// Straight down, with north (-Z) up the screen, so east (+X) is to the right.
		let view = Float4x4.LookAtRH(.(0, cCameraHeight, 0), .(0, 0, 0), .(0, 0, -1));
		let projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);

		MakeTexture(device, .RGBA8UnormSrgb, 255, 255, var white, var whiteView);
		// An offset map pointing east: red full, green at the half that means nothing.
		MakeTexture(device, .RGBA8Unorm, 255, 128, var eastward, var eastwardView);
		defer
		{
			device.WaitIdle();
			device.DestroyTextureView(ref whiteView);
			device.DestroyTexture(ref white);
			device.DestroyTextureView(ref eastwardView);
			device.DestroyTexture(ref eastward);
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
		let half = Primitives.Quad(3.0f, 6.0f);
		defer delete half;

		let scene = scope ExtractedScene();
		// The quad faces +Z; a quarter turn about X lays it face up.
		void Ground(Float3 at, Material material)
		{
			let data = scene.Add<MeshRenderData>();
			data.World = Float4x4.RotationX(-Math.PI_f * 0.5f) * Float4x4.Translation(at);
			data.WorldCenter = at;
			data.WorldRadius = 4.0f;
			data.Mesh = half;
			data.Material = material;
			data.RendererId = meshRenderer.RendererId;
			data.Category = RenderCategories.Opaque;
		}
		Ground(.(-1.5f, 0.0f, 0.0f), red);
		Ground(.(1.5f, 0.0f, 0.0f), green);

		// What the render data borrows, held for the frame.
		var instance = ParticleBillboardInstance();
		var vertices = TrailVertex[6]();
		var colours = ParticleBillboardInstance[2]();
		if (drawn == .Colours)
		{
			for (int i < 2)
			{
				colours[i].Position = .((i == 0) ? cProbeWorldX : -cProbeWorldX, 1.0f, 0.0f);
				colours[i].Width = 0.6f;
				colours[i].Height = 0.6f;
				colours[i].Mode = 2.0f; // flat on the ground
				colours[i].SoftDistance = (i == 0) ? 0.0f : softDistance;
				colours[i].Color = .(0.5f, 0.0f, 0.0f, 1.0f); // linear
				colours[i].UvRect = .(0.0f, 0.0f, 1.0f, 1.0f);
				let data = scene.Add<ParticleBillboardRenderData>();
				data.Category = (i == 0) ? RenderCategories.Transparent : RenderCategories.WorldUI;
				data.RendererId = particleRenderer.RendererId;
				data.WorldCenter = colours[i].Position;
				data.WorldRadius = 1.0f;
				data.Instances = &colours[i];
				data.Count = 1;
				data.Texture = whiteView;
				data.Blend = .Alpha;
			}
		}
		if (drawn == .Ring)
		{
			// Four units across, so the probe, one unit from the centre, sits halfway out.
			instance.Position = .(cProbeWorldX - 1.0f, 1.0f, 0.0f);
			instance.Width = 4.0f;
			instance.Height = 4.0f;
			instance.Mode = 2.0f; // flat on the ground
			// Opaque, since a particle's alpha scales its strength, over the whole texture.
			instance.Color = .(1.0f, 1.0f, 1.0f, 1.0f);
			instance.UvRect = .(0.0f, 0.0f, 1.0f, 1.0f);
			let ring = scene.Add<ParticleBillboardRenderData>();
			ring.Category = RenderCategories.Distortion;
			ring.RendererId = particleRenderer.RendererId;
			ring.WorldCenter = instance.Position;
			ring.WorldRadius = 3.0f;
			ring.Instances = &instance;
			ring.Count = 1;
			ring.Texture = whiteView;
			ring.Blend = .Distortion;
			ring.Distortion.Shape = .Ring;
			ring.Distortion.Strength = cStrength;
			ring.Distortion.Radius = 0.5f;
			ring.Distortion.Width = 0.25f;
		}
		if (drawn == .Ribbon)
		{
			// Along +X, its u running east and its v across it, north to south.
			let west0 = Corner(-2.0f, -1.0f, 0.0f, 0.0f);
			let west1 = Corner(-2.0f, 1.0f, 0.0f, 1.0f);
			let east0 = Corner(1.0f, -1.0f, 1.0f, 0.0f);
			let east1 = Corner(1.0f, 1.0f, 1.0f, 1.0f);
			vertices[0] = west0;
			vertices[1] = west1;
			vertices[2] = east0;
			vertices[3] = east0;
			vertices[4] = west1;
			vertices[5] = east1;
			let ribbon = scene.Add<ParticleTrailRenderData>();
			ribbon.Category = RenderCategories.Distortion;
			ribbon.RendererId = particleRenderer.RendererId;
			ribbon.WorldCenter = .(-0.5f, 1.0f, 0.0f);
			ribbon.WorldRadius = 3.0f;
			ribbon.Vertices = &vertices[0];
			ribbon.VertexCount = 6;
			ribbon.Texture = eastwardView;
			ribbon.Blend = .Distortion;
			ribbon.Distortion.Shape = .Texture;
			ribbon.Distortion.Strength = cStrength;
		}

		var camera = ViewCamera();
		camera.View = view;
		camera.Projection = projection;
		camera.Position = .(0, cCameraHeight, 0);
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
		let p = image.At(probeX, cSize / 2);
		for (int c < 4)
			pixel[c] = p[c];
		device.WaitIdle();
		return pixel;
	}

	/// Whether this box can run the probes at all.
	private static bool HasVulkan()
	{
		let fixture = scope ParticleProbeFixture();
		return fixture.Ready;
	}

	[Test]
	public static void AHorizontalBillboardRingPushesTheGroundAwayFromItsCentre()
	{
		if (!HasVulkan())
			return;
		let still = Render(.None);
		Test.Assert((still[0] > 100) && (still[1] < 50), scope $"undistorted {still[0]}, {still[1]}"); // red

		let bent = Render(.Ring);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"pushed east {bent[0]}, {bent[1]}"); // green
	}

	/// The ribbon has no instance of its own: its frame on the screen comes from how its texture
	/// coordinate changes from pixel to pixel, which this checks the direction and size of.
	[Test]
	public static void ARibbonMovesTheGroundAlongItsOffsetMap()
	{
		if (!HasVulkan())
			return;
		let bent = Render(.Ribbon);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"moved east {bent[0]}, {bent[1]}"); // green
	}

	/// Both billboards in the one frame, so the alpha blend draws into the HDR colour and into the
	/// target in turn, each with a pipeline of its own.
	[Test]
	public static void ABillboardDrawnAfterTonemapKeepsItsColourAndIsStillSoft()
	{
		if (!HasVulkan())
			return;
		let before = Render(.Colours, cProbeX);
		let after = Render(.Colours, cEastProbeX);
		let said = scope $"before tonemap {before[0]}, {before[1]}; after {after[0]}, {after[1]}";
		// Linear 0.5 is 188 in sRGB, exactly, after tonemap; the tone map moves it before.
		Test.Assert((after[0] >= 185) && (after[0] <= 191), said);
		Test.Assert(after[1] < 5, said);
		Test.Assert(before[0] > 50, said);
		Test.Assert((before[0] < 180) || (before[0] > 196), said);

		// A unit over the ground with a fade band of four, it lets most of the green through.
		let soft = Render(.Colours, cEastProbeX, 4.0f);
		let saidSoft = scope $"soft {soft[0]}, {soft[1]}; after {after[0]}";
		Test.Assert((int)soft[0] < (int)after[0] - 40, saidSoft);
		Test.Assert(soft[1] > 60, saidSoft);
		// Faded by the ground a unit under it, not erased: without the scene's depth the fade reads
		// the fallback and takes all of it.
		Test.Assert(soft[0] > 50, saidSoft);
	}
}
