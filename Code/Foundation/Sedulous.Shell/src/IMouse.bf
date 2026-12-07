using System;

namespace Sedulous.Shell;

interface IMouse
{
	/// Window space position.
	float X { get; }
	float Y { get; }

	/// Desktop global position, in logical screen coordinates.
	///
	/// Multi window dragging uses this: a window that follows the cursor keeps changing
	/// what its own local coordinates mean mid drag, while global ones stay comparable.
	float GlobalX { get; }
	float GlobalY { get; }

	float DeltaX { get; }
	float DeltaY { get; }
	float ScrollX { get; }
	float ScrollY { get; }

	bool IsButtonDown(MouseButton button);
	bool IsButtonPressed(MouseButton button);
	bool IsButtonReleased(MouseButton button);
	/// This frame's moves and button changes in order, each where it happened, in the coordinates
	/// X and Y report. The polled position and edges lose both the order and the place: a click
	/// lands where the pointer ended the frame, two clicks in one frame read as one, a release then
	/// a press as a press then a release. A reader that delivers clicks reads these instead. The
	/// span lasts until the next read or the next frame.
	Span<MouseStep> Steps { get; }

	bool RelativeMode { get; }
	void SetRelativeMode(bool enabled);
	bool CursorVisible { get; }
	void SetCursorVisible(bool visible);
	void SetCursor(CursorType cursor);

	/// Keeps events flowing while the cursor is outside the window.
	///
	/// Required for a drag or resize that leaves the window: without it the OS stops
	/// delivering events at the window edge, so the operation stalls there and the release
	/// outside is never seen, which leaves the drag stuck on.
	void SetGlobalCapture(bool enabled);
}
