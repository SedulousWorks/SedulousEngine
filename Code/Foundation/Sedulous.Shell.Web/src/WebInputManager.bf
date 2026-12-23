using System;
using System.Collections;
using Sedulous.Shell;

namespace Sedulous.Shell.Web;

/// Every input device for a canvas, fed by the browser's HTML5 listeners.
///
/// Keys are listened for on the WINDOW and pointers on the CANVAS. That split is deliberate: a
/// canvas only receives key events while it holds DOM focus, which it loses to any other
/// element on the page, whereas the pointer must not fire for clicks outside the canvas.
///
/// The listeners do not touch the devices. They queue, and Update drains the queue once a
/// frame, so a frame reads one coherent snapshot. See WebRawEvent.
class WebInputManager : IInputManager
{
	private const int cMaxGamepads = 4;

	private WebKeyboard mKeyboard = new .() ~ delete _;
	private WebMouse mMouse = new .() ~ delete _;
	private WebTouch mTouch = new .() ~ delete _;
	private WebGamepad[cMaxGamepads] mSlots = .(null, null, null, null);
	private List<IGamepad> mConnected = new .() ~ delete _;

	private List<WebRawEvent> mQueue = new .() ~ delete _;
	private List<InputEvent> mEvents = new .() ~ delete _;

	private String mSelector = new .() ~ delete _;
	private uint32 mMainWindow;
	/// BORROWED: whose text input (StartTextInput) decides whether a key press types: the
	/// canvas's window.
	private IWindow mTextWindow;
	private float mPointerScaleX = 1.0f;
	private float mPointerScaleY = 1.0f;
	/// The canvas's backing size: touches normalize over it.
	/// The finger the mouse copies (CopyFingerToMouse), while one is down.
	private uint64 mMouseFinger = 0;
	private bool mMouseFingerDown = false;
	private float mBackingWidth = 0.0f;
	private float mBackingHeight = 0.0f;

	public this()
	{
		for (int i < cMaxGamepads)
			mSlots[i] = new WebGamepad();
	}

	public ~this()
	{
		for (int i < cMaxGamepads)
			delete mSlots[i];
	}

	public IKeyboard Keyboard => mKeyboard;
	public IMouse Mouse => mMouse;
	public ITouch Touch => mTouch;

	public int32 GamepadCount => (int32)mConnected.Count;

	public IGamepad GetGamepad(int32 index)
	{
		if ((index < 0) || (index >= (int32)mConnected.Count))
			return null;
		return mConnected[index];
	}

	public Span<InputEvent> Events => .(mEvents.Ptr, mEvents.Count);

	/// One canvas, so whatever is hovered or focused is that window.
	public uint32 HoverWindow => mMainWindow;
	public uint32 FocusedWindow => mMainWindow;

	/// The window whose text input decides whether a key press types: the canvas's.
	public void SetTextWindow(IWindow window) => mTextWindow = window;

