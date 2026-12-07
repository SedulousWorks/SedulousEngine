using System;
using System.Collections;
using SDL3;
using Sedulous.Shell;

namespace Sedulous.Shell.SDL3;

/// The desktop shell: one SDL3 backend covering Wayland, X11, Win32 and Cocoa.
///
/// We own the entry point, so SDL_SetMainReady is called before SDL_Init to stop SDL taking
/// main for itself.
///
/// DEGRADES rather than fails: with no display, MainWindow is null and IsRunning is false,
/// so a host exits immediately instead of crashing. That is what lets the whole shell be
/// exercised headlessly.
class SDL3Shell : IShell
{
	private SDL3WindowManager mWindows = new .() ~ delete _;
	private SDL3InputManager mInput = new .() ~ delete _;
	private SDL3DialogService mDialogs ~ delete _;
	private bool mInitialized;
	private bool mRunning = true;
	private delegate bool() mCloseHandler ~ delete _;
	private bool mInBackground;
	private delegate void() mOnEnterBackground ~ delete _;
	private delegate void() mOnEnterForeground ~ delete _;
	/// Collected during the pump and drained per frame by the host.
	private List<DroppedFile> mDropped = new .() ~ DeleteContainerAndItems!(_);

	public this(WindowSettings settings = .())
	{
		mDialogs = new SDL3DialogService(mWindows);

		SDL3.SDL_SetMainReady();
		// An application that draws the IME's composition in its fields asks for its text (SDL
		// reads the hint as it starts).
		if (settings.DrawsTextComposition)
			SDL3.SDL_SetHint(SDL3.SDL_HINT_IME_IMPLEMENTED_UI, "composition");
#if BF_PLATFORM_ANDROID
		// The back button comes to the app as a key (KeyCode.Back), where by default Android's
		// activity takes it; what the game does not handle goes back to it (PassBackToPlatform).
		SDL3.SDL_SetHint(SDL3.SDL_HINT_ANDROID_TRAP_BACK_BUTTON, "1");
#endif
		if (!SDL3.SDL_Init(.SDL_INIT_VIDEO | .SDL_INIT_GAMEPAD))
		{
			mRunning = false;
			return;
		}
		mInitialized = true;
		SDL3.SDL_AddEventWatch(=> OnWatchedEvent, Internal.UnsafeCastToPtr(this));
		mWindows.ReadScreens();

		if (mWindows.CreateWindow(settings) case .Ok(let main))
		{
			if (let window = mWindows.Find(main.Id))
				mInput.SetWindow(window.Handle);
		}
		else
		{
			mRunning = false;
		}
	}

	/// Android: the app goes to the background, kept as it is (Activity.moveTaskToBack). The
	/// activity's own back (SDL_SendAndroidBackButton) does that only for an app opened from the
	/// launcher, and ends the activity otherwise, so the app started over when opened again.
	/// Nothing on a desktop, which has no back of its own.
	public void PassBackToPlatform()
	{
#if BF_PLATFORM_ANDROID
		let env = (JniEnv*)SDL3.SDL_GetAndroidJNIEnv();
		let activity = SDL3.SDL_GetAndroidActivity();
		if ((env == null) || (activity == null))
			return;
		let functions = env.Functions;
		let type = functions.GetObjectClass(env, activity);
		let moveTaskToBack = functions.GetMethodID(env, type, "moveTaskToBack", "(Z)Z");
		if (moveTaskToBack != null)
		{
			uint64 nonRoot = 1; // a jvalue holding the jboolean true
			functions.CallBooleanMethodA(env, activity, moveTaskToBack, &nonRoot);
		}
		if (functions.ExceptionCheck(env) != 0)
			functions.ExceptionClear(env);
		functions.DeleteLocalRef(env, type);
		functions.DeleteLocalRef(env, activity);
#endif
	}

#if BF_PLATFORM_ANDROID
	/// The JNI calls PassBackToPlatform makes, at their places in JNI's function table (fixed
	/// by the JNI specification: jni.h's JNINativeInterface).
	[CRepr]
	private struct JniFunctions
	{
		private void*[17] mBefore17;
		public function void(JniEnv* env) ExceptionClear; // 17
		private void*[5] mBefore23;
		public function void(JniEnv* env, void* object) DeleteLocalRef; // 23
		private void*[7] mBefore31;
		public function void*(JniEnv* env, void* object) GetObjectClass; // 31
		private void* mBefore33;
		public function void*(JniEnv* env, void* type, char8* name, char8* signature) GetMethodID; // 33
		private void*[5] mBefore39;
		public function uint8(JniEnv* env, void* object, void* method, uint64* arguments) CallBooleanMethodA; // 39
		private void*[188] mBefore228;
		public function uint8(JniEnv* env) ExceptionCheck; // 228
	}

