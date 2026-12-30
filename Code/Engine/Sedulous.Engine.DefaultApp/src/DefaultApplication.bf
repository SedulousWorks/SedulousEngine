using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.VFS;
using Sedulous.Engine.Animation;
using Sedulous.Engine.Run;
using Sedulous.Engine.GUI;
using Sedulous.Engine.Input;
using Sedulous.Engine.Net;
using Sedulous.Engine.Render;
using Sedulous.Engine.Scene;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Script.Facades;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Graphics;
using Sedulous.Image;
using Sedulous.Net.Manager;
using Sedulous.Net.Replication;
using Sedulous.Profiler;
using Sedulous.Profiler.Capture;
using Sedulous.Resource;
using Sedulous.Run;
using Sedulous.Runtime;
using Sedulous.Runtime.Client;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Shell;
using Sedulous.RHI;
using Sedulous.Render;
using Sedulous.Input;
using Sedulous.RHI.Capture;

namespace Sedulous.Engine.DefaultApp;

/// An opinionated application base that registers the standard engine subsystems.
///
/// A game wanting the batteries included engine derives from this and adds its own in
/// Configure, calling the base first; a game wanting only its own implements the application
/// interface directly and links none of this.
///
/// It lives in its OWN library precisely so the base client never pulls the engine subsystems
/// in, and it registers ALL of them, so subsystem registration has one home rather than one
/// per entry point.
///
/// It also owns the GAME SCRIPT lifecycle: the run host wiring, the facade surface, the
/// backends, the per context configurator, the load facade and the script tick.
class DefaultApplication : IApplication, ISceneObserver, IPluginDomainObserver
{
	/// BORROWED: stable for the application's lifetime.
	private IApplicationHost mHost = null;

	private SceneSubsystem mScenes = null;
	private RenderSubsystem mRender = null ~ delete _;
	/// Offered to the subsystems (the audio plugin reads the project's bus layout through it).
	private ApplicationResources mResourcesService = new .() ~ delete _;
	private InputSubsystem mInput = null ~ delete _;
	/// None without graphics.
	private AnimationSubsystem mAnimation = null;
	/// OWNED, like the other REGISTERED subsystems: the context drives one it did not create
	/// and never frees it.
	/// The engine's GUI, beside the UI while both live. OWNED and REGISTERED, as the UI is.
	private GuiSubsystem mGui = null ~ delete _;

	/// The live runs (every ApplicationRun), handed to the subsystem manager for every subsystem.
	/// Made in Configure; declared before the instances so it
	/// outlives them and hears each one go.
	private RunRegistry mRuns = null ~ delete _;
	/// Names the extra instances' runs ("Game 2", ...).
	private uint32 mRunsMade = 1;
	/// The primary running game, which every application level operation targets.
	private ApplicationRun mInstance = new .() ~ delete _;
	private List<ApplicationRun> mExtraInstances = new .() ~ DeleteContainerAndItems!(_);

	private String mDataRootOverride = new .() ~ delete _;
	private String mDataRoot = new .() ~ delete _;
	/// OWNED: the layered mount over the data root, resolved once in Configure or given by the
	/// host (SetDataFileSystem); null when the host gave its own layered mount (SetDataLayers).
	private IFileSystem mDataMount = null ~ delete _;
	/// The data mount every consumer of engine data is handed: the plugins' Data/ laid over the
	/// data root. mDataMount's, or the host's (BORROWED then).
	private LayeredFileSystem mDataLayers = null;
	/// The project packages' layers, taken off with the plugin host.
	private List<String> mProjectDataLayers = new .() ~ DeleteContainerAndItems!(_);
	/// What CreatePluginHost hands the process's plugin host, which goes before them.
	private ClientServices mClientServices = new .() ~ delete _;
	private EnginePluginServices mEnginePluginServices = null ~ delete _;
	/// The process's plugin host. Declared after what it borrows, so it goes first.
	private PluginHost mPlugins = null ~ delete _;

	/// OWNED only when this application made it. Embedded in a larger host it BORROWS one,
	/// and then the host pumps it.
	private ResourceManager mOwnedResources = null ~ delete _;
	private ResourceManager mBorrowedResources = null;
	/// BORROWED: what the resources this application makes read. A LayeredContentDatabase (a
	/// game run from its project folder: its cooked products over its sources) is given the
	/// manager's predicate while the manager lives, so the authored records its factories read
	/// (a prefab) come from beneath.
	private IContentDatabase mContentDatabase = null;
	/// BORROWED: where a scene id resolves for a script's Run.LoadSceneAsync. The content
	/// database unless the host names another, the player's authored source database say.
	private IContentDatabase mSceneDatabase = null;
	/// The runtime script surface, populated once from the root; every run binds it.
	/// Registered with ScriptSurfaces once populated, so the plugins' Engine parts put their own
	/// types on it.
	private ScriptSurface mScriptSurface = new .() ~ { ScriptSurfaces.Unregister(_); delete _; };

	private NetworkStartup mNetStartup = .();

	/// `Save` to scripts outside every run (the editor's Simulate): every fallback read, nothing
	/// written, rather than a fault on a missing service. On the application's services, since no
	/// subsystem sits beside RunSaves' owner (ApplicationRun, a run); a run's own comes first.
	private SavesFacade mIdleSaves = new .(null) ~ delete _;
	/// What a run's own code loads resources through: this application's manager, whichever it is
	/// at the call.
	private ResourceSource mResourceSource ~ delete _;
	/// The resolution the game draws at, fitted into the window by mRenderFit; nought draws at
	/// the window's size. With it, the pointer the game and its screen UI read is in render
	/// pixels (mFittedInput).
	private uint32 mRenderWidth = 0;
	private uint32 mRenderHeight = 0;
	private FitMode mRenderFit = .Letterbox;
	private FittedInputSource mFittedInput = null ~ delete _;
	private ScreenOrientation mOrientation = .Any;
	/// The window's safe area is less than the window (a phone's bars, its camera's cutout): the
	/// game's frame is fitted into it, and the pointer through that fit.
	private bool mInset = false;
	/// The window's units are not its pixels (a scaled display): the pointer, which arrives in
	/// units, goes through the fit, which scales it to pixels.
	private bool mScaledPointer = false;

