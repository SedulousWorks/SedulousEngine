using System;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Fonts;
using Sedulous.Fonts.TrueType;
using Sedulous.Fonts.HarfBuzz; // the shaper the editor's fonts get
using Sedulous.Fonts.Bidi; // mixed-direction lines in visual order
using Sedulous.Graphics;
using Sedulous.Profiler;
using Sedulous.Runtime.Client; // IApplicationHost
using Sedulous.VFS;
using Sedulous.GUI; // with GUI.Hosting's host, GUI.Docking's, GUI.Toolkit's and GUI.Code's sheets and elements
using Sedulous.Profiler.GUI; // its sheet and elements
using Sedulous.Editor.Core;

namespace Sedulous.Editor.App;

// EditorWindow: the editor's GUI on its main window. It
// owns the GUI host (the window's input, frames, renderer and picture baker), the fonts the
// editor's sheet names, the editor's own files (EditorResources) and the frame read from
// Data/Editor/Shell.xml, with its status bar (EditorStatusBar) and the toast host over its dock.
// Its look is the editor's sheet (Editor/editor.css over its tokens), the chosen density's sheet
// after it and a `:root` block of the user's inputs (the accent), then the user's theme overrides
// (a file in their data folder, so any token or rule is theirs to set), the scheme
// and less motion through the GUI's media; a change to those files on disk (the editor's
// development loop, or the user's overrides) applies at once.

/// An accent Preferences offers: its name and its fill.
struct EditorAccent
{
	public StringView Name;
	public StringView Fill;

	public this(StringView name, StringView fill)
	{
		Name = name;
		Fill = fill;
	}
}

/// A present mode Preferences offers, by the name the settings file keeps.
struct EditorPresentMode
{
	public StringView Name;
	public Sedulous.RHI.PresentMode Mode;

	public this(StringView name, Sedulous.RHI.PresentMode mode)
	{
		Name = name;
		Mode = mode;
	}
}

/// The user's appearance inputs (Preferences): the scheme, the accent, the density, less motion,
/// the UI scale and how the windows present. The defaults are the editor's. A class: it owns its text;
/// Set copies another.
class EditorLook
{
	/// The densities the editor's sheets give (Editor/density-<name>.css), in their order.
	public static readonly StringView[3] Densities = .("compact", "default", "comfortable");
	/// The accents Preferences offers, each a fill white text reads on (azure is the editor's).
	/// Any other #rrggbb is taken too.
	public static readonly EditorAccent[4] Accents = .(
		.("Azure", "#2f6fdf"),
		.("Violet", "#6d5bd8"),
		.("Teal", "#0f8a7e"),
		.("Magenta", "#b03d93"));

	public bool Dark = true;
	public String Accent = new .("#2f6fdf") ~ delete _; // azure
	/// compact, default or comfortable: Editor/density-<name>.css.
	public String Density = new .("compact") ~ delete _;
	public bool ReduceMotion = false;
	public float UiScale = 1.0f;
	public Sedulous.RHI.PresentMode PresentMode = .Fifo; // vsync

	/// The present modes Preferences offers, by the name the settings file keeps, in their order:
	/// vsync first, the default.
	public static readonly EditorPresentMode[3] PresentModes = .(
		.("vsync", .Fifo),
		.("mailbox", .Mailbox),
		.("immediate", .Immediate));

	/// The name the settings file keeps for `mode`; vsync's for a mode Preferences does not offer.
	public static StringView PresentModeName(Sedulous.RHI.PresentMode mode)
	{
		for (let entry in PresentModes)
		{
			if (entry.Mode == mode)
				return entry.Name;
		}
		return PresentModes[0].Name;
	}

	public void Set(EditorLook other)
	{
		if (other === this)
			return;
		Dark = other.Dark;
		Accent.Set(other.Accent);
		Density.Set(other.Density);
		ReduceMotion = other.ReduceMotion;
		UiScale = other.UiScale;
		PresentMode = other.PresentMode;
	}

	/// The look the user's settings ask for (null: none, the defaults); what they leave unset or
	/// name wrongly (a density with no sheet, an accent that is no colour) is the editor's default.
	public void ReadFrom(EditorUiSettings ui)
	{
		Set(scope EditorLook()); // the defaults, then what the settings say over them
		if (ui == null)
			return;
		Dark = ui.Scheme != "light";
		if (IsHexColor(ui.Accent))
			Accent.Set(ui.Accent);
		for (let density in Densities)
		{
			if (density == (StringView)ui.Density)
				Density.Set(density);
		}
		ReduceMotion = ui.ReduceMotion;
		UiScale = Math.Clamp(ui.UiScale, EditorUiSettings.MinUiScale, EditorUiSettings.MaxUiScale);
		for (let entry in PresentModes)
		{
			if (entry.Name == (StringView)ui.PresentMode)
				PresentMode = entry.Mode;
		}
	}