	/// A JNIEnv: a pointer to the function table.
	[CRepr]
	private struct JniEnv
	{
		public JniFunctions* Functions;
	}
#endif

	public ~this()
	{
		// Devices and windows first, then SDL: anything SDL owned that is freed after
		// SDL_Quit calls into a subsystem that no longer exists.
		mInput.ReleaseDevices();
		mWindows.DestroyAllNow();
		if (mInitialized)
		{
			SDL3.SDL_RemoveEventWatch(=> OnWatchedEvent, Internal.UnsafeCastToPtr(this));
			SDL3.SDL_Quit();
		}
	}

	/// SDL's event watch: the app's going to the background and coming back are answered as SDL
	/// raises them, not when the queue is next drained (the platform may take the window's surface
	/// away once the background one returns). The earliest word of going, and the last of coming
	/// back (the window's new surface is there by then). On Android SDL raises both on the thread
	/// that pumps its events, the app's own.
	private static bool OnWatchedEvent(void* userData, SDL_Event* event)
	{
		let shell = (SDL3Shell)Internal.UnsafeCastToObject(userData);
		if (((SDL_EventType)event.type == .SDL_EVENT_WILL_ENTER_BACKGROUND) && !shell.mInBackground)
		{
			shell.mInBackground = true;
			if (shell.mOnEnterBackground != null)
				shell.mOnEnterBackground();
		}
		else if (((SDL_EventType)event.type == .SDL_EVENT_DID_ENTER_FOREGROUND) && shell.mInBackground)
		{
			shell.mInBackground = false;
			if (shell.mOnEnterForeground != null)
				shell.mOnEnterForeground();
		}
		return true;
	}

	public IWindowManager WindowManager => mWindows;
	public IWindow MainWindow => mWindows.MainWindow;
	public IInputManager Input => mInput;
	public IDialogService Dialogs => mDialogs;

	/// Running until an exit is asked for or the main window goes.
	public bool IsRunning
	{
		get
		{
			let main = mWindows.MainWindow;
			return mRunning && (main != null) && main.IsOpen;
		}
	}

	public void RequestExit() => mRunning = false;

	public bool InBackground => mInBackground;

	public void SetBackgroundHandlers(delegate void() onEnterBackground, delegate void() onEnterForeground)
	{
		delete mOnEnterBackground;
		mOnEnterBackground = onEnterBackground;
		delete mOnEnterForeground;
		mOnEnterForeground = onEnterForeground;
	}

	/// TAKES OWNERSHIP of the handler, replacing any previous one.
	public void SetMainWindowCloseHandler(delegate bool() handler)
	{
		delete mCloseHandler;
		mCloseHandler = handler;
	}

	public void DrainDroppedFiles(List<DroppedFile> outFiles)
	{
		for (let dropped in mDropped)
			outFiles.Add(dropped);
		mDropped.Clear();
	}

	public void SetClipboardText(StringView text)
	{
		let owned = scope String(text); // Null terminated for the C call.
		SDL3.SDL_SetClipboardText(owned);
	}

	/// SDL allocates the text and the caller frees it.
	public void GetClipboardText(String outText)
	{
		outText.Clear();
		let text = SDL3.SDL_GetClipboardText();
		if (text == null)
			return;
		outText.Append(StringView(text));
		SDL3.SDL_free(text);
	}

	public bool HasClipboardText => SDL3.SDL_HasClipboardText();