	// ---- screenshots ----
	private ScreenshotCapture mScreenshot = new .() ~ delete _;
	/// OWNED: the setter takes the reference.
	private ScreenshotOptions mScreenshotOptions = new .() ~ delete _;
	/// The frames FinishFrame saw, which is what --screenshot-frame counts.
	private uint64 mRenderedFrames = 0;
	/// Of the --screenshot run: --screenshot-count frames, then done.
	private uint32 mScreenshotsTaken = 0;
	private bool mScreenshotExitPending = false;
	/// The P key armed the profiler, for the rest of the run.
	private bool mProfilerArmedByKey = false;
	/// --profile-overlay: the overlay shown from the start, once the UI is up.
	private bool mProfilerOverlayAtStart = false;
	/// Made on first show (F3, --profile-overlay, Run.SetProfilerOverlay).
	private ProfilerOverlayHost mProfilerOverlay ~ delete _;
	/// OnStartup installed the global profiler, so OnShutdown takes it down.
	private bool mInstalledProfiler = false;
	private float mExitAfterSeconds = 0.0f;
	/// --profile-capture: seconds to capture from the start, begun once the profiler is installed.
	private double mProfileCaptureSeconds = 0.0;
	private float mRunSeconds = 0.0f;

	// ==================== accessors ====================

	public ApplicationRun Instance => mInstance;
	/// The live runs (null before Configure); also on the subsystem manager, for subsystems. A
	/// run the application does not make (an editor scene page's) joins them here.
	public RunRegistry Runs => mRuns;
	/// The primary instance's scene group: a scene created here renders.
	public SceneManager PrimaryScenes => mInstance.Scenes;

	public InputSubsystem Input => mInput;
	/// The engine's GUI: its screen tier, its components, `Gui` in scripts.
	public GuiSubsystem Gui => mGui;
	public NetworkManager Net => mInstance.NetEndpoint;

	public ResourceManager Resources =>
		(mBorrowedResources != null) ? mBorrowedResources : mOwnedResources;

	/// A preset role entered at startup. None leaves it offline, which is the default.
	public void SetNetworkStartup(NetworkStartup startup) => mNetStartup = startup;

	// ---- screenshots ----

	/// Captures the next presented frame of the main window to `path` as a PNG. F11 does
	/// this with a timestamped name in the working directory; --screenshot does it at a
	/// chosen frame. The write lands one frame later, the GPU having to finish the copy
	/// first.
	public void CaptureScreenshot(StringView path) => mScreenshot.Request(path);

	/// The --screenshot flags, from ScreenshotOptions.FromArguments: capture at frame N or
	/// after S seconds, optionally exiting once written. Takes ownership.
	public void SetScreenshotOptions(ScreenshotOptions options)
	{
		delete mScreenshotOptions;
		mScreenshotOptions = options;
	}

	/// Exits the host after this many seconds of updates, nought never. The player's
	/// --exit-after.
	public void SetExitAfterSeconds(float seconds) => mExitAfterSeconds = seconds;

	/// A profile capture of the first `seconds` of the run, to <user-data>/profiles (as F9
	/// takes one of the next five); nought takes none.
	public void SetProfileCaptureSeconds(double seconds) => mProfileCaptureSeconds = seconds;

	/// Shows the profiler overlay once the GUI is up (the player's --profile-overlay, the web
	/// page's ?profile-overlay). F3 toggles it at any time.
	public void SetProfilerOverlayAtStart(bool shown) => mProfilerOverlayAtStart = shown;

	/// The overlay host, made on first use over the global profiler; it shows on this app's GUI.
	/// Whether the host exists at all: OnShutdown takes it down with the GUI it drew on, so
	/// nothing of it outlives that GUI's element tables.
	public bool HasProfilerOverlay => mProfilerOverlay != null;

	public ProfilerOverlayHost ProfilerOverlay
	{
		get
		{
			if (mProfilerOverlay == null)
				mProfilerOverlay = new ProfilerOverlayHost(HasGlobalProfiler() ? GlobalProfiler() : null);
			return mProfilerOverlay;
		}
	}

	/// An explicit data root, which beats the discovery walk. The player fills this from
	/// --data-root; set it before Configure or it is too late to matter.
	public void SetDataRoot(StringView path) => mDataRootOverride.Set(path);

	/// The data mount itself, made by the host, for engine data that is not a folder (an
	/// Android app's, under its APK's assets/Data, read in place). Set it before Configure; the
	/// application TAKES OWNERSHIP. No data root is resolved then, and DataRoot stays empty.
	public void SetDataFileSystem(IFileSystem mount)
	{
		if (mDataMount != mount)
			delete mDataMount;
		mDataMount = mount;
	}

	/// A layered data mount the host made and keeps (the editor reads its own files through the
	/// same one), BORROWED: plugin packages are laid on it. Set it before Configure; no data root
	/// is resolved then.
	public void SetDataLayers(LayeredFileSystem mount) => mDataLayers = mount;

	/// Where engine data was found, empty when it was not.
	public StringView DataRoot => mDataRoot;
	/// The engine facade surface every script in this app binds against; the editor's
	/// script page browses and completes over it. Borrowed.
	public ScriptSurface ScriptSurface => mScriptSurface;

	/// The mount over that root, the plugins' Data/ laid over it, which is what every consumer of
	/// engine data is handed.
	public IFileSystem DataFileSystem => mDataLayers;
	/// The same mount, for laying a package over it.
	public LayeredFileSystem DataLayers => mDataLayers;

	/// The process's plugin host, for `role`: over this app's subsystem manager, checking plugins
	/// against this engine's version, and given what this app offers its plugins (the client
	/// services, its host and data mount, and the engine's service for Engine parts). One per
	/// process, OWNED by the app: the caller adds the plugins compiled in and enables the
	/// project's. A host made before is unloaded and replaced (the editor makes one per open
	/// project). The app destroys it in OnShutdown, so no plugin outlives the subsystems it added
	/// to, and an app overriding OnShutdown calls this one. Null before Configure. BORROWED.
	public PluginHost CreatePluginHost(HostRole role)
	{
		if (mHost == null)
			return null; // not configured yet: there is no host or data mount to offer
		DestroyPluginHost(); // one per process
		let plugins = new PluginHost(mHost.Subsystems, role, Sedulous.Engine.Project.EngineVersion.String);
		mClientServices.Host = mHost;
		mClientServices.Data = mDataLayers;
		if (mEnginePluginServices == null)
		{
			mEnginePluginServices = new .();
			mEnginePluginServices.SetObserver(this); // the plugins' factories follow their domains
		}
		plugins.Provide(mClientServices); // a new host has enabled nothing: both are accepted
		mEnginePluginServices.Attach(plugins);
		mPlugins = plugins;
		return plugins;
	}

