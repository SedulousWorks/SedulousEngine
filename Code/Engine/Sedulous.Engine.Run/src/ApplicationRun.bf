using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Input;
using Sedulous.Messaging;
using Sedulous.Net.Manager;
using Sedulous.Net.Tls;
#if !BF_PLATFORM_WASM
using Sedulous.Net.Tls.MbedTLS;
#endif
using Sedulous.Http.Script;
using Sedulous.Http.Client;
using Sedulous.Resource;
using Sedulous.Run;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Engine.Input; // InputFacade
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Script.Facades;

namespace Sedulous.Engine.Run;

/// ONE running game, as an object.
///
/// It owns a scene group, that group's event bus, this run's input runtime, its networking,
/// and its time scale. A player owns one; an editor owns an array of them, which is what
/// makes several games in flight at once, and a headless dedicated server beside them,
/// possible at all.
///
/// The scene is CREATED BY THE CALLER and paired in, and the app keeps its own policy: what
/// to load, and what to do to a scene once it is live. What lives here is the orchestration
/// both of those would otherwise hand roll identically.
/// TO A SCRIPT it is `Run`: the run's tier above the scenes, reached as a per run service,
/// so the instance a script's calls land on is the one whose runtime ran the script and
/// never another's. Its verbs are the level loads, the exit, the time scale and the run
/// bus, which is what a `Game` orchestrator drives boot and level flow with:
/// `let t = Run.LoadSceneAsync(id); while (!Run.LoadComplete(t)) yield();`.
///
/// It IS its run, through RunBase: its id, name, sessions, event
/// bus, and what it owns registered on it, so others reach those through the run.
[Scriptable, ScriptService, DisplayName("Run")]
class ApplicationRun : RunBase, IRunInput
{
	/// What the APP does to a scene the moment one of its tracked loads completes: find a
	/// camera, start it, enable simulation. Pairing it as the current scene is the instance's
	/// own bookkeeping and happens first.
	public typealias SceneActivationPolicy = delegate void(Scene scene);

	/// One tracked load and the ticket it answers to.
	private struct TrackedLoad
	{
		public int32 Ticket;
		public SceneLoadHandle Handle;
	}

	/// OWNED: this run's scenes, ticked once registered with the scene subsystem.
	private SceneManager mSceneManager = new .() ~ delete _;
	/// BORROWED: the current scene, which the group owns.
	private Scene mScene = null;

	private bool mHeadless = false;

	/// OWNED: the platform's TLS backend for this run (Mbed TLS natively; none in a browser,
	/// which does TLS itself), made on first use: https requests and wss joins check with it.
	private ITlsBackend mTls = null ~ delete _;
	/// OWNED: this run's networking.
	private NetworkController mNetwork = new .() ~ delete _;
	/// OWNED: `Http` to this run's scripts. Its client is made on the scripts' first request,
	/// pumped by TickScript and reset by StopRunBehavior.
	private HttpFacade mHttpFacade = new .() ~ delete _;
	/// OWNED: `RenderQuality` to this run's scripts: the levels the host offers.
	private RenderQualityFacade mQualityFacade = new .() ~ delete _;
	/// OWNED: `Display` to this run's scripts: the present modes the host offers.
	private DisplayFacade mDisplayFacade = new .() ~ delete _;

	/// OWNED: this run's action state, so one instance's input never reaches another's.
	private ActionRuntime mInputRuntime = new .() ~ delete _;
	/// The player's rebinding of mInputRuntime, kept in mSaves' global store.
	private PlayerBindings mBindings = new .() ~ delete _;
	/// BORROWED: the viewport or the shell's devices. Null means no input at all.
	private IInputSourceProvider mInputSource = null;

	/// The loads in flight, keyed by ticket. An entry lives only while its load is IN FLIGHT
	/// or has FAILED: a successful activation RETIRES its entry, and a retired ticket then
	/// reads terminal safe through the unknown ticket fallback, which is exactly the answer
	/// after activation anyway. A failed one lingers so the failure stays truthful, and
	/// failures are exceptional, so this stays bounded across level changes.
	private List<TrackedLoad> mLoads = new .() ~ delete _;
	/// Only ever grows, so a ticket never aliases a retired one.
	private int32 mNextTicket = 0;

	private SceneActivationPolicy mActivationPolicy = null ~ delete _;

	// ---- the Game tier ----

	/// What the APP does to turn a scene id into a load on this instance: the content
	/// database lookup and the prefab resolver are its. TAKES OWNERSHIP of the delegate.
	public typealias SceneLoader = delegate SceneLoadHandle(Guid sceneId);
	/// Where `Run.RequestExit` goes: the host's loop, or the editor's Game tab session.
	/// TAKES OWNERSHIP of the delegate.
	public typealias ExitRequest = delegate void(int32 code);
	/// Shows or hides the app's profiler overlay.
	public typealias ProfilerOverlayRequest = delegate void(bool shown);
	/// Whether the app can show a profiler overlay.
	public typealias ProfilerAvailability = delegate bool();

