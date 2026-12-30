using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// A scene overlay's prepare step runs for each view, before that view's overlay pass:
/// offscreen layers (the GUI's filters) are recorded there, since passes do not nest.
class SceneOverlayPrepareTests
{
	/// Notes each view its prepare step had, and whether every view its pass drew had been
	/// prepared first.
	private class RecordingSceneOverlay : ISceneOverlay
	{
		public List<uint32> Prepared = new .() ~ delete _;
		public int Renders = 0;
		public bool EveryRenderPrepared = true;

		public void PrepareOverlay(ICommandEncoder encoder, SceneOverlayView view)
		{
			Prepared.Add(view.ViewportWidth);
		}

		public void Render(IRenderPassEncoder encoder, SceneOverlayView view)
		{
			++Renders;
			EveryRenderPrepared = EveryRenderPrepared && Prepared.Contains(view.ViewportWidth);
		}
	}

	[Test]
	public static void EachViewsSceneOverlaysArePreparedBeforeItsOverlayPass()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;
		let registry = scope RendererRegistry();
		let frame = scope RenderFrame(fixture.Device, registry, 2);
		let overlay = scope RecordingSceneOverlay();
		let overlays = scope List<ISceneOverlay>();
		overlays.Add(overlay);
		frame.SetSceneOverlays(overlays);

		let scene = scope ExtractedScene();
		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(), .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(), .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
		frame.End();

		Test.Assert(overlay.Renders == 2);
		Test.Assert(overlay.Prepared.Count == 2);
		Test.Assert(overlay.EveryRenderPrepared);
	}
}