	/// Unloads the process's plugins and destroys their host (nothing when there is none).
	public void DestroyPluginHost()
	{
		if (mPlugins == null)
			return;
		mPlugins.Unload();
		DeleteAndNullify!(mPlugins);
		for (let id in mProjectDataLayers)
			if (mDataLayers != null)
				mDataLayers.RemoveLayer(id);
		ClearAndDeleteItems!(mProjectDataLayers);
	}

	/// Lays the `Data/` folder of each project package `enabled` names that the plugin host loaded
	/// over the data mount, under the plugin's id, so a file it holds is read at the path it would
	/// have under the data root. Called after the project's plugins load; they come off again with
	/// the plugin host (DestroyPluginHost). The packages the binary links are laid in Configure. A
	/// package whose Data/ holds a file already in the mount is not laid, and that is logged
	/// naming both.
	public void LayProjectPluginData(StringView projectDir, List<EnabledPlugin> enabled)
	{
		if ((mPlugins == null) || (mDataLayers == null) || projectDir.IsEmpty)
			return;
		for (let entry in enabled)
		{
			if (entry.Path.IsEmpty || !mPlugins.IsLoaded(entry.Id) || mDataLayers.HasLayer(entry.Id))
				continue;
			let folder = PathJoin(PathJoin(projectDir, entry.Path, .. scope .()), "Data", .. scope .());
			if (PluginData.Lay(mDataLayers, entry.Id, folder) && mDataLayers.HasLayer(entry.Id))
				mProjectDataLayers.Add(new .(entry.Id));
		}
	}

	/// The process's plugin host, or null when none is made. BORROWED.
	public PluginHost Plugins => mPlugins;

	/// A data-root-relative path as an absolute one, for the few things that take a path
	/// rather than a mount: a cooked output database, a model a loader opens itself.
	public void DataPath(StringView relative, String outPath) =>
		Sedulous.VFS.DataPath(mDataRoot, relative, outPath);

	/// Hands over a manager this application does NOT own, which is what an editor embedding
	/// it does.
	public void SetResourceManager(ResourceManager borrowed)
	{
		mBorrowedResources = borrowed;
		if (mGui != null)
			mGui.SetResourceManager(Resources); // the GUI's documents, sheets and images by guid
		PointSpawnersAtScenes();
	}

	public void SetContentDatabase(IContentDatabase database)
	{
		mContentDatabase = database;
	}

	/// Every composed scene's spawn system pointed at the app's resources, which its prefabs
	/// load through. When they change, the scenes that already exist follow (an editor's,
	/// across a project close or switch), not only those composed after: one left pointing at a
	/// closed project's manager would spawn from freed memory.
	private void PointSpawnersAtScenes()
	{
		if (mScenes == null)
			return;
		mScenes.ForEachScene(scope (scene) =>
			{
				if (let spawner = scene.GetSystem<PrefabSpawnSystem>())
					spawner.SetSource(Resources);
			});
	}
	/// The database scene ids resolve in for script driven loads; the content database when
	/// none is named. A game run from its project folder names its sources here while its
	/// content database is its cooked one over them, which lets no scene through.
	public void SetSceneDatabase(IContentDatabase database)
	{
		mSceneDatabase = database;
	}
	public IContentDatabase SceneDatabase => (mSceneDatabase != null) ? mSceneDatabase : mContentDatabase;

	/// Attaches a borrowed manager AFTER startup, registering the standard factories on it.
	public void AttachResourceManager(ResourceManager borrowed, IApplicationHost host)
	{
		mBorrowedResources = borrowed;
		if (borrowed != null)
			RegisterStandardFactories(borrowed, host);
		if (mGui != null)
			mGui.SetResourceManager(Resources);
		PointSpawnersAtScenes();
	}

	public void SetPrimaryScene(Scene scene) => mInstance.SetScene(scene);
	public Scene PrimaryScene => mInstance.GetScene();

	// ==================== configuration ====================

	/// The main window's render configuration. Declared here rather than left to the
	/// interface's default, because an interface default is reachable only through the
	/// interface: a subclass could not override it.
	public virtual RenderWindowDesc MainRenderWindow => .();