	/// Wires the listeners to the page. Called once by the shell, after the canvas exists.
	public void RegisterCallbacks(StringView selector, uint32 mainWindowId)
	{
		mMainWindow = mainWindowId;
		mSelector.Set(selector);

#if BF_PLATFORM_WASM
		let self = Internal.UnsafeCastToPtr(this);
		let canvas = mSelector.CStr();
		let window = EmscriptenHtml5.TargetWindow;

		EmscriptenHtml5.emscripten_set_keydown_callback_on_thread(window, self, false, => OnKey,
			EmscriptenHtml5.PthreadMain);
		EmscriptenHtml5.emscripten_set_keyup_callback_on_thread(window, self, false, => OnKey,
			EmscriptenHtml5.PthreadMain);

		EmscriptenHtml5.emscripten_set_mousemove_callback_on_thread(canvas, self, false,
			=> OnMouseMove, EmscriptenHtml5.PthreadMain);
		EmscriptenHtml5.emscripten_set_mousedown_callback_on_thread(canvas, self, false,
			=> OnMouseButton, EmscriptenHtml5.PthreadMain);
		// Pointer lock (a game's mouse look): asked for the canvas, and the document says when the
		// lock holds or ends.
		mMouse.SetCanvas(canvas);
		EmscriptenHtml5.emscripten_set_pointerlockchange_callback_on_thread(EmscriptenHtml5.TargetDocument,
			self, false, => OnPointerLockChange, EmscriptenHtml5.PthreadMain);
		// The release on the window: a drag that leaves the canvas lets go out there, and only the
		// window hears it (a button never released stays held in the game).
		EmscriptenHtml5.emscripten_set_mouseup_callback_on_thread(window, self, false,
			=> OnMouseButton, EmscriptenHtml5.PthreadMain);
		EmscriptenHtml5.emscripten_set_wheel_callback_on_thread(canvas, self, false, => OnWheel,
			EmscriptenHtml5.PthreadMain);

		EmscriptenHtml5.emscripten_set_touchstart_callback_on_thread(canvas, self, false,
			=> OnTouch, EmscriptenHtml5.PthreadMain);
		EmscriptenHtml5.emscripten_set_touchmove_callback_on_thread(canvas, self, false,
			=> OnTouch, EmscriptenHtml5.PthreadMain);
		EmscriptenHtml5.emscripten_set_touchend_callback_on_thread(canvas, self, false,
			=> OnTouch, EmscriptenHtml5.PthreadMain);
		EmscriptenHtml5.emscripten_set_touchcancel_callback_on_thread(canvas, self, false,
			=> OnTouch, EmscriptenHtml5.PthreadMain);

		// Focus leaving the page, or the page hidden: the releases that follow go elsewhere, so
		// whatever is held is let go (no key stuck down after an Alt+Tab).
		EmscriptenHtml5.emscripten_set_blur_callback_on_thread(window, self, false, => OnBlur,
			EmscriptenHtml5.PthreadMain);
		EmscriptenHtml5.emscripten_set_visibilitychange_callback_on_thread(self, false,
			=> OnVisibilityChange, EmscriptenHtml5.PthreadMain);

		// Gamepads are POLLED in Update: a browser reveals a pad only after the user presses
		// something on it, so there is nothing to register for.
#endif
	}

	/// Rolls the frame, then applies everything the browser queued since the last one.
	public void Update()
	{
		RefreshPointerScale();

		mKeyboard.BeginFrame();
		mMouse.BeginFrame();
		for (int i < cMaxGamepads)
			mSlots[i].BeginFrame();

		mEvents.Clear();
		for (let raw in mQueue)
			Apply(raw);
		mQueue.Clear();

		PollGamepads();
	}

	/// The CSS pixel to backing pixel scale for pointer coordinates.
	///
	/// Pointer events report CSS pixels while the window reports the canvas's BACKING size, and
	/// on any display with a device pixel ratio above one those differ. Unscaled, every click
	/// lands at a fraction of where it looks. Derived from the two live sizes rather than from
	/// the ratio, so whatever policy sized the backing store is honoured automatically.
	private void RefreshPointerScale()
	{
		mPointerScaleX = 1.0f;
		mPointerScaleY = 1.0f;

#if BF_PLATFORM_WASM
		if (mSelector.IsEmpty)
			return;

		let canvas = mSelector.CStr();
		double cssWidth = 0.0;
		double cssHeight = 0.0;
		int32 backingWidth = 0;
		int32 backingHeight = 0;

		if ((EmscriptenHtml5.emscripten_get_element_css_size(canvas, &cssWidth, &cssHeight)
				!= .Success)
			|| (EmscriptenHtml5.emscripten_get_canvas_element_size(canvas, &backingWidth,
				&backingHeight) != .Success))
			return;

		mBackingWidth = (float)backingWidth;
		mBackingHeight = (float)backingHeight;
		if ((cssWidth > 0.0) && (backingWidth > 0))
			mPointerScaleX = (float)((double)backingWidth / cssWidth);
		if ((cssHeight > 0.0) && (backingHeight > 0))
			mPointerScaleY = (float)((double)backingHeight / cssHeight);
#endif
	}