	/// Drains SDL's queue into this frame's state.
	///
	/// The devices are rolled FIRST, so everything the loop then delivers belongs to this
	/// frame and the pressed and released edges compare against the last one.
	///
	/// Every input event is both EMITTED and folded into the device snapshot. The stream is
	/// the source of truth and the snapshot is a fold over it; maintaining them separately
	/// is how polling and event handling come to disagree.
	public void ProcessEvents()
	{
		mInput.Update();
		mWindows.ClearEvents();

		SDL_Event event = default;
		while (SDL3.SDL_PollEvent(&event))
		{
			// SDL types the field as a raw integer so user events, which are outside the
			// enumeration, still fit. Everything switched on here IS in it.
			switch ((SDL_EventType)event.type)
			{
			case .SDL_EVENT_DROP_FILE:
				if (event.drop.data != null)
				{
					let dropped = new DroppedFile();
					dropped.Window = (uint32)event.drop.windowID;
					dropped.X = event.drop.x;
					dropped.Y = event.drop.y;
					dropped.Path.Append(StringView(event.drop.data));
					mDropped.Add(dropped);
				}

			case .SDL_EVENT_QUIT:
				// Interceptable, like the close button: an application with unsaved work
				// gets to ask before it goes.
				if (!RequestMainWindowClose())
					break;
				if (let main = mWindows.MainWindow)
				{
					main.Close();
					mWindows.PushEvent(CloseEvent(main.Id));
				}
				mRunning = false;

			case .SDL_EVENT_WINDOW_CLOSE_REQUESTED:
				HandleCloseRequested((uint32)event.window.windowID);

			case .SDL_EVENT_WINDOW_RESIZED:
				let resizedId = (uint32)event.window.windowID;
				if (let window = mWindows.Find(resizedId))
				{
					let width = (uint32)event.window.data1;
					let height = (uint32)event.window.data2;
					window.OnResized(width, height);

					var e = WindowEvent();
					e.Type = .Resized;
					e.WindowId = resizedId;
					e.Width = width;
					e.Height = height;
					mWindows.PushEvent(e);
				}

			case .SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
				// The pixels changed without the units (the window moved to a display of another
				// scale, or the scale changed): a resize to whoever sizes by pixels.
				let changedId = (uint32)event.window.windowID;
				if (let window = mWindows.Find(changedId))
				{
					var e = WindowEvent();
					e.Type = .Resized;
					e.WindowId = changedId;
					e.Width = window.Width;
					e.Height = window.Height;
					mWindows.PushEvent(e);
				}

			case .SDL_EVENT_WINDOW_MOVED:
				var moved = SimpleEvent(.Moved, (uint32)event.window.windowID);
				moved.X = event.window.data1;
				moved.Y = event.window.data2;
				mWindows.PushEvent(moved);

			case .SDL_EVENT_DISPLAY_ORIENTATION, .SDL_EVENT_DISPLAY_ADDED, .SDL_EVENT_DISPLAY_REMOVED,
				.SDL_EVENT_DISPLAY_MOVED, .SDL_EVENT_DISPLAY_DESKTOP_MODE_CHANGED,
				.SDL_EVENT_DISPLAY_CONTENT_SCALE_CHANGED, .SDL_EVENT_DISPLAY_USABLE_BOUNDS_CHANGED:
				mWindows.ReadScreens(); // a screen came, went, moved or was rescaled

			case .SDL_EVENT_WINDOW_EXPOSED:
				mWindows.PushEvent(SimpleEvent(.Exposed, (uint32)event.window.windowID));

			case .SDL_EVENT_WINDOW_FOCUS_GAINED:
				let focusedId = (uint32)event.window.windowID;
				// The routing authority for the keyboard and the pads, which are not bound
				// to a window the way the pointer is.
				mInput.SetFocusWindow(focusedId);
				mWindows.PushEvent(SimpleEvent(.FocusGained, focusedId));

			case .SDL_EVENT_WINDOW_FOCUS_LOST:
				let blurredId = (uint32)event.window.windowID;
				// Only if it is still the focused one: focus can have moved on already.
				if (mInput.FocusedWindow == blurredId)
					mInput.SetFocusWindow(0);
				mWindows.PushEvent(SimpleEvent(.FocusLost, blurredId));

			case .SDL_EVENT_WINDOW_MOUSE_ENTER:
				mInput.SetHoverWindow((uint32)event.window.windowID);

			case .SDL_EVENT_WINDOW_MOUSE_LEAVE:
				if (mInput.HoverWindow == (uint32)event.window.windowID)
					mInput.SetHoverWindow(0);

			case .SDL_EVENT_KEY_DOWN, .SDL_EVENT_KEY_UP:
				var e = InputEvent();
				e.Kind = event.key.down ? .KeyDown : .KeyUp;
				e.Window = (uint32)event.key.windowID;
				e.Key = SDL3KeyMap.Key(event.key.scancode);
				e.Modifiers = SDL3KeyMap.Modifiers(event.key.mod);
				mInput.EmitEvent(e);
				// A key this shell does not name still reaches the stream, so a consumer
				// that works in scancodes is not cut off; it is simply not folded into the
				// snapshot, which is indexed by KeyCode.
				if (e.Key != .Unknown)
				{
					mInput.KeyboardDevice.SetKey(e.Key, event.key.down);
					mInput.KeyboardDevice.SetModifiers(e.Modifiers);
				}

			case .SDL_EVENT_TEXT_INPUT:
				// Only arrives once SDL_StartTextInput has run, which the UI drives from
				// whatever holds focus. One event may carry SEVERAL characters, so the whole
				// UTF-8 run is copied and the consumer decodes it.
				var e = InputEvent();
				e.Kind = .TextInput;
				e.Window = (uint32)event.text.windowID;
				// Bounded by the payload, so a long composition is TRUNCATED, between whole
				// characters, rather than written past the end of a fixed array.
				InputEvent.CopyEventText(ref e.Text, event.text.text);
				mInput.EmitEvent(e);

			case .SDL_EVENT_TEXT_EDITING:
				// An IME's composition, when the application draws it (DrawsTextComposition).
				var e = InputEvent();
				e.Kind = .TextEditing;
				e.Window = (uint32)event.edit.windowID;
				InputEvent.CopyEventText(ref e.Text, event.edit.text);
				e.EditCursor = event.edit.start;
				e.EditLength = event.edit.length;
				mInput.EmitEvent(e);

			case .SDL_EVENT_MOUSE_MOTION:
				mInput.SetHoverWindow((uint32)event.motion.windowID);
				var e = InputEvent();
				e.Kind = .MouseMove;
				e.Window = (uint32)event.motion.windowID;
				e.X = event.motion.x;
				e.Y = event.motion.y;
				e.DX = event.motion.xrel;
				e.DY = event.motion.yrel;
				e.Modifiers = SDL3KeyMap.Modifiers(SDL3.SDL_GetModState()); // a Shift drag: SDL's mouse events carry none
				mInput.EmitEvent(e);
				mInput.MouseDevice.OnMotion(event.motion.x, event.motion.y,
					event.motion.xrel, event.motion.yrel, e.Window, e.Modifiers);

			case .SDL_EVENT_MOUSE_BUTTON_DOWN, .SDL_EVENT_MOUSE_BUTTON_UP:
				let down = ((SDL_EventType)event.type == .SDL_EVENT_MOUSE_BUTTON_DOWN);
				var e = InputEvent();
				e.Kind = down ? .MouseButtonDown : .MouseButtonUp;
				e.Window = (uint32)event.button.windowID;
				e.Button = SDL3KeyMap.Mouse((uint32)event.button.button);
				e.X = event.button.x;
				e.Y = event.button.y;
				e.Modifiers = SDL3KeyMap.Modifiers(SDL3.SDL_GetModState()); // a Shift+click
				mInput.EmitEvent(e);
				mInput.MouseDevice.OnButton((uint32)event.button.button, down, e.X, e.Y, e.Window, e.Modifiers);

			case .SDL_EVENT_MOUSE_WHEEL:
				var e = InputEvent();
				e.Kind = .MouseWheel;
				e.Window = (uint32)event.wheel.windowID;
				e.X = event.wheel.x;
				e.Y = event.wheel.y;
				e.Modifiers = SDL3KeyMap.Modifiers(SDL3.SDL_GetModState()); // a Ctrl+wheel
				mInput.EmitEvent(e);
				mInput.MouseDevice.OnWheel(event.wheel.x, event.wheel.y);

			// A touchscreen's fingers only: a trackpad's are the mouse already, and its pinch comes
			// as one gesture (below), so they are not taken for touches on the window.
			case .SDL_EVENT_FINGER_DOWN, .SDL_EVENT_FINGER_MOTION:
				if (IsTrackpad(event.tfinger.touchID))
					break;
				var e = InputEvent();
				e.Kind = ((SDL_EventType)event.type == .SDL_EVENT_FINGER_DOWN) ? .TouchDown : .TouchMove;
				e.Window = (uint32)event.tfinger.windowID;
				e.TouchId = (uint64)event.tfinger.fingerID;
				e.X = event.tfinger.x;
				e.Y = event.tfinger.y;
				e.Value = event.tfinger.pressure;
				mInput.EmitEvent(e);
				// In the mouse's coordinates too (SDL window coordinates): normalized times the
				// window's size.
				int32 width = 0;
				int32 height = 0;
				if (let window = SDL3.SDL_GetWindowFromID(event.tfinger.windowID))
					SDL3.SDL_GetWindowSize(window, &width, &height);
				mInput.TouchDevice.AddOrUpdate(.(e.TouchId, e.X, e.Y, e.Value, e.X * (float)width, e.Y * (float)height));

			case .SDL_EVENT_FINGER_UP, .SDL_EVENT_FINGER_CANCELED:
				if (IsTrackpad(event.tfinger.touchID))
					break;
				var e = InputEvent();
				e.Kind = ((SDL_EventType)event.type == .SDL_EVENT_FINGER_UP) ? .TouchUp : .TouchCancel;
				e.Window = (uint32)event.tfinger.windowID;
				e.TouchId = (uint64)event.tfinger.fingerID;
				e.X = event.tfinger.x;
				e.Y = event.tfinger.y;
				mInput.EmitEvent(e);
				mInput.TouchDevice.Remove(e.TouchId);

			case .SDL_EVENT_PINCH_BEGIN, .SDL_EVENT_PINCH_UPDATE, .SDL_EVENT_PINCH_END:
				var e = InputEvent();
				switch ((SDL_EventType)event.type)
				{
				case .SDL_EVENT_PINCH_BEGIN: e.Kind = .PinchBegin;
				case .SDL_EVENT_PINCH_UPDATE: e.Kind = .PinchUpdate;
				default: e.Kind = .PinchEnd;
				}
				e.Window = (uint32)event.pinch.windowID;
				e.Value = event.pinch.scale;
				mInput.EmitEvent(e);

			case .SDL_EVENT_GAMEPAD_ADDED:
				mInput.AddGamepad((uint32)event.gdevice.which);

			case .SDL_EVENT_GAMEPAD_REMOVED:
				mInput.RemoveGamepad((uint32)event.gdevice.which);

			case .SDL_EVENT_GAMEPAD_BUTTON_DOWN, .SDL_EVENT_GAMEPAD_BUTTON_UP:
				if (let pad = mInput.FindGamepadById((uint32)event.gbutton.which))
				{
					let button = SDL3KeyMap.Button((SDL_GamepadButton)event.gbutton.button);
					// A button this shell does not name is DROPPED rather than folded onto
					// a neighbour, which would fire the wrong action.
					if (button != .Count)
					{
						let down = ((SDL_EventType)event.type == .SDL_EVENT_GAMEPAD_BUTTON_DOWN);
						var e = InputEvent();
						e.Kind = down ? .GamepadButtonDown : .GamepadButtonUp;
						// Pads are not bound to a window, so they are tagged with whichever
						// one has the focus.
						e.Window = mInput.FocusedWindow;
						e.Gamepad = pad.Index;
						e.PadButton = button;
						mInput.EmitEvent(e);
						pad.SetButton(button, down);
					}
				}

			case .SDL_EVENT_GAMEPAD_AXIS_MOTION:
				if (let pad = mInput.FindGamepadById((uint32)event.gaxis.which))
				{
					let axis = SDL3KeyMap.Axis((SDL_GamepadAxis)event.gaxis.axis);
					if (axis != .Count)
					{
						var e = InputEvent();
						e.Kind = .GamepadAxis;
						e.Window = mInput.FocusedWindow;
						e.Gamepad = pad.Index;
						e.PadAxis = axis;
						e.Value = (float)event.gaxis.value / 32767.0f;
						mInput.EmitEvent(e);
						// Not folded: the pad reads its axes live from SDL, so there is no
						// snapshot to update.
					}
				}

			default:
			}
		}
	}

