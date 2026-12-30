using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Graphics; // RenderWindowDesc: the main window drawn pre-rotated
using Sedulous.Engine.DefaultApp;
using Sedulous.Engine.Run;
using Sedulous.Engine.GUI;
using Sedulous.Engine.Project;
using Sedulous.Engine.Render;
using Sedulous.Engine.Scene;
using Sedulous.Fonts.Resource;
using Sedulous.Input.Resource;
using Sedulous.Resource;
using Sedulous.Runtime;
using Sedulous.Runtime.Client;
using Sedulous.Scene;
using Sedulous.Settings;
using Sedulous.Script.Resource;
using Sedulous.VFS;
using Sedulous.VFS.Pak;
using Sedulous.Xml.Serialization;

namespace Sedulous.Player;

/// The generic game runner: a project with NO native game code at all.
///
/// The engine's subsystems, the project's content, and its default scene. Two layouts are
/// understood, and a staged distribution WINS where both are present, because a distribution
/// can sit inside the project tree it was built from.
///
/// The project's run behavior is launched before the scene, so a script can own boot
/// entirely: a project with no default scene and a running script has something to run.
class PlayerApplication : DefaultApplication
{
	private PlayerOptions mOptions;

	private ProjectSettings mSettings = new .() ~ delete _;
	/// The user's settings (the saved quality choice, the mixer's volumes): read once, every
	/// section kept, and written whole, so one section never overwrites another.
	private Settings mUserSettings = new .() ~ delete _;
	/// Offered to the subsystems, which read and write their own sections (the audio plugin's
	/// volumes).
	private ApplicationUserSettings mUserSettingsService = new .(mUserSettings) ~ delete _;

	/// The game's root: the project directory, or the mount the host gave.
	private IFileSystem mRoot = null ~ delete _;
	/// Distribution only.
	private PakFileSystem mPak = null ~ delete _;
	// Project mode only.
	private NativeFileSystem mContentMount = null ~ delete _;
	private NativeFileSystem mCookedMount = null ~ delete _;
	/// Of two records with one guid, which keeps it (the project's own over a plugin's).
	private ContentIdentityOrder mIdentityOrder = null ~ delete _;
	private delegate bool(StringView heldPath, StringView claimingPath) mKeepsIdentity = null ~ delete _;

	/// Project mode: the authored scenes.
	private ContentDatabase mSourceDb = null ~ delete _;
	/// The products, and a distribution's scenes too.
	private ContentDatabase mContentDb = null ~ delete _;
	/// Project mode: what the resources read, the products over the sources, so the authored
	/// records a factory reads (a prefab, never cooked) come from the sources. A distribution's
	/// pak holds everything, so it has none.
	private LayeredContentDatabase mResourceDb = null ~ delete _;
	/// BORROWED: whichever of the source and content databases scenes come from.
	private ContentDatabase mSceneDb = null;

	/// BORROWED: the scene subsystem owns it.
	private Scene mScene = null;

	// The boot splash and the asynchronous load behind it.
	private SceneLoadHandle mBootLoad = .();
	/// The splash on the GUI's overlay layer (null: none), with a reference of ours.
	private Sedulous.GUI.Node mGuiSplash = null;
	/// The engine's own splash's bar (in mGuiSplash); null for an authored one.
	private Sedulous.GUI.ProgressBar mSplashProgress = null;
	/// The SedulousEngine logo the default loading screen shows, built into the player so a
	/// game needs no file of it.
	private const String cEngineLogo = Compiler.ReadText("../../../Data/Branding/sedulous-logo.svg");
	private String mBootScenePath = new .() ~ delete _;
	private bool mBooting = false;

	/// The serializer factories the databases and the settings store hold. OWNED here,
	/// because a database keeps the one it was given for as long as it lives.
	private SerializerFactory mBinaryFactory
		= (new (stream, mode) => new BinarySerializerContext(stream, mode)) ~ delete _;
	private SerializerFactory mXmlFactory
		= (new (stream, mode) => new XmlSerializerContext(stream, mode)) ~ delete _;