	private void Apply(WebRawEvent raw)
	{
		switch (raw.Type)
		{
		case .Key:
			mKeyboard.SetKey(raw.Key, raw.Down);
			mKeyboard.SetModifiers(raw.Modifiers);

			InputEvent key = .();
			key.Kind = raw.Down ? .KeyDown : .KeyUp;
			key.Window = mMainWindow;
			key.Key = raw.Key;
			key.Modifiers = raw.Modifiers;
			mEvents.Add(key);

		case .Text:
			InputEvent text = .();
			text.Kind = .TextInput;
			text.Window = mMainWindow;
			var typed = raw.Text;
			InputEvent.CopyEventText(ref text.Text, &typed[0]);
			mEvents.Add(text);

		case .MouseMove:
			let x = raw.X * mPointerScaleX;
			let y = raw.Y * mPointerScaleY;
			let dx = raw.DX * mPointerScaleX;
			let dy = raw.DY * mPointerScaleY;
			mMouse.OnMotion(x, y, dx, dy, mMainWindow, raw.Modifiers);

			InputEvent move = .();
			move.Kind = .MouseMove;
			move.Window = mMainWindow;
			move.X = x;
			move.Y = y;
			move.DX = dx;
			move.DY = dy;
			move.Modifiers = raw.Modifiers;
			mEvents.Add(move);

		case .MouseButton:
			// A release heard on the window for a button the canvas never pressed: a click on the
			// page around it, nothing of the game's.
			if (!raw.Down && !mMouse.IsButtonDown(raw.Button))
				break;
			mMouse.OnButton(raw.Button, raw.Down, mMainWindow, raw.Modifiers);

			InputEvent button = .();
			button.Kind = raw.Down ? .MouseButtonDown : .MouseButtonUp;
			button.Window = mMainWindow;
			button.Button = raw.Button;
			button.Modifiers = raw.Modifiers;
			mEvents.Add(button);

		case .Wheel:
			mMouse.OnWheel(raw.ScrollX, raw.ScrollY);

			InputEvent wheel = .();
			wheel.Kind = .MouseWheel;
			wheel.Window = mMainWindow;
			wheel.X = raw.ScrollX;
			wheel.Y = raw.ScrollY;
			wheel.Modifiers = raw.Modifiers;
			mEvents.Add(wheel);

		case .Touch:
			// Backing pixels, where the mouse reports; normalized over the canvas for the touch
			// bindings (the touch contract: they were pixels here, so no touch region ever
			// matched in a browser).
			let touchX = raw.X * mPointerScaleX;
			let touchY = raw.Y * mPointerScaleY;
			let normalX = (mBackingWidth > 0.0f) ? touchX / mBackingWidth : 0.0f;
			let normalY = (mBackingHeight > 0.0f) ? touchY / mBackingHeight : 0.0f;
			if (raw.Phase == .End)
				mTouch.Remove(raw.TouchId);
			else
				mTouch.Upsert(.(raw.TouchId, normalX, normalY, 1.0f, touchX, touchY));

			InputEvent touch = .();
			touch.Kind = (raw.Phase == .Start) ? .TouchDown
				: ((raw.Phase == .Move) ? .TouchMove : .TouchUp);
			touch.Window = mMainWindow;
			touch.TouchId = raw.TouchId;
			touch.X = touchX;
			touch.Y = touchY;
			mEvents.Add(touch);
			CopyFingerToMouse(raw.TouchId, raw.Phase, touchX, touchY);

		case .ReleaseAll:
			ReleaseAll();
		}
	}

	/// Every held key, button and finger lets go, with the events a real release brings.
	private void ReleaseAll()
	{
		TouchPoint point;
		while (mTouch.GetTouchPoint(0, out point))
		{
			var up = WebRawEvent();
			up.Type = .Touch;
			up.TouchId = point.Id;
			up.Phase = .End;
			up.X = (mPointerScaleX > 0.0f) ? point.PointerX / mPointerScaleX : 0.0f;
			up.Y = (mPointerScaleY > 0.0f) ? point.PointerY / mPointerScaleY : 0.0f;
			Apply(up);
		}
		for (int b < (int)MouseButton.Count)
		{
			if (!mMouse.IsButtonDown((MouseButton)b))
				continue;
			var up = WebRawEvent();
			up.Type = .MouseButton;
			up.Button = (MouseButton)b;
			Apply(up);
		}
		for (int k < (int)KeyCode.Count)
		{
			if (!mKeyboard.IsKeyDown((KeyCode)k))
				continue;
			var up = WebRawEvent();
			up.Type = .Key;
			up.Key = (KeyCode)k;
			Apply(up);
		}
		mKeyboard.SetModifiers(.None);
	}