	/// OWNED: this run's script host, the gameplay context the game script AND this
	/// instance's scenes' behaviours share. The subsystem wires it like its own; its scripts find
	/// this run's services (`Run`, `Input`, `Save`, `Net`, `Http`) through it, before the
	/// application's.
	private BehaviorRunHost mRunHost = new .() ~ delete _;
	/// OWNED: `Input` to this run's scripts, over this run's action runtime alone.
	private InputFacade mInputFacade = null ~ delete _;
	/// OWNED: this run's saves, and `Saves` to its scripts over them.
	private RunSaves mSaves = new .() ~ delete _;
	private SavesFacade mSavesFacade = null ~ delete _;
	/// OWNED: `Net` to this run's scripts, over the networking controller.
	private NetFacade mNetFacade = null ~ delete _;
	/// The orchestrator: an instance of the game script's class. Null when no script runs.
	private BehaviorObject mGame = null;
	/// BORROWED: the resource manager owns the product.
	private BehaviorClass mGameClass = null;
	/// Why the last game script stopped on its own: the handler it faulted in and the
	/// runtime's problems, or why it did not start. Empty while it runs or after a
	/// clean stop; a start clears it.
	private String mRunBehaviorFault = new .() ~ delete _;
	/// Seconds of frames TickScript has run since ResetRunClock: the host's delta, NOT scaled
	/// by the context's, the run's or the scene's time scale, so it keeps going while the game
	/// pauses its scene with Run.TimeScale = 0 (a menu over a paused scene still takes clicks).
	/// A scripted playtest times its input by it.
	private double mRunTime = 0;
	/// The host's delta of the last TickScript, before any time scale.
	private float mRealDelta = 0;
	private SceneLoader mSceneLoader = null ~ delete _;
	private ExitRequest mExitRequest = null ~ delete _;
	private ProfilerOverlayRequest mProfilerOverlay = null ~ delete _;
	private ProfilerAvailability mProfilerAvailable = null ~ delete _;
	private Dictionary<String, uint32> mGameSubscriptions = new .() ~ DeleteDictionaryAndKeys!(_);
	/// The Game class's callbacks subscribed, each owning its handler's name; handed to the bus
	/// as they unsubscribe (a handler may fault the Game class, and so unsubscribe them, while it
	/// runs).
	private List<delegate void(Variant)> mGameCallbacks = new .() ~ DeleteContainerAndItems!(_);

	public this() : base("Game")
	{
		// This instance IS the run: its scenes carry it, so their bus is the run's (ONE object,
		// nothing relaying between them) and run scoped systems (audio) group them by it. Set on
		// the GROUP, so each scene has it as it is created, before its systems bind.
		mSceneManager.SetSceneRun(this);
		mInputFacade = new InputFacade(mInputRuntime, mBindings);
		mSavesFacade = new SavesFacade(mSaves);
		mNetFacade = new NetFacade(mNetwork);
		// Every context of this run finds this run's services through the run (Run, its input, its
		// save, its HTTP, its networking), a behaviour's as much as a game script's.
		mRunHost.OwningRun = this;
		// The run's HTTP client is made on its scripts' first request, and https and a wss join
		// use the run's TLS backend, made when first needed.
		mHttpFacade.SetFactory(new () => HttpClients.Create(TlsBackend));
		mNetwork.TlsBackendSource = new () => TlsBackend;
		// An endpoint a message's handler releases inside its pump is deleted at the run's flush.
		mNetwork.SetMutations(Mutations);
		// What the run owns and others reach through it (RunServices.Get, and its scripts by type):
		// borrowed, fields all.
		Register<ApplicationRun>(this);
		Register<InputFacade>(mInputFacade);
		Register<SavesFacade>(mSavesFacade);
		Register<NetFacade>(mNetFacade);
		Register<NetworkController>(mNetwork);
		Register<INetworkController>(mNetwork); // how the engine's network subsystem reaches it (below this library)
		Register<ActionRuntime>(mInputRuntime);
		Register<IRunInput>(this); // the input subsystem drives it as the frame begins
		Register<RunSaves>(mSaves);
		Register<PlayerBindings>(mBindings); // the Input facade's rebinding
		mBindings.SetStore(mSaves.Global.Bindings, new () => { mSaves.Global.MarkChanged(); });
		Register<BehaviorRunHost>(mRunHost);
		Register<HttpFacade>(mHttpFacade);
		Register<RenderQualityFacade>(mQualityFacade);
		Register<DisplayFacade>(mDisplayFacade);
		// Then the services contributed from outside (a plugin's per-run state).
		RunServiceContributions.Global.Attach(this);
	}

	/// The platform's TLS backend for this run, made on first use; null in a browser.
	public ITlsBackend TlsBackend
	{
		get
		{
#if !BF_PLATFORM_WASM
			if (mTls == null)
				mTls = new MbedTlsBackend();
#endif
			return mTls;
		}
	}

	/// This run's HTTP for its scripts.
	public HttpFacade Http => mHttpFacade;
	/// The quality levels this run offers its scripts; the host fills it.
	public RenderQualityFacade Quality => mQualityFacade;
	/// How the window presents, to scripts; the host offers the modes and decides what a choice does.
	public DisplayFacade Display => mDisplayFacade;

