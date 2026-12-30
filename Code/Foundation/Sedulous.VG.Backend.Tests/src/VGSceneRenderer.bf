using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.TestSupport;
using Sedulous.Shaders;
using Sedulous.VG;
using Sedulous.VG.Renderer;

namespace Sedulous.VG.Backend.Tests;

/// Renders one recorded vector scene and reads the pixels back.
///
/// Single sampled with a STENCIL attachment, which is what the stencil then cover fills need;
/// above one sample it renders into a multisampled target that resolves into the readback
/// texture, the same arrangement the canvas and window hosts use. An Encoded scene draws into the
/// sRGB target through its UNORM view, as a host does for an Encoded canvas; the readback is the
/// target's bytes either way.
static class VGSceneRenderer
{
	public const uint32 Size = 128;
	private const TextureFormat cTargetFormat = .RGBA8UnormSrgb;
	private const TextureFormat cDepthStencilFormat = .Depth24PlusStencil8;

	public static Color ByteColor(uint8 r, uint8 g, uint8 b) => ToColor(Color32(r, g, b, 255));

	public static CapturedImage RenderScene(VGProbeFixture fixture, delegate void(VGContext) record,
		uint32 sampleCount = 1, VGBlendSpace blendSpace = .Linear)
	{
		let device = fixture.Device;
		let encoded = blendSpace == .Encoded;
		let drawFormat = encoded ? TextureFormat.RGBA8Unorm : cTargetFormat;
		let shaders = fixture.Host;

		let vertex = shaders.GetVariant("vg", .Vertex, .None);
		let fragment = shaders.GetVariant("vg", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return null;

		let distanceField = shaders.GetVariant("vg_df", .Fragment, .None);
		let gradRadial = shaders.GetVariant("vg_grad_radial", .Fragment, .None);
		let gradConic = shaders.GetVariant("vg_grad_conic", .Fragment, .None);
		let boxVertex = shaders.GetVariant("vg_box", .Vertex, .None);
		let boxFragment = shaders.GetVariant("vg_box", .Fragment, .None);
		let layerFragment = shaders.GetVariant("vg_layer", .Fragment, .None);
		let blurVertex = shaders.GetVariant("vg_blur", .Vertex, .None);
		let blurFragment = shaders.GetVariant("vg_blur", .Fragment, .None);
		let colorFragment = shaders.GetVariant("vg_color", .Fragment, .None);
		let shadowFragment = shaders.GetVariant("vg_shadow", .Fragment, .None);
		// Else boxes would quietly tessellate, layers be opacity pushes, blurred layers stay sharp
		// and colour filters do nothing, and their probes prove nothing.
		if ((!boxVertex.IsValid) || (!boxFragment.IsValid) || (!layerFragment.IsValid) || (!blurVertex.IsValid)
			|| (!blurFragment.IsValid) || (!colorFragment.IsValid) || (!shadowFragment.IsValid))
			return null;

		var targetConfig = VGTargetConfig();
		targetConfig.SampleCount = sampleCount;
		targetConfig.DepthStencilFormat = cDepthStencilFormat;
		targetConfig.BlendSpace = blendSpace;

		let renderer = scope VGRenderer();
		if (renderer.Initialize(device, vertex, fragment, drawFormat, 2, distanceField,
			gradRadial, gradConic, targetConfig, shadowFragment, boxVertex, boxFragment, layerFragment, blurVertex,
			blurFragment, colorFragment) case .Err)
			return null;

		defer renderer.Dispose();

		var colorDesc = TextureDesc.RenderTarget(cTargetFormat, Size, Size);
		colorDesc.Usage |= .CopySrc;
		colorDesc.AlternateViewFormat = encoded ? TextureFormat.RGBA8Unorm : .Undefined;
		if (!(device.CreateTexture(colorDesc) case .Ok(var target)))
			return null;
		defer device.DestroyTexture(ref target);

		var targetViewDesc = TextureViewDesc();
		targetViewDesc.Format = drawFormat;
		if (!(device.CreateTextureView(target, targetViewDesc) case .Ok(var targetView)))
			return null;
		defer device.DestroyTextureView(ref targetView);

		TextureHandle msaa = .Invalid;
		TextureViewHandle msaaView = .Invalid;
		defer
		{
			if (msaaView.IsValid)
				device.DestroyTextureView(ref msaaView);
			if (msaa.IsValid)
				device.DestroyTexture(ref msaa);
		}

		if (sampleCount > 1)
		{
			var msaaDesc = TextureDesc.RenderTarget(drawFormat, Size, Size, sampleCount);
			msaaDesc.Usage = .RenderTarget;
			if (!(device.CreateTexture(msaaDesc) case .Ok(let created)))
				return null;
			msaa = created;

			if (!(device.CreateTextureView(msaa, .()) case .Ok(let createdView)))
				return null;
			msaaView = createdView;
		}

		var depthDesc = TextureDesc();
		depthDesc.Dimension = .Texture2D;
		depthDesc.Format = cDepthStencilFormat;
		depthDesc.Width = Size;
		depthDesc.Height = Size;
		depthDesc.Depth = 1;
		depthDesc.Usage = .DepthStencil;
		depthDesc.SampleCount = sampleCount;
		if (!(device.CreateTexture(depthDesc) case .Ok(var depthStencil)))
			return null;
		defer device.DestroyTexture(ref depthStencil);

		if (!(device.CreateTextureView(depthStencil, .()) case .Ok(var depthStencilView)))
			return null;
		defer device.DestroyTextureView(ref depthStencilView);

		if (!(device.CreateCommandPool(.Graphics) case .Ok(var pool)))
			return null;
		defer device.DestroyCommandPool(ref pool);

		if (!(device.CreateFence(0) case .Ok(var fence)))
			return null;
		defer device.DestroyFence(ref fence);

		let queue = device.GetQueue(.Graphics);
		if (queue == null)
			return null;

		let context = scope VGContext();
		context.SetStencilFills(true);
		context.SetPerPixelGradients((gradRadial.IsValid) && (gradConic.IsValid));
		context.SetAnalyticBoxes(true);
		context.SetLayers(true);
		record(context);

		renderer.BeginFrame(0);
		let slice = renderer.Prepare(context.GetBatch(), 0, Size, Size);

		if (!(pool.CreateEncoder() case .Ok(var encoder)))
			return null;
		defer pool.DestroyEncoder(ref encoder);

		// The layers in their own passes, before the target's.
		renderer.RenderLayers(encoder, 0, slice);

		encoder.TransitionTexture(target, .Undefined, .RenderTarget);
		if (msaa.IsValid)
			encoder.TransitionTexture(msaa, .Undefined, .RenderTarget);
		encoder.TransitionTexture(depthStencil, .Undefined, .DepthStencilWrite);

		var color = ColorAttachment();
		color.View = (msaaView.IsValid) ? msaaView : targetView;
		color.ResolveTarget = (msaaView.IsValid) ? targetView : TextureViewHandle.Invalid;
		color.LoadOp = .Clear;
		// The multisampled samples are not wanted after the resolve.
		color.StoreOp = (msaaView.IsValid) ? .DontCare : .Store;
		color.ClearValue = ClearColor.Black;

		var depth = DepthStencilAttachment();
		depth.View = depthStencilView;
		depth.DepthLoadOp = .Clear;
		depth.DepthStoreOp = .DontCare;
		depth.StencilLoadOp = .Clear;
		depth.StencilStoreOp = .DontCare;
		depth.StencilClearValue = 0;

		var passDesc = RenderPassDesc();
		passDesc.ColorAttachments.Add(color);
		passDesc.DepthStencilAttachment = depth;
		passDesc.Label = "vg.probe";

		let pass = encoder.BeginRenderPass(passDesc);
		if (pass == null)
			return null;

		renderer.Render(pass, Size, Size, 0, slice);
		pass.End();

		encoder.TransitionTexture(target, .RenderTarget, .CopySrc);

		let commandBuffer = encoder.Finish();
		if (commandBuffer == null)
			return null;

		var buffers = ICommandBuffer[1](commandBuffer);
		queue.Submit(.(&buffers[0], 1), fence, 1);
		fence.Wait(1);

		// The target is left in the copy source state; the shared substrate owns the rest.
		let image = RhiTestSupport.Readback(device, target, Size, Size);
		device.WaitIdle();
		return image;
	}
}
