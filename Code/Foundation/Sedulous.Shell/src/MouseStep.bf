using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Shell;

enum MouseStepKind : uint8
{
	case Move;
	case Down;
	case Up;
}

/// One of the frame's mouse events as a mouse keeps it: a move, or a button going down or up,
/// where it happened (in the mouse's own coordinates, as X and Y), with the modifiers held and the
/// window it came from (0 when the source names none).
struct MouseStep
{
	public MouseStepKind Kind = .Move;
	/// Down and Up.
	public MouseButton Button = .Left;
	public Float2 At = .(0.0f, 0.0f);
	public KeyModifiers Modifiers = .None;
	public uint32 Window = 0;

	public this() {}

	public this(MouseStepKind kind, MouseButton button, Float2 at, KeyModifiers modifiers = .None, uint32 window = 0)
	{
		Kind = kind;
		Button = button;
		At = at;
		Modifiers = modifiers;
		Window = window;
	}
}

/// The frame's mouse steps in order, as a device records them. While no button is held, moves in
/// a row within one window are kept as the last, since hover needs only where the pointer came to
/// rest; while one is held every move is kept, so a drag or a stroke has all its points. Where
/// each press and release happened stays exact either way.
class MouseStepLog
{
	private List<MouseStep> mSteps = new .() ~ delete _;
	/// The buttons down, by bit.
	private uint32 mHeld = 0;

	public void Move(Float2 at, uint32 window, KeyModifiers modifiers)
	{
		if ((mHeld == 0) && !mSteps.IsEmpty && (mSteps.Back.Kind == .Move) && (mSteps.Back.Window == window))
		{
			mSteps.Back.At = at;
			mSteps.Back.Modifiers = modifiers;
			return;
		}
		mSteps.Add(.(.Move, .Left, at, modifiers, window));
	}

	public void Button(MouseButton button, bool down, Float2 at, uint32 window, KeyModifiers modifiers)
	{
		let bit = (uint32)1 << (uint32)button;
		mHeld = down ? (mHeld | bit) : (mHeld & ~bit);
		mSteps.Add(.(down ? .Down : .Up, button, at, modifiers, window));
	}

	/// Begins the next frame's steps; the buttons held stay held.
	public void Clear() => mSteps.Clear();

	public Span<MouseStep> View => mSteps;
}