	/// Asks the installed handler whether the main window may close. No handler means yes.
	public bool RequestMainWindowClose()
	{
		if (mCloseHandler == null)
			return true;
		return mCloseHandler();
	}

	/// A vetoed main window close does NOTHING: no event, no teardown. The application
	/// carries on and exits later on its own terms.
	private void HandleCloseRequested(uint32 id)
	{
		let main = mWindows.MainWindow;
		let isMain = (main != null) && (main.Id == id);

		if (isMain && !RequestMainWindowClose())
			return;

		mWindows.PushEvent(CloseEvent(id));

		// A secondary window closing is the application's business, delivered as an event.
		// The main one closing stops the shell.
		if (isMain)
		{
			main.Close();
			mRunning = false;
		}
	}

	private static WindowEvent CloseEvent(uint32 id) => SimpleEvent(.CloseRequested, id);

	private static WindowEvent SimpleEvent(WindowEventType type, uint32 id)
	{
		var e = WindowEvent();
		e.Type = type;
		e.WindowId = id;
		return e;
	}

	/// A trackpad's touch device: SDL reports its fingers as touches too, and its pinch as a
	/// gesture.
	private static bool IsTrackpad(SDL_TouchID touch)
	{
		let type = SDL3.SDL_GetTouchDeviceType(touch);
		return (type == .SDL_TOUCH_DEVICE_INDIRECT_ABSOLUTE) || (type == .SDL_TOUCH_DEVICE_INDIRECT_RELATIVE);
	}
}