	public virtual void Configure(IApplicationHost host)
	{
		mHost = host;
		// The runs: the primary instance first, extra ones as CreateInstance makes them; every
		// subsystem finds them through the subsystem manager.
		mRuns = new RunRegistry();
		mRuns.Add(mInstance);
		host.Subsystems.SetRunManager(mRuns);
		// The current resource manager, for subsystems that read the project's content themselves
		// (the audio plugin's bus layout): a getter, as the manager changes with the project.
		delete mResourcesService.Current;
		mResourcesService.Current = new () => Resources;
		host.Subsystems.RegisterService<ApplicationResources>(mResourcesService);

		// The data root is resolved ONCE, here, and mounted. Nothing below the application
		// knows where it is, only what it reads relative to it. A mount the host gave is used
		// as it is, with no root to resolve.
		if (mDataLayers != null)
		{
			GlobalLog(.Information, "DefaultApplication: data root: the layered mount the host gave");
			ResolveDataRoot(mDataRootOverride, mDataRoot); // for DataPath; the mount is the host's
		}
		else if (mDataMount != null)
		{
			GlobalLog(.Information, "DefaultApplication: data root: the mount the host gave");
		}
		else
		{
			ResolveDataRoot(mDataRootOverride, mDataRoot);
			if (mDataRoot.IsEmpty)
			{
				// The mount still points at where a dist would keep it, so every miss on the way
				// out names the place rather than reading as an unexplained absence.
				GlobalLog(.Error,
					"DefaultApplication: no data root, so there are no engine shaders and no built in font. Put Data beside the executable, or pass {} <dir>.",
					cDataRootArgument);
				PathJoin(GetExecutableDirectory(.. scope String()), "Data", mDataRoot);
				host.RequestExit(1);
			}
			mDataMount = new NativeFileSystem(mDataRoot);
		}
		if (mDataLayers == null)
		{
			// Plugin packages lay their Data/ over the root: in a source checkout each linked
			// plugin's package.
			let layered = new LayeredFileSystem(mDataMount, "the data root");
			PluginData.LayOwn(layered, mDataRoot);
			mDataMount = layered;
			mDataLayers = layered;
		}

		EngineScriptSurface.Populate(mScriptSurface);
		ScriptSurfaces.Register(mScriptSurface);
		mScenes = host.Subsystems.AddSubsystem<SceneSubsystem>();
		// The assembly blueprint: every registered manager's scene is built from the FULL
		// composition, which is the single source of truth.
		// TAKES OWNERSHIP, so nothing here keeps a reference to free a second time.
		mScenes.SetComposition(EngineSceneComposition.Build());
		// The run's scene group lives on the instance, so it is registered here to tick on
		// the context's lane.
		mScenes.RegisterManager(mInstance.Scenes);
		// A script's Spawn reaches the content through the scene's spawn system, which only
		// the app can point at the database and the manager.
		mScenes.RegisterObserver(this, .SystemsReady);

		let graphics = host.Graphics;
		if ((graphics != null) && (graphics.Raw != null))
		{
			mRender = new RenderSubsystem(graphics.Raw, graphics.FramesInFlight, mDataLayers);
			host.Subsystems.RegisterSubsystem<RenderSubsystem>(mRender);
			// Camera views draw plain meshes from retained mesh scenes (unless --no-mesh-scene),
			// which see a reload through whichever resource manager the app has at the time.
			mRender.SetMeshSceneResources(new () => Resources);
			mRender.MeshScenes = mMeshScenesAtStart;

			// Drives skeletal animation off the scene tick, and needs the render managers.
			mAnimation = host.Subsystems.AddSubsystem<AnimationSubsystem>();
		}

		// Scripting: the run's surface. The COMPLETE runtime surface, from the composition root,
		// never a hand picked subset: a list kept here would drift. A script language is a plugin,
		// whose backend registers as the host loads it.
		let scripts = host.Subsystems.AddSubsystem<BehaviorSubsystem>();
		scripts.Configure = new (runtime) =>
			{
				runtime.Bind(mScriptSurface);
				for (let p in runtime.Problems)
					GlobalLog(.Warning, scope $"Script: {p}");
				ClearAndDeleteItems!(runtime.Problems);
				// The services a script reaches by handle are found by type as it calls: its run
				// host's, its run's, then the application's, which each subsystem offers itself.
			};
		host.Subsystems.RegisterService(mIdleSaves);
		if (mResourceSource == null)
			mResourceSource = new .(new () => Resources);
		host.Subsystems.RegisterService(mResourceSource);
		// The scene facades' drawer.
		DebugFacade.Renderer = mRender;
		WireInstanceScripting(mInstance, host);

		// The net subsystem injects the replication managers into every scene so authored
		// network components work, and OWNS the per frame transport pump, over the runs'
		// endpoints (it finds the runs on the subsystem manager).
		host.Subsystems.AddSubsystem<NetworkSubsystem>();

		mInput = new InputSubsystem((host.Shell != null) ? host.Shell.Input : null);
		host.Subsystems.RegisterSubsystem<InputSubsystem>(mInput);
		// Every run's action runtime reaches the GUI's consumption and touch guide through the runs.
		// The primary instance reads the shell's devices by default, which is the player's
		// path; an editor tab overrides this to its own gated source.
		mInstance.SetInputSource(mInput.ShellSource);

		// The engine's GUI: every game has it (its screen tier, its components, `Gui` in its
		// scripts).
		mGui = new GuiSubsystem(mDataLayers);
		host.Subsystems.RegisterSubsystem<GuiSubsystem>(mGui);
		// Its prompts name the game's bindings: the primary instance's runtime, which the game runs on.
		mGui.SetPromptRuntime(mInstance.InputRuntime);

		// Each instance owns its OWN endpoint and goes online at runtime through the facade,
		// so there is no application owned socket. The primary carries the prefab spawn
		// resolver and the optional startup preset; an extra gets the resolver when created.
		mInstance.Network.SetSpawnResolverFactory(new () => MakeSpawnResolver());
		ApplyNetworkStartup(mInstance);
	}

	// ==================== instances ====================

	/// An ADDITIONAL running game, which is what several games in flight at once needs, and
	/// what an in editor dedicated server is when headless.
	public ApplicationRun CreateInstance(bool headless = false)
	{
		if ((mScenes == null) || (mHost == null))
			return null;

		let instance = new ApplicationRun();
		mRunsMade++;
		instance.SetName(scope $"Game {mRunsMade}");
		if (mRuns != null)
			mRuns.Add(instance); // it leaves the registry as it is destroyed (ReleaseInstance)
		instance.Headless = headless;

		mScenes.RegisterManager(instance.Scenes);
		instance.Network.SetSpawnResolverFactory(new () => MakeSpawnResolver());

		if (mInput != null)
			instance.SetInputSource(GameInputSource);
		WireInstanceScripting(instance, mHost);

		mExtraInstances.Add(instance);
		return instance;
	}

	// ==================== the game script ====================

	/// An instance's run host wired like the subsystem's own, and the instance's `Run`
	/// verbs backed by this app: scene ids resolve in the scene database, a load's scene
	/// gets the app's activation, and an exit reaches the host.
	private void WireInstanceScripting(ApplicationRun instance, IApplicationHost host)
	{
		if (let scripts = host.Subsystems.GetSubsystem<BehaviorSubsystem>())
			scripts.ConfigureHost(instance.RunHost);
		instance.SetSceneLoader(new (sceneId) =>
			{
				let db = SceneDatabase;
				let sceneInstance = (db != null) ? db.GetInstance(sceneId) : null;
				if (sceneInstance == null)
				{
					var failed = SceneLoadHandle();
					failed.Failed = true;
					return failed;
				}
				return instance.LoadSceneAsync(sceneInstance, Resources);
			});
		instance.SetExitRequest(new (code) => host.RequestExit(code));
		// Run.SetProfilerOverlay / Run.ProfilerAvailable: this app's overlay, the one F3
		// toggles. In ShippingRelease it shows nothing and reads unavailable; the calls stay.
		instance.SetProfilerOverlay(new (shown) =>
			{
				if (mGui == null)
					return;
				if (shown)
					ProfilerOverlay.Show(mGui);
				else if (mProfilerOverlay != null)
					mProfilerOverlay.Hide();
			}, new () =>
			{
#if SHIPPING
				return false;
#else
				return (mGui != null) && HasGlobalProfiler();
#endif
			});
		instance.SetSceneActivationPolicy(new (scene) => ApplyLoadedSceneActivation(scene));
	}

	/// What a scene gets the moment a script driven load lands: started and simulating.
	/// A player seeds a camera first, so a script loaded level renders.
	protected virtual void ApplyLoadedSceneActivation(Scene scene)
	{
		if (scene == null)
			return;
		scene.Start();
		scene.SetSimulationEnabled(true);
	}

	/// Launches the game script on the primary instance: a class with `onStart()`,
	/// `onUpdate(dt)`, `onStop()` and `on<Event>` handlers, all optional. The CALLER resolves
	/// where the class comes from, the manifest's startup script for the player. A fault
	/// stops the script, not the game.
	public bool StartRunBehavior(BehaviorClass scriptClass) => mInstance.StartRunBehavior(scriptClass);
	public void StopRunBehavior() => mInstance.StopRunBehavior();
	public bool RunBehaviorRunning => mInstance.RunBehaviorRunning;