	/// The first finger down is the mouse too, its left button held while it is: as SDL copies a
	/// finger to the mouse, so a GUI that takes the pointer from the mouse (a screen fitted to its
	/// own resolution) is tapped on the web as on a phone's native app. Its events come after the
	/// finger's, and a GUI that also reads the fingers knows them for the copy and drops them.
	private void CopyFingerToMouse(uint64 finger, WebRawEvent.TouchPhase phase, float x, float y)
	{
		if ((phase == .Start) && !mMouseFingerDown)
		{
			mMouseFinger = finger;
			mMouseFingerDown = true;
		}
		else if (!mMouseFingerDown || (finger != mMouseFinger))
		{
			return;
		}
		let dx = x - mMouse.X;
		let dy = y - mMouse.Y;
		mMouse.OnMotion(x, y, dx, dy, mMainWindow, .None);
		InputEvent move = .();
		move.Kind = .MouseMove;
		move.Window = mMainWindow;
		move.X = x;
		move.Y = y;
		move.DX = dx;
		move.DY = dy;
		mEvents.Add(move);
		if (phase == .Move)
			return;
		let down = phase == .Start;
		if (!down)
			mMouseFingerDown = false;
		mMouse.OnButton(.Left, down, mMainWindow, .None);
		InputEvent button = .();
		button.Kind = down ? .MouseButtonDown : .MouseButtonUp;
		button.Window = mMainWindow;
		button.Button = .Left;
		mEvents.Add(button);
	}

	/// Rebuilds the connected list and emits this frame's button transitions.
	private void PollGamepads()
	{
		mConnected.Clear();

#if BF_PLATFORM_WASM
		EmscriptenHtml5.emscripten_sample_gamepad_data();
		let reported = EmscriptenHtml5.emscripten_get_num_gamepads();
		// NEGATIVE means the browser has no Gamepad API at all, which is not zero pads.
		if (reported < 0)
			return;

		let count = Math.Min((int)reported, cMaxGamepads);
		for (int i < count)
		{
			EmscriptenGamepadEvent state = .();
			if ((EmscriptenHtml5.emscripten_get_gamepad_status((int32)i, &state) != .Success)
				|| !state.Connected)
			{
				mSlots[i].SetDisconnected();
				continue;
			}

			let pad = mSlots[i];
			pad.Ingest((int32)i, &state);
			mConnected.Add(pad);
			EmitGamepadTransitions(pad, (int32)i);
		}
#endif
	}

	private void EmitGamepadTransitions(WebGamepad pad, int32 index)
	{
		for (var button = GamepadButton.South; button < .Count; button++)
		{
			if (pad.IsButtonPressed(button))
			{
				InputEvent down = .();
				down.Kind = .GamepadButtonDown;
				down.Window = mMainWindow;
				down.PadButton = button;
				down.Gamepad = index;
				mEvents.Add(down);
			}
			else if (pad.IsButtonReleased(button))
			{
				InputEvent up = .();
				up.Kind = .GamepadButtonUp;
				up.Window = mMainWindow;
				up.PadButton = button;
				up.Gamepad = index;
				mEvents.Add(up);
			}
		}
	}

	// ---- the browser's listeners ----
	//
	// Plain function pointers, so the manager arrives as userData. Each one QUEUES and returns
	// false, which lets the event keep propagating: a page that wants to handle it too still
	// can, and the browser's own defaults, scrolling and text selection, are left to the page's
	// CSS rather than suppressed from here.

	private static WebInputManager FromUserData(void* userData) =>
		(WebInputManager)Internal.UnsafeCastToObject(userData);

	private static bool OnKey(int32 eventType, EmscriptenKeyboardEvent* event, void* userData)
	{
		let self = FromUserData(userData);
		let code = StringView(&event.Code[0]);

		WebRawEvent raw = .();
		raw.Type = .Key;
		raw.Key = WebKeyMap.FromDom(code);
		raw.Modifiers = WebKeyMap.Modifiers(event.CtrlKey, event.ShiftKey, event.AltKey,
			event.MetaKey);
		raw.Down = eventType == EmscriptenEventType.KeyDown;
		self.mQueue.Add(raw);
		// While the window takes text, a key that types a character is a text event too: what a
		// text field reads, as SDL's text input gives the desktop.
		if (raw.Down && (self.mTextWindow != null) && self.mTextWindow.IsTextInputActive)
		{
			let key = StringView(&event.Key[0]);
			let typed = InputEvent.TypedCharacterLength(key, raw.Modifiers);
			if ((typed > 0) && (typed < WebRawEvent.cTextCapacity))
			{
				WebRawEvent text = .();
				text.Type = .Text;
				for (int i < typed)
					text.Text[i] = key[i];
				self.mQueue.Add(text);
				return true; // typed into the field: not the browser's (AltGr included)
			}
		}
		return false;
	}

	/// The modifiers a DOM mouse or wheel event says were held: a Shift+click, a Ctrl+wheel.
	private static KeyModifiers MouseModifiers(EmscriptenMouseEvent* event)
		=> WebKeyMap.Modifiers(event.CtrlKey, event.ShiftKey, event.AltKey, event.MetaKey);

