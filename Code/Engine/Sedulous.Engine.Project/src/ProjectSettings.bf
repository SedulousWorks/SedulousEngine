using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Runtime;
using Sedulous.Settings;

namespace Sedulous.Engine.Project;

/// The shared, committed part of a project: the Project.xml payload.
///
/// Also the distribution manifest, which is the same shape without the editor's concerns.
/// It lives in the runtime rather than the editor so a shipping binary carries no editor
/// code to read the project it was built from.
///
/// A guid is the AUTHORITATIVE reference in every pair below and survives a rename or a
/// move; the string beside it is the readable mirror, and the fallback for a manifest
/// written before its guid existed.
///
/// A field marked [Setting] is one the Project Settings dialog and the MCP tools offer, on the
/// tab its category names (General, Startup, Audio, UI, Display, Quality, in the order first
/// named).
///
/// FIELD ORDER IS THE WIRE: the generator walks the declaration, so inserting a field in the
/// middle changes what existing manifests mean. Append, and bump the version when the shape
/// has to change. Version 10 dropped the old UI's theme and loading document (Engine.UI,
/// deleted); a version 9 manifest still reads, its keyed reader passing the two by. A field
/// dropped without a version bump is passed by the same way: nativeModule, the library path
/// of a game's native module, went when a game's native code became a package of the
/// project's (Plugins/<Name>), and a manifest that names one reads with the path dropped.
/// Version 11 dropped the scene pass's MSAA count, a quality level's now: a manifest of 9 or
/// 10 still reads, its count into MsaaSamplesBeforeLevels. Version 12 named the run behavior
/// for what it is: a manifest of 9 to 11 carries it as startupScript and startupScriptId, which
/// still read, and a manifest saved again writes the new keys alone. Version 13 is the one
/// particles left the engine at, for its official plugin: a manifest of 9 to 12 had them built in,
/// and reads with the plugin enabled (AfterRead), so nothing it did with them stops working.
/// Version 14 is the one terrain left at, its vegetation with it: a manifest of 9 to 13 reads
/// with the terrain plugin enabled the same way. Version 15 is navigation's: a manifest of 9 to 14
/// reads with the navigation plugin enabled. Version 16 is AngelScript's: a project of 9 to 15 had
/// it in the engine, and enables it as the editor opens it when it has AngelScript files, and no
/// other (EditorProject.EnableLanguagesInUse). Version 17 is physics': a manifest
/// of 9 to 16 had physics, with Jolt, in the engine, and reads with the physics and physics_jolt
/// plugins enabled. Version 18 is audio's: a manifest of 9 to 17 had audio, with miniaudio, in the
/// engine and its default bus layout here, and reads with the audio and audio_miniaudio plugins
/// enabled and the layout moved into audio's settings. Version 19 names the run behavior by its
/// language and key: a manifest of 9 to 18 carries its asset's id and path, the id read aside for
/// the editor to name by its key (RunBehaviorIdBeforeKeys) and the path read past.
[Serializable(19, true, 9)]
class ProjectSettings
{
	[Setting("Name", "General")]
	public String Name = new .() ~ delete _;
	/// The engine that last saved this project. Re-stamped on every save. Named for the WIRE
	/// KEY, which the generator derives from the field name.
	public String EngineVersion = new .() ~ delete _;

	[Setting("Default scene", "SceneDocument", "(none)", "Startup"), SettingSummary("Default scene")]
	public Guid DefaultSceneId;
	/// The default scene's source database path.
	public String DefaultScene = new .() ~ delete _;
	/// The run behavior's source database path a manifest before 19 carried beside its id: read
	/// past, never written.
	[Retired(19, "runBehavior"), Renamed(12, "startupScript")]
	public String RunBehaviorPathBeforeKeys = new .() ~ delete _;