	public void ReleaseInstance(ApplicationRun instance)
	{
		if ((instance == null) || (instance === mInstance))
			return;

		let at = mExtraInstances.IndexOf(instance);
		if (at < 0)
			return;

		// Destroy whatever scenes are left, with the aware subsystems notified: before the manager
		// is unregistered, which takes away the uninstaller that tells them.
		instance.Scenes.Clear();
		if (mScenes != null)
			mScenes.UnregisterManager(instance.Scenes);
		mExtraInstances.RemoveAt(at);
		// Its sound, its screens and its Audio end with it: its run's end reaches every subsystem.
		let runId = instance.Id;
		delete instance;
		// Its Gui after every runtime it made.
		if (mGui != null)
			mGui.EndRunScripts(runId);
	}

	/// The primary first, then every extra.
	private void ForEachInstance(delegate void(ApplicationRun instance) fn)
	{
		fn(mInstance);
		for (let instance in mExtraInstances)
			fn(instance);
	}

	// ==================== lifecycle ====================

	public virtual void OnStartup(IApplicationHost host)
	{
		// An application gets a profiler, so the P key below has a CPU tree to print.
		//
		// The profiler is an installable global rather than an always-live singleton, which
		// is the better shape for a tool or a test that wants none - but nothing was
		// installing one, so HasGlobalProfiler was false in every sample and half of
		// DumpProfileOnRequest could never run. An application is exactly the case that
		// should have one.
		if (!HasGlobalProfiler())
		{
			InitGlobalProfiler(new Profiler(), true);
			mInstalledProfiler = true;
		}
#if !SHIPPING
		if (mProfileCaptureSeconds > 0.0)
			StartProfileCapture(mProfileCaptureSeconds);
#endif

		RegisterProductTypes();

		let graphics = host.Graphics;
		if ((graphics != null) && (graphics.Raw != null) && (mGui != null))
			mGui.EnsureRenderReady(graphics.Raw, (int32)graphics.FramesInFlight);

		if ((mBorrowedResources == null) && (mContentDatabase != null))
		{
			// The host's task pool, so a factory that supports it decodes off the main thread
			// without holding the frame's workers; with none, loads are synchronous.
			mOwnedResources = new ResourceManager(mContentDatabase, host.Tasks);
			// What nothing has held for a while is released; the scenes say what they use.
			mOwnedResources.SetUnusedFrames(ResourceManager.cApplicationUnusedFrames);
			Sedulous.Scene.Scene.HoldResources(mOwnedResources);
			if (let layered = mContentDatabase as LayeredContentDatabase)
			{
				let resources = mOwnedResources;
				layered.SetFallthrough(new [=resources] (storedTypeName) => resources.ReadsAuthoredRecord(storedTypeName));
			}
		}
		PointSpawnersAtScenes();

		let resources = Resources;
		if ((mGui != null) && mProfilerOverlayAtStart)
			ProfilerOverlay.Show(mGui);
		if (mGui != null)
			mGui.SetResourceManager(resources); // the GUI's documents, sheets and images by guid
		// A headless or content free application attaches one later, or never.
		if (resources == null)
			return;

		RegisterStandardFactories(resources, host);
	}

	/// Nothing by default: a subclass hooks the moment the engine is up and the project can
	/// start being read.
	public virtual void OnLaunch(IApplicationHost host) {}

	/// Leaving play: the runs' games and scenes go while the subsystems they live in are alive.
	/// The player's host shuts the subsystems down next and calls OnShutdown after that, so
	/// scene teardown there reached physics, audio and the rest after they had gone. An app
	/// overriding this calls this one.
	public virtual void OnExit(IApplicationHost host)
	{
		TearDownRuns();
	}

	/// Every run's game script told it exits, then every run's scenes stopped and gone.
	/// Idempotent: OnExit does it in the player, and OnShutdown again for the editor, which
	/// calls that before it shuts its runtime's subsystems down and never calls OnExit.
	protected void TearDownRuns()
	{
		// Every game script's onStop() before its scenes go.
		ForEachInstance(scope (instance) => instance.StopRunBehavior());
		ForEachInstance(scope (instance) => instance.Scenes.Clear());
	}

	public virtual void OnUpdate(IApplicationHost host, float deltaTime)
	{
#if !SHIPPING
		if (mMeasureFrames > 0)
			MeasureStep(host);
#endif
		// A back button nothing in the game handled (no GUI used it, no action binds it) is the
		// platform's: a phone puts the app in the background.
		if ((mGui != null) && mGui.BackUnhandled && (host.Shell != null))
			host.Shell.PassBackToPlatform();
		// A screenshot recorded last frame: the GPU has run that frame by now for any slot the
		// host reuses, but not necessarily this one, and a screenshot is a one off, so wait
		// for everything, then map, write, and honour --screenshot-exit.
		if (mScreenshot.Recorded)
		{
			let graphics = host.Graphics;
			if ((graphics != null) && (graphics.Raw != null))
			{
				graphics.Raw.WaitIdle();
				let written = scope Image();
				mScreenshot.Complete(graphics.Raw, written).IgnoreError();
			}
			if (mScreenshotExitPending)
				host.RequestExit(0);
		}

		mRunSeconds += deltaTime;
		if (mRender != null)
			mRender.TimeSeconds = mRunSeconds; // the WIND sway's clock
		if ((mExitAfterSeconds > 0.0f) && (mRunSeconds >= mExitAfterSeconds))
			host.RequestExit(0);

		// Finish the async loads FIRST, so this frame's spawns and ticks see ready
		// resources. Only the manager this application OWNS is pumped: embedded in a larger
		// host it borrows one, and that host pumps it, so pumping here as well would double
		// pump it.
		if (mOwnedResources != null)
		{
			mOwnedResources.Pump();
			// Once a frame, as the editor does for its own: products a reload replaced, and those
			// nothing has held for a while, go.
			mOwnedResources.CollectGarbage();
		}

		let contextScale = host.Subsystems.TimeScale;

		// Every instance, the primary and any extras. Their input was evaluated as the frame
		// began (the input subsystem drives every run's), so a tick sees this frame's keys.
		ForEachInstance(scope (instance) =>
			{
				// Activate any load that finished, which is why this follows the pump.
				instance.PumpLoads();
				// The game script sees this frame's input, and the bus drains after it with
				// no script call active.
				instance.TickScript(deltaTime, contextScale);
				instance.DrainRunEvents();
			});

		DumpProfileOnRequest(host);
		ProfileCaptureOnRequest(host);
		ProfilerOverlayOnRequest(host);
		CaptureOnRequest(host);
	}