	public ~this()
	{
		RunServiceContributions.Global.Detach(this);
		// Disposed first, while the fields registered on it still exist: their stop hooks run,
		// and the run's manager hears it go.
		Dispose();
		// The game script, then the scenes, whose behaviours live on the host, then the
		// host itself with the fields. The input source is borrowed and may be gone by now, so
		// the script's stop asks no pad of it to stop rumbling.
		mInputSource = null;
		// The host goes below whatever pins it, and the subsystem that installed its check may
		// already be gone at shutdown: the check is not asked again.
		DeleteAndNullify!(mRunHost.TeardownCheck);
		StopRunBehavior();
		ClearScenes();
		mRunHost.Teardown();
	}

	/// Pairs a scene in as the current one.
	public void SetScene(Scene scene)
	{
		mScene = scene;
		// Replication follows the current scene across loads.
		mNetwork.SetReplicatedScene(scene);

		// An ADOPTED scene belongs to this run too, and so shares its bus.
		if (scene != null)
			scene.SetRun(this);
	}

	public Scene GetScene() => mScene;
	/// The run's live scene, null until one is.
	[Scriptable]
	public Scene CurrentScene => mScene;

	/// This instance has a live current scene, which is what a caller waits on rather than
	/// assuming one exists at launch.
	[Scriptable]
	public bool SceneReady => mScene != null;

	/// Simulated and scripted, but NOT rendered by the host: no camera and no swapchain
	/// needed, which is what an in editor dedicated server is.
	public bool Headless
	{
		get => mHeadless;
		set => mHeadless = value;
	}

	/// This run's term in the time model: the delta a scene sees is the host's, times the
	/// context's scale, times THIS, times the scene's own. One by default, so a single
	/// instance collapses to the model without it. It is the scene GROUP's scale, so nought
	/// pauses the run's scenes, behaviours, physics and timers, while the Game orchestrator,
	/// whose onUpdate(dt) does not take this scale, keeps going and can resume.
	[Scriptable, ScriptName("TimeScale")]
	public float InstanceTimeScale
	{
		get => mSceneManager.TimeScale;
		set => mSceneManager.TimeScale = value;
	}

	/// This run's scene group.
	public SceneManager Scenes => mSceneManager;

	/// Delivers this frame's queued events. Cascade bounded like a scene's, and safe with
	/// nothing subscribed.
	/// Held while debug paused, so what was published during the pause is delivered after
	/// it rather than into a held run or dropped.
	public void DrainRunEvents()
	{
		if (!mRunHost.IsDebugPaused)
			DrainEvents();
	}

	// ==================== Scenes ====================

	/// Creates a scene in this instance's group: it belongs to this run, so its behaviours run
	/// on this run's host, one gameplay context per run.
	///
	/// `activate` false leaves it out of the ticking and drawing sets, which is what an async
	/// load wants: a scene being streamed must not be seen until it is whole.
	public Scene CreateScene(StringView name, bool activate = true)
	{
		// The group gives the scene this run before it assembles, so the script subsystem binds
		// its behaviours to this run's host (the one registered on it), and the scene's events
		// and the run's are one object by the time anything binds to either.
		return mSceneManager.CreateScene(name, activate);
	}

	/// Destroys a scene in this instance's group.
	///
	/// Any tracked load whose pending target IS this scene is dropped FIRST: the handle holds
	/// a borrowed scene, and pumping could otherwise activate one that had just been freed. A
	/// dropped ticket then reads terminal safe through the unknown ticket fallback.
	public void DestroyScene(Scene scene)
	{
		for (int i = mLoads.Count - 1; i >= 0; i--)
		{
			if (mLoads[i].Handle.Scene === scene)
				mLoads.RemoveAt(i);
		}

		// If this IS the replicated scene, the endpoint is unwired before it dies, so a later
		// connect never finds a dead scene and the live one stops replicating it.
		if (scene === mScene)
			SetScene(null);

		mSceneManager.DestroyScene(scene);
	}

	/// Tears down ALL of this instance's scenes for a stop that KEEPS the instance, which is
	/// what an editor does between plays.
	///
	/// Every load in flight is dropped first, for the reason above, then the current scene is
	/// cleared and the group destroyed.
	public void ClearScenes()
	{
		mLoads.Clear();
		SetScene(null);
		mSceneManager.Clear();

		// The group's time scale is RUN scoped, and the group survives a stop, so a game
		// paused at the stop must not leave the next play frozen.
		mSceneManager.TimeScale = 1.0f;
	}

	/// Loads a cooked scene into this group and resolves its resources SYNCHRONOUSLY.
	///
	/// The scene comes back active and fully resolved but NOT started: what happens to it
	/// next is the app's policy. Null if the load itself failed. The prefabs it places come
	/// from `resources`, each read once however many times it is placed.
	public Scene LoadScene(Instance sceneInstance, ResourceManager resources)
	{
		let scene = CreateScene(sceneInstance.Name);
		if ((scene == null) || (SceneStorage.LoadScene(sceneInstance, scene) case .Err))
		{
			if (scene != null)
				DestroyScene(scene);
			return null;
		}

		SceneResolve.ResolveSceneResources(scene, resources);

		if (scene.PendingPrefabInstanceCount > 0)
		{
			ScenePrefabs.ResolveScenePrefabs(scene, resources);
			// And bind what the prefabs brought with them.
			SceneResolve.ResolveSceneResources(scene, resources);
		}

		return scene;
	}

