using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.Render;

/// The window space overlay coordinator.
///
/// The pair of this and the scene renderer is the engine's two tier model: scene attached UI
/// renders per view inside the compose, and window chrome renders once per target after the
/// scene has been composed onto it.
interface IScreenRenderer
{
	/// Idempotent and NON OWNING: unregister before destroying.
	void RegisterOverlay(IScreenOverlay overlay);
	void UnregisterOverlay(IScreenOverlay overlay);

	/// Opens ONE load op pass against the target, which must be in the render target state
	/// and is left there, and calls every registered overlay in order with the active
	/// encoder. Does nothing when nothing is registered or the target is null.
	///
	/// `encodedTarget`, when given, is a UNORM view of the same sRGB texture: the pass draws
	/// through it and the overlays blend encoded values (ScreenOverlayView.EncodedTarget).
	/// `safeArea` is the window's safe area (ScreenOverlayView.SafeArea), empty for all of it.
	/// `preRotation` is how the target's content is turned from the window's picture
	/// (ScreenOverlayView.PreRotation); `width` and `height` stay the target's.
	void RenderOverlays(ICommandEncoder encoder, TextureViewHandle target, TextureFormat targetFormat,
		uint32 width, uint32 height, uint32 frameIndex, TextureViewHandle encodedTarget = .Invalid, Rectangle safeArea = .(),
		ContentRotation preRotation = .None);
}