	/// F9: a capture of the next five seconds, to <user-data>/profiles (a .aeprofile, the
	/// profile stream, and a .json beside it for Perfetto).
	private void ProfileCaptureOnRequest(IApplicationHost host)
	{
#if !SHIPPING
		let shell = host.Shell;
		let input = (shell != null) ? shell.Input : null;
		let keyboard = (input != null) ? input.Keyboard : null;
		if ((keyboard != null) && keyboard.IsKeyPressed(.F9))
			StartProfileCapture(5.0);
#endif
	}

	/// F3: the profiler overlay on and off; and while it shows, the frames that ended since
	/// reach it before the GUI draws.
	private void ProfilerOverlayOnRequest(IApplicationHost host)
	{
		let shell = host.Shell;
		let input = (shell != null) ? shell.Input : null;
		let keyboard = (input != null) ? input.Keyboard : null;
		if ((keyboard != null) && keyboard.IsKeyPressed(.F3) && (mGui != null))
			ProfilerOverlay.Toggle(mGui);
		if (mProfilerOverlay != null)
			mProfilerOverlay.Refresh();
	}

	private void StartProfileCapture(double seconds)
	{
		if (!HasGlobalProfiler())
			return;
		let folder = GetUserDataDirectory(.. scope .());
		folder.Append("/profiles");
		if (CaptureRecorder.Process.Start(GlobalProfiler(), seconds, folder))
			GlobalLog(.Information, "Profiler: capturing {} seconds to {}", seconds, folder);
	}

	/// Press F11 for a timestamped PNG in the working directory.
	private void CaptureOnRequest(IApplicationHost host)
	{
		let shell = host.Shell;
		let input = (shell != null) ? shell.Input : null;
		let keyboard = (input != null) ? input.Keyboard : null;

		if ((keyboard == null) || !keyboard.IsKeyPressed(.F11))
			return;

		CaptureScreenshot(scope $"screenshot_{DateTime.Now.Ticks}.png");
	}

	/// The last thing a frame does before the host presents it: records the armed screenshot
	/// copy off the backbuffer, which is in the RenderTarget state and is left there. The
	/// base OnRenderWindow calls it; a subclass that overrides OnRenderWindow calls it at its
	/// end, after its last draw into the backbuffer.
	protected void FinishFrame(IApplicationHost host, ref FrameContext frame)
	{
		mRenderedFrames++;
		// The --screenshot run: from the due frame, one file a frame until --screenshot-count
		// are taken (each recorded here and written by the next frame's update, before this
		// records the next), and --screenshot-exit only after the last.
		if (mScreenshotOptions.Requested && (mScreenshotsTaken < mScreenshotOptions.Count)
			&& ((mScreenshotsTaken > 0) || mScreenshotOptions.Due(mRenderedFrames, mRunSeconds)))
		{
			mScreenshot.Request(mScreenshotOptions.PathFor(mScreenshotsTaken, .. scope .()));
			mScreenshotsTaken++;
			mScreenshotExitPending = mScreenshotOptions.ExitAfter
				&& (mScreenshotsTaken == mScreenshotOptions.Count);
		}

		if (!mScreenshot.Armed)
			return;

		let graphics = host.Graphics;
		if ((graphics == null) || (graphics.Raw == null) || (frame.Encoder == null)
			|| (frame.Window == null))
		{
			return; // stays armed for a frame that has a backbuffer
		}

		let recorded = mScreenshot.Record(graphics.Raw, frame.Encoder, frame.Backbuffer,
			frame.Window.Swap.Format, frame.Width, frame.Height, .RenderTarget, 0, 0, frame.PreRotation);
		if (!recorded && mScreenshotExitPending)
			host.RequestExit(1); // asked for a file that cannot be produced: the exit code says so
	}

	/// Press P for the previous frame's processor scope tree and the per pass timings.
	///
	/// A subclass overriding the update calls the base to keep this, and the timings are read
	/// after a stall, which is fine for something asked for by hand.
	private void DumpProfileOnRequest(IApplicationHost host)
	{
		let shell = host.Shell;
		let input = (shell != null) ? shell.Input : null;
		let keyboard = (input != null) ? input.Keyboard : null;

		if ((keyboard == null) || !keyboard.IsKeyPressed(.P))
			return;

		if (HasGlobalProfiler())
		{
			// The profiler records only while something watches it: the first press arms it for
			// the rest of the run, and each press prints the newest frame.
			if (!mProfilerArmedByKey)
			{
				GlobalProfiler().Arm();
				mProfilerArmedByKey = true;
				Console.WriteLine("Profiler armed; press P again for a frame.");
				return;
			}
			// The newest frame, its GPU passes included once they have arrived (a frame or two
			// late).
			let report = scope String();
			GlobalProfiler().BuildReport(report);
			Console.WriteLine(report);
		}
	}

	/// The game draws at `width` x `height`, fitted into the window by `fit` (the bars black),
	/// and its screen UI lays out at that size and draws crisp at the window's; its pointer
	/// reads in render pixels. Nought on either axis draws at the window's own size.
	public void SetRenderResolution(uint32 width, uint32 height, FitMode fit)
	{
		let fixedSize = (width > 0) && (height > 0);
		mRenderWidth = fixedSize ? width : 0;
		mRenderHeight = fixedSize ? height : 0;
		mRenderFit = fit;
		if (mGui != null)
			mGui.SetScreenResolution(mRenderWidth, mRenderHeight, fit); // the GUI's screen tier too
		UpdateFittedInput();
	}

	public bool HasRenderResolution => (mRenderWidth > 0) && (mRenderHeight > 0);

	/// The shape the game is made for: on a window of the other shape it is presented turned a
	/// quarter. Any takes the window's shape.
	public void SetOrientation(ScreenOrientation orientation)
	{
		mOrientation = orientation;
		if (mGui != null)
			mGui.SetScreenOrientation(orientation);
		UpdateFittedInput();
	}

	public ScreenOrientation Orientation => mOrientation;

	/// A render resolution, an orientation or a safe area may move the game's frame off the
	/// window's: the game then reads its pointer through the fitted source.
	private bool FitsInput => HasRenderResolution || (mOrientation != .Any) || mInset || mScaledPointer;

