using System;
using Sedulous.Core;
using Sedulous.Shell;

namespace Sedulous.Shell.Null;

/// A window with no operating system behind it.
///
/// Every property is recorded rather than applied, which is exactly what makes multi
/// window logic testable: create, move, resize and close all behave, and nothing needs a
/// display.
class NullWindow : IWindow
{
	private uint32 mId;
	private uint32 mWidth;
	/// Pixels a window unit (SetPixelDensity).
	private float mPixelDensity = 1.0f;
	private uint32 mHeight;
	private int32 mX;
	private int32 mY;
	private bool mOpen = true;
	private bool mMinimized;
	private bool mMaximized;
	private bool mSurfaceGone;
	private bool mHasSafeArea;
	private Rectangle mSafeArea;
	private bool mTextInput;
	private TextInputKind mTextInputKind = .Text;
	private (int32 x, int32 y, int32 width, int32 height, int32 caretX) mTextInputArea;
	private uint32 mRaised;
	private String mTitle = new .() ~ delete _;

	public this(uint32 id, WindowSettings settings)
	{
		mId = id;
		mWidth = settings.Width;
		mHeight = settings.Height;
		mX = settings.Positioned ? settings.X : 0;
		mY = settings.Positioned ? settings.Y : 0;
		mTitle.Set(settings.Title);
	}

	public uint32 Id => mId;
	public uint32 Width => mWidth;
	public uint32 Height => mHeight;
	// As many pixels as window units, unless a test gives it a pixel density (a scaled display).
	public uint32 PixelWidth => (uint32)((float)mWidth * mPixelDensity + 0.5f);
	public uint32 PixelHeight => (uint32)((float)mHeight * mPixelDensity + 0.5f);
	public void SetPixelDensity(float density) { mPixelDensity = (density > 0.0f) ? density : 1.0f; }
	public int32 X => mX;
	public int32 Y => mY;

	public void SetPosition(int32 x, int32 y) { mX = x; mY = y; }
	public void SetSize(uint32 width, uint32 height) { mWidth = width; mHeight = height; }

	public float ContentScale => 1.0f;
	/// No window system. The handle stands for the window's surface, which a test takes away as a
	/// phone's platform does in the background (SetSurfaceGone).
	public NativeWindow Native
	{
		get
		{
			var native = NativeWindow();
			native.Window = mSurfaceGone ? null : Internal.UnsafeCastToPtr(this);
			return native;
		}
	}

	/// A test takes the window's surface away, and gives it back.
	public void SetSurfaceGone(bool gone) => mSurfaceGone = gone;

	/// What a test says the system covers, as a phone's bars do: the safe area left, in pixels.
	public void SetSafeArea(Rectangle area)
	{
		mSafeArea = area;
		mHasSafeArea = true;
	}

	public Rectangle SafeArea => mHasSafeArea ? mSafeArea : .(0.0f, 0.0f, (float)PixelWidth, (float)PixelHeight);

	public bool IsOpen => mOpen;
	public bool IsMinimized => mMinimized;
	public bool IsMaximized => mMaximized;
	/// Recorded: there is no screen to fill.
	public void Maximize() => mMaximized = true;
	public void Close() => mOpen = false;
	/// Headless: just counted.
	public void Raise() => mRaised++;
	/// Headless: just recorded.
	public void SetTitle(StringView title) => mTitle.Set(title);

	public void StartTextInput(TextInputKind kind = .Text)
	{
		mTextInput = true;
		mTextInputKind = kind;
	}
	public void StopTextInput() => mTextInput = false;
	public bool IsTextInputActive => mTextInput;
	public TextInputKind ActiveTextInputKind => mTextInputKind;
	/// Headless: just recorded.
	public void SetTextInputArea(int32 x, int32 y, int32 width, int32 height, int32 caretX) =>
		mTextInputArea = (x, y, width, height, caretX);

	// ---- what a test drives, since there is no OS to drive it ----

	/// What SetTextInputArea was last told.
	public (int32 x, int32 y, int32 width, int32 height, int32 caretX) LastTextInputArea => mTextInputArea;

	public void Resize(uint32 width, uint32 height) { mWidth = width; mHeight = height; }
	public void SetMinimized(bool minimized) => mMinimized = minimized;
	/// The user restoring the window from maximized, or maximizing it.
	public void SetMaximized(bool maximized) => mMaximized = maximized;
	/// What SetTitle was last told (the settings' title until then).
	public StringView Title => mTitle;
	/// How many times Raise was called.
	public uint32 RaiseCount => mRaised;
}