	/// Loads a cooked scene INACTIVE and puts its resource binds on the workers.
	///
	/// The handle is polled for progress, which is what a loading screen reads, and the scene
	/// is activated once it completes. It never ticks or draws while it loads. The prefabs it
	/// places bind at once, as a spawn's do, since placing one needs its payload now.
	public SceneLoadHandle LoadSceneAsync(Instance sceneInstance, ResourceManager resources)
	{
		var handle = SceneLoadHandle();
		handle.Resources = resources;

		let scene = CreateScene(sceneInstance.Name, false);
		if ((scene == null) || (SceneStorage.LoadScene(sceneInstance, scene) case .Err))
		{
			if (scene != null)
				DestroyScene(scene);

			handle.Failed = true;
			return handle;
		}

		{
			// Under the scope the scene's references bind through the async path, so the whole
			// set decodes on workers rather than one blocking build after another.
			let scope_ = AsyncBindScope(resources);
			defer scope_.Dispose();
			SceneResolve.ResolveSceneResources(scene, resources);
		}

		if (scene.PendingPrefabInstanceCount > 0)
		{
			// The spawn itself binds nothing, so it runs outside the scope and what it brought
			// binds inside a second one.
			ScenePrefabs.ResolveScenePrefabs(scene, resources);

			let scope_ = AsyncBindScope(resources);
			defer scope_.Dispose();
			SceneResolve.ResolveSceneResources(scene, resources);
		}

		handle.Scene = scene;
		// Snapshotted AFTER every bind has been issued, or the denominator would be a number
		// the load had already passed.
		handle.Total = resources.PendingCount;
		return handle;
	}

	/// Activates a COMPLETED load: into the ticking and drawing sets.
	///
	/// Null when the handle failed or has not finished. The caller then runs the same policy
	/// the synchronous path gets.
	public Scene ActivateLoadedScene(ref SceneLoadHandle handle)
	{
		if (handle.Failed || (handle.Scene == null) || !handle.IsComplete)
			return null;

		mSceneManager.ActivateScene(handle.Scene);
		return handle.Scene;
	}

	// ==================== Tracked loads ====================

	/// What the APP does to a scene once one of its tracked loads completes. TAKES OWNERSHIP
	/// of the delegate.
	public void SetSceneActivationPolicy(SceneActivationPolicy policy)
	{
		delete mActivationPolicy;
		mActivationPolicy = policy;
	}

	/// Registers a load in flight under a fresh ticket.
	///
	/// The ticket is one based, so nought is never issued and doubles as "did not start".
	public int32 TrackLoad(SceneLoadHandle handle)
	{
		mNextTicket++;

		var tracked = TrackedLoad();
		tracked.Ticket = mNextTicket;
		tracked.Handle = handle;
		mLoads.Add(tracked);

		return mNextTicket;
	}

	/// Drives the tracked loads: any whose resources finished is activated, paired in, and
	/// handed to the app's policy, EXACTLY ONCE. Cheap with nothing in flight.
	public void PumpLoads()
	{
		// An index walk rather than a range one: a successful activation retires its entry in
		// place, so the list shrinks under the loop. A failed or still streaming entry stays
		// and the walk steps past it.
		var i = 0;
		while (i < mLoads.Count)
		{
			var load = mLoads[i];
			if (load.Handle.Failed || !load.Handle.IsComplete)
			{
				i++;
				continue;
			}

			let activated = ActivateLoadedScene(ref load.Handle);
			if (activated == null)
			{
				// Complete but unactivatable, which nothing produces today: terminal.
				load.Handle.Failed = true;
				mLoads[i] = load;
				i++;
				continue;
			}

			// The instance's own bookkeeping first, then the app's policy.
			let previous = mScene;
			SetScene(activated);
			mSceneManager.CurrentScene = activated;
			if (mActivationPolicy != null)
				mActivationPolicy(activated);

			// A level load REPLACES the level it lands over. Left alone, the old one kept
			// ticking unseen beside the new: its player still read the input, its falls still
			// reached the run bus, and every restart stacked one more.
			if ((previous != null) && (previous !== activated))
				DestroyScene(previous);

			// Retired: the ticket now reads terminal safe through the fallback.
			mLoads.RemoveAt(i);
		}
	}

	/// An unknown or expired ticket reads complete rather than pending, so a caller polling
	/// one in a loop can never hang on it.
	[Scriptable]
	public float LoadProgress(int32 ticket)
	{
		for (let load in mLoads)
		{
			if (load.Ticket == ticket)
				return load.Handle.Progress;
		}
		return 1.0f;
	}

