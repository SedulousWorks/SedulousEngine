using System;
using SDL3;
using Sedulous.Shell;

namespace Sedulous.Shell.SDL3;

/// Pointer state, its buttons latched like the keyboard's keys.
///
/// Deltas and scroll are per FRAME and reset by BeginFrame: they are "how much since last
/// time", so a frame with no motion has to read zero rather than the last motion again.
class SDL3Mouse : IMouse
{
	private SDL_Window* mWindow;
	private float mX, mY, mDeltaX, mDeltaY, mScrollX, mScrollY;
	private ButtonLatch[(int)MouseButton.Count] mButtons;
	/// This frame's.
	private MouseStepLog mSteps = new .() ~ delete _;
	private bool mRelative;
	/// Where relative mode began (the window the pointer was in, by id since the window may
	/// close while locked, and its place there), to put the cursor back when it ends: SDL
	/// leaves it wherever the hidden movement carried it.
	private uint32 mRelativeWindow;
	private float mRelativeX;
	private float mRelativeY;
	private bool mCursorVisible = true;
	private bool mGlobalCapture;
	private CursorType mCursor = .Default;
	/// Created on first use and kept: making one per frame is a syscall per frame.
	private SDL_Cursor*[(int)CursorType.Count] mCursors;

	public float X => mX;
	public float Y => mY;

	/// Desktop space, asked of SDL each time rather than tracked: nothing feeds it through
	/// the event stream, and it is read rarely.
	public float GlobalX
	{
		get
		{
			float x = 0, y = 0;
			SDL3.SDL_GetGlobalMouseState(&x, &y);
			return x;
		}
	}

	public float GlobalY
	{
		get
		{
			float x = 0, y = 0;
			SDL3.SDL_GetGlobalMouseState(&x, &y);
			return y;
		}
	}

	public float DeltaX => mDeltaX;
	public float DeltaY => mDeltaY;
	public float ScrollX => mScrollX;
	public float ScrollY => mScrollY;

	public bool IsButtonDown(MouseButton button) => mButtons[Index(button)].Down;
	public bool IsButtonPressed(MouseButton button) => mButtons[Index(button)].Pressed;
	public bool IsButtonReleased(MouseButton button) => mButtons[Index(button)].Released;
	public Span<MouseStep> Steps => mSteps.View;

	public bool RelativeMode => mRelative;

	/// What a first person camera uses: the pointer stops moving and only deltas arrive.
	///
	/// SDL is told only of a change. It locks the window the pointer is in (a float's, not only
	/// the main one), and unlocking puts the cursor back where the lock began.
	public void SetRelativeMode(bool enabled)
	{
		if (enabled == mRelative)
			return;
		if (enabled)
		{
			var window = SDL3.SDL_GetMouseFocus();
			if (window == null)
				window = mWindow;
			SDL3.SDL_GetMouseState(&mRelativeX, &mRelativeY);
			mRelativeWindow = (window != null) ? (uint32)SDL3.SDL_GetWindowID(window) : 0;
			if (window != null)
				SDL3.SDL_SetWindowRelativeMouseMode(window, true);
		}
		else
		{
			let window = (mRelativeWindow != 0) ? SDL3.SDL_GetWindowFromID((SDL_WindowID)mRelativeWindow) : null;
			if (window != null)
			{
				SDL3.SDL_SetWindowRelativeMouseMode(window, false);
				// Back where the lock began, as the hand left it, not where the hidden motion went.
				SDL3.SDL_WarpMouseInWindow(window, mRelativeX, mRelativeY);
			}
			mRelativeWindow = 0;
		}
		mRelative = enabled;
	}

	public bool CursorVisible => mCursorVisible;

	public void SetCursorVisible(bool visible)
	{
		mCursorVisible = visible;
		if (visible)
			SDL3.SDL_ShowCursor();
		else
			SDL3.SDL_HideCursor();
	}

	/// Cached per type. A cursor SDL cannot make leaves the current one alone, which is
	/// better than the pointer disappearing.
	public void SetCursor(CursorType cursor)
	{
		mCursor = cursor;
		let index = (int)cursor;
		if ((index < 0) || (index >= (int)CursorType.Count))
			return;

		if (mCursors[index] == null)
			mCursors[index] = SDL3.SDL_CreateSystemCursor(SystemCursor(cursor));
		if (mCursors[index] != null)
			SDL3.SDL_SetCursor(mCursors[index]);
	}

	/// Keeps events coming while a button is held outside the window, which is what makes a
	/// drag that leaves the window still work.
	public void SetGlobalCapture(bool enabled)
	{
		mGlobalCapture = enabled;
		SDL3.SDL_CaptureMouse(enabled);
	}

	public void SetWindow(SDL_Window* window) => mWindow = window;

	/// Frees the cached cursors. Called BEFORE SDL_Quit, because freeing one afterwards
	/// calls into a torn down video subsystem.
	public void ReleaseCursors()
	{
		for (int i < (int)CursorType.Count)
		{
			if (mCursors[i] != null)
			{
				SDL3.SDL_DestroyCursor(mCursors[i]);
				mCursors[i] = null;
			}
		}
	}

	/// Deltas ACCUMULATE within a frame: several motion events can arrive between pumps and
	/// the frame wants their sum, not the last one. Each event's place and window, and the
	/// modifiers held, go to the frame's steps too.
	public void OnMotion(float x, float y, float relativeX, float relativeY, uint32 window, KeyModifiers modifiers)
	{
		mX = x;
		mY = y;
		mDeltaX += relativeX;
		mDeltaY += relativeY;
		mSteps.Move(.(x, y), window, modifiers);
	}

	public void OnButton(uint32 sdlButton, bool down, float x, float y, uint32 window, KeyModifiers modifiers)
	{
		let button = SDL3KeyMap.Mouse(sdlButton);
		if (button != .Count)
		{
			mButtons[Index(button)].Set(down);
			mSteps.Button(button, down, .(x, y), window, modifiers);
		}
	}

	public void OnWheel(float x, float y)
	{
		mScrollX += x;
		mScrollY += y;
	}

	public void BeginFrame()
	{
		for (var button in ref mButtons)
			button.BeginFrame();
		mSteps.Clear();
		mDeltaX = 0; mDeltaY = 0;
		mScrollX = 0; mScrollY = 0;
	}

	private static int Index(MouseButton button)
	{
		let index = (int)button;
		return ((index >= 0) && (index < (int)MouseButton.Count)) ? index : 0;
	}

	private static SDL_SystemCursor SystemCursor(CursorType cursor)
	{
		switch (cursor)
		{
		case .Pointer: return .SDL_SYSTEM_CURSOR_POINTER;
		case .Text: return .SDL_SYSTEM_CURSOR_TEXT;
		case .Wait: return .SDL_SYSTEM_CURSOR_WAIT;
		case .Crosshair: return .SDL_SYSTEM_CURSOR_CROSSHAIR;
		case .ResizeNWSE: return .SDL_SYSTEM_CURSOR_NWSE_RESIZE;
		case .ResizeNESW: return .SDL_SYSTEM_CURSOR_NESW_RESIZE;
		case .ResizeEW: return .SDL_SYSTEM_CURSOR_EW_RESIZE;
		case .ResizeNS: return .SDL_SYSTEM_CURSOR_NS_RESIZE;
		case .Move: return .SDL_SYSTEM_CURSOR_MOVE;
		case .NotAllowed: return .SDL_SYSTEM_CURSOR_NOT_ALLOWED;
		default: return .SDL_SYSTEM_CURSOR_DEFAULT;
		}
	}
}