	/// The look into the user's settings, the section's other fields kept.
	public void StoreInto(EditorUiSettings ui)
	{
		ui.Scheme.Set(Dark ? "dark" : "light");
		ui.Accent.Set(Accent);
		ui.Density.Set(Density);
		ui.ReduceMotion = ReduceMotion;
		ui.UiScale = UiScale;
		ui.PresentMode.Set(PresentModeName(PresentMode));
	}

	/// Whether `text` is a colour as #rrggbb.
	public static bool IsHexColor(StringView text)
	{
		if ((text.Length != 7) || (text[0] != '#'))
			return false;
		for (int i = 1; i < 7; i++)
		{
			let c = text[i];
			if (!(((c >= '0') && (c <= '9')) || ((c >= 'a') && (c <= 'f')) || ((c >= 'A') && (c <= 'F'))))
				return false;
		}
		return true;
	}
}

class EditorWindow
{
	/// The keys the satellite libraries' widgets need, which a host binds once for its GUI (as it
	/// adds their sheets): the code editor's Return, Backspace, arrows and the rest are bound in its
	/// own key context, so without these a script page took typing and nothing else.
	public static void BindEditorWidgetKeys(Keymap keymap)
	{
		BindCodeEditorKeys(keymap);
	}

	/// How every editor window presents: in `mode` (Preferences' choice; vsync until the user's
	/// settings are read) with two swap chain images. A third image would hide a compositor late
	/// returning one, at a frame more of latency.
	public static RenderWindowDesc EditorRenderWindowDesc(Sedulous.RHI.PresentMode mode = .Fifo)
	{
		var desc = RenderWindowDesc();
		desc.PresentMode = mode;
		desc.BufferCount = 2;
		return desc;
	}

	/// The frame's markup and the editor's sheet, under the data root.
	public const String cFramePath = "Editor/Shell.xml";
	/// The editor's own folder under the data root, the one its resources watch for changes: the
	/// data root also holds the sample projects, whose files a sweep of the whole would walk.
	public const String cEditorFolder = "Editor";
	public const String cSheetPath = "Editor/editor.css";
	/// The user's theme overrides: the folder under their data folder, and the file in it.
	public const String cThemeFolder = "theme";
	public const String cThemeOverridesPath = "overrides.css";

	/// About once a second: a sweep is a walk of the editor's folder.
	private const float cSweepSeconds = 1.0f;

	// Close lets each go, in the order the GUI needs (the trees, the host, then what it
	// borrowed); the field cleanups find them gone.
	private String mDataRoot = new .() ~ delete _;
	private EditorLook mLook = new .() ~ delete _;
	/// Borrowed (the runtime host's).
	private GraphicsDevice mDevice = null;
	/// Borrowed (the runtime host's).
	private Sedulous.Graphics.RenderWindow mWindow = null;
	/// The shaders' mount.
	private NativeFileSystem mData = null ~ delete _;
	private VgShaderLibrary mShaders = null ~ delete _;
	private TrueTypeFontService mFonts = null ~ delete _;
	private EditorResources mResources = null ~ delete _;
	/// The user's overrides' folder; null: none.
	private EditorResources mTheme = null ~ delete _;
	private GuiHost mHost = null ~ delete _;
	/// References of ours (the tree holds its own).
	private SceneRoot mRoot = null ~ _?.ReleaseRef();
	private Node mFrame = null ~ _?.ReleaseRef();
	private ToastHost mToasts = null ~ _?.ReleaseRef();
	/// Over the window in place of the frame while shown (the project manager): a reference of
	/// ours, the tree holding its own.
	private Node mScreen = null ~ _?.ReleaseRef();
	/// Over the frame's items: it goes before the frame.
	private EditorStatusBar mStatus = null ~ delete _;
	/// The sheet again when the editor's files or the overrides change.
	private Effect mReload = null ~ delete _;
	private float mSinceSweep = 0.0f;

	public ~this()
	{
		Close();
	}