	/// The input map bound at startup. Nil for none.
	[Setting("Default input map", "InputMapAsset", "(none)", "Startup"), SettingSummary("Input map")]
	public Guid DefaultInputMapId;
	/// The mixer layout a manifest of version 17 or before carried, before it was the audio
	/// plugin's setting: AfterRead moves it into audio's settings. Read from such a manifest alone
	/// and never written; nil when the manifest has none.
	[Retired(18, "defaultBusLayoutId")]
	public Guid BusLayoutBeforeAudioPlugin;
	/// What a manifest before 19 named the run behavior by: its asset's id, for the editor to name
	/// by its key. Never written; nil when the manifest has none.
	[Retired(19, "runBehaviorId"), Renamed(12, "startupScriptId")]
	public Guid RunBehaviorIdBeforeKeys;
	/// The run behavior (a class deriving from RunBehavior) the player and the Game tab start, by
	/// its key (a script's path within Code/, a native class's full name) and its language. Its
	/// cooked class is the one under the id the two make. An empty key: none.
	[Appended(19), Setting("Run behavior", null, "(none)", "Startup"), SettingBehavior("RunBehavior", "runBehaviorLanguage"), SettingSummary("Run behavior")]
	public String RunBehaviorClass = new .() ~ delete _;
	/// The run behavior's language, which its picker sets with it.
	[Appended(19), Setting("Run behavior language", "Startup")]
	public String RunBehaviorLanguage = new .() ~ delete _;
	/// The cooked font the game UI defaults to. Nil for the development fallback.
	[Setting("Default UI font", "FontAsset", "(built-in)", "UI"), SettingSummary("UI font")]
	public Guid DefaultUiFontId;

	/// The scene pass's MSAA count a manifest of version 10 or before carried, before the count
	/// was a quality level's: what the editor's upgrade gives the project's first level. Read
	/// from such a manifest alone and never written, so a copy of the settings carries none;
	/// nought when the manifest has none.
	[Retired(11, "renderMsaaSamples")]
	public uint32 MsaaSamplesBeforeLevels = 0;

	/// Cooked fonts the game UI loads BESIDE the default one, each its own family, which a
	/// label picks by `font-family` (a title face beside the body text). [Appended], so a
	/// manifest saved before it reads as none.
	[Appended, Setting("Other UI fonts", "FontAsset", "(none)", "UI")]
	public List<Guid> UiFontIds = new .() ~ delete _;

	/// The resolution the game DRAWS at, fitted into whatever shows it (the player's window,
	/// the editor's Game tab) by RenderFit. Nought on either axis draws at the output's own
	/// size, which is what a game that adapts to any size wants.
	[Appended, Setting("Render width", "Display"), Range(0, 16384, 1)]
	public uint32 RenderWidth = 0;
	[Appended, Setting("Render height", "Display"), Range(0, 16384, 1)]
	public uint32 RenderHeight = 0;
	/// How a fixed render resolution maps onto an output of another shape.
	[Appended, Setting("Render fit", "Display")]
	public FitMode RenderFit = .Letterbox;

	/// The player's window: its size (ignored by Borderless, which takes the display's), how
	/// it takes the screen, and whether the user may resize it. An export preset overrides
	/// these per platform.
	[Appended, Setting("Window width", "Display"), Range(1, 16384, 1)]
	public uint32 WindowWidth = 1280;
	[Appended, Setting("Window height", "Display"), Range(1, 16384, 1)]
	public uint32 WindowHeight = 720;
	[Appended, Setting("Window mode", "Display")]
	public WindowMode WindowMode = .Windowed;
	[Appended, Setting("Window resizable", "Display")]
	public bool WindowResizable = true;
	/// How the window presents. [Appended], so a manifest saved before it reads vsync.
	[Appended, Setting("Present mode", "Display")]
	public WindowPresentMode PresentMode = .Vsync;
	/// The shape the game is made for: Any takes the window's; Landscape or Portrait is
	/// presented turned on a window of the other shape (a landscape game on a phone held
	/// upright). An export preset overrides it per platform.
	[Appended, Setting("Orientation", "Display")]
	public ScreenOrientation Orientation = .Any;

	/// The engine GUI's cooked sheets, in order over its built in theme, each over those before
	/// it (a game's own over a shared one). Its fonts are the UI's. [Appended], so a manifest
	/// saved before it reads as none.
	[Appended, Setting("GUI sheets", "GuiStyleSheetAsset", "(none)", "UI")]
	public List<Guid> GuiStyleSheetIds = new .() ~ delete _;
	/// The size the game's screens (the screen GUI, outside any scene) are written for: they scale
	/// with the window as a reference-resolution canvas does, apart from the render resolution.
	/// Nought on either axis lays them out in the window's own pixels. [Appended].
	[Appended, Setting("Screen reference width", "UI"), Range(0, 16384, 1)]
	public uint32 GuiReferenceWidth = 0;
	[Appended, Setting("Screen reference height", "UI"), Range(0, 16384, 1)]
	public uint32 GuiReferenceHeight = 0;
	/// The cooked GUI document the player's boot splash shows through the engine GUI while the
	/// default scene loads, its progress the GUI's data value `bootProgress` (0 to 1). Nil for
	/// the engine's own loading screen. [Appended].
	[Appended, Setting("Loading screen", "GuiDocumentAsset", "(built-in)", "Startup")]
	public Guid GuiLoadingDocumentId;
	/// The plugins the project enables, in order, each with its platforms and settings. An entry
	/// whose plugin is missing is kept as read and written back unchanged. [Appended], so a
	/// manifest saved before it reads none.
	[Appended]
	public List<EnabledPlugin> Plugins = new .() ~ DeleteContainerAndItems!(_);

