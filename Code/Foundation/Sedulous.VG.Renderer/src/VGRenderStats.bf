namespace Sedulous.VG.Renderer;

/// What one Render DID with the commands it was handed: how many dispatched, and how many
/// were SKIPPED because the pipeline the command needed was never built.
///
/// A skip is not a failure but a deliberate refusal: a stale batch's winding fans, or a box
/// shadow's quadrant quads, would both draw as flat colour under a substitute pipeline, so
/// not drawing them is the correct outcome. Counting them is what makes that decision
/// testable without looking at pixels.
struct VGRenderStats
{
	public int32 Drawn = 0;
	public int32 Skipped = 0;
	/// Under a clip that leaves nothing of the target: not drawn.
	public int32 ClippedOut = 0;
	/// Offscreen layers drawn (RenderLayers).
	public int32 Layers = 0;
	/// Scissors set: one only where the clip is not the one already set.
	public int32 Scissors = 0;

	public this() {}
}