	/// Opens the GUI on the host's main window over the data root: the shaders, the fonts, the
	/// frame and the sheet, with the user's theme overrides from `themeFolder` (made if it is not
	/// there; empty: none). `look` is copied. False (logged, and nothing kept) when the window, the
	/// device, the shaders or the frame are missing; the editor then runs with no interface.
	public bool Open(IApplicationHost host, StringView dataRoot, EditorLook look, StringView themeFolder = default)
	{
		Close(); // opened again: the last GUI goes first
		let window = host.MainRenderWindow;
		if ((window == null) || (host.Graphics == null) || (host.Graphics.Raw == null) || (host.Shell == null))
		{
			GlobalLog(.Error, "Editor: no window or device: the editor runs without its interface");
			return false;
		}
		mWindow = window;
		mDevice = host.Graphics;
		mDataRoot.Set(dataRoot);
		mData = new NativeFileSystem(dataRoot);
		mShaders = new VgShaderLibrary();
		if (!mShaders.Load(mDevice.Raw, mData))
		{
			GlobalLog(.Error, "Editor: the GUI's shaders did not load from '{}'", dataRoot);
			Close();
			return false;
		}
		RegisterGuiElements();
		RegisterToolkitElements();
		RegisterCodeElements();
		RegisterProfilerElements();
		// Shaped by HarfBuzz and reordered by the bidirectional algorithm, installed before a font
		// loads so its atlas takes what shaping reaches.
		HarfBuzzShaping.Install();
		BidiAlgorithm.Install();
		mFonts = new TrueTypeFontService();
		mResources = new EditorResources(dataRoot, cEditorFolder);
		if (!themeFolder.IsEmpty)
		{
			// A place for the file the user writes (the data folder first, should it be new).
			CreateDirectory(PathParent(themeFolder, .. scope .()));
			CreateDirectory(themeFolder);
			mTheme = new EditorResources(themeFolder);
		}

		mHost = new GuiHost(mDevice, host.Shell, mFonts, mShaders.Set);
		{
			// A float in an OS window of its own: the runtime host's.
			let opener = new GuiHost.WindowOpener();
			opener.Open = new [=host, =this] (settings) => host.OpenWindow(settings, EditorRenderWindowDesc(mLook.PresentMode));
			opener.Close = new (opened) => host.CloseWindow(opened);
			mHost.SetWindowOpener(opener);
		}
		let styles = mHost.Styles;
		styles.ResourceProvider = mResources;
		mHost.Context.ResourceProvider = mResources;
		BindEditorWidgetKeys(mHost.Context.Keymap);
		styles.SetFontFaceLoader(new (face, source) => LoadFontFace(face, source));
		// The satellites' sheets over the widgets'.
		let theme = scope $"{Sedulous.GUI.Theme.DefaultThemeCSS}\n{DockingSheetCSS()}\n{ToolkitSheetCSS()}\n{CodeSheetCSS()}\n{ProfilerSheetCSS()}";
		let userAgent = scope StyleSheet();
		CSSParser.Parse(theme, "theme", userAgent);
		styles.UserAgentSheet = userAgent; // copied

		mRoot = new SceneRoot(mHost.Context);
		mFrame = LoadMarkup(cFramePath);
		if (mFrame == null)
		{
			GlobalLog(.Error, "Editor: the editor's frame ({}) did not load", cFramePath);
			Close();
			return false;
		}
		mRoot.AddChild(mFrame);
		mStatus = new EditorStatusBar(mFrame);
		mToasts = new ToastHost();
		ToastsInto(mFrame).AddChild(mToasts);
		SetLook(look);
		// The editor's own files or the user's overrides changed on disk: the sheet applies again.
		mReload = new Effect(new () =>
			{
				mResources.TrackChanges();
				if (mTheme != null)
					mTheme.TrackChanges();
				if (mFrame != null)
					ApplySheet();
			});
		mHost.AttachWindow(mWindow, mRoot);
		return true;
	}

	/// The look (copied): the sheets for the density, the accent as an input, the scheme and
	/// motion through the media, the UI scale through the host, and the present mode to every
	/// window, at once.
	public void SetLook(EditorLook look)
	{
		mLook.Set(look);
		if (mHost == null)
			return;
		mHost.UiScale = mLook.UiScale;
		mHost.Context.DarkScheme = mLook.Dark;
		mHost.Context.ReducedMotion = mLook.ReduceMotion;
		ApplySheet();
		ApplyPresentMode();
	}

	/// Presents each of `windows` in `mode`, their swap chains made again at once. Returns how many
	/// refused it (a surface without the mode, a driver without tearing); those go on as they were.
	public static int PresentWindowsIn(Span<Sedulous.Graphics.RenderWindow> windows, Sedulous.RHI.PresentMode mode)
	{
		var refused = 0;
		for (let window in windows)
		{
			if ((window != null) && !window.SetPresentMode(mode))
				refused++;
		}
		return refused;
	}