	/// The game's quality levels (Render Quality assets), in the order an options menu lists
	/// them, and the one it starts at where no export preset picks another (play-in-editor, a
	/// run from the project folder): nil is the list's last level, and a project with no list
	/// runs at the engine's own highest. An export preset picks its own among these.
	/// [Appended], so a manifest saved before them reads none.
	[Appended, Setting("Quality levels", "RenderQualityAsset", "(none)", "Quality")]
	public List<Guid> QualityLevelIds = new .() ~ delete _;
	[Appended, Setting("Default quality", "RenderQualityAsset", "(the last level)", "Quality")]
	public Guid DefaultQualityId;

	/// Folders outside the project its MCP tools work in (a game's sources beside it, "../Game"),
	/// relative to the project's folder. Listing one grants nothing by itself: a host lets its
	/// tools reach a listed folder only once the user has approved it for this project, a record
	/// kept in the user's data, never in the project. An export leaves the list out: it is the
	/// authoring machine's. [Appended], so a manifest saved before it reads none.
	[Appended, Setting("MCP folders", "General")]
	public List<String> McpFolders = new .() ~ DeleteContainerAndItems!(_);

	/// The entries of plugins turned off, kept with their platforms and settings so turning one
	/// on again brings its configuration back. Nothing loads or exports them. [Appended], so a
	/// manifest saved before it reads none.
	[Appended]
	public List<EnabledPlugin> DisabledPlugins = new .() ~ DeleteContainerAndItems!(_);

	/// The data version the manifest was read at: nought when it carried none (a type unregistered
	/// where it was written). Never written. A project open asks it whether to enable what an older
	/// project used (ReadBefore).
	[NotSerialized]
	public uint32 ReadDataVersion = 0;

	/// Whether the manifest was read at a version older than `version` (and recorded one).
	public bool ReadBefore(uint32 version) => (ReadDataVersion >= 9) && (ReadDataVersion < version);

	/// An engine system that became an official plugin, with the data version it left at.
	public struct FormerlyBuiltIn
	{
		public String Id;
		public uint32 LeftAt;

		public this(String id, uint32 leftAt)
		{
			Id = id;
			LeftAt = leftAt;
		}
	}

	private static FormerlyBuiltIn[?] sFormerlyBuiltIn = .(.("particles", 13), .("terrain", 14), .("navigation", 15),
		.("physics_jolt", 17), .("physics", 17), .("audio_miniaudio", 18), .("audio", 18));

	/// A script language that became an official plugin: its language id (its plugin's id), the
	/// data version it left at, and the extension of its source files (lowercase, no dot).
	public struct LanguageBecamePlugin
	{
		public String Id;
		public uint32 LeftAt;
		public String SourceExtension;

		public this(String id, uint32 leftAt, String sourceExtension)
		{
			Id = id;
			LeftAt = leftAt;
			SourceExtension = sourceExtension;
		}
	}

	/// A project read at an older version enables the ones whose files it has, and no other (the
	/// editor's project open does it). The extensions are written here because the languages'
	/// plugins, which know them, have not loaded when a project opens.
	private static LanguageBecamePlugin[?] sLanguagesBecamePlugins = .(.("angelscript", 16, "as"));
	public static Span<LanguageBecamePlugin> LanguagesBecamePlugins => sLanguagesBecamePlugins;

	/// Once read (the [Serializable] hook): a system that left the engine for an official plugin
	/// stays on in a project written before it left. Nought is a read with no version recorded,
	/// never an old one.
	public void AfterRead(uint32 readVersion)
	{
		ReadDataVersion = readVersion;
		for (let former in sFormerlyBuiltIn)
		{
			if ((readVersion >= 9) && (readVersion < former.LeftAt) && (FindPlugin(former.Id) == null))
			{
				let entry = new EnabledPlugin();
				entry.Id.Set(former.Id);
				Plugins.Add(entry);
			}
		}
		if (BusLayoutBeforeAudioPlugin.IsSet)
			MoveBusLayoutIntoAudio(BusLayoutBeforeAudioPlugin);
	}

