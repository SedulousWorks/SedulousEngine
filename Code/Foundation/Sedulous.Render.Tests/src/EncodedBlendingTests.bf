using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// A camera that blends encoded has its post tone map pass and its scene overlays drawn through
/// the target's UNORM twin, the renderers told to write encoded colour.
class EncodedBlendingTests
{
	/// Notes what the post tone map pass told it about the target it draws into, drawing nothing.
	private class PostTonemapRecorder : Renderer
	{
		private static uint16[1] sCategories = .(RenderCategories.WorldUI);

		public bool Saw = false;
		public TextureFormat ColorFormat = .Undefined;
		public bool EncodedTarget = false;

		public override Span<uint16> SupportedCategories => .(&sCategories[0], 1);

		public override void Resolve(RenderRecordContext context, Span<DrawItem> items,
			List<ResolvedDraw> outDraws)
		{
			Saw = true;
			ColorFormat = context.ColorFormat;
			EncodedTarget = context.EncodedTarget;
		}
	}

	/// Notes the last view its overlay pass drew.
	private class OverlayRecorder : ISceneOverlay
	{
		public int Renders = 0;
		public SceneOverlayView LastView;

		public void Render(IRenderPassEncoder encoder, SceneOverlayView view)
		{
			++Renders;
			LastView = view;
		}
	}

	/// Without a twin, or without the request, both blend linear; a plain UNORM target stores
	/// encoded values already, so its post tone map draws write encoded colour through its own
	/// view.
	[Test]
	public static void ACameraThatBlendsEncodedDrawsAfterTheToneMapThroughTheTwinView()
	{
		// target, the camera's request, a twin given, the post tone map pass's format, its
		// encoded output, the overlays drawn encoded
		Check(.BGRA8UnormSrgb, true, true, .BGRA8Unorm, true, true);
		Check(.BGRA8UnormSrgb, true, false, .BGRA8UnormSrgb, false, false);
		Check(.BGRA8UnormSrgb, false, true, .BGRA8UnormSrgb, false, false);
		Check(.BGRA8Unorm, true, true, .BGRA8Unorm, true, false);
	}

	private static void Check(TextureFormat target, bool encodedBlending, bool giveTwin,
		TextureFormat expectedFormat, bool expectedEncodedOutput, bool expectedEncodedOverlay)
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;
		let device = fixture.Device;
		var desc = TextureDesc.RenderTarget(target, 64, 64);
		desc.AlternateViewFormat = TextureFormats.SrgbTwin(target);
		desc.Label = "EncodedBlendingTests.Target";
		var texture = device.CreateTexture(desc).Value;
		defer device.DestroyTexture(ref texture);
		var view = device.CreateTextureView(texture, .() { Format = target, Label = "EncodedBlendingTests.Own" }).Value;
		defer device.DestroyTextureView(ref view);
		var twin = device.CreateTextureView(texture,
			.() { Format = TextureFormats.SrgbTwin(target), Label = "EncodedBlendingTests.Twin" }).Value;
		defer device.DestroyTextureView(ref twin);

		let recorder = scope PostTonemapRecorder();
		let overlay = scope OverlayRecorder();
		{
			let registry = scope RendererRegistry();
			registry.Register(recorder);
			let frame = scope RenderFrame(device, registry, 2);
			let overlays = scope List<ISceneOverlay>();
			overlays.Add(overlay);
			frame.SetSceneOverlays(overlays);

			let scene = scope ExtractedScene();
			let panel = scene.Add<RenderData>();
			panel.Category = RenderCategories.WorldUI;
			panel.RendererId = recorder.RendererId;
			panel.WorldRadius = 1.0f;

			var settings = ViewSettings();
			settings.Post.TaaEnabled = false;
			settings.EncodedBlending = encodedBlending;
			settings.TargetAlternateView = giveTwin ? twin : .Invalid;

			frame.Begin(fixture.Encoder, 0);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(), settings, view, target, 64, 64);
			frame.End();
		}

		let label = scope $"target {target}, encoded {encodedBlending}, twin {giveTwin}";
		Test.Assert(recorder.Saw, label);
		Test.Assert(recorder.ColorFormat == expectedFormat, label);
		Test.Assert(recorder.EncodedTarget == expectedEncodedOutput, label);
		Test.Assert(overlay.Renders == 1, label);
		Test.Assert(overlay.LastView.EncodedTarget == expectedEncodedOverlay, label);
		Test.Assert(overlay.LastView.TargetFormat
			== (expectedEncodedOverlay ? TextureFormats.SrgbTwin(target) : target), label);
	}
}