	public this(PlayerOptions options)
	{
		mOptions = options;
		// The base owns the exit timer, so a smoke run and a --screenshot-exit run share one.
		SetExitAfterSeconds(options.ExitAfterSeconds);
	}

	private SerializerFactory MakeBinaryFactory() => mBinaryFactory;
	private SerializerFactory MakeXmlFactory() => mXmlFactory;

	// ==================== startup ====================

	/// The player draws everything through the frame's turn (the scene through its fit, its screens
	/// through the overlay view), so on a display that presents turned (a phone held away from its
	/// natural orientation) it draws pre-rotated and the display has no turning to do. A desktop's
	/// display presents as the window stands, and nothing changes there.
	public override RenderWindowDesc MainRenderWindow
	{
		get
		{
			var desc = RenderWindowDesc();
			desc.PreRotate = true;
			desc.PresentMode = mOptions.PresentMode;
			return desc;
		}
	}

	public override void OnStartup(IApplicationHost host)
	{
		if (!OpenProject(host))
			return;

		// The base builds the resource manager and the standard factories over this
		// database, and registers the product types with them.
		SetContentDatabase((mResourceDb != null) ? (IContentDatabase)mResourceDb : mContentDb);
		base.OnStartup(host);

		// The game GUI's text input: the player owns its window, so the GUI drives the platform's
		// text input on it as a text field's focus moves. An editor leaves this null, its own GUI
		// owning that there.
		if ((Gui != null) && (host.Shell != null))
			Gui.SetTextInputTarget(host.Shell.MainWindow);

		// The plugins the project enables that this player links (the engine's, and a project's
		// own player's packages), after the base startup so a part finds the engine's subsystems,
		// and before the first scene, whose components may be theirs.
		if (let plugins = CreatePluginHost(.Player))
		{
			ProjectPlugins.Load(plugins, mSettings, scope .());
			// The loaded project packages' Data/ over the data mount, off again with the plugin host.
			LayProjectPluginData(mOptions.ProjectDir, mSettings.Plugins);
		}
	}

	/// Opens whichever layout the project directory actually is. False means the run cannot
	/// continue, and it has already asked to exit.
	private bool OpenProject(IApplicationHost host)
	{
		if (mOptions.GameRoot != null)
		{
			mRoot = mOptions.GameRoot;
			mOptions.GameRoot = null;
		}
		else
		{
			mRoot = new NativeFileSystem(mOptions.ProjectDir);
		}

		// A distribution WINS when present: a staged one can sit inside a project tree.
		if ((mOptions.ContentPak != null) || mRoot.Exists(ProjectLayout.DistContentPak))
			return OpenDistribution(host);

		if (mRoot.Exists(ProjectLayout.ManifestFile))
			return OpenProjectTree(host);

		GlobalLog(.Error,
			"Player: '{}' is neither a project nor a distribution: it has no manifest and no content pak",
			mOptions.ProjectDir);
		host.RequestExit(1);
		return false;
	}

	private bool OpenDistribution(IApplicationHost host)
	{
		if (mOptions.ContentPak != null)
		{
			mPak = mOptions.ContentPak;
			mOptions.ContentPak = null;
		}
		else
		{
			let pakPath = scope String();
			PathJoin(mOptions.ProjectDir, ProjectLayout.DistContentPak, pakPath);
			mPak = new PakFileSystem(pakPath);
		}
		if (!mPak.IsValid
			|| (ProjectManifest.Load(mRoot, mSettings, ProjectLayout.DistManifestFile) case .Err))
		{
			GlobalLog(.Error, "Player: the distribution at '{}' is unreadable",
				mOptions.ProjectDir);
			host.RequestExit(1);
			return false;
		}

		mContentDb = new ContentDatabase(mPak, MakeBinaryFactory(),
			ProjectLayout.CookedAssetExtension);
		// The scenes live IN the pak, binary like every other product.
		mSceneDb = mContentDb;
		SetSceneDatabase(mSceneDb);

		GlobalLog(.Information, "Player: distribution mode, {} pak entries", mPak.EntryCount);
		return true;
	}