	/// The fitted input while FitsInput, the shell's devices directly otherwise, for the input
	/// subsystem and every instance.
	private void UpdateFittedInput()
	{
		if (mInput == null)
			return;
		if (FitsInput)
		{
			if (mFittedInput == null)
				mFittedInput = new FittedInputSource(mInput.ShellSource);
			// A placeholder until the first frame fits it to the window (RenderInstanceScene).
			mFittedInput.Fit = ContentFit(.(0, 0, 1, 1), .(mRenderWidth, mRenderHeight), mRenderFit);
			mInput.SetSourceProvider(mFittedInput);
		}
		else if (mFittedInput != null)
		{
			mInput.ClearSourceProviderIf(mFittedInput);
		}
		let source = GameInputSource;
		ForEachInstance(scope [&] (instance) => { instance.SetInputSource(source); });
	}

	/// The source a run reads the devices through: fitted when the game's frame may be off the
	/// window's (pointer positions in render pixels), the shell's own otherwise. What
	/// UpdateFittedInput hands every instance, and an instance made after it starts with.
	private IInputSourceProvider GameInputSource =>
		(FitsInput && (mFittedInput != null)) ? (IInputSourceProvider)mFittedInput : mInput.ShellSource;

	/// The scenes, the overlays, then the screenshot. A subclass that draws something of its
	/// own over the scenes overrides this and calls RenderFrame, its own drawing, then
	/// FinishFrame, in that order, so a screenshot has the whole frame in it.
	public virtual void OnRenderWindow(IApplicationHost host, ref FrameContext frame)
	{
		RenderFrame(host, ref frame);
		FinishFrame(host, ref frame);
	}

	/// One scene into the window's safe area: at its size, or at the render resolution fitted
	/// into it, and turned a quarter when the game's orientation is not the area's shape (a
	/// landscape game on a phone held upright draws at the area's pixels, turned). The pointer's
	/// fit follows the window as it resizes and turns. All of it is in the `window`'s space; a
	/// frame drawn pre-rotated (`preRotation`) takes it turned onto the backbuffer, `width` x
	/// `height`.
	private void RenderInstanceScene(RenderSubsystem render, Scene scene, TextureViewHandle target,
		TextureViewHandle alternateTarget, uint32 width, uint32 height, TextureFormat colorFormat, Rectangle safe,
		Float2 window, ContentRotation preRotation)
	{
		let turn = ContentFit.TurnFor(mOrientation, safe.Width, safe.Height);
		let turned = turn != .None;
		let content = HasRenderResolution ? Float2(mRenderWidth, mRenderHeight)
			: (turned ? Float2(safe.Height, safe.Width) : Float2(safe.Width, safe.Height));
		let fit = ContentFit(safe, content, HasRenderResolution ? mRenderFit : .Stretch, turn);
		if (mFittedInput != null)
			mFittedInput.Fit = fit;
		// The backbuffer is the host's to transition; its UNORM view is what a camera that blends
		// encoded draws through.
		var state = TargetState();
		state.AlternateView = alternateTarget;
		if (!HasRenderResolution && !turned && !mInset && (preRotation == .None))
		{
			render.RenderScene(scene, target, colorFormat, width, height, .(), null, state);
			return;
		}
		// Drawn into the backbuffer: the window's fit, turned with the window when the frame is
		// pre-rotated (its region turned onto the backbuffer, its turn added to).
		let drawn = ContentFit(ContentFit.TurnRectangle(fit.Region, preRotation, window), fit.ContentSize, fit.Mode,
			ContentFit.AddTurns(fit.Rotation, preRotation));
		let dst = drawn.DstRect();
		let viewport = ViewportRect((int32)dst.X, (int32)dst.Y, (uint32)Math.Max(dst.Width, 1.0f),
			(uint32)Math.Max(dst.Height, 1.0f));
		render.RenderScene(scene, target, colorFormat, width, height, viewport, null, state, null,
			null, null, SceneSize.FromFit(drawn));
	}

	/// Every non headless instance's scenes and the window space overlays, into the
	/// backbuffer, which is left in the RenderTarget state.
	protected void RenderFrame(IApplicationHost host, ref FrameContext frame)
	{
		let render = host.Subsystems.GetSubsystem<RenderSubsystem>();
		let scenes = host.Subsystems.GetSubsystem<SceneSubsystem>();

		if ((render == null) || !render.IsReady || (scenes == null) || (frame.Encoder == null)
			|| (!frame.BackbufferView.IsValid) || (frame.Window == null))
		{
			// No renderer, so present something rather than nothing.
			frame.Clear(0.08f, 0.09f, 0.12f, 1.0f);
			return;
		}

		let colorFormat = frame.Window.Swap.Format;

		// The texture canvases draw BEFORE the scene, so a material sampling one sees this
		// frame's interface.
		if (mGui != null)
			mGui.RenderTextures(frame.Encoder, (uint32)frame.FrameIndex); // its canvases' and panels' textures

		// The part of the window nothing of the system covers (a phone's status bar, its camera's
		// cutout): the game's frame, its screens and its pointer keep inside it. All of it is in the
		// window's space, where the pointer is; a frame drawn pre-rotated (a phone's display that
		// presents turned) takes the window's picture turned into the backbuffer.
		let preRotation = frame.PreRotation;
		let frameW = (float)((frame.WindowWidth != 0) ? frame.WindowWidth : frame.Width);
		let frameH = (float)((frame.WindowHeight != 0) ? frame.WindowHeight : frame.Height);
		let window = Float2(frameW, frameH);
		if (mInput != null)
			mInput.ShellSource.SetPointerArea(window); // the unfitted pointer reads 0 to 1 over the window
		var safe = frame.Window.Window.SafeArea;
		safe.X = Math.Clamp(safe.X, 0.0f, frameW);
		safe.Y = Math.Clamp(safe.Y, 0.0f, frameH);
		safe.Width = Math.Clamp(safe.Width, 1.0f, frameW - safe.X);
		safe.Height = Math.Clamp(safe.Height, 1.0f, frameH - safe.Y);
		let inset = (safe.X > 0.0f) || (safe.Y > 0.0f) || (safe.Width < frameW) || (safe.Height < frameH);
		if (inset != mInset)
		{
			mInset = inset;
			UpdateFittedInput(); // the pointer goes through the fit from now on, or no longer
		}
		let os = frame.Window.Window;
		let pixelsPerUnit = Float2((os.Width > 0) ? ((float)os.PixelWidth / (float)os.Width) : 1.0f,
			(os.Height > 0) ? ((float)os.PixelHeight / (float)os.Height) : 1.0f);
		let scaledPointer = (pixelsPerUnit.X != 1.0f) || (pixelsPerUnit.Y != 1.0f);
		if (scaledPointer != mScaledPointer)
		{
			mScaledPointer = scaledPointer;
			UpdateFittedInput();
		}
		if (mFittedInput != null)
			mFittedInput.PixelsPerUnit = pixelsPerUnit;

		render.BeginRendering(frame.Encoder, frame.FrameIndex);

		// Every NON headless instance's scenes: a headless dedicated server simulates but is
		// never drawn. The clear comes from the scene's own camera.
		ForEachInstance(scope (instance) =>
			{
				if (instance.Headless)
					return;

				for (let scene in instance.Scenes.ActiveScenes)
					RenderInstanceScene(render, scene, frame.BackbufferView, frame.BackbufferAlternateView, frame.Width, frame.Height,
						colorFormat, safe, window, preRotation);
			});

		// The scene tier's overlays draw inside the compose.
		render.EndRendering();

		// And the window space ones composite over the finished frame through the registry,
		// so the host names no source; through the backbuffer's UNORM view when the window has
		// one, so the screen UI blends encoded values, as browsers do (VG's Encoded blend space).
		// The overlays load the backbuffer the scene's last pass wrote, and nothing between them
		// orders the two: the render graph leaves the backbuffer as it found it (RenderTarget) and
		// adds no barrier, and a pass begins without one. A tiled GPU can then run them overlapped
		// and the scene's write can land after the overlays', dropping the UI from a frame.
		frame.Encoder.TransitionTexture(frame.Backbuffer, .RenderTarget, .RenderTarget);
		render.RenderOverlays(frame.Encoder, frame.BackbufferView, colorFormat, frame.Width,
			frame.Height, frame.FrameIndex, frame.BackbufferAlternateView, safe, preRotation);
	}