	/// Presents every window in the look's mode: the main one (attached to the GUI only once the
	/// frame is built, after the first look) and each floating panel's. New panels' windows are
	/// made in it by the opener.
	private void ApplyPresentMode()
	{
		let windows = scope System.Collections.List<Sedulous.Graphics.RenderWindow>();
		windows.Add(mWindow);
		let main = mWindow;
		mHost.ForEachWindow(scope [&] (window) =>
			{
				if (window !== main)
					windows.Add(window);
			});
		let refused = PresentWindowsIn(windows, mLook.PresentMode);
		if (refused > 0)
			GlobalLog(.Warning, "Editor: {} window(s) cannot present as '{}' on this device; they keep the mode they had",
				refused, EditorLook.PresentModeName(mLook.PresentMode));
	}

	/// The look in effect. The window's.
	public EditorLook Look => mLook;

	/// A file's text by its path under the data root (a code language's), appended; false when it
	/// is not there.
	public bool LoadText(StringView path, String outText) => (mResources != null) && mResources.LoadText(path, outText);

	/// A page's or a panel's markup by its path under the data root (Editor/...): a node with one
	/// reference, the caller's, or null (logged) when it does not load.
	public Node LoadMarkup(StringView path)
	{
		let text = scope String();
		if ((mHost == null) || !mResources.LoadText(path, text))
		{
			GlobalLog(.Error, "Editor: markup '{}' is not there", path);
			return null;
		}
		let loader = scope MarkupLoader(mHost.Context.ElementSet, null, mFonts);
		loader.SetDataModel(mHost.Context.Data);
		return loader.LoadFromString(text);
	}

	/// A toast over the dock, its severity the notice's; the same message again counts on the one
	/// shown. An error stays until it is dismissed, and so does one with an action (Open Folder on
	/// an export), its button running `action`; the rest go after five seconds. TAKES OWNERSHIP of
	/// `action`.
	public void ShowToast(NoticeKind kind, StringView message, StringView actionText = default, delegate void() action = null)
	{
		if (mToasts == null)
		{
			delete action;
			return;
		}
		PostNotice(mToasts, kind, message, actionText, action);
	}

	/// Posts a notice on `toasts` as ShowToast does: keyed by its message, so a repeat counts on
	/// the one shown rather than stacking another. TAKES OWNERSHIP of `action`.
	public static ToastId PostNotice(ToastHost toasts, NoticeKind kind, StringView message, StringView actionText = default,
		delegate void() action = null)
	{
		let request = scope ToastRequest();
		MakeToast(kind, message, actionText, request);
		if (action == null)
			return toasts.Post(request); // copied
		return toasts.Post(request, new [=action] (pressed) => { action(); } ~ delete action);
	}

	/// The toast a notice shows, into `outRequest`: its severity, the message as its title and its
	/// key; an error until closed, the rest five seconds; with an action's text, a button and no
	/// time out.
	public static void MakeToast(NoticeKind kind, StringView message, StringView actionText, ToastRequest outRequest)
	{
		switch (kind)
		{
		case .Success: outRequest.Severity = .Success;
		case .Warning: outRequest.Severity = .Warning;
		case .Error: outRequest.Severity = .Error;
		default: outRequest.Severity = .Info;
		}
		outRequest.Title = message;
		outRequest.Key = message;
		outRequest.Duration = (kind == .Error) ? 0.0f : 5.0f;
		if (!actionText.IsEmpty)
		{
			outRequest.AddAction("action", actionText, "");
			outRequest.Duration = 0.0f; // until closed: its button is there to be used
		}
	}

	/// Where the toasts stack in `frame`: over its dock (`frame-dock`), at its bottom right, so
	/// they sit above the status bar; the frame itself when it has no dock.
	public static Node ToastsInto(Node frame)
	{
		let dock = frame.FindElement("frame-dock");
		return (dock != null) ? dock : frame;
	}

	/// The status bar's message.
	public void SetStatus(StringView message)
	{
		if (mStatus != null)
			mStatus.SetMessage(message);
	}

	/// The status bar: its message, the job running, the agent; null with no interface. The
	/// window's.
	public EditorStatusBar StatusBar => mStatus;

	/// A screen over the whole window in place of the frame (the project manager); null puts the
	/// frame back. The window takes a reference of its own. Nothing with no interface.
	public void ShowScreen(Node screen)
	{
		if ((mRoot == null) || (mFrame == null))
			return;
		if (screen != null)
			screen.AddRef(); // first: the screen shown again is not let go below
		if (mScreen != null)
		{
			mScreen.RemoveFromParent();
			mScreen.ReleaseRef();
		}
		mScreen = screen;
		mFrame.Displayed = mScreen == null;
		if (mScreen != null)
			mRoot.AddChild(mScreen);
	}