	private bool OpenProjectTree(IApplicationHost host)
	{
		if (ProjectManifest.Load(mRoot, mSettings) case .Err)
		{
			GlobalLog(.Error, "Player: the project manifest at '{}' is unreadable",
				mOptions.ProjectDir);
			host.RequestExit(1);
			return false;
		}

		let contentPath = scope String();
		PathJoin(mOptions.ProjectDir, ProjectLayout.ContentDir, contentPath);
		mContentMount = new NativeFileSystem(contentPath);
		// The enabled plugins' content, linked in as the editor links it (Plugins/<id>), so what the
		// game refers to of it is there; the player writes none of it.
		{
			let links = scope List<PluginContentLink>();
			defer { ClearAndDeleteItems!(links); }
			PluginContentLinks.Find(mOptions.ProjectDir, mSettings, FindDataRoot(.. scope .()), links);
			for (let link in links)
				mContentMount.Link(link.Path, link.Content, true);
		}

		let cookedPath = scope String();
		PathJoin(mOptions.ProjectDir, ProjectLayout.CookedDir, cookedPath);
		mCookedMount = new NativeFileSystem(cookedPath);

		mIdentityOrder = new ContentIdentityOrder(mSettings);
		mKeepsIdentity = new (held, claiming) => mIdentityOrder.Keeps(held, claiming);
		var scan = ContentScanOptions();
		scan.KeepsIdentity = mKeepsIdentity; // the project's own record answers
		mSourceDb = new ContentDatabase(mContentMount, MakeXmlFactory(),
			ProjectLayout.SourceAssetExtension, scan);
		mContentDb = new ContentDatabase(mCookedMount, MakeBinaryFactory(),
			ProjectLayout.CookedAssetExtension);
		// Read once, at start: the player is not an editor, and nothing here changes them.
		mResourceDb = new LayeredContentDatabase(mContentDb, mSourceDb);
		// The authored scenes, with the products (and the prefabs) coming through the resources.
		// A scene is never loaded through a reference, so scenes are read from the sources.
		mSceneDb = mSourceDb;
		SetSceneDatabase(mSceneDb);
		return true;
	}

	// ==================== launch ====================

	public override void OnLaunch(IApplicationHost host)
	{
		if (mSceneDb == null)
			return;
		if (host.Subsystems.GetSubsystem<SceneSubsystem>() == null)
			return;

		let instance = ResolveStartupScene(host);
		if ((instance == null) && !mOptions.SceneOverride.IsEmpty)
			return;

		ApplyProjectBindings(host);

		// The game's saves live beside the user's settings, the global store read before the game
		// launches.
		{
			let userData = scope String();
			GetUserDataDirectory(userData);
			let savesName = ProjectLayout.SavesFolderName(mSettings.Name, .. scope String());
			Instance.SetSavesFolder(PathJoin(userData, savesName, .. scope String()));
		}

		// The run behavior launches FIRST: its onStart() may load the first level itself, and
		// a startup scene, when the manifest names one, loads behind it. The player's one run
		// plays one session, from here to OnExit.
		Instance.Start();
		LoadAndStartRunBehavior();

		if (instance != null)
			BeginBootScene(host, instance);
		else if (RunBehaviorRunning)
			GlobalLog(.Information, "Player: no startup scene; the run behavior owns boot");
		else
			GlobalLog(.Information,
				"Player: no startup scene resolved, and no run behavior to own boot, so nothing is running");
	}