	/// Going to the background, each run writes what its game saved: the platform may end the app
	/// there without asking, and a run's save is otherwise written as the run ends.
	public virtual void OnEnterBackground(IApplicationHost host)
	{
		ForEachInstance(scope (instance) => { instance.Saves.Flush(); });
	}

	public virtual void OnShutdown(IApplicationHost host)
	{
		// The plugins first, after the subsystems have stopped and before anything they added to
		// goes: the reverse of their load, which came between Configure and the start.
		DestroyPluginHost();
		// The subsystems have shut down (and stopped listening): nothing reaches the runs through
		// the subsystem manager after this. The runs themselves go with the app.
		host.Subsystems.SetRunManager(null);
		host.Subsystems.UnregisterService<SavesFacade>();
		host.Subsystems.UnregisterService<ApplicationResources>();
		// Off the GUI's overlay layer and the profiler let go, while both are alive.
		if (mProfilerOverlay != null)
		{
			mProfilerOverlay.Hide();
			// And gone with it: its widgets hold that GUI's element tables, and left to the app's
			// own destructor its nodes released tables the GUI had already freed.
			DeleteAndNullify!(mProfilerOverlay);
		}
		// Paired with the install in OnStartup; owned, so this frees it. One this application
		// found installed (an editor's, which its Play-in-editor game shares) stays.
		if (mInstalledProfiler)
		{
			ShutdownGlobalProfiler();
			mInstalledProfiler = false;
		}
		// The runs' games and scenes: gone already in the player (OnExit); for the editor here.
		TearDownRuns();
		DebugFacade.Renderer = null;

		// Each manager's scenes go before it is unregistered, so the aware subsystems hear of them.
		for (let instance in mExtraInstances)
		{
			instance.Scenes.Clear();
			if (mScenes != null)
				mScenes.UnregisterManager(instance.Scenes);
		}
		ClearAndDeleteItems!(mExtraInstances);

		mInstance.Scenes.Clear();
		if (mScenes != null)
			mScenes.UnregisterManager(mInstance.Scenes);

		let graphics = host.Graphics;
		if ((graphics != null) && (graphics.Raw != null))
			mScreenshot.Release(graphics.Raw);

		// The products release while the device is alive, then the factories (the texture
		// factory holds the device). A borrowed manager outlives this application, so it
		// forgets them first.
		if (mGui != null)
			mGui.SetResourceManager(null);
		// The view's predicate asks the manager this application made, which goes next.
		if ((mOwnedResources != null) && (let layered = mContentDatabase as LayeredContentDatabase))
			layered.SetFallthrough(null);
		DeleteAndNullify!(mOwnedResources);
		if (mBorrowedResources != null)
			mFactories.Unregister(mBorrowedResources);
		mFactories.Clear();
	}

	// ==================== networking ====================

	/// Every composed scene's spawn system gets the app's resources.
	public void OnSystemsReady(Scene scene)
	{
		if (let spawner = scene.GetSystem<PrefabSpawnSystem>())
			spawner.SetSource(Resources);
	}

	/// Resolves a prefab a replicated spawn named, into the scene the endpoint replicates.
	///
	/// The APP owns this because it is the only thing that knows the resource manager; the
	/// NetworkController applies it to each endpoint, so a reconnect keeps it and the app
	/// hands it over once at wiring rather than rewiring per endpoint.
	///
	/// The server assigns the ids and the game rules decide relevancy. Replication then
	/// applies the transform and the fields ON TOP of what spawns here, so this only has to
	/// produce the entity, not position it.
	private StateReplication.SpawnHandler MakeSpawnResolver()
	{
		// Reads the manager WHEN INVOKED, not when wired: it is made or handed over after
		// construction, and the controller asks for this once.
		return new (scene, prefab, id) =>
			ResolveNetworkPrefab(Resources, scene, prefab);
	}

	/// The resolver's body: the one spawn recipe, PrefabSpawnSystem's, with the app's manager
	/// supplied. A script's Spawn runs the same one through the scene. A prefab not loaded yet
	/// is loaded at once, so the entity exists in the frame the message arrives.
	///
	/// Answers an unassigned handle for every failure, and does so deliberately: a replicated
	/// spawn that cannot be resolved should produce NO entity rather than half of one, and the
	/// replication that follows applies transform and fields on top of whatever this returns.
	public static EntityHandle ResolveNetworkPrefab(ResourceManager resources, Scene scene, Guid prefab)
		=> PrefabSpawnSystem.SpawnInto(scene, resources, prefab);

	/// Enters a preset role at startup. None leaves it offline.
	private void ApplyNetworkStartup(ApplicationRun instance)
	{
		switch (mNetStartup.Role)
		{
		case .None:
		case .Server:
			instance.StartServer(mNetStartup.ListenPort, mNetStartup.Dedicated);
		case .Client:
			instance.Connect(mNetStartup.ServerHost, mNetStartup.ServerPort);
		}
	}
}
