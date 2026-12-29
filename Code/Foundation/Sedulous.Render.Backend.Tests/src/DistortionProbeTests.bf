using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.RHI.TestSupport;
using Sedulous.Shaders;

namespace Sedulous.Render.Backend.Tests;

/// The distortion layer on a real device: a draw that writes an offset moves the picture behind
/// it by that much, and an offset that lands on something in front of the distortion leaves the
/// pixel as it was, while one that lands on something behind it, however near, still bends.
///
/// The scene is a wall split red on the left and green on the right, seen straight on. A test
/// renderer draws one distortion plane across the whole view, a unit in front of the wall,
/// writing a rightward offset of a quarter of the image and its own depth; or sprites distort
/// it, with their three shapes. Only horizontal offsets are used, so the answer does not depend
/// on which way a backend stores its rows.
class DistortionProbeTests
{
	private const uint32 cSize = 64;
	/// A quarter of the image to the right, in its texture coordinates.
	private const float cOffset = 0.25f;
	private const float cCameraZ = 5.0f;
	/// A pixel left of the middle, on the red half, whose offset lands on the green half.
	private const uint32 cProbeX = 24;

	/// Draws each of its items as one triangle over the whole view at a fixed depth, writing a
	/// fixed offset and that depth: the least a distortion draw can be, so the probe tests the
	/// layer and not a shape.
	private class OffsetRenderer : Renderer
	{
		private const String cShader = "probe_distortion_offset";
		private static uint16[1] sCategories = .(RenderCategories.Distortion);

		private IDevice mDevice;
		private ShaderSystem mShaders;
		private PipelineLayoutHandle mLayout = .Invalid;
		private RenderPipelineHandle mPipeline = .Invalid;
		private BufferHandle mIndices = .Invalid;

		public this(IDevice device, ShaderSystem shaders, float depth)
		{
			mDevice = device;
			mShaders = shaders;
			let vertex = scope String();
			vertex.AppendF("float4 main(uint vid : SV_VertexID) : SV_Position {{\n    float2 raw = float2((vid << 1) & 2, vid & 2);\n    return float4(raw * 2.0 - 1.0, {0}, 1.0);\n}}\n", depth);
			let fragment = scope String();
			fragment.AppendF("float4 main(float4 pos : SV_Position) : SV_Target {{\n    return float4({0}, 0.0, 0.0, pos.z);\n}}\n", cOffset);
			mShaders.RegisterSource(cShader, .Vertex, vertex, "main");
			mShaders.RegisterSource(cShader, .Fragment, fragment, "main");

			mLayout = mDevice.CreatePipelineLayout(PipelineLayoutDesc()).Value;
			var bufferDesc = BufferDesc();
			bufferDesc.Size = sizeof(uint16) * 3;
			bufferDesc.Usage = .Index | .CopyDst;
			bufferDesc.Memory = .CpuToGpu;
			bufferDesc.Label = "probe.distortion.indices";
			mIndices = mDevice.CreateBuffer(bufferDesc).Value;
			let mapped = (uint16*)mDevice.Map(mIndices);
			Test.Assert(mapped != null);
			mapped[0] = 0;
			mapped[1] = 1;
			mapped[2] = 2;
			mDevice.Unmap(mIndices);
		}

		public ~this()
		{
			if (mPipeline.IsValid)
				mDevice.DestroyRenderPipeline(ref mPipeline);
			if (mLayout.IsValid)
				mDevice.DestroyPipelineLayout(ref mLayout);
			if (mIndices.IsValid)
				mDevice.DestroyBuffer(ref mIndices);
		}

		public override Span<uint16> SupportedCategories => .(&sCategories[0], 1);

		public override void Resolve(RenderRecordContext context, Span<DrawItem> items,
			List<ResolvedDraw> outDraws)
		{
			if (!mPipeline.IsValid)
				mPipeline = MakePipeline(context.ColorFormat, context.DepthFormat);
			for (int i < items.Length)
			{
				var draw = ResolvedDraw();
				draw.Pso = mPipeline;
				draw.IndexBuffer = mIndices;
				draw.IndexFormat = .UInt16;
				draw.IndexCount = 3;
				outDraws.Add(draw);
			}
		}

		/// Into the offset image as every distortion draws, the offsets added and its depth kept
		/// in alpha, and depth tested without writing, so the scene in front hides it.
		private RenderPipelineHandle MakePipeline(TextureFormat colorFormat, TextureFormat depthFormat)
		{
			let vertex = mShaders.GetVariant(cShader, .Vertex, .None);
			let fragment = mShaders.GetVariant(cShader, .Fragment, .None);
			Test.Assert(vertex.IsValid && fragment.IsValid);

			var color = ColorTargetState();
			color.Format = colorFormat;
			color.Blend = BlendState.AdditiveMaxAlpha;
			var fragmentState = FragmentState();
			fragmentState.Shader = .(fragment, .Fragment);
			fragmentState.Targets = .(&color, 1);
			var depthStencil = DepthStencilState();
			depthStencil.Format = depthFormat;
			depthStencil.DepthTestEnabled = true;
			depthStencil.DepthWriteEnabled = false;
			depthStencil.DepthCompare = Depth.NearerOrEqual;

			var desc = RenderPipelineDesc();
			desc.Layout = mLayout;
			desc.Vertex.Shader = .(vertex, .Vertex);
			desc.Fragment = fragmentState;
			desc.DepthStencil = depthStencil;
			desc.Primitive.Topology = .TriangleList;
			desc.Primitive.CullMode = .None;
			desc.Label = "probe.distortion";
			return mDevice.CreateRenderPipeline(desc).Value;
		}
	}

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
		desc.Label = "probe.white";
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