	/// True once terminal, whether the load landed or failed. A retained entry is terminal
	/// only when it FAILED, every successful one having been retired.
	[Scriptable]
	public bool LoadComplete(int32 ticket)
	{
		for (let load in mLoads)
		{
			if (load.Ticket == ticket)
				return load.Handle.Failed;
		}
		return true;
	}

	[Scriptable]
	public bool LoadFailed(int32 ticket)
	{
		for (let load in mLoads)
		{
			if (load.Ticket == ticket)
				return load.Handle.Failed;
		}
		return false;
	}

	// ==================== The Game tier ====================

	/// This run's script host. The subsystem wires it; the instance's scenes' behaviours
	/// and its game script run on it.
	public BehaviorRunHost RunHost => mRunHost;

	public void SetSceneLoader(SceneLoader loader)
	{
		delete mSceneLoader;
		mSceneLoader = loader;
	}

	public void SetExitRequest(ExitRequest request)
	{
		delete mExitRequest;
		mExitRequest = request;
	}

	/// The app's profiler overlay, behind Run.SetProfilerOverlay and Run.ProfilerAvailable.
	/// TAKES OWNERSHIP of both; either may be null, and unwired nothing shows and the
	/// profiler reads unavailable.
	public void SetProfilerOverlay(ProfilerOverlayRequest request, ProfilerAvailability available)
	{
		delete mProfilerOverlay;
		mProfilerOverlay = request;
		delete mProfilerAvailable;
		mProfilerAvailable = available;
	}

	/// Starts a level load by id: the ticket a script polls, or nought when the load could
	/// not start, a wrong id or no loader. The scene activates through the app's policy once
	/// its resources land, on the pump, and replaces the current one then.
	[Scriptable]
	public int32 LoadSceneAsync(Guid sceneId)
	{
		if ((mSceneLoader == null) || (sceneId == Guid()))
			return 0;
		var handle = mSceneLoader(sceneId);
		if (handle.Failed || (handle.Scene == null))
			return 0;
		return TrackLoad(handle);
	}

	/// Loads a level now, its resources bound before the call returns; it becomes the level at
	/// the next frame's top, where PumpLoads adopts it as it does an async load (the app's policy
	/// applied, the current one destroyed). Adopted where it was asked (a level's fixed step, an
	/// event handler), it grew the scene list being ticked, started the new scene there and
	/// destroyed the level the script was running in. False when it could not, and the current
	/// one stays.
	[Scriptable]
	public bool LoadScene(Guid sceneId)
	{
		let ticket = LoadSceneAsync(sceneId);
		if (ticket == 0)
			return false;
		// The load's resources bind on workers; pumping them out here makes the call the
		// synchronous convenience it claims to be.
		for (let load in mLoads)
		{
			if (load.Ticket != ticket)
				continue;
			let handle = load.Handle;
			while (!handle.IsComplete)
				handle.Resources.Pump(0.010);
		}
		return !LoadFailed(ticket);
	}

	/// LoadSceneAsync for the scene a field names (a level's exit): its ticket, or nought.
	public int32 LoadSceneAsync(SceneRef scene) => LoadSceneAsync(scene.Id);

	/// LoadScene for the scene a field names: false, the current one kept, when it names none
	/// or the load fails.
	public bool LoadScene(SceneRef scene) => LoadScene(scene.Id);

	/// Ends the run with an exit code: the standalone host stops its loop, an editor stops
	/// the Game tab's session. Nothing wired is a no-op.
	[Scriptable]
	public void RequestExit(int32 code = 0)
	{
		if (mExitRequest != null)
			mExitRequest(code);
	}

	/// Shows or hides the app's profiler overlay (frame times, the longest scopes and GPU
	/// passes, the counters), for a game's debug menu. The app decides what that means; in a
	/// ShippingRelease build nothing shows. Bound in every build, so a script compiles the
	/// same in the shipped game; unwired, a no-op.
	[Scriptable]
	public void SetProfilerOverlay(bool shown)
	{
		if (mProfilerOverlay != null)
			mProfilerOverlay(shown);
	}

	/// Whether SetProfilerOverlay can show anything here: false in a ShippingRelease build and
	/// where the app has no overlay, so a debug menu can hide its entry; false unwired.
	[Scriptable]
	public bool ProfilerAvailable() => (mProfilerAvailable != null) && mProfilerAvailable();

	/// Publishes on the run bus, which every scene of this run shares: the Game orchestrator
	/// and every behaviour declaring `on<Event>` hear it when the bus drains.
	[Scriptable]
	public void Emit(StringView eventName) => Events.Publish(StringHash(eventName), Variant());
	[Scriptable]
	public void Emit(StringView eventName, float payload) => Events.Publish(StringHash(eventName), ScriptPayloads.Of(payload));
	[Scriptable]
	public void Emit(StringView eventName, int32 payload) => Events.Publish(StringHash(eventName), ScriptPayloads.Of(payload));
	[Scriptable]
	public void Emit(StringView eventName, bool payload) => Events.Publish(StringHash(eventName), ScriptPayloads.Of(payload));
	[Scriptable]
	public void Emit(StringView eventName, StringView payload) => Events.Publish(StringHash(eventName), ScriptPayloads.Of(payload));
	[Scriptable]
	public void Emit(StringView eventName, EntityHandle payload) => Events.Publish(StringHash(eventName), ScriptPayloads.Of(payload));
	[Scriptable]
	public void Emit(StringView eventName, Float3 payload) => Events.Publish(StringHash(eventName), ScriptPayloads.Of(payload));
	[Scriptable]
	public void Emit(StringView eventName, Float4 payload) => Events.Publish(StringHash(eventName), ScriptPayloads.Of(payload));