	/// The manifest's run behavior: its cooked class, under the id its language and key make,
	/// bound from the content database. None is fine; one that does not resolve is an error the
	/// run survives.
	private void LoadAndStartRunBehavior()
	{
		if (mSettings.RunBehaviorClass.IsEmpty || (Resources == null))
			return;
		let scriptId = BehaviorKeys.BehaviorClassId(mSettings.RunBehaviorLanguage, mSettings.RunBehaviorClass);
		let scriptClass = Resources.Bind<BehaviorClass>(scriptId).Get;
		if (scriptClass == null)
		{
			GlobalLog(.Error, "Player: the run behavior {} '{}' was not found among the cooked code", mSettings.RunBehaviorLanguage, mSettings.RunBehaviorClass);
			return;
		}
		StartRunBehavior(scriptClass);
	}

	/// A script loaded level gets the player's full activation: a camera, then the base's
	/// start and simulation. The load's scene is the run's current one from here.
	protected override void ApplyLoadedSceneActivation(Scene scene)
	{
		EnsureCameraOn(scene);
		base.ApplyLoadedSceneActivation(scene);
		mScene = scene;
	}

	/// The override first, then the manifest's identifier, which survives a rename, then its
	/// path mirror.
	private Instance ResolveStartupScene(IApplicationHost host)
	{
		if (!mOptions.SceneOverride.IsEmpty)
		{
			let instance = mSceneDb.GetInstanceByPath(mOptions.SceneOverride);
			// An EXPLICIT scene that did not resolve is a user error, unlike an absent
			// default, which simply means there is none.
			if (instance == null)
			{
				GlobalLog(.Error, "Player: the requested scene '{}' did not resolve",
					mOptions.SceneOverride);
				host.RequestExit(1);
			}
			return instance;
		}

		if (mSettings.DefaultSceneId != Guid())
		{
			if (let instance = mSceneDb.GetInstance(mSettings.DefaultSceneId))
				return instance;
		}

		if (!mSettings.DefaultScene.IsEmpty)
			return mSceneDb.GetInstanceByPath(mSettings.DefaultScene);

		return null;
	}

	/// Everything the project asked the engine for: the input map, the multisampling, and the GUI's
	/// fonts and sheets (the audio plugin applies its mix itself as the run starts).
	private void ApplyProjectBindings(IApplicationHost host)
	{
		BindInputMap();
		LoadUserSettings();
		// The subsystems read and write their own sections through the service.
		host.Subsystems.RegisterService<ApplicationUserSettings>(mUserSettingsService);
		ApplyQuality(host);
		ApplyPresentMode(host);
		BindGuiFontsAndSheets();
		// The resolution the game draws at, fitted into whatever window it got.
		SetRenderResolution(mSettings.RenderWidth, mSettings.RenderHeight, mSettings.RenderFit);
		SetOrientation(mSettings.Orientation); // presented turned on a window of the other shape
	}

	/// The project's default map, onto the PRIMARY instance's own runtime. Unset or
	/// unresolved binds no actions at all.
	private void BindInputMap()
	{
		if ((Input == null) || (mSettings.DefaultInputMapId == Guid()) || (Resources == null))
			return;

		let map = Resources.Bind<InputMapResource>(mSettings.DefaultInputMapId).Get;
		if (map == null)
		{
			GlobalLog(.Warning, "Player: the default input map did not resolve");
			return;
		}

		Instance.SetInputMap(map.Map);
		GlobalLog(.Information, "Player: input map bound, {} set(s)", map.Map.Sets.Count);
	}

