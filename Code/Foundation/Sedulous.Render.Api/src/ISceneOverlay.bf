using Sedulous.RHI;

namespace Sedulous.Render;

/// A per view overlay source, meaning scene attached UI.
///
/// The pass and the colour target are ALREADY BOUND: an implementer records draws and
/// configures its own pipeline state, and never opens a pass of its own. Every overlay of a
/// view shares one load op pass over the final image, with a step before it opens.
interface ISceneOverlay : IOverlay
{
	/// Work recorded on the frame's encoder before the view's overlay pass begins, since passes
	/// do not nest: offscreen layers Render then composites, say. `view` is the one Render
	/// receives next. Most sources need none.
	void PrepareOverlay(ICommandEncoder encoder, SceneOverlayView view) {}

	void Render(IRenderPassEncoder encoder, SceneOverlayView view);
}