	/// Whether a game script is running: instantiated and not faulted.
	public bool RunBehaviorRunning => mGame != null;
	/// Reads a property of the running game script (a score, a lives count) into `value`;
	/// false with no script running or no such property.
	public bool GetRunBehaviorProperty(StringView name, ref ScriptValue value)
	{
		if (mGame == null)
			return false;
		return mGame.GetProperty(name, ref value);
	}

	/// Why the game script stopped on its own; empty when it did not (see mRunBehaviorFault).
	public StringView RunBehaviorFault => mRunBehaviorFault;
	/// Seconds of frames since ResetRunClock, unscaled (see mRunTime); standing still while
	/// the debugger holds the run.
	public double RunTime => mRunTime;
	/// A run's clock from zero: its time, and its real delta, which `onStart()` would otherwise
	/// read as the previous run's last frame.
	public void ResetRunClock()
	{
		mRunTime = 0;
		mRealDelta = 0;
	}

	/// This frame's seconds before any time scale, the context's included. `onUpdate(dt)`
	/// already ignores Run.TimeScale; coroutine waits stand still at TimeScale 0.
	[Scriptable, ScriptName("RealDeltaTime")]
	public float RealDeltaTime => mRealDelta;
	/// Seconds of frames since the run started, unscaled: RunTime to a script.
	[Scriptable, ScriptName("RealTime")]
	public float RealTime => (float)mRunTime;

	/// A step debugger over this run: its behaviours and its game script. The configurator
	/// applies the breakpoints and takes the pointer; TAKES OWNERSHIP of the delegate.
	public void RequestDebugger(delegate void(IScriptDebugger debugger) configurator) => mRunHost.Scripts.RequestDebugger(configurator);
	public IScriptDebugger Debugger => mRunHost.Scripts.Debugger;
	public bool IsDebugPaused => mRunHost.IsDebugPaused;

	/// Compiles and launches the game script: the class's constructor, then `onStart()` when
	/// it has one; `onUpdate(dt)` each tick and `onStop()` at the stop, all optional, its
	/// `on<Event>` handlers subscribed to the run bus. False when the class did not load or
	/// instantiate, logged. A class of another kind than RunBehavior is refused, RunBehaviorFault
	/// saying which kind it is. A second start stops the first.
	public bool StartRunBehavior(BehaviorClass scriptClass)
	{
		StopRunBehavior();
		mRunBehaviorFault.Clear();
		if (scriptClass == null)
			return false;
		if (scriptClass.Kind != .Run)
		{
			if (scriptClass.Kind == .None)
				mRunBehaviorFault.AppendF("'{}' declares no behavior class: the run behavior derives from RunBehavior (class Game : RunBehavior)", scriptClass.SourceName);
			else
				mRunBehaviorFault.AppendF("'{}' derives from {}: the run behavior derives from RunBehavior", scriptClass.ClassName, BehaviorKinds.TypeName(scriptClass.Kind));
			GlobalLog(.Error, scope $"Run: {mRunBehaviorFault}");
			return false;
		}
		let game = mRunHost.Instantiate(scriptClass, .Run);
		if (game == null)
		{
			let why = mRunHost.TakeLastError(.. scope .());
			mRunBehaviorFault.AppendF("the run behavior '{}' did not start", scriptClass.SourceName);
			if (!why.IsEmpty)
				mRunBehaviorFault.AppendF(": {}", why);
			GlobalLog(.Error, scope $"Run: {mRunBehaviorFault}");
			return false;
		}
		mGame = game;
		mGameClass = scriptClass;
		mRunHost.HasGameScriptHold = true;
		SubscribeGameHandlers(scriptClass);
		InvokeGame(BehaviorSystem.cOnStart, default);
		GlobalLog(.Information, scope $"Run: game script '{scriptClass.ClassName}' launched");
		return mGame != null;
	}