	/// The quality level the game starts at (the player's saved choice, else its export
	/// preset's, else the project's), set before the first scene: its MSAA count, antialiasing
	/// and tiers over what the scenes ask for. The subsystem clamps the count per view to what the
	/// device can do (2x is 1x on WebGPU). A game that lists no levels runs at the engine's own
	/// highest. The run offers the levels to its scripts (RenderQuality): a choice plays at once
	/// and is kept for the next run.
	private void ApplyQuality(IApplicationHost host)
	{
		let render = host.Subsystems.GetSubsystem<RenderSubsystem>();
		if (render == null)
			return;
		var start = QualityLevels.Offer(Instance.Quality, mSettings, Resources, QualityLevels.Saved(mUserSettings));
		// --quality: this run's level by its label, for measuring a level or trying it; a label the
		// game does not offer leaves the start as it was.
		if (!mOptions.QualityOverride.IsEmpty)
		{
			let asked = Instance.Quality.Find(mOptions.QualityOverride);
			if (asked != Guid())
				Instance.Quality.CurrentId = start = asked;
			else
				GlobalLog(.Warning, "Player: --quality '{}': the game offers no level of that label", mOptions.QualityOverride);
		}
		let quality = (start != Guid()) ? Resources.Bind<RenderQualityLevel>(start).Get : null;
		if (quality != null)
		{
			render.SetQuality(quality.Values);
			GlobalLog(.Information, "Player: quality level '{}' ({}x MSAA)", quality.Values.Label, quality.Values.MsaaSamples);
		}
		else
		{
			GlobalLog(.Information, "Player: quality: the engine's own highest ({}x MSAA)", render.Quality.MsaaSamples);
		}
		Instance.Quality.SetOnChoose(new [=this, =render] (id) =>
			{
				let chosen = (Resources != null) ? Resources.Bind<RenderQualityLevel>(id).Get : null;
				if (chosen == null)
					return;
				render.SetQuality(chosen.Values);
				QualityLevels.Keep(mUserSettings, id);
				SaveUserSettings();
				GlobalLog(.Information, "Player: quality level '{}' chosen", chosen.Values.Label);
			});
	}

	/// How the window presents: --present-mode for this run, else the player's saved choice, else
	/// the project's (an export preset's in a dist). The run offers the modes to its scripts
	/// (Display): a choice presents at once and is kept for the next run.
	private void ApplyPresentMode(IApplicationHost host)
	{
		let display = Instance.Display;
		let start = DisplayModes.StartupPresentMode(mSettings, DisplayModes.Saved(mUserSettings), mOptions.PresentModeOverride);
		if (!mOptions.PresentModeOverride.IsEmpty && (start != (StringView)mOptions.PresentModeOverride))
			GlobalLog(.Warning, "Player: --present-mode '{}': no mode has that name (vsync, mailbox or immediate)", mOptions.PresentModeOverride);
		DisplayModes.Offer(display, start);
		let window = host.MainRenderWindow;
		if (window != null)
		{
			if (PresentModes.Find(start, let mode) && (window.PresentMode != mode) && !window.SetPresentMode(mode))
				GlobalLog(.Warning, "Player: the window cannot present as '{}'", start);
			display.CurrentMode = PresentModes.Name(window.PresentMode);
		}
		GlobalLog(.Information, "Player: present mode '{}'", display.CurrentMode);
		display.SetOnChoose(new [=this, =host] (name) =>
			{
				let shown = host.MainRenderWindow;
				if (!PresentModes.Find(name, let mode) || ((shown != null) && !shown.SetPresentMode(mode)))
				{
					GlobalLog(.Warning, "Player: the window cannot present as '{}'; it keeps the mode it had", name);
					return false;
				}
				DisplayModes.Keep(mUserSettings, name);
				SaveUserSettings();
				GlobalLog(.Information, "Player: present mode '{}' chosen", name);
				return true;
			});
	}

	/// The user's settings file, read once: <userdata>/<project>.user.settings.xml. Absent on a
	/// first run.
	private void LoadUserSettings()
	{
		QualityUserSettings.RegisterAll();
		DisplayUserSettingsTypes.RegisterAll();
		let dataDir = scope String();
		GetUserDataDirectory(dataDir);
		let userFs = scope NativeFileSystem(dataDir);
		let fileName = scope String();
		UserSettingsFileName(fileName);
		let stream = userFs.Open(fileName, .Read);
		if (stream == null)
			return;
		defer delete stream;
		if (mUserSettings.Load(stream, MakeXmlFactory()) case .Err)
			GlobalLog(.Warning, "Player: the user settings did not read; the defaults stand");
	}