	/// A screen shows in place of the frame.
	public bool ShowsScreen => mScreen != null;

	/// A frame's node by its id (the dock's host, the status bar's items); null when none is.
	/// The tree's.
	public Node FindById(StringView id) => (mFrame != null) ? mFrame.FindElement(id) : null;

	/// One frame: the editor's files swept for changes (about once a second), then the GUI.
	public void Update(float deltaTime)
	{
		if (mHost == null)
			return;
		mSinceSweep += deltaTime;
		if (mSinceSweep >= cSweepSeconds)
		{
			using (ProfileScope("Editor.Sweep"))
			{
				mSinceSweep = 0.0f;
				mResources.Poll();
				if ((mTheme != null) && mTheme.Poll())
					GlobalLog(.Information, "Editor: the theme overrides applied again ({})", cThemeOverridesPath);
			}
		}
		mHost.Update(deltaTime);
	}

	/// Draws the GUI into `frame`'s window (the main window and any float's).
	public void Render(ref FrameContext frame)
	{
		if (mHost != null)
			mHost.RenderWindow(ref frame);
	}

	/// Takes the GUI down, before the device goes: the frames in flight finish first, since the
	/// host's renderer and the shaders it draws with go.
	public void Close()
	{
		if ((mHost != null) && (mDevice != null) && (mDevice.Raw != null))
			mDevice.Raw.WaitIdle();
		DeleteAndNullify!(mReload);
		if ((mHost != null) && (mWindow != null))
			mHost.DetachWindow(mWindow);
		if (mScreen != null)
		{
			mScreen.ReleaseRef();
			mScreen = null;
		}
		if (mToasts != null)
		{
			mToasts.ReleaseRef();
			mToasts = null;
		}
		DeleteAndNullify!(mStatus);
		if (mFrame != null)
		{
			mFrame.ReleaseRef();
			mFrame = null;
		}
		if (mRoot != null)
		{
			mRoot.ReleaseRef();
			mRoot = null;
		}
		if (mHost != null)
		{
			// The GUI lets go of what it borrows from the window before it goes.
			mHost.Context.ResourceProvider = null;
			mHost.Styles.ResourceProvider = null;
		}
		DeleteAndNullify!(mHost);
		DeleteAndNullify!(mTheme);
		DeleteAndNullify!(mResources);
		DeleteAndNullify!(mFonts);
		DeleteAndNullify!(mShaders);
		DeleteAndNullify!(mData);
		mWindow = null;
		mDevice = null;
		mSinceSweep = 0.0f;
	}

	public bool IsOpen => mHost != null;
	/// The window's, as are the rest; null while closed.
	public GuiHost Host => mHost;
	public SceneRoot Root => mRoot;
	public EditorResources Resources => mResources;
	public TrueTypeFontService Fonts => mFonts;

	/// The sheet `look` makes from the editor's files, appended to `outSheet`: the editor's sheet,
	/// the density's after it (its sizes win), then a `:root` block of the inputs (the accent).
	public static void SheetFor(IResourceProvider resources, EditorLook look, String outSheet) => SheetFor(resources, look, null, outSheet);

	/// The same, then the user's overrides from `theme` (null: none), last so what they set wins.
	public static void SheetFor(IResourceProvider resources, EditorLook look, IResourceProvider theme, String outSheet)
	{
		resources.LoadText(cSheetPath, outSheet);
		let density = scope String();
		if (resources.LoadText(scope $"Editor/density-{look.Density}.css", density))
		{
			outSheet.Append('\n');
			outSheet.Append(density);
		}
		outSheet.AppendF("\n:root {{ --accent-input: {}; }}\n", look.Accent);
		let overrides = scope String();
		if ((theme != null) && theme.LoadText(cThemeOverridesPath, overrides))
		{
			outSheet.Append(overrides);
			outSheet.Append('\n');
		}
	}

	private void ApplySheet()
	{
		let text = SheetFor(mResources, mLook, mTheme, .. scope String());
		let sheet = scope StyleSheet();
		CSSParser.Parse(text, cSheetPath, sheet);
		mHost.Styles.StyleSheet = sheet; // copied
	}

	/// A face a sheet's @font-face names, from its file under the data root.
	private bool LoadFontFace(StringView face, StringView source)
	{
		var options = FontLoadOptions.ExtendedLatin();
		options.PixelHeight = 16.0f;
		options.LastCodepoint = 0x17F;
		if (mFonts.LoadFont(face, PathJoin(mDataRoot, source, .. scope String()), options) == .Success)
			return true;
		GlobalLog(.Error, "Editor: the @font-face {} ({}) did not load", face, source);
		return false;
	}
}
