using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.VG;
using Sedulous.VG.Renderer;

namespace Sedulous.VG.Renderer.Tests;

/// What the renderer does not do again: upload a batch its frame slot already holds, set a scissor
/// already set, or rebind a bind group over a pipeline switch.
class VGUploadSkipTests
{
	private static void DrawWindow(VGContext window)
	{
		window.FillRect(.(10, 10, 100, 50), .Red);
		window.FillCircle(.(50, 50), 20, .Blue);
	}

	/// A window whose GUI did not change draws its last batch again: the slot's buffers hold it from
	/// the last frame that used the slot, so nothing is written. What changes the bytes (a Clear and
	/// a redraw, another extent) uploads, and a slice that differs forgets the ones after it, whose
	/// bytes it may write over.
	[Test]
	public static void ABatchTheSlotAlreadyHoldsIsNotUploadedAgain()
	{
		let fixture = scope RendererFixture();
		let renderer = fixture.Renderer;
		let window = scope VGContext();
		DrawWindow(window);
		let popup = scope VGContext();
		popup.FillRect(.(0, 0, 10, 10), .Green);

		renderer.BeginFrame(0);
		let first = renderer.Prepare(window.GetBatch(), 0, 800, 600);
		Test.Assert(first.IsValid);
		Test.Assert(renderer.GeometryUploadCount == 1);
		renderer.BeginFrame(1); // the other slot holds nothing yet
		renderer.Prepare(window.GetBatch(), 1, 800, 600);
		Test.Assert(renderer.GeometryUploadCount == 2);

		// The same batch in slot 0 again: already there, and the slice is the same.
		renderer.BeginFrame(0);
		let again = renderer.Prepare(window.GetBatch(), 0, 800, 600);
		Test.Assert(renderer.GeometryUploadCount == 2);
		Test.Assert(again.IsValid);
		Test.Assert(again.VertexByteOffset == first.VertexByteOffset);
		Test.Assert(again.IndexByteOffset == first.IndexByteOffset);
		Test.Assert(again.DrawCommandCount == first.DrawCommandCount);

		// Another extent decides its layers' bounds: uploaded.
		renderer.BeginFrame(0);
		renderer.Prepare(window.GetBatch(), 0, 640, 480);
		Test.Assert(renderer.GeometryUploadCount == 3);

		// Two slices in slot 1, both kept; then the first redrawn, which forgets the second.
		renderer.BeginFrame(1);
		renderer.Prepare(window.GetBatch(), 1, 800, 600);
		renderer.Prepare(popup.GetBatch(), 1, 800, 600);
		Test.Assert(renderer.GeometryUploadCount == 4, "the window held, the popup written");
		renderer.BeginFrame(1);
		renderer.Prepare(window.GetBatch(), 1, 800, 600);
		renderer.Prepare(popup.GetBatch(), 1, 800, 600);
		Test.Assert(renderer.GeometryUploadCount == 4, "both held");
		window.Clear();
		DrawWindow(window);
		renderer.BeginFrame(1);
		renderer.Prepare(window.GetBatch(), 1, 800, 600);
		renderer.Prepare(popup.GetBatch(), 1, 800, 600);
		Test.Assert(renderer.GeometryUploadCount == 6, "a new revision, and the popup after it");
	}

	[Test]
	public static void TheScissorIsSetOnlyWhereTheClipChangesAndBindsSurviveAPipelineSwitch()
	{
		let fixture = scope RendererFixture(false, true);
		let renderer = fixture.Renderer;

		// Three unclipped shapes, then two inside one clip rect, then one unclipped again: three
		// scissors (the viewport, the clip, the viewport). Shapes of one state merge into one command,
		// so the box scene below is where draws in a row share their scissor.
		let context = scope VGContext();
		context.FillRect(.(0, 0, 8, 8), .Red);
		context.FillCircle(.(20, 20), 4, .Blue);
		context.FillRect(.(30, 0, 8, 8), .Green);
		context.PushClipRect(.(0, 32, 32, 32));
		context.FillRect(.(0, 32, 8, 8), .Red);
		context.FillCircle(.(20, 50), 4, .Blue);
		context.PopClip();
		context.FillRect(.(40, 40, 8, 8), .Green);

		renderer.BeginFrame(0);
		let slice = renderer.Prepare(context.GetBatch(), 0, 64, 64);
		Test.Assert(slice.IsValid);
		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer fixture.Device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(let encoder));
		let pass = encoder.BeginRenderPass(.());
		renderer.Render(pass, 64, 64, 0, slice);
		Test.Assert(renderer.LastRenderStats.Drawn >= 3);
		Test.Assert(renderer.LastRenderStats.Scissors == 3, scope $"{renderer.LastRenderStats.Scissors} scissors");

		// A box between two fills switches pipeline twice; the one texture stays bound throughout.
		let boxes = scope VGContext();
		boxes.SetAnalyticBoxes(true);
		boxes.FillRect(.(0, 0, 8, 8), .Red);
		boxes.DrawBox(.(10, 10, 20, 20), .(4.0f), .Blue);
		boxes.FillRect(.(40, 40, 8, 8), .Green);
		renderer.BeginFrame(0);
		let mixed = renderer.Prepare(boxes.GetBatch(), 0, 64, 64);
		Test.Assert(mixed.IsValid);
		let pipelinesBefore = fixture.Device.Counters().PipelineBinds;
		let bindsBefore = fixture.Device.Counters().BindGroupBinds;
		renderer.Render(pass, 64, 64, 0, mixed);
		Test.Assert(renderer.LastRenderStats.Drawn == 3);
		Test.Assert(renderer.LastRenderStats.Scissors == 1, "three draws, none clipped: one scissor");
		Test.Assert(fixture.Device.Counters().PipelineBinds - pipelinesBefore >= 3);
		Test.Assert(fixture.Device.Counters().BindGroupBinds - bindsBefore == 1);
		pass.End();
	}
}