	/// A project written before audio was a plugin kept its bus layout here: it becomes the audio
	/// plugin's setting (Sedulous.Audio.AudioSettings' defaultBusLayoutId), on an entry that has
	/// none of its own.
	private void MoveBusLayoutIntoAudio(Guid layout)
	{
		let audio = FindPlugin("audio");
		if ((audio == null) || !audio.Settings.IsEmpty)
			return;
		var id = layout;
		let text = id.ToString(.. scope .(), 'D'); // as the settings' serializer writes it
		let xml = scope $"<string name=\"defaultBusLayoutId\">{text}</string>";
		audio.Settings.AddRange(Span<uint8>((uint8*)xml.Ptr, xml.Length));
	}

	/// The project's entry for plugin `id`, or null when it enables no such plugin. BORROWED.
	public EnabledPlugin FindPlugin(StringView id)
	{
		for (let entry in Plugins)
		{
			if (entry.Id == id)
				return entry;
		}
		return null;
	}

	/// The entry kept for plugin `id` while it is turned off, or null. BORROWED.
	public EnabledPlugin FindDisabledPlugin(StringView id)
	{
		for (let entry in DisabledPlugins)
		{
			if (entry.Id == id)
				return entry;
		}
		return null;
	}

	/// Turns plugin `id` off: its entry moves to DisabledPlugins, settings and all, over any entry
	/// kept there for it before. False when the project enables no such plugin.
	public bool DisablePlugin(StringView id)
	{
		for (int i < Plugins.Count)
		{
			let entry = Plugins[i];
			if (entry.Id != id)
				continue;
			Plugins.RemoveAt(i);
			ForgetDisabledPlugin(entry.Id);
			DisabledPlugins.Add(entry);
			return true;
		}
		return false;
	}

	/// Turns plugin `id` on and answers its entry (BORROWED): the enabled one when there is one,
	/// else the entry kept when it was turned off (its settings back), else a new entry with
	/// defaults.
	public EnabledPlugin EnablePlugin(StringView id)
	{
		if (let entry = FindPlugin(id))
			return entry;
		for (int i < DisabledPlugins.Count)
		{
			let entry = DisabledPlugins[i];
			if (entry.Id != id)
				continue;
			DisabledPlugins.RemoveAt(i);
			Plugins.Add(entry);
			return entry;
		}
		let entry = new EnabledPlugin();
		entry.Id.Set(id);
		Plugins.Add(entry);
		return entry;
	}

	/// Drops the entry kept for plugin `id` while it was off, if any.
	public void ForgetDisabledPlugin(StringView id)
	{
		for (int i = DisabledPlugins.Count - 1; i >= 0; i--)
		{
			if (DisabledPlugins[i].Id != id)
				continue;
			delete DisabledPlugins[i];
			DisabledPlugins.RemoveAt(i);
		}
	}

	/// Whether `id` is one of the game's quality levels, the only ones a default or a preset may
	/// start at (an options menu offers the list alone).
	public bool IsQualityLevel(Guid id) => QualityLevelIds.Contains(id);

	/// The quality level the game starts at: the player's own choice (`saved`, a level the game
	/// saved for it) while it is still one of the game's levels, else the manifest's default (a
	/// dist's is its export preset's) while it is one, else the list's last. Nil when the game
	/// lists none, which runs at the engine's own highest level.
	public Guid StartupQuality(Guid saved)
	{
		if (saved.IsSet && IsQualityLevel(saved))
			return saved;
		if (DefaultQualityId.IsSet && IsQualityLevel(DefaultQualityId))
			return DefaultQualityId;
		return QualityLevelIds.IsEmpty ? Guid() : QualityLevelIds.Back;
	}

	/// Whether the game draws at a fixed resolution rather than at its output's size.
	public bool HasRenderResolution => (RenderWidth > 0) && (RenderHeight > 0);

	/// The player's window in a few words, appended: "1280 × 720, windowed", "1280 × 720,
	/// fullscreen", or "borderless, the display's size".
	public void WindowSummary(String outText)
	{
		if (WindowMode == .Borderless)
			outText.Append("borderless, the display's size");
		else
			outText.AppendF("{} × {}, {}", WindowWidth, WindowHeight, (WindowMode == .Fullscreen) ? "fullscreen" : "windowed");
	}

	/// Rewrites the readable path mirror from its guid (the default scene's), after a settings
	/// editor changed the guid. `pathOf` appends an asset's path, or nothing for a guid that names
	/// none.
	public void RefreshPathMirrors(delegate void(Guid id, String outPath) pathOf)
	{
		DefaultScene.Clear();
		if (DefaultSceneId.IsSet)
			pathOf(DefaultSceneId, DefaultScene);
	}
}