	/// Writes the user's settings whole, every section.
	private void SaveUserSettings()
	{
		let dataDir = scope String();
		GetUserDataDirectory(dataDir);
		CreateDirectory(dataDir);
		let userFs = scope NativeFileSystem(dataDir);
		let buffer = scope MemoryStream();
		if (mUserSettings.Save(buffer, MakeXmlFactory()) case .Err)
			return;
		let fileName = scope String();
		UserSettingsFileName(fileName);
		if (userFs.Save(fileName, buffer.Bytes) case .Ok)
			PersistUserData();
	}

	/// The engine GUI: the project's fonts (the default and the others, each a family) and its
	/// sheets, in order. The default is a cooked font; unset or unresolved leaves the GUI's built in
	/// font, WHICH A DISTRIBUTION DOES NOT HAVE: a distributed game needs it bound for any text.
	private void BindGuiFontsAndSheets()
	{
		if ((Gui == null) || (Resources == null))
			return;

		// A hold per font bound: the GUI's font service points into each product.
		let owners = scope List<SharedObject>();
		defer { for (let owner in owners) owner.Release(); }
		Font defaultFont = null;
		if (mSettings.DefaultUiFontId != Guid())
		{
			let proxy = Resources.Bind<Font>(mSettings.DefaultUiFontId);
			owners.Add(new ResourceHold(proxy.Handle));
			defaultFont = proxy.Get;
			if (defaultFont != null)
				GlobalLog(.Information, "Player: default UI font bound");
			else
				GlobalLog(.Warning, "Player: the default UI font did not resolve");
		}
		else
			GlobalLog(.Information, "Player: the project names no default UI font; game UI text draws with the built-in font");
		let others = scope List<Font>();
		for (let id in mSettings.UiFontIds)
		{
			let proxy = Resources.Bind<Font>(id);
			if (let font = proxy.Get)
			{
				others.Add(font);
				owners.Add(new ResourceHold(proxy.Handle));
			}
			else
				GlobalLog(.Warning, "Player: UI font {} did not resolve", id);
		}
		Gui.SetFonts(defaultFont, others, owners);
		Gui.SetStyleSheets(mSettings.GuiStyleSheetIds);
		Gui.SetScreenReference(mSettings.GuiReferenceWidth, mSettings.GuiReferenceHeight);
	}

	/// Pushes the splash, then loads the scene BEHIND it, with the update driving both.
	private void BeginBootScene(IApplicationHost host, Instance instance)
	{
		mBootScenePath.Clear();
		instance.GetPath(mBootScenePath);

		PushSplash();

		mBootLoad = Instance.LoadSceneAsync(instance, Resources);

		if (mBootLoad.Failed)
		{
			PopSplash();
			GlobalLog(.Error, "Player: the scene '{}' failed to load", mBootScenePath);
			host.RequestExit(1);
			return;
		}

		mBooting = true;
		// Painted once before the first pump, so the splash is on screen immediately.
		DriveSplash(0.0f);
	}

	// ==================== the frame ====================

	public override void OnUpdate(IApplicationHost host, float deltaTime)
	{
		base.OnUpdate(host, deltaTime);

		if (mBooting)
			DriveBoot(host);
	}

	private void DriveBoot(IApplicationHost host)
	{
		DriveSplash(mBootLoad.Progress);
		if (!mBootLoad.IsComplete)
			return;

		mBooting = false;
		let activated = Instance.ActivateLoadedScene(ref mBootLoad);
		PopSplash();

		if (activated == null)
		{
			GlobalLog(.Error, "Player: the scene '{}' failed to activate", mBootScenePath);
			host.RequestExit(1);
			return;
		}

		mScene = activated;
		EnsureCameraOn(mScene);
		mScene.Start();
		mScene.SetSimulationEnabled(true);
		SetPrimaryScene(mScene);

		GlobalLog(.Information, "Player: running the scene '{}'", mBootScenePath);
	}