	private static bool OnMouseMove(int32 eventType, EmscriptenMouseEvent* event, void* userData)
	{
		let self = FromUserData(userData);

		WebRawEvent raw = .();
		raw.Type = .MouseMove;
		raw.X = (float)event.TargetX;
		raw.Y = (float)event.TargetY;
		raw.DX = (float)event.MovementX;
		raw.DY = (float)event.MovementY;
		raw.Modifiers = MouseModifiers(event);
		self.mQueue.Add(raw);
		return false;
	}

	private static bool OnMouseButton(int32 eventType, EmscriptenMouseEvent* event, void* userData)
	{
		let self = FromUserData(userData);

		WebRawEvent raw = .();
		raw.Type = .MouseButton;
		raw.Button = FromDomButton(event.Button);
		raw.Down = eventType == EmscriptenEventType.MouseDown;
		raw.Modifiers = MouseModifiers(event);
		self.mQueue.Add(raw);
		if (raw.Down)
			self.mMouse.RequestLockOnPress(); // inside the press: the browser grants it here
		return false;
	}

	private static bool OnPointerLockChange(int32 eventType, EmscriptenPointerlockChangeEvent* event,
		void* userData)
	{
		FromUserData(userData).mMouse.OnLockChanged(event.IsActive); // only the canvas asks for one
		return false;
	}

	private static bool OnWheel(int32 eventType, EmscriptenWheelEvent* event, void* userData)
	{
		let self = FromUserData(userData);

		// deltaMode says what the browser COUNTED IN, and it varies by device: a trackpad
		// reports pixels and many mice report lines. Reading either as the other scrolls by
		// about a factor of sixteen.
		var scale = 1.0;
		switch (event.DeltaMode)
		{
		case EmscriptenWheelEvent.DeltaModeLine: scale = 1.0 / 16.0;
		case EmscriptenWheelEvent.DeltaModePage: scale = 1.0;
		default: scale = 1.0 / 100.0; // pixels
		}

		WebRawEvent raw = .();
		raw.Type = .Wheel;
		// Negated: the DOM counts a downward scroll POSITIVE, and every other backend here
		// reports a scroll away from the user as positive.
		raw.ScrollX = (float)(-event.DeltaX * scale);
		raw.ScrollY = (float)(-event.DeltaY * scale);
		raw.Modifiers = MouseModifiers(&event.Mouse);
		self.mQueue.Add(raw);
		return false;
	}

	private static bool OnTouch(int32 eventType, EmscriptenTouchEvent* event, void* userData)
	{
		let self = FromUserData(userData);

		let phase = (eventType == EmscriptenEventType.TouchStart) ? WebRawEvent.TouchPhase.Start
			: ((eventType == EmscriptenEventType.TouchMove) ? WebRawEvent.TouchPhase.Move
				: WebRawEvent.TouchPhase.End);

		let count = Math.Min((int)event.NumTouches, EmscriptenTouchEvent.MaxTouches);
		for (int i < count)
		{
			// A touch event carries EVERY live finger, and only the changed ones are what it is
			// about. Acting on all of them moves fingers that did not move.
			if (!event.Touches[i].IsChanged)
				continue;

			WebRawEvent raw = .();
			raw.Type = .Touch;
			raw.TouchId = (uint64)event.Touches[i].Identifier;
			raw.X = (float)event.Touches[i].TargetX;
			raw.Y = (float)event.Touches[i].TargetY;
			raw.Phase = phase;
			self.mQueue.Add(raw);
		}
		return false;
	}

	/// Queued as an event, so the releases come in order with the rest of the frame's input and
	/// carry the events a real release brings (a GUI drag ends).
	private static bool OnBlur(int32 eventType, EmscriptenFocusEvent* event, void* userData)
	{
		var raw = WebRawEvent();
		raw.Type = .ReleaseAll;
		FromUserData(userData).mQueue.Add(raw);
		return false;
	}

	private static bool OnVisibilityChange(int32 eventType, EmscriptenVisibilityChangeEvent* event,
		void* userData)
	{
		if (event.Hidden)
		{
			var raw = WebRawEvent();
			raw.Type = .ReleaseAll;
			FromUserData(userData).mQueue.Add(raw);
		}
		return false;
	}

	/// The DOM's button number. Its middle and right are the other way round from ours.
	private static MouseButton FromDomButton(uint16 button)
	{
		switch (button)
		{
		case 0: return .Left;
		case 1: return .Middle;
		case 2: return .Right;
		case 3: return .X1;
		case 4: return .X2;
		default: return .Left;
		}
	}
}
