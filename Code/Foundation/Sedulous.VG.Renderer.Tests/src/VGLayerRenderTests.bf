using System;
using Sedulous.Core;
using Sedulous.Image;
using Sedulous.RHI;
using Sedulous.VG;
using Sedulous.VG.Renderer;

namespace Sedulous.VG.Renderer.Tests;

/// Offscreen layers through the renderer: each drawn into a target of its own by RenderLayers,
/// then composited into what holds it.
class VGLayerRenderTests
{
	/// The batch: a fill on the target, a half layer holding a fill and a nested Screen layer,
	/// and a layer wholly off the canvas.
	private static void Record(VGContext context)
	{
		context.SetLayers(true);
		context.FillRect(.(0, 0, 8, 8), .White); // into the target
		context.PushLayer(0.5f);
		context.FillRect(.(10, 10, 20, 20), .Red);
		context.PushLayer(0.5f, .Screen); // nested, with a blend of its own
		context.FillRect(.(20, 20, 20, 20), .Blue);
		context.PopLayer();
		context.PopLayer();
		context.PushLayer(0.5f); // wholly off the canvas: never drawn, its composite skipped
		context.FillRect(.(200, 200, 10, 10), .Red);
		context.PopLayer();
	}

	/// Three frames over two slots, so the slots' targets are reused; returns the last frame's
	/// layer stats and the target's.
	private static void Run(RendererFixture fixture, ShaderModuleHandle layerShader, VGBatch batch,
		out VGRenderStats layers, out VGRenderStats onTarget)
	{
		layers = .();
		onTarget = .();
		var config = VGTargetConfig();
		// Layer targets resolve their own multisampled draws, and carry a stencil.
		config.SampleCount = 4;
		config.DepthStencilFormat = VGRenderer.PickStencilCapableFormat(fixture.Device, 4);
		let renderer = scope VGRenderer();
		Test.Assert(renderer.Initialize(fixture.Device, fixture.VertexShader, fixture.FragmentShader,
			.BGRA8UnormSrgb, 2, .Invalid, .Invalid, .Invalid, config, .Invalid, .Invalid, .Invalid, layerShader) case .Ok);
		defer renderer.Dispose();

		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer fixture.Device.DestroyCommandPool(ref pool);
		for (int32 frame < 3)
		{
			let slot = frame % 2;
			renderer.BeginFrame(slot);
			let slice = renderer.Prepare(batch, slot, 64, 64);
			Test.Assert(slice.IsValid);
			Test.Assert(slice.LayerCount == 3);

			Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
			renderer.RenderLayers(encoder, slot, slice);
			let pass = encoder.BeginRenderPass(.());
			renderer.Render(pass, 64, 64, slot, slice);
			pass.End();
			pool.DestroyEncoder(ref encoder);
			layers = renderer.LastLayerStats;
			onTarget = renderer.LastRenderStats;
		}
	}

	/// With the composite shader the two layers on the canvas are drawn (each its own fill, the
	/// outer one also the inner one's composite), and the target gets the white fill and the
	/// outer composite, the off canvas layer's composite skipped. Without it no layer is drawn
	/// and every composite is skipped, never drawn by the default shader, which would multiply
	/// the premultiplied colour again.
	[Test]
	public static void LayersDrawIntoTargetsOfTheirOwnThenCompositeIntoWhatHoldsThem()
	{
		let fixture = scope RendererFixture(false, true);
		let context = scope VGContext();
		Record(context);
		let batch = context.GetBatch();
		Test.Assert(batch.Layers.Count == 3);

		VGRenderStats layers;
		VGRenderStats onTarget;
		Run(fixture, fixture.LayerFragmentShader, batch, out layers, out onTarget);
		Test.Assert(layers.Layers == 2);
		Test.Assert(layers.Drawn == 3);
		Test.Assert(layers.Skipped == 0);
		Test.Assert(onTarget.Drawn == 2);
		Test.Assert(onTarget.Skipped == 1);

		Run(fixture, .Invalid, batch, out layers, out onTarget);
		Test.Assert(layers.Layers == 0);
		Test.Assert(onTarget.Drawn == 1);
		Test.Assert(onTarget.Skipped == 2);
	}

	/// The render passes one RenderLayers records for a single layer blurred by `blur` (a sigma),
	/// filtered by `color` and shadowed by `shadow`.
	private static uint64 LayerPasses(RendererFixture fixture, ShaderModuleHandle blurVertex, ShaderModuleHandle blurFragment,
		float blur = 3.0f, VGColorMatrix? color = null, ShaderModuleHandle colorFragment = .Invalid,
		VGDropShadow shadow = default)
	{
		let context = scope VGContext();
		context.SetLayers(true);
		context.PushLayer(1.0f, .Normal, blur, color, shadow);
		context.FillRect(.(20, 20, 16, 16), .White);
		context.PopLayer();
		let batch = context.GetBatch();

		var config = VGTargetConfig();
		// The content resolves; the blur passes run single sampled.
		config.SampleCount = 4;
		config.DepthStencilFormat = VGRenderer.PickStencilCapableFormat(fixture.Device, 4);
		let renderer = scope VGRenderer();
		Test.Assert(renderer.Initialize(fixture.Device, fixture.VertexShader, fixture.FragmentShader,
			.BGRA8UnormSrgb, 1, .Invalid, .Invalid, .Invalid, config, .Invalid, .Invalid, .Invalid, fixture.LayerFragmentShader,
			blurVertex, blurFragment, colorFragment) case .Ok);
		defer renderer.Dispose();
		renderer.BeginFrame(0);
		let slice = renderer.Prepare(batch, 0, 64, 64);
		Test.Assert(slice.IsValid);

		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer fixture.Device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		let before = fixture.Device.Counters().RenderPasses;
		renderer.RenderLayers(encoder, 0, slice);
		Test.Assert(renderer.LastLayerStats.Layers == 1);
		return fixture.Device.Counters().RenderPasses - before;
	}