	/// `onStop()`, then release. Idempotent; the fault path lands here too.
	public void StopRunBehavior()
	{
		ClearGameSubscriptions();
		// Any rumble the game started ends with it: no pad is left buzzing after its run.
		if (mInputSource != null)
			ActionRuntime.StopAllRumble(mInputSource);
		// So does a pointer it locked: none is left held after its run, and the next run starts
		// unlocked.
		if ((mInputSource != null) && mInputRuntime.PointerLockApplied)
			ActionRuntime.ReleasePointerLock(mInputSource);
		mInputRuntime.ResetPointerLock();
		// What the game saved and did not write yet is kept: the run writes it as it ends.
		mSaves.Flush(); // a slot written at its save points keeps only what its own flush wrote
		if (mGame != null)
		{
			InvokeGame(BehaviorSystem.cOnStop, default);
			if (mGame != null)
			{
				mGame.CancelCoroutines();
				mGame.Release();
			}
			mGame = null;
			mGameClass = null;
			// The game held the host; it may go now, when no scene of the run still pins it.
			mRunHost.HasGameScriptHold = false;
			mRunHost.CheckTeardown();
			// Networking belongs to the game's run: what it hosted or joined closes with it,
			// after its onStop() had the chance to say goodbye. An editor's Game tab stopped and
			// started again would otherwise come back still a server, its port still held.
			// Only a game's stop: StartRunBehavior stops first, and an app's startup preset hosts
			// or joins before the game launches.
			mNetwork.StopNetworking();
		}
		// So do its HTTP requests: no answer reaches a script that has stopped.
		mHttpFacade.Reset();
		mBindings.CancelCapture(); // a rebinding the game left listening ends with it
	}

	/// Ticks the game script and moves the run's clock: once per frame, before the run bus
	/// drains. A faulting update stops THIS run's script, not the run.
	///
	/// The orchestrator's `onUpdate(dt)` is the host's delta through the context's and the
	/// current scene's scales, NOT the run's (Run.TimeScale): the Game sets that scale to pause
	/// or slow its scenes, and the timers it keeps over them (a celebration, a countdown on a
	/// frozen screen) go on in real time. The run's coroutines, behaviours' among them, advance
	/// by gameplay time, the run's scale included, so a pause still holds them.
	public void TickScript(float hostDeltaTime, float contextTimeScale)
	{
		// What the game script asks to destroy or replace waits until its update returns.
		Mutations.Enter();
		TickScriptDeferred(hostDeltaTime, contextTimeScale);
		Mutations.Leave();
		Mutations.Flush();
	}

	/// TickScript's body, run with the run's mutations deferred.
	private void TickScriptDeferred(float hostDeltaTime, float contextTimeScale)
	{
		// Debug paused: the debugger holds a suspended call. A new update each frame would
		// hit the breakpoint again per frame and orphan the held call; script time stands
		// still, like the scene sim.
		if (mRunHost.IsDebugPaused)
			return;
		// The host's pause (the editor's toolbar) holds the game still with its scene: no update
		// for the Game class, the run's clock not counting, and its HTTP answers waiting. A game's
		// own pause (time scale nought) is the game's business and still ticks it.
		if (State == .Paused)
			return;
		let sceneScale = (mScene != null) ? mScene.TimeScale : 1.0f;
		let orchestrator = FrameTime(hostDeltaTime, contextTimeScale, 1.0f, sceneScale).SceneDelta;
		let gameplay = FrameTime(hostDeltaTime, contextTimeScale, mSceneManager.TimeScale, sceneScale).SceneDelta;
		mRunTime += hostDeltaTime;
		mRealDelta = hostDeltaTime;
		// Answers to the run's HTTP requests reach their handlers here, on the game's thread,
		// whether a game script or behaviours sent them.
		mHttpFacade.Pump();
		// The run's services step with its gameplay time, whether or not a game script runs.
		UpdateServices(gameplay);
		if (mGame != null)
		{
			var args = ScriptValue[1](.FromFloat(orchestrator));
			InvokeGame(BehaviorSystem.cOnUpdate, .(&args[0], 1));
		}
		mRunHost.Advance(gameplay);
	}

	/// A run bus event into the orchestrator's `on<Event>(payload)`. At drain time, no
	/// script call active, so it dispatches directly; held while debug paused.
	private void DispatchGameEvent(StringView handler, Variant payload)
	{
		if ((mGame == null) || mRunHost.IsDebugPaused)
			return;
		var payload;
		var value = ScriptPayloads.ValueOf(ref payload, mScene);
		var args = ScriptValue[1](value);
		InvokeGame(handler, value.IsNil ? default : .(&args[0], 1));
	}

	/// A call on the orchestrator, gated by the class declaring it: a script without an
	/// `Update` is fine. A fault stops the script.
	private void InvokeGame(StringView handler, Span<ScriptValue> args)
	{
		if ((mGame == null) || !mGame.HasMethod(handler, args.Length))
			return;
		var result = ScriptValue.Nil;
		if (mGame.Invoke(handler, args, ref result))
			return;
		if (mRunHost.IsDebugPaused)
			return; // suspended at a breakpoint, not a fault; the debugger completes it
		GlobalLog(.Error, scope $"Run: the game script faulted in {handler}; stopped");
		mRunBehaviorFault.Set(scope $"faulted in {handler}");
		let problems = scope String();
		mRunHost.Scripts.ReportProblems(problems);
		// A native behavior's fault gives its own reason.
		if (problems.IsEmpty)
			mRunHost.TakeLastError(problems);
		if (!problems.IsEmpty)
			mRunBehaviorFault.AppendF(": {}", problems);
		let faulted = mGame;
		mGame = null;
		faulted.CancelCoroutines();
		faulted.Release();
		ClearGameSubscriptions();
	}