	public override void OnExit(IApplicationHost host)
	{
		StopRunBehavior();
		Instance.Stop(); // its session ends: whatever follows the run's lifecycle hears it
		SetPrimaryScene(null);
		if (mScene != null)
			mScene.Stop();
		// The run's scenes go now, while the subsystems are alive; mScene was one of them.
		base.OnExit(host);
		mScene = null;
	}

	public override void OnShutdown(IApplicationHost host)
	{
		// The subsystems have shut down, each putting its own into the user's settings (the
		// audio plugin's volumes): written whole, beside the rest.
		host.Subsystems.UnregisterService<ApplicationUserSettings>();
		SaveUserSettings();

		// Releases the products while the device is still alive.
		base.OnShutdown(host);
	}

	private void UserSettingsFileName(String outName)
	{
		outName.Set(mSettings.Name.IsEmpty ? "project" : mSettings.Name);
		outName.Append(".user.settings.xml");
	}

	// ==================== scene helpers ====================

	/// A scene with no camera renders nothing at all, which looks like a broken build rather
	/// than an unfinished one, so one is added and the omission is said out loud.
	private void EnsureCameraOn(Scene scene)
	{
		if (scene == null)
			return;

		let cameras = scene.GetSystem<CameraComponentManager>();
		if (cameras == null)
			return;

		var hasCamera = false;
		cameras.ForEach(scope [&] (component, owner) => { hasCamera = true; });
		if (hasCamera)
			return;

		GlobalLog(.Warning, "Player: the scene has no camera, so a default one is added");

		let entity = scene.CreateEntity("PlayerCamera");
		var transform = Transform();
		transform.Position = .(8.0f, 6.0f, 10.0f);
		transform.Rotation = Quaternion.FromAxisAngle(.(0, 1, 0), 0.675f)
			* Quaternion.FromAxisAngle(.(1, 0, 0), -0.42f);
		scene.SetLocalTransform(entity, transform);
		cameras.Add(entity);
	}

	// ==================== the boot splash ====================

	/// The engine GUI's splash, when the project names one (GuiLoadingDocumentId): on the GUI's
	/// overlay layer, its progress the GUI's data value `bootProgress`. False when there is none
	/// or it does not resolve, and the engine's own shows instead.
	private bool PushGuiSplash()
	{
		if ((Gui == null) || (mSettings.GuiLoadingDocumentId == Guid()) || (Resources == null))
			return false;

		let document = Resources.Bind<Sedulous.GUI.Resources.GuiDocument>(mSettings.GuiLoadingDocumentId).Get;
		if (document == null)
		{
			GlobalLog(.Warning, "Player: the GUI loading screen did not resolve; the engine's own shows");
			return false;
		}
		SetBootProgress(0.0f);
		mGuiSplash = Gui.PushOverlay(document);
		return mGuiSplash != null;
	}

	private void SetBootProgress(float progress)
	{
		Gui.GuiContext.Data.Set("bootProgress", Variant.Create((double)progress));
	}

	private void PushSplash()
	{
		if (PushGuiSplash() || (Gui == null))
			return;

		// None authored: the engine's own, with its logo.
		let screen = GuiLoadingScreen.Build(cEngineLogo);
		mGuiSplash = screen.Root;
		mSplashProgress = screen.Progress;
		Gui.PushOverlay(mGuiSplash);
	}

	private void PopSplash()
	{
		if (mGuiSplash != null)
		{
			if (Gui != null)
				Gui.RemoveOverlay(mGuiSplash);
			mGuiSplash.ReleaseRef();
			mGuiSplash = null;
		}
		mSplashProgress = null;
	}

	private void DriveSplash(float progress)
	{
		if ((mGuiSplash == null) || (Gui == null))
			return;
		if (mSplashProgress != null)
			mSplashProgress.Value = progress; // the engine's own
		else
			SetBootProgress(progress);
	}
}