	/// A blurred layer runs two blur passes, across then down, after its content and before its
	/// composite; without the blur shaders, none, and the layer composites sharp.
	[Test]
	public static void ABlurredLayerRunsTwoBlurPassesOrNoneWithoutTheShader()
	{
		let fixture = scope RendererFixture(false, true);
		Test.Assert(LayerPasses(fixture, fixture.BlurVertexShader, fixture.BlurFragmentShader) == 3,
			"the content, across, down");
		Test.Assert(LayerPasses(fixture, .Invalid, .Invalid) == 1, "the content alone");
	}

	/// A colour filtered layer runs one colour pass, after its blur; the identity runs none, and
	/// without the colour shader the layer draws unfiltered.
	[Test]
	public static void AColourFilteredLayerRunsOneColourPassAfterItsBlurOrNoneWithoutTheShader()
	{
		let fixture = scope RendererFixture(false, true);
		let blurVertex = fixture.BlurVertexShader;
		let blurFragment = fixture.BlurFragmentShader;
		let colorFragment = fixture.ColorFragmentShader;
		let grey = VGColorMatrix.Grayscale(1.0f);
		Test.Assert(LayerPasses(fixture, blurVertex, blurFragment, 0.0f, grey, colorFragment) == 2, "the content, the colour");
		Test.Assert(LayerPasses(fixture, blurVertex, blurFragment, 3.0f, grey, colorFragment) == 4,
			"the content, across, down, the colour");
		Test.Assert(LayerPasses(fixture, blurVertex, blurFragment, 0.0f, .(), colorFragment) == 1, "the identity costs nothing");
		Test.Assert(LayerPasses(fixture, blurVertex, blurFragment, 0.0f, grey, .Invalid) == 1, "no shader: drawn unfiltered");
	}

	/// A drop shadow is tinted in a colour pass, then blurred when it blurs, after the layer's own
	/// filter.
	[Test]
	public static void ADropShadowIsTintedInAColourPassAndBlurredWhenItBlurs()
	{
		let fixture = scope RendererFixture(false, true);
		let blurVertex = fixture.BlurVertexShader;
		let blurFragment = fixture.BlurFragmentShader;
		let colorFragment = fixture.ColorFragmentShader;
		var sharp = VGDropShadow(.(3.0f, 3.0f), 0.0f, .Black);
		var soft = sharp;
		soft.Blur = 2.0f;
		Test.Assert(LayerPasses(fixture, blurVertex, blurFragment, 0.0f, .(), colorFragment, sharp) == 2, "the content, the tint");
		Test.Assert(LayerPasses(fixture, blurVertex, blurFragment, 0.0f, .(), colorFragment, soft) == 4,
			"the content, the tint, across, down");
		Test.Assert(LayerPasses(fixture, blurVertex, blurFragment, 0.0f, VGColorMatrix.Grayscale(1.0f), colorFragment, soft) == 5,
			"the filter before the shadow");
	}

	/// What one frame draws on the target for a fill and a premultiplied image, with or without
	/// the composite shader.
	private static VGRenderStats DrawPremultiplied(RendererFixture fixture, ShaderModuleHandle layerShader, VGBatch batch)
	{
		let renderer = scope VGRenderer();
		Test.Assert(renderer.Initialize(fixture.Device, fixture.VertexShader, fixture.FragmentShader,
			.BGRA8UnormSrgb, 2, .Invalid, .Invalid, .Invalid, .(), .Invalid, .Invalid, .Invalid, layerShader) case .Ok);
		defer renderer.Dispose();
		renderer.BeginFrame(0);
		let slice = renderer.Prepare(batch, 0, 64, 64);
		Test.Assert(slice.IsValid);
		Test.Assert(slice.LayerCount == 0);

		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer fixture.Device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		renderer.RenderLayers(encoder, 0, slice);
		let pass = encoder.BeginRenderPass(.());
		renderer.Render(pass, 64, 64, 0, slice);
		pass.End();
		return renderer.LastRenderStats;
	}

	/// A premultiplied image draws through the composite shader with its own texture, no layer
	/// target asked for; without the shader it is skipped, never premultiplied again by the
	/// default one.
	[Test]
	public static void APremultipliedImageDrawsThroughTheCompositeShaderWithItsOwnTextureOrNotAtAll()
	{
		let fixture = scope RendererFixture(false, true);
		uint8[16] pixels = default;
		let picture = scope OwnedImageData(2, 2, .RGBA8, .(&pixels[0], 16), .Linear);
		let context = scope VGContext();
		context.FillRect(.(0, 0, 8, 8), .White);
		context.DrawImagePremultiplied(picture, .(10, 10, 20, 20), .(0, 0, 2, 2));
		let batch = context.GetBatch();

		let with = DrawPremultiplied(fixture, fixture.LayerFragmentShader, batch);
		Test.Assert(with.Drawn == 2, "the fill and the picture");
		Test.Assert(with.Skipped == 0);
		let without = DrawPremultiplied(fixture, .Invalid, batch);
		Test.Assert(without.Drawn == 1);
		Test.Assert(without.Skipped == 1);
	}
}