	/// Sprites a unit in front of the wall, facing the camera.
	private enum SpriteDraw
	{
		case None;
		case OffsetMap;
		case Ring;
		case Swirl;
	}

	private struct Probe
	{
		/// The offset renderer's plane over the whole view.
		public bool Plane = false;
		/// A blue quad in front of the plane, over where the offset lands.
		public bool NearQuad = false;
		/// The green half half a unit nearer, still behind the plane.
		public bool GreenNearer = false;
		public SpriteDraw Sprite = .None;

		public this() {}
	}

	/// Renders the scene twice into a fresh sRGB target and answers the probe pixel's bytes;
	/// zeros when the box has no Vulkan device.
	private static uint8[4] Render(Probe probe)
	{
		uint8[4] pixel = .();
		let fixture = scope BackendProbeFixture(.Vulkan);
		if (!fixture.Ready)
			return pixel;
		let device = fixture.Device;
		let shaders = fixture.Shaders;

		let psoCache = scope PipelineStateCache(shaders, device);
		let materials = scope MaterialSystem();
		Test.Assert(materials.Initialize(device) case .Ok);
		let meshRenderer = scope MeshRenderer(device, shaders, psoCache, materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let view = Float4x4.LookAtRH(.(0, 0, cCameraZ), .(0, 0, 0), .(0, 1, 0));
		let projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		// The plane a unit in front of the wall, as the backend's depth sees it.
		let clip = Float4(0.0f, 0.0f, 1.0f, 1.0f) * (view * projection);
		let offsetRenderer = scope OffsetRenderer(device, shaders, clip.Z / clip.W);

		let spriteRenderer = scope SpriteRenderer(device, shaders, 2);
		Test.Assert(spriteRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		registry.Register(offsetRenderer);
		registry.Register(spriteRenderer);
		let tonemap = scope TonemapPass(device, shaders, 2);
		Test.Assert(tonemap.Initialize() case .Ok);
		let distortion = scope DistortionPass(device, shaders, 2);
		Test.Assert(distortion.Initialize() case .Ok);
		let frame = scope RenderFrame(device, registry, 2, null, tonemap);
		frame.SetDistortion(distortion);

		MakeTexture(device, .RGBA8UnormSrgb, 255, 255, var white, var whiteView);
		// An offset map pointing right: red full, green at the half that means nothing.
		MakeTexture(device, .RGBA8Unorm, 255, 128, var rightward, var rightwardView);
		defer
		{
			device.WaitIdle();
			device.DestroyTextureView(ref whiteView);
			device.DestroyTexture(ref white);
			device.DestroyTextureView(ref rightwardView);
			device.DestroyTexture(ref rightward);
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
		let blue = Unlit("probe.blue", .(0, 0, 1, 1));
		defer delete blue;
		let wallHalf = Primitives.Quad(3.0f, 6.0f);
		defer delete wallHalf;
		let small = Primitives.Quad(0.6f, 0.6f);
		defer delete small;

		let scene = scope ExtractedScene();
		void Add(StaticMesh mesh, Float3 position, Material material)
		{
			let data = scene.Add<MeshRenderData>();
			data.World = Float4x4.Translation(position);
			data.WorldCenter = position;
			data.WorldRadius = 4.0f;
			data.Mesh = mesh;
			data.Material = material;
			data.RendererId = meshRenderer.RendererId;
			data.Category = RenderCategories.Opaque;
		}
		Add(wallHalf, .(-1.5f, 0.0f, 0.0f), red);
		Add(wallHalf, .(1.5f, 0.0f, probe.GreenNearer ? 0.5f : 0.0f), green);
		// Two units in front of the wall, so nearer than the plane, over the point the probe's
		// offset lands on and not over the probe itself.
		if (probe.NearQuad)
			Add(small, .(0.5f, 0.0f, 2.0f), blue);
		if (probe.Plane)
		{
			let plane = scene.Add<RenderData>();
			plane.Category = RenderCategories.Distortion;
			plane.RendererId = offsetRenderer.RendererId;
			plane.WorldCenter = .(0.0f, 0.0f, 1.0f);
			plane.WorldRadius = 10.0f;
		}

		// The probe's point on the sprites' plane: at four units from the camera, the view's half
		// width is 4 tan 30 degrees, and the probe is 0.22 of it left of the middle.
		const float cProbeWorldX = -0.508f;
		void AddSprite(Float3 at, float size, DistortionShape shape, TextureViewHandle picture)
		{
			let sprite = scene.Add<SpriteRenderData>();
			sprite.WorldCenter = at;
			sprite.WorldRadius = size;
			sprite.Size = .(size, size);
			sprite.Category = RenderCategories.Distortion;
			sprite.RendererId = spriteRenderer.RendererId;
			sprite.Texture = picture;
			sprite.Distortion.Shape = shape;
			sprite.Distortion.Strength = 1.15f;
			sprite.Distortion.Radius = 0.5f;
			sprite.Distortion.Width = 0.25f;
		}
		// 1.15 units at four units from the camera is a quarter of this view.
		switch (probe.Sprite)
		{
		case .OffsetMap:
			AddSprite(.(0.0f, 0.0f, 1.0f), 10.0f, .Texture, rightwardView);
		case .Ring:
			// Four units across, so the probe, one unit from the centre, sits halfway out.
			AddSprite(.(cProbeWorldX - 1.0f, 0.0f, 1.0f), 4.0f, .Ring, .Invalid);
		case .Swirl:
			AddSprite(.(cProbeWorldX, 1.0f, 1.0f), 4.0f, .Swirl, .Invalid);
		case .None:
		}

		var camera = ViewCamera();
		camera.View = view;
		camera.Projection = projection;
		camera.Position = .(0, 0, cCameraZ);
		camera.FarZ = 100.0f;

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8UnormSrgb;
		textureDesc.Width = cSize;
		textureDesc.Height = cSize;
		textureDesc.Usage = .RenderTarget | .CopySrc;
		textureDesc.Label = "distortion.target";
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

	/// Whether this box can run the probes at all.
	private static bool HasVulkan()
	{
		let fixture = scope BackendProbeFixture(.Vulkan);
		return fixture.Ready;
	}

	[Test]
	public static void ADistortionMovesThePictureBehindItByItsOffset()
	{
		if (!HasVulkan())
			return;
		let still = Render(.());
		Test.Assert((still[0] > 100) && (still[1] < 50), scope $"undistorted {still[0]}, {still[1]}"); // red

		var probe = Probe();
		probe.Plane = true;
		let bent = Render(probe);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"distorted {bent[0]}, {bent[1]}"); // green
	}

	/// A blue quad in front of the plane covers the point the probe's offset lands on. Its colour
	/// must not be pulled into the pixel, which shows the wall further back.
	[Test]
	public static void AnOffsetLandingOnSomethingInFrontOfTheDistortionLeavesThePixelAsItWas()
	{
		if (!HasVulkan())
			return;
		var probe = Probe();
		probe.Plane = true;
		probe.NearQuad = true;
		let guarded = Render(probe);
		Test.Assert(guarded[2] < 50, scope $"guarded {guarded[0]}, {guarded[1]}, {guarded[2]}: no blue pulled in");
		Test.Assert((guarded[0] > 100) && (guarded[1] < 50), scope $"guarded {guarded[0]}, {guarded[1]}: the pixel's own red");
	}

	/// The green half stands half a unit nearer than the red, still behind the plane, as a floor
	/// sloping toward the camera stands nearer at the bottom of the view than a ring lying on it.
	/// The offset lands on something nearer than what the pixel shows, but behind what distorts.
	[Test]
	public static void AnOffsetLandingOnSomethingNearerButBehindTheDistortionStillBends()
	{
		if (!HasVulkan())
			return;
		var probe = Probe();
		probe.Plane = true;
		probe.GreenNearer = true;
		let bent = Render(probe);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"distorted {bent[0]}, {bent[1]}"); // green
	}

	/// A camera facing sprite whose offset map points right moves the picture by its strength in
	/// world units on the sprite, from the red half onto the green.
	[Test]
	public static void ASpriteReadingItsPictureAsAnOffsetMapMovesThePicture()
	{
		if (!HasVulkan())
			return;
		var probe = Probe();
		probe.Sprite = .OffsetMap;
		let bent = Render(probe);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"distorted {bent[0]}, {bent[1]}"); // green
	}

	/// A ring sprite whose centre is left of the probe, with the probe on its ring, pushes the
	/// probe's picture outward, to the right, onto the green half.
	[Test]
	public static void ARingPushesThePictureAwayFromItsCentre()
	{
		if (!HasVulkan())
			return;
		var probe = Probe();
		probe.Sprite = .Ring;
		let bent = Render(probe);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"pushed out {bent[0]}, {bent[1]}"); // green
	}

	/// A swirl whose centre is straight above the probe turns the probe's picture counter
	/// clockwise about it, which below the centre is to the right, onto the green half. Read with
	/// up and down swapped, it would turn left and stay red.
	[Test]
	public static void ASwirlTurnsThePictureAboutItsCentre()
	{
		if (!HasVulkan())
			return;
		var probe = Probe();
		probe.Sprite = .Swirl;
		let bent = Render(probe);
		Test.Assert((bent[1] > 100) && (bent[0] < 50), scope $"turned {bent[0]}, {bent[1]}"); // green
	}
}