	private void SubscribeGameHandlers(BehaviorClass scriptClass)
	{
		for (let handler in scriptClass.Handlers)
		{
			let eventName = BehaviorSystem.EventNameOf(handler, .. scope .());
			if (eventName.IsEmpty || mGameSubscriptions.ContainsKey(eventName))
				continue;
			let name = new String(eventName);
			// The handler's name lives as long as the callback, which owns it.
			let handlerName = new String(handler);
			delegate void(Variant) callback = new (payload) => { DispatchGameEvent(handlerName, payload); } ~ delete handlerName;
			mGameCallbacks.Add(callback);
			mGameSubscriptions[name] = Events.Subscribe(StringHash(eventName), callback);
		}
	}

	private void ClearGameSubscriptions()
	{
		// The bus deletes each callback once it is not running: this may be a handler faulting
		// the Game class.
		for (let entry in mGameSubscriptions)
			Events.Unsubscribe(entry.value, true);
		mGameCallbacks.Clear();
		DeleteDictionaryAndKeys!(mGameSubscriptions);
		mGameSubscriptions = new .();
	}

	// ==================== Save ====================

	/// Names this run's saves folder and reads its global store (the player's user data directory,
	/// a Game tab's project Editor/ folder; ProjectLayout.SavesFolderName names it). The run's
	/// scripts reach the stores through their facades, and the run writes what changed when its
	/// script stops. Empty: the global store is kept for the run only, and there are no slots.
	/// The player's bindings in the global store apply over the game's controls.
	public void SetSavesFolder(StringView folder)
	{
		mSaves.Open(folder);
		mBindings.SetStore(mSaves.Global.Bindings, new () => { mSaves.Global.MarkChanged(); });
		mBindings.Reapply();
	}

	/// The player's bindings over the game's controls: rebinding, kept in the run's global store.
	public PlayerBindings Bindings => mBindings;

	/// This run's saves.
	public RunSaves Saves => mSaves;

	// ==================== Input ====================

	/// This run's input source: an editor's gated viewport, or the player's shell devices.
	///
	/// The runtime reads ONLY this source, which is what isolates input across surfaces: only
	/// the focused one reports anything. Null means no input.
	public void SetInputSource(IInputSourceProvider source)
	{
		mInputSource = source;
	}

	/// Installs the action map. Each instance has its own runtime and its own copy.
	/// The player's own bindings, in the run's global store (SetSavesFolder), lie over it.
	public void SetInputMap(InputMap map) => mBindings.Install(mInputRuntime, map);

	/// This run's action runtime.
	public ActionRuntime InputRuntime => mInputRuntime;

	/// Evaluates the runtime against its source. The input subsystem calls it for every run as
	/// the frame begins (IRunInput). Nothing to do without a source.
	public void DriveInput(float deltaTime, float contextTimeScale)
	{
		if (mInputSource == null)
			return;

		mInputRuntime.SetTimeScale(contextTimeScale);
		mBindings.Poll(mInputSource); // a capture takes its press before the actions read
		mInputRuntime.Update(mInputSource, deltaTime);
		TraceInput();
	}

	/// SEDULOUS_INPUT_TRACE set: twice a second, what the input path saw (each pad's left
	/// stick and south button as the device reports them) and what the actions made of it.
	/// For a device where input misbehaves and no debugger reaches, a handheld say.
	private void TraceInput()
	{
		if (sTraceInput == 0)
		{
			let value = scope String();
			sTraceInput = ((Environment.GetEnvironmentVariable("SEDULOUS_INPUT_TRACE", value) case .Ok) && !value.IsEmpty) ? 1 : -1;
		}
		if ((sTraceInput < 0) || ((mInputRuntime.Frame % 30) != 0))
			return;
		let line = scope String();
		line.AppendF("InputTrace: frame {} source {} pads {}", mInputRuntime.Frame, mInputSource.GetType().GetName(.. scope .()), mInputSource.GamepadCount);
		for (int32 i < mInputSource.GamepadCount)
		{
			if (let pad = mInputSource.GetGamepad(i))
				line.AppendF(" [{} '{}' connected {} left ({:0.00},{:0.00}) south {}]", pad.Index, pad.Name, pad.Connected,
					pad.Axis(.LeftX), pad.Axis(.LeftY), pad.IsButtonDown(.South));
		}
		let actions = scope String();
		mInputRuntime.AppendStateSummary(actions);
		line.AppendF(" | {}", actions);
		GlobalLog(.Information, line);
	}

	/// Nought unread, 1 tracing, -1 not.
	private static int sTraceInput = 0;

	// ==================== Networking ====================

	/// This run's networking controller, exposed so an app can reach it directly. The
	/// forwards below are for callers that only want the role controls.
	public NetworkController Network => mNetwork;

	public bool StartServer(uint16 port, bool dedicated) =>
		mNetwork.StartServer(port, dedicated);
	public bool Connect(StringView host, uint16 port) => mNetwork.Connect(host, port);
	public void StopNetworking() => mNetwork.StopNetworking();
	public NetworkManager NetEndpoint => mNetwork.NetEndpoint;
}
