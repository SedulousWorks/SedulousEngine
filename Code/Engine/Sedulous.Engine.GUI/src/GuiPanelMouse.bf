using System;
using Sedulous.Core;
using Sedulous.Shell;

namespace Sedulous.Engine.GUI;

/// The mouse as a world panel (or a fitted screen tier) sees it: at the point the pointer falls
/// in its pixels, with the frame's steps in its pixels too; its buttons, wheel and the rest the
/// real one's, which it BORROWS, as it borrows the steps.
class GuiPanelMouse : IMouse
{
	private IMouse mMouse;
	private Float2 mAt;
	private Span<MouseStep> mSteps;

	public this(IMouse mouse, Float2 at, Span<MouseStep> steps)
	{
		mMouse = mouse;
		mAt = at;
		mSteps = steps;
	}

	public float X => mAt.X;
	public float Y => mAt.Y;
	public float GlobalX => mMouse.GlobalX;
	public float GlobalY => mMouse.GlobalY;
	public float DeltaX => mMouse.DeltaX;
	public float DeltaY => mMouse.DeltaY;
	public float ScrollX => mMouse.ScrollX;
	public float ScrollY => mMouse.ScrollY;

	public bool IsButtonDown(MouseButton button) => mMouse.IsButtonDown(button);
	public bool IsButtonPressed(MouseButton button) => mMouse.IsButtonPressed(button);
	public bool IsButtonReleased(MouseButton button) => mMouse.IsButtonReleased(button);
	public Span<MouseStep> Steps => mSteps;

	public bool RelativeMode => mMouse.RelativeMode;
	public void SetRelativeMode(bool enabled) => mMouse.SetRelativeMode(enabled);
	public bool CursorVisible => mMouse.CursorVisible;
	public void SetCursorVisible(bool visible) => mMouse.SetCursorVisible(visible);
	public void SetCursor(CursorType cursor) => mMouse.SetCursor(cursor);
	public void SetGlobalCapture(bool enabled) => mMouse.SetGlobalCapture(enabled);
}
