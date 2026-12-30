using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.Profiler;
using Sedulous.Render;
using Sedulous.RenderGraph; // GpuPassTimer: the screen overlays as a GPU pass
using Sedulous.Resource;
using Sedulous.RHI;
using Sedulous.VFS;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Shaders;

namespace Sedulous.Engine.Render;

/// The application level renderer: it owns the frame, the renderer registry and the per scene
/// snapshots, and draws what extraction produced.
///
/// It renders rather than ticks, which is why it sorts LATE: everything that moves has
/// already moved by the time it runs.
class RenderSubsystem : Subsystem, ISceneObserver, ISceneRenderer, IScreenRenderer
{
	/// BORROWED: the owner outlives the subsystem.
	private IDevice mDevice;
	private uint32 mFramesInFlight;

	private ShaderSystemHost mShaderHost = new .() ~ delete _;
	/// BORROWED from the application: where the engine's shader corpus is read from.
	private IFileSystem mDataFileSystem = null;
	/// BORROWED from the host above.
	private ShaderSystem mShaders = null;

	private RendererRegistry mRegistry = new .() ~ delete _;
	/// Per scene contributors, BORROWED, and cleared when their scene is destroyed.
	private List<SceneProvider> mProviders = new .() ~ delete _;

	private OverlayRegistry<ISceneOverlay> mSceneOverlays = new .() ~ delete _;
	private OverlayRegistry<IScreenOverlay> mScreenOverlays = new .() ~ delete _;

	private RenderFrame mFrame = null ~ delete _;
	/// The GPU picker, created on the first request; owned, and freed after the frame.
	private PickSystem mPickSystem = null ~ delete _;
	// ---- the pass set, all OWNED and all OPTIONAL ----
	//
	// Every one of these degrades rather than fails: no clustering falls back to the shader's
	// all lights path, no shadows renders unshadowed, no lighting leaves flat ambient, and no
	// tonemap writes the target directly. That is what lets the renderer come up on a machine
	// that cannot do all of it.
	private PipelineStateCache mPsoCache = null ~ delete _;
	private MaterialSystem mMaterialSystem = null ~ delete _;
	private MeshRenderer mMeshRenderer = null ~ delete _;
	private SpriteRenderer mSpriteRenderer = null ~ delete _;
	private ClusterSystem mClusterSystem = null ~ delete _;
	private TonemapPass mTonemapPass = null ~ delete _;
	private ShadowSystem mShadowSystem = null ~ delete _;
	private IBLSystem mIblSystem = null ~ delete _;
	private ReflectionProbeSystem mProbeSystem = null ~ delete _;
	private SkyPass mSkyPass = null ~ delete _;
	private BloomPass mBloomPass = null ~ delete _;
	private TaaPass mTaaPass = null ~ delete _;
	private AoPass mAoPass = null ~ delete _;
	private SsrPass mSsrPass = null ~ delete _;
	private SsgiPass mSsgiPass = null ~ delete _;
	private FxaaPass mFxaaPass = null ~ delete _;
	private DebugBlitPass mDebugBlitPass = null ~ delete _;
	private DecalPass mDecalPass = null ~ delete _;
	private DistortionPass mDistortionPass = null ~ delete _;
	private DebugDrawPass mDebugPass = null ~ delete _;
	private ExposurePass mExposurePass = null ~ delete _;

	// ---- the snapshot pool ----
	//
	// One snapshot per scene per frame, REUSED across frames rather than reallocated, with the
	// owners recorded alongside so two views of one scene share the extraction instead of
	// doing it twice.
	private List<ExtractedScene> mScenes = new .() ~ DeleteContainerAndItems!(_);
	private int mSceneCount = 0;
	private List<Scene> mSnapshotOwners = new .() ~ delete _;
	/// Per worker extraction arenas, provisioned once a frame.
	private RenderContext mRenderContext = new .() ~ delete _;

	/// Read once, from the environment, so an occlusion debug view can be forced on without a
	/// rebuild when comparing backends.
	private bool mAoDebugEnvRead = false;
	private int32 mAoDebugEnv = 0;

	// ---- global post override ----
	//
	// Exposure, bloom and the rest are AUTHORED per scene and resolved per view. These stay as
	// a GLOBAL override for a sample's debug panel: touching ANY of them latches the flag, and
	// the resolve then prefers these over what the scene authored. Left alone, which is the
	// editor's path, the scene's own settings drive.
	private bool mGlobalPostActive = false;
	private float mExposure = 1.0f;
	/// The WIND sway's clock.
	private float mTimeSeconds = 0.0f;
	private bool mBloomEnabled = true;
	private float mBloomIntensity = 0.05f;
	private float mBloomThreshold = 1.0f;
	private float mBloomKnee = 0.6f;
	/// Partial by default, because full darkens a curved surface more than it should.
	private AoMode mAoMode = .Off;
	private float mAoStrength = 0.6f;
	private float mAoRadius = 0.5f;
	private float mAoIntensity = 1.0f;
	/// A pure renderer toggle rather than an override, so it does NOT latch.
	private int32 mAoDebug = 0;
	private bool mSsrEnabled = false;
	private SsrParams mSsrParams = .();
	/// The level every view draws at (QualityFor), and a viewport's own, each owned.
	private RenderQualitySettings mQuality = new .() ~ delete _;
	private Dictionary<void*, RenderQualitySettings> mViewportQuality = new .() ~ DeleteDictionaryAndValues!(_);
	/// The ceiling the device reported, filled once the passes are built.
	private uint32 mMaxMsaaSamples = 1;
	/// Null means multisampling is unavailable, whatever the device reports.
	private MsaaResolvePass mMsaaResolvePass = null ~ delete _;
	private bool mInstanceSharing = true;
	/// SetMeshScenes: a scene's retained meshes and what keeps them in step with it.
	private class RetainedMeshes
	{
		public MeshScene Meshes = new .();
		public MeshSceneFeeder Feeder;
		/// The feeder's. BORROWED.
		public ResourceManager Resources;
		/// Debug: every cMeshSceneCheckInterval-th sync is compared with extraction.
		public uint32 Syncs = 0;
		/// Debug: a difference is said once per scene.
		public bool Warned = false;

		public this(Scene scene, ResourceManager resources)
		{
			Feeder = new .(scene, Meshes, resources);
			Resources = resources;
		}

		/// The feeder first: it lets go of the scene's lists and borrows the meshes.
		public ~this()
		{
			delete Feeder;
			delete Meshes;
		}
	}
	/// Debug builds compare each mesh scene with a fresh extraction this often (in syncs).
	private const uint32 cMeshSceneCheckInterval = 120;
	/// On by default; `--no-mesh-scene` draws plain meshes from extraction, the path a mesh scene is
	/// compared against.
	private bool mMeshScenesOn = true;
	/// What the scenes' references resolve through, asked each frame (it may be replaced). OWNED.
	private delegate ResourceManager() mMeshSceneResources = null ~ delete _;
	private Dictionary<Scene, RetainedMeshes> mMeshScenes = new .() ~ DeleteDictionaryAndValues!(_);
	private bool mViewCulling = true;
	private bool mFxaaEnabled = false;
	private float mFxaaSubpixel = 0.75f;
	private bool mTaaEnabled = false;
	private float mTaaBlend = 0.97f;
	private float mTaaGamma = 1.25f;
	/// How fast the history drops with motion, per pixel of motion a frame.
	private float mTaaMotionScale = 1.0f / 32.0f;

	// ---- debug draw destinations ----
	private DebugDraw mDebugGlobal = new .() ~ delete _;
	private DebugDraw mDebugScreen = new .() ~ delete _;
	private Dictionary<Scene, DebugDraw> mDebugScenes = new .() ~ DeleteDictionaryAndValues!(_);
	/// DrawnCamera: each scene's camera as last drawn through its own primary camera.
	private Dictionary<Scene, ViewCamera> mDrawnCameras = new .() ~ delete _;

	/// Counts BeginRendering: a target camera's interval runs on it.
	private uint64 mFrameNumber = 0;
	/// The scenes whose target cameras rendered this frame. BORROWED.
	private List<Scene> mTargetScenes = new .() ~ delete _;
	/// Inside RenderTargetCameras: its views render no targets of their own and draw no
	/// scene debug lines or scene tier overlays.
	private bool mRenderingTargets = false;
	/// RenderTargetCameras' list, kept between frames.
	private List<TargetCameraView> mTargetViews = new .() ~ delete _;
	private Dictionary<void*, DebugDraw> mDebugViews = new .() ~ DeleteDictionaryAndValues!(_);

	// ---- the screen overlay attachment ----
	//
	// A stencil buffer for the screen tier's stencil then cover fills, cached at the target
	// size. A resize destroys the old pair (the device keeps it while a frame in flight reads
	// it) and recreates at the new size.
	private bool mOverlayDsProbed = false;
	private TextureFormat mOverlayDsFormat = .Undefined;
	private TextureHandle mOverlayDsTexture = .Invalid;
	private TextureViewHandle mOverlayDsView = .Invalid;
	private uint32 mOverlayDsWidth = 0;
	private uint32 mOverlayDsHeight = 0;
	/// The screen overlays on the GPU as the profiler's `gui.screen`: a timer for each
	/// RenderOverlays call of a frame, in call order (an editor draws a game's overlays once for
	/// each view of it), since a timer measures one pass a frame.
	private List<GpuPassTimer> mOverlayTimers = new .() ~ DeleteContainerAndItems!(_);
	private uint64 mOverlayTimerFrame = uint64.MaxValue;
	private int mOverlayTimersUsed = 0;

	/// The PREVIOUS frame's graph inventory, OWNED, taken at compose time while the graph
	/// still holds it: the next begin rebuilds the graph and it would be gone.
	private List<DebugResourceInfo> mDebugResourceSnapshot = new .() ~ DeleteContainerAndItems!(_);

	/// The data mount is BORROWED: the application resolves the data root, owns the mount and
	/// outlives every subsystem it hands it to.
	public this(IDevice device, uint32 framesInFlight, IFileSystem dataFileSystem)
	{
		mDevice = device;
		mFramesInFlight = (framesInFlight < 1) ? 1 : framesInFlight;
		mDataFileSystem = dataFileSystem;
	}

	/// The overlay pass makes its depth target on first use, initialized or not, so one never
	/// shut down still holds it.
	public ~this()
	{
		ReleaseOverlayDepth();
		ClearAndDeleteItems!(mOverlayTimers); // their query sets, while the device lives
	}

	/// Renders rather than ticks, so it runs after everything that moves has moved.
	public override int32 UpdateOrder => 1000;

	/// Ready once the frame exists. Everything below it is inert until then, which is what a
	/// machine with no shaders gets rather than a crash.
	public bool IsReady => mFrame != null;

	public IDevice Device => mDevice;
	public ShaderSystem Shaders => mShaders;
	public uint32 FramesInFlight => mFramesInFlight;

	// ---- extension seam --------------------------------------------------------------------

	/// The BUILT IN mesh renderer's registration id, which is what mesh shaped data routes to.
	/// A producer of MeshRenderData outside the extractor stamps THIS, never a literal nought.
	public uint16 MeshRendererId => (mMeshRenderer != null) ? mMeshRenderer.RendererId : 0;

	/// Registers an external renderer, BORROWED, and hands back the dispatch id to stamp on
	/// its render data. The pipeline drives the whole registry per frame.
	public uint16 RegisterRenderer(Renderer renderer)
	{
		mRegistry.Register(renderer);
		return renderer.RendererId;
	}

	/// Removes a renderer registered above (a plugin's part, as it unloads). The caller frees
	/// its GPU resources only once the frames in flight that used them have finished.
	public void UnregisterRenderer(Renderer renderer)
	{
		mRegistry.Unregister(renderer);
	}

	/// Registers a render data provider FOR a scene, BORROWED. It is invoked during that
	/// scene's extraction and dropped when the scene is destroyed.
	public void RegisterProvider(Scene scene, IRenderDataProvider provider)
	{
		mProviders.Add(SceneProvider(scene, provider));
	}

	/// Removes `provider` from every scene it was registered for (its plugin unloading while
	/// the scenes live on).
	public void UnregisterProvider(IRenderDataProvider provider)
	{
		for (int i = mProviders.Count - 1; i >= 0; i--)
		{
			if (mProviders[i].Provider === provider)
				mProviders.RemoveAt(i);
		}
	}

	/// Whether `provider` is registered for `scene` (its extraction will call it).
	public bool HasProvider(Scene scene, IRenderDataProvider provider)
	{
		for (let entry in mProviders)
		{
			if ((entry.Scene === scene) && (entry.Provider === provider))
				return true;
		}
		return false;
	}

	// ---- frame -----------------------------------------------------------------------------

	/// The frame delta reaches the pipeline, where the auto exposure eases against it.
	public override void Update(float deltaTime)
	{
		if (mFrame != null)
			mFrame.SetDeltaSeconds(deltaTime);
	}

	/// Drops everything keyed on a scene that is going away.
	///
	/// The providers are borrowed and about to dangle. The debug list has to go for a second
	/// reason: the map is keyed on the scene itself and anything may mint an entry, so without
	/// this every reload leaks one, and a recycled address would silently adopt the dead
	/// scene's drawings.
	public void OnDestroying(Scene scene)
	{
		for (int i = mProviders.Count - 1; i >= 0; i--)
		{
			if (mProviders[i].Scene === scene)
				mProviders.RemoveAt(i);
		}

		if (mDebugScenes.GetAndRemove(scene) case .Ok(let pair))
			delete pair.value;
		mDrawnCameras.Remove(scene);

		// Its retained meshes: the feeder lets go of the scene's lists while the scene is still here.
		if (mMeshScenes.GetAndRemove(scene) case .Ok(let retained))
		{
			if (mMeshRenderer != null)
				mMeshRenderer.ForgetMeshScene(retained.value.Meshes);
			delete retained.value;
		}
	}

	// ---- global post override ---------------------------------------------------------------

	/// Whether any global setter has been touched. Until one is, the scene's authored settings
	/// are what resolve.
	public bool GlobalPostActive => mGlobalPostActive;

	/// The application's run clock in seconds, handed to the frame every time rendering
	/// begins: the WIND vertex sway's phase. Not a post setting, so it does not take the
	/// global override with it.
	public float TimeSeconds
	{
		get => mTimeSeconds;
		set => mTimeSeconds = value;
	}

	/// The linear multiplier the tonemap applies.
	public float Exposure
	{
		get => mExposure;
		set { mExposure = value; mGlobalPostActive = true; }
	}

	/// Off skips the whole pyramid rather than running it at zero strength.
	public bool BloomEnabled
	{
		get => mBloomEnabled;
		set { mBloomEnabled = value; mGlobalPostActive = true; }
	}

	public float BloomIntensity
	{
		get => mBloomIntensity;
		set { mBloomIntensity = value; mGlobalPostActive = true; }
	}

	public float BloomThreshold
	{
		get => mBloomThreshold;
		set { mBloomThreshold = value; mGlobalPostActive = true; }
	}

	public float BloomKnee
	{
		get => mBloomKnee;
		set { mBloomKnee = value; mGlobalPostActive = true; }
	}

	public AoMode AoMode
	{
		get => mAoMode;
		set { mAoMode = value; mGlobalPostActive = true; }
	}

	/// The composite amount.
	public float AoStrength
	{
		get => mAoStrength;
		set { mAoStrength = value; mGlobalPostActive = true; }
	}

	/// The world space radius the estimator searches.
	public float AoRadius
	{
		get => mAoRadius;
		set { mAoRadius = value; mGlobalPostActive = true; }
	}

	public float AoIntensity
	{
		get => mAoIntensity;
		set { mAoIntensity = value; mGlobalPostActive = true; }
	}

	/// Which intermediate the occlusion pass shows. A frame global debug view, NOT an
	/// override, so it deliberately does not latch the flag.
	public int32 AoDebug
	{
		get => mAoDebug;
		set => mAoDebug = value;
	}

	public bool SsrEnabled
	{
		get => mSsrEnabled;
		set { mSsrEnabled = value; mGlobalPostActive = true; }
	}

	public SsrParams* SsrParams => &mSsrParams;

	/// The quality level every view draws at (the player's, from its project and preset; the
	/// engine's own highest until a host sets one): its MSAA count and antialiasing, and its tiers
	/// over what each scene asks for. The count is clamped per view to the device. Not part of
	/// the global override: the host's, applied over either. BORROWED; SetQuality copies.
	public RenderQualitySettings Quality => mQuality;

	/// The shadow textures and the environment's prefiltered maps are shared by every view, so
	/// they follow this level's tiers, not a viewport's.
	public void SetQuality(RenderQualitySettings quality)
	{
		quality.CopyTo(mQuality);
		ApplyShadowResolution();
		ApplyEnvironmentResolution();
	}

	/// The cascades' and the atlas tiles' sizes, from the level's shadows tier.
	private void ApplyShadowResolution()
	{
		if (mShadowSystem == null)
			return;
		let sizes = QualityApply.ShadowResolutionFor(mQuality.Shadows);
		mShadowSystem.SetResolutions(sizes.cascade, sizes.atlasTile);
	}

	/// The sky's prefiltered lighting every scene's context bakes at, and the reflection
	/// probes', from the level's environment tier.
	private void ApplyEnvironmentResolution()
	{
		if (mIblSystem != null)
			mIblSystem.SetPrefilterResolution(QualityApply.EnvironmentResolutionFor(mQuality.EnvironmentResolution));
		if (mProbeSystem != null)
			mProbeSystem.SetResolution(QualityApply.ProbeResolutionFor(mQuality.EnvironmentResolution));
	}

	/// A level for the views drawn with `viewportKey` alone (a Game tab plays at its game's level
	/// while the editor's own views keep theirs), copied, until cleared.
	public void SetViewportQuality(void* viewportKey, RenderQualitySettings quality)
	{
		if (mViewportQuality.TryGetValue(viewportKey, let existing))
		{
			quality.CopyTo(existing);
			return;
		}
		let own = new RenderQualitySettings();
		quality.CopyTo(own);
		mViewportQuality[viewportKey] = own;
	}

	public void ClearViewportQuality(void* viewportKey)
	{
		if (mViewportQuality.GetAndRemove(viewportKey) case .Ok(let entry))
			delete entry.value;
	}

	/// The level the views drawn with `viewportKey` take: its own, else the global one. BORROWED.
	public RenderQualitySettings QualityFor(void* viewportKey)
	{
		if ((viewportKey != null) && mViewportQuality.TryGetValue(viewportKey, let own))
			return own;
		return mQuality;
	}

	/// The post processing a view of `scene` drawn with `viewportKey` gets: the global override
	/// once one of its setters was called, else the scene's authored settings (or its
	/// profile's); either way under that view's quality level, whose antialiasing the global
	/// override's own replaces.
	public ViewPostConfig ViewPost(Scene scene, void* viewportKey = null)
	{
		var post = ViewPostConfig();
		if (mGlobalPostActive)
		{
			post.Exposure = mExposure;
			// The legacy global API has no operator toggle.
			post.AgxTonemap = true;
			post.BloomEnabled = mBloomEnabled;
			post.BloomThreshold = mBloomThreshold;
			post.BloomKnee = mBloomKnee;
			post.BloomIntensity = mBloomIntensity;
			post.AoMode = (uint32)mAoMode;
			post.AoStrength = mAoStrength;
			post.AoRadius = mAoRadius;
			post.AoIntensity = mAoIntensity;
			post.TaaEnabled = mTaaEnabled;
			post.TaaBlend = mTaaBlend;
			post.TaaGamma = mTaaGamma;
			post.FxaaEnabled = mFxaaEnabled;
			post.FxaaSubpixel = mFxaaSubpixel;
			post.SsrEnabled = mSsrEnabled;
			post.SsrIntensity = mSsrParams.Intensity;
		}
		else if (let system = scene.GetSystem<PostProcessSystem>())
		{
			post = ScenePost.Resolve(*system.Effective); // the scene's, or its profile's
		}
		// A fade (a sequence's) is the scene's at run time, over either.
		if (let system = scene.GetSystem<PostProcessSystem>())
		{
			let fade = system.Fade;
			post.Fade = .(fade.Color.R, fade.Color.G, fade.Color.B, Math.Clamp(fade.Amount, 0.0f, 1.0f));
		}
		// The view's quality level over either: its MSAA count, its tiers over the effects and its
		// antialiasing, unless a debug panel set its own.
		QualityApply.Apply(ref post, QualityFor(viewportKey), !mGlobalPostActive);
		return post;
	}

	/// Whether this EXACT count is usable on the active device.
	///
	/// The valid set is not contiguous, since some backends offer only one and four, so a
	/// menu has to ask per count rather than assume everything up to a ceiling.
	public bool SupportsMsaaSamples(uint32 count)
	{
		// One is always available, and is what off means.
		if (count <= 1)
			return true;

		// Multisampling needs the resolve pass. Without it, or without a device, only one is
		// usable however capable the hardware is.
		if ((mMsaaResolvePass == null) || (mDevice == null))
			return false;

		return (count <= mMaxMsaaSamples) && mDevice.SupportsSampleCount(count);
	}

	/// Builds the instance data once and shares it between the depth prepass and the forward
	/// pass, rather than filling it twice.
	public bool InstanceSharing
	{
		get => mInstanceSharing;
		set => mInstanceSharing = value;
	}

	/// Whether camera views draw their plain meshes from a retained mesh scene kept per scene (fed
	/// from what changed) instead of from the frame's extracted items. Off by default: both paths
	/// stay until they are measured against each other (`--mesh-scene` turns it on). Turned off,
	/// the scenes' meshes stop being kept and extraction draws them.
	public bool MeshScenes
	{
		get => mMeshScenesOn;
		set
		{
			if (!value && mMeshScenesOn)
				ForgetMeshScenes();
			mMeshScenesOn = value;
		}
	}

	/// The manager the scenes' references resolve through, asked each frame since it may be
	/// replaced: a reload behind a reference is seen through it, and a new one describes every
	/// mesh again. TAKES OWNERSHIP of the delegate.
	public void SetMeshSceneResources(delegate ResourceManager() resources)
	{
		delete mMeshSceneResources;
		mMeshSceneResources = resources;
	}

	/// A scene's retained meshes, made on first use and brought up to date: RenderScene calls it
	/// on a scene's first view of a frame while mesh scenes are on.
	public MeshScene SyncMeshScene(Scene scene)
	{
		using (ProfileScope("Render.MeshSceneSync"))
		{
			let resources = (mMeshSceneResources != null) ? mMeshSceneResources() : null;
			RetainedMeshes retained;
			if (!mMeshScenes.TryGetValue(scene, out retained))
			{
				retained = new RetainedMeshes(scene, resources);
				mMeshScenes[scene] = retained;
			}
			if (retained.Resources !== resources)
			{
				retained.Feeder.SetResources(resources);
				retained.Resources = resources;
			}
			using (ProfileScope("MeshScene.BeginFrame"))
			{
				retained.Meshes.BeginFrame(); // last frame's changes went up with last frame
			}
			retained.Feeder.Sync();
#if DEBUG
			if (++retained.Syncs % cMeshSceneCheckInterval == 0)
				CheckMeshScene(scene, retained);
#endif
			return retained.Meshes;
		}
	}

	/// A change the feeder missed is a stale mesh: extracts the scene as the item path would and
	/// compares. Said once per scene, the first difference named.
	private void CheckMeshScene(Scene scene, RetainedMeshes retained)
	{
		using (ProfileScope("Render.MeshSceneCheck"))
		{
			let extracted = scope ExtractedScene();
			RenderExtract.ExtractSceneInto(scene, extracted);
			let first = scope String();
			let differing = retained.Feeder.Compare(extracted, first);
			if ((differing > 0) && !retained.Warned)
			{
				GlobalLog(.Warning, "Render: mesh scene of '{}' differs from extraction: {} meshes; {}", scene.Name,
					differing, first);
				retained.Warned = true;
			}
		}
	}

	/// A scene's retained meshes as they stand, or null (off, or not drawn yet).
	public MeshScene MeshSceneOf(Scene scene) =>
		mMeshScenes.TryGetValue(scene, let retained) ? retained.Meshes : null;

	/// Lets every scene's retained meshes go, each feeder letting go of its scene's lists.
	private void ForgetMeshScenes()
	{
		for (let retained in mMeshScenes.Values)
		{
			if (mMeshRenderer != null)
				mMeshRenderer.ForgetMeshScene(retained.Meshes);
			delete retained;
		}
		mMeshScenes.Clear();
	}

	/// Skips renderables outside the camera frustum, per view. Off by default: it is a no op
	/// for a benchmark that frames everything and a win for a real scene with much off screen.
	/// Shadow casters are gathered separately, so culling the camera view never drops a shadow.
	public bool ViewCulling
	{
		get => mViewCulling;
		set => mViewCulling = value;
	}

	/// Last frame's totals, summed over views. Both nought when culling was off.
	public void ViewCullStats(out uint32 culled, out uint32 total)
	{
		if (mFrame != null)
		{
			mFrame.CullStats(out culled, out total);
			return;
		}
		culled = 0;
		total = 0;
	}

	/// The fallback when temporal is off. Ignored while it is on.
	public bool FxaaEnabled
	{
		get => mFxaaEnabled;
		set { mFxaaEnabled = value; mGlobalPostActive = true; }
	}

	public float FxaaSubpixel
	{
		get => mFxaaSubpixel;
		set { mFxaaSubpixel = value; mGlobalPostActive = true; }
	}

	public bool TaaEnabled
	{
		get => mTaaEnabled;
		set { mTaaEnabled = value; mGlobalPostActive = true; }
	}

	/// The history weight, which is what stability trades against ghosting.
	public float TaaBlend
	{
		get => mTaaBlend;
		set { mTaaBlend = value; mGlobalPostActive = true; }
	}

	public float TaaGamma
	{
		get => mTaaGamma;
		set { mTaaGamma = value; mGlobalPostActive = true; }
	}

	/// How fast the history is dropped as things move.
	public float TaaMotionScale
	{
		get => mTaaMotionScale;
		set => mTaaMotionScale = value;
	}

	// ---- debug draw -------------------------------------------------------------------------
	//
	// Destinations by WHERE the draw lands. Global goes into every view; a scene's goes into
	// every view OF THAT SCENE, so two scenes side by side do not bleed into each other; a
	// view's goes only into the one view whose key matches, which keeps an editor viewport's
	// grid out of a second view of the same scene; the screen one is drawn ONCE over the whole
	// window, so a three dimensional call there has no camera and is ignored.

	public DebugDraw DebugGlobal => mDebugGlobal;
	public DebugDraw DebugScreen => mDebugScreen;

	/// The camera `scene` was last drawn through by its own primary camera, at the shape it drew
	/// at and unjittered: what a script's view ray goes through, so a pointer meets what it is
	/// over. False when the scene has not been drawn that way (headless, or only through an
	/// editor's camera).
	public bool DrawnCamera(Scene scene, out ViewCamera outCamera)
	{
		if (mDrawnCameras.TryGetValue(scene, let drawn))
		{
			outCamera = drawn;
			return true;
		}
		outCamera = .();
		return false;
	}

	public DebugDraw DebugScene(Scene scene)
	{
		if (mDebugScenes.TryGetValue(scene, let existing))
			return existing;

		let created = new DebugDraw();
		mDebugScenes[scene] = created;
		return created;
	}

	public DebugDraw DebugView(void* viewportKey)
	{
		if (mDebugViews.TryGetValue(viewportKey, let existing))
			return existing;

		let created = new DebugDraw();
		mDebugViews[viewportKey] = created;
		return created;
	}

	// ---- GPU picking ------------------------------------------------------------------------

	/// Asks for the entities under a viewport rect, in the coordinates of the viewport's last
	/// RenderScene. Returns the request id, or PickSystem.cInvalidRequest for a null key. The
	/// pass is declared in the next frame that renders the viewport, and the result is
	/// readable a couple of frames later through TryTakePickResult.
	public uint32 RequestPick(void* viewportKey, int32 x, int32 y, uint32 width = 1,
		uint32 height = 1)
	{
		if ((viewportKey == null) || (mDevice == null))
			return PickSystem.cInvalidRequest;
		EnsurePickSystem();
		return mPickSystem.Request(viewportKey, .(x, y, width, height));
	}

	/// Takes a finished request's hits. False while it is still in flight, or once it has
	/// expired or been cancelled.
	public bool TryTakePickResult(uint32 request, PickResult outResult)
	{
		if (mPickSystem == null)
			return false;
		return mPickSystem.TryTakeResult(request, outResult);
	}

	public bool IsPickPending(uint32 request)
	{
		return (mPickSystem != null) && mPickSystem.IsPending(request);
	}

	/// Drops every request against a viewport: for a viewport closing while a pick is in
	/// flight.
	public void CancelPicks(void* viewportKey)
	{
		if (mPickSystem != null)
			mPickSystem.Cancel(viewportKey);
	}

	private void EnsurePickSystem()
	{
		if (mPickSystem != null)
			return;
		mPickSystem = new PickSystem(mDevice);
		if (mFrame != null)
			mFrame.SetPick(mPickSystem);
	}

	// ---- environment source -----------------------------------------------------------------

	/// Sets the scene's equirectangular environment, as four floats per texel.
	///
	/// The image based lighting rebuilds from it when the sky mode asks for one. A COPY is
	/// taken and uploaded next frame, and it is a no op where lighting is unavailable.
	public void SetSkyEquirect(uint32 width, uint32 height, Span<float> rgba)
	{
		if (mIblSystem != null)
			mIblSystem.SetEquirect(width, height, rgba);
	}

	/// Sets the scene's cube environment: six faces concatenated in the usual axis order.
	public void SetSkyCubemap(uint32 faceSize, Span<uint8> sixFaces)
	{
		if (mIblSystem != null)
			mIblSystem.SetCubemap(faceSize, sixFaces);
	}


	// ---- bring up ---------------------------------------------------------------------------

	protected override void OnInit()
	{
		// The host settles the pack versus compiler question: a cooked pack in the data root
		// means no compiler is needed, and otherwise it stands one up over the root's Shaders
		// folder with hot reload. Every consumer uses the same host over the same mount.
		if (mShaderHost.Initialize(mDevice, mDataFileSystem) case .Err)
			return; // neither a compiler nor a pack, so the renderer stays inert

		mShaders = mShaderHost.System;

		let format = mDevice.PreferredShaderFormat;
		if (mShaderHost.UsingPack)
		{
			GlobalLog(.Information, "RenderSubsystem: using a cooked shader pack, {} variants", mShaderHost.PackVariantCount);
		}
		else if (format == .WGSL)
		{
			// The runtime compiler cannot emit this format at all, so every lookup will miss
			// and the scene renders BLACK. Said loudly, because the symptom otherwise looks
			// like a broken scene rather than a missing cook.
			GlobalLog(.Error, "RenderSubsystem: the device wants WGSL and there is no cooked pack. The runtime compiler cannot produce WGSL, so NOTHING will render.");
		}

		mPsoCache = new PipelineStateCache(mShaders, mDevice);
		mMaterialSystem = new MaterialSystem();
		if (mMaterialSystem.Initialize(mDevice) case .Err)
		{
			DeleteAndNullify!(mMaterialSystem);
			return;
		}

		mMeshRenderer = new MeshRenderer(mDevice, mShaders, mPsoCache, mMaterialSystem,
			mFramesInFlight);
		if (mMeshRenderer.Initialize() case .Err)
		{
			DeleteAndNullify!(mMeshRenderer);
			return;
		}
		// FIRST, so it takes renderer id nought, which is what render data defaults to.
		mRegistry.Register(mMeshRenderer);

		// Sprites register next, taking id one, and share the blended forward pass.
		mSpriteRenderer = new SpriteRenderer(mDevice, mShaders, mFramesInFlight);
		if (mSpriteRenderer.Initialize() case .Ok)
		{
			mRegistry.Register(mSpriteRenderer);
		}
		else
		{
			DeleteAndNullify!(mSpriteRenderer);
		}

		// Clustered light culling, one compute pass per view.
		mClusterSystem = new ClusterSystem(mDevice, mShaders, mFramesInFlight);
		if (mClusterSystem.Initialize() case .Err)
			DeleteAndNullify!(mClusterSystem);

		// The forward pass renders linear high range colour; this maps it to the target.
		mTonemapPass = new TonemapPass(mDevice, mShaders, mFramesInFlight);
		if (mTonemapPass.Initialize() case .Err)
			DeleteAndNullify!(mTonemapPass);

		mShadowSystem = new ShadowSystem(mDevice, mFramesInFlight);
		if (mShadowSystem.Initialize() case .Err)
			DeleteAndNullify!(mShadowSystem);
		else
		{
			mShadowSystem.SetShaderSystem(mShaders);
			// A level set before the renderer started (a host's first SetQuality).
			ApplyShadowResolution();
		}

		mIblSystem = new IBLSystem(mDevice, mShaders);
		if (mIblSystem.Initialize() case .Err)
			DeleteAndNullify!(mIblSystem);

		mProbeSystem = new ReflectionProbeSystem(mDevice, mShaders);
		// Made at the level's size (a host's first SetQuality, before the renderer started).
		mProbeSystem.SetResolution(QualityApply.ProbeResolutionFor(mQuality.EnvironmentResolution));
		if (mProbeSystem.Initialize() case .Err)
			DeleteAndNullify!(mProbeSystem);
		ApplyEnvironmentResolution();

		// The visible sky, drawn from the environment.
		mSkyPass = new SkyPass(mDevice, mShaders, mFramesInFlight);
		if (mSkyPass.Initialize() case .Err)
			DeleteAndNullify!(mSkyPass);

		mBloomPass = new BloomPass(mDevice, mShaders);
		if (mBloomPass.Initialize() case .Err)
			DeleteAndNullify!(mBloomPass);

		mTaaPass = new TaaPass(mDevice, mShaders);
		if (mTaaPass.Initialize() case .Err)
			DeleteAndNullify!(mTaaPass);

		mAoPass = new AoPass(mDevice, mShaders);
		if (mAoPass.Initialize() case .Err)
			DeleteAndNullify!(mAoPass);

		mSsrPass = new SsrPass(mDevice, mShaders);
		if (mSsrPass.Initialize() case .Err)
			DeleteAndNullify!(mSsrPass);

		mSsgiPass = new SsgiPass(mDevice, mShaders);
		if (mSsgiPass.Initialize() case .Err)
			DeleteAndNullify!(mSsgiPass);

		// Without the resolve pass multisampling is unavailable whatever the device can do,
		// and every view clamps itself to one sample.
		mMsaaResolvePass = new MsaaResolvePass(mDevice, mShaders);
		if (mMsaaResolvePass.Initialize() case .Err)
			DeleteAndNullify!(mMsaaResolvePass);

		mMaxMsaaSamples = (mMsaaResolvePass != null) ? mDevice.MaxColorDepthSampleCount : 1;
		GlobalLog(.Information, "RenderSubsystem: scene pass multisampling resolve={} ceiling={}x",
			(mMsaaResolvePass != null) ? "ok" : "FAILED", mMaxMsaaSamples);

		mFxaaPass = new FxaaPass(mDevice, mShaders, mFramesInFlight);
		if (mFxaaPass.Initialize() case .Err)
			DeleteAndNullify!(mFxaaPass);

		mDebugBlitPass = new DebugBlitPass(mDevice, mShaders, mFramesInFlight);
		if (mDebugBlitPass.Initialize() case .Err)
			DeleteAndNullify!(mDebugBlitPass);

		mDecalPass = new DecalPass(mDevice, mShaders, mFramesInFlight);
		if (mDecalPass.Initialize() case .Err)
			DeleteAndNullify!(mDecalPass);

		// Bends the lit image by what distorts in a view. Optional.
		mDistortionPass = new DistortionPass(mDevice, mShaders, mFramesInFlight);
		if (mDistortionPass.Initialize() case .Err)
			DeleteAndNullify!(mDistortionPass);

		mDebugPass = new DebugDrawPass(mDevice, mShaders, mFramesInFlight);
		if (mDebugPass.Initialize() case .Err)
			DeleteAndNullify!(mDebugPass);

		// Auto exposure goes quiet if this fails; the fixed setting still works.
		mExposurePass = new ExposurePass(mDevice, mShaders, mFramesInFlight);
		if (mExposurePass.Initialize() case .Err)
			DeleteAndNullify!(mExposurePass);

		mFrame = new RenderFrame(mDevice, mRegistry, mFramesInFlight, mClusterSystem,
			mTonemapPass, mShadowSystem, mIblSystem, mSkyPass, mBloomPass, mTaaPass, mAoPass,
			mFxaaPass, mExposurePass, mDebugBlitPass);
		if (mPickSystem != null)
			mFrame.SetPick(mPickSystem);
	}

	/// Registers as a scene observer, which is how the borrowed providers get cleaned up.
	protected override void OnReady()
	{
		if (Manager == null)
			return;

		if (let scenes = Manager.GetSubsystem<Sedulous.Engine.Scene.SceneSubsystem>())
			scenes.RegisterObserver(this, .Destroying);
	}

	/// Destroys the screen overlay attachment outright rather than retiring it: the device is
	/// idle, or never used it, so nothing is still reading it.
	private void ReleaseOverlayDepth()
	{
		if (mOverlayDsView.IsValid)
			mDevice.DestroyTextureView(ref mOverlayDsView);
		if (mOverlayDsTexture.IsValid)
			mDevice.DestroyTexture(ref mOverlayDsTexture);
	}

	protected override void OnShutdown()
	{
		if (Manager != null)
		{
			if (let scenes = Manager.GetSubsystem<Sedulous.Engine.Scene.SceneSubsystem>())
				scenes.UnregisterObserver(this);
		}

		// The GPU has to finish before anything it is still reading is freed.
		mDevice.WaitIdle();

		// Feeders let go of their scenes' lists; the buffers go before the renderer.
		ForgetMeshScenes();
		ReleaseOverlayDepth();

		// EXPLICITLY ORDERED, rather than left to the field destructors.
		//
		// Beef destroys fields in reverse declaration order, which is not the order these
		// depend on each other in. The frame has to go first, because it holds the per frame
		// bind groups and encoders that still reference descriptor sets the material system
		// owns; freeing those first is what validation catches as a set still in use by a
		// command buffer. Every pass goes before the shader host it borrowed its system from,
		// the mesh renderer before the material system whose instances it holds, and the
		// material system before the pipeline cache.
		//
		// Nulled as they go, so the `~ delete _` on each field is a no-op afterwards.
		DeleteAndNullify!(mFrame);
		// After the frame, which records through it; its readback buffers go straight to the
		// idle device.
		DeleteAndNullify!(mPickSystem);

		DeleteAndNullify!(mClusterSystem);
		DeleteAndNullify!(mTonemapPass);
		DeleteAndNullify!(mExposurePass);
		DeleteAndNullify!(mShadowSystem);
		DeleteAndNullify!(mSkyPass);
		DeleteAndNullify!(mBloomPass);
		DeleteAndNullify!(mTaaPass);
		DeleteAndNullify!(mAoPass);
		DeleteAndNullify!(mSsrPass);
		DeleteAndNullify!(mSsgiPass);
		DeleteAndNullify!(mFxaaPass);
		DeleteAndNullify!(mDecalPass);
		DeleteAndNullify!(mDistortionPass);
		DeleteAndNullify!(mDebugPass);
		DeleteAndNullify!(mDebugBlitPass);
		DeleteAndNullify!(mProbeSystem);
		DeleteAndNullify!(mIblSystem);
		DeleteAndNullify!(mSpriteRenderer);

		DeleteAndNullify!(mMeshRenderer);
		DeleteAndNullify!(mMaterialSystem);
		DeleteAndNullify!(mPsoCache);

		// BORROWED from the host, which owns it and frees it in Shutdown.
		mShaders = null;
		mShaderHost.Shutdown();
	}

	// ---- the frame ---------------------------------------------------------------------------

	/// Opens the frame: hands the renderer everything it needs for it, then begins recording.
	public void BeginRendering(ICommandEncoder encoder, uint32 frameIndex)
	{
		if (mFrame == null)
			return;

		// A shader reload (throttled inside the provider): the passes destroy and rebuild their
		// version stamped pipelines; the device keeps the old ones while frames in flight use
		// them.
		if (mShaders != null)
			mShaders.PumpReloads();

		mSceneCount = 0;
		mTargetScenes.Clear();
		mFrameNumber++;
		// Per frame tags, which is what lets two views of one scene share its snapshot.
		mSnapshotOwners.Clear();
		for (int i < mScenes.Count)
			mSnapshotOwners.Add(null);

		// One arena per worker slot, or a single one where there is no job system.
		let slotCount = HasGlobalJobSystem() ? (uint32)GlobalJobs().SlotCount : 1;
		mRenderContext.BeginFrame(slotCount);

		mFrame.SetExposure(mExposure);
		// The previous value stays behind in the frame, for the motion vectors.
		mFrame.SetTime(mTimeSeconds);
		mFrame.SetBloom(mBloomEnabled ? mBloomIntensity : 0.0f, mBloomThreshold, mBloomKnee);
		mFrame.SetTaa(mTaaEnabled, mTaaBlend, mTaaGamma, mTaaMotionScale);

		// A debug harness: the environment can force the occlusion debug channel to screen, so
		// the reconstruction can be compared across backends without a rebuild.
		if (!mAoDebugEnvRead)
		{
			mAoDebugEnvRead = true;
			let value = scope String();
			if ((Environment.GetEnvironmentVariable("ENV_AO_DEBUG", value) case .Ok)
				&& !value.IsEmpty)
			{
				let first = value[0];
				if (first.IsDigit)
					mAoDebugEnv = (int32)(first - '0');
			}
		}
		if (mAoDebugEnv != 0)
			mAoDebug = mAoDebugEnv;

		mFrame.SetAo(mAoMode, mAoStrength, mAoRadius, mAoIntensity, mAoDebug);
		mFrame.SetFxaa(mFxaaEnabled, mFxaaSubpixel);
		mFrame.SetInstanceSharing(mInstanceSharing);
		mFrame.SetViewCulling(mViewCulling);
		mFrame.SetDebug(mDebugPass, mDebugGlobal, mDebugScreen);
		mFrame.SetSceneOverlays(mSceneOverlays.LiveItems);
		mFrame.SetDecal(mDecalPass);
		mFrame.SetDistortion(mDistortionPass);
		mFrame.SetSsr(mSsrPass);
		mFrame.SetSsgi(mSsgiPass);
		mFrame.SetSsrParams(mSsrEnabled, mSsrParams);
		mFrame.SetMsaaResolve(mMsaaResolvePass);
		mFrame.SetProbes(mProbeSystem);

		// The probe records re-accumulate per scene, so they start empty each frame.
		if (mProbeSystem != null)
			mProbeSystem.BeginFrame();

		mFrame.Begin(encoder, frameIndex);
	}

	/// Collects a scene, seen from its primary camera or from the override, into the frame.
	/// Between the brackets.
	/// A view's history key: the viewport's key, a render texture's view (invalid for the
	/// window's target), the scene and the viewport's corner. Never nought.
	public static uint64 HistoryKeyFor(void* viewportKey, TextureViewHandle targetView, uint64 sceneSerial,
		int32 x, int32 y)
	{
		var hash = FnvOffsetBasis;
		void Mix(uint64 value) { hash = (hash ^ value) &* FnvPrime; }
		Mix((uint64)(int)viewportKey);
		// The handle's own value: the same view the same key every frame.
		Mix(targetView.IsValid ? (uint64)targetView.GetHashCode() : 0);
		Mix(sceneSerial);
		Mix(((uint64)(uint32)x << 32) | (uint32)y);
		return (hash != 0) ? hash : 1;
	}

	public void RenderScene(Scene scene, TextureViewHandle target, TextureFormat targetFormat,
		uint32 width, uint32 height, ViewportRect viewport = .(),
		CameraOverride* cameraOverride = null, TargetState targetState = .(),
		ViewPostOverride* postOverride = null, void* viewportKey = null,
		ViewDebugView debugView = null, SceneSize sceneSize = .())
	{
		if ((mFrame == null) || (!target.IsValid))
			return;

		// ONE extraction per scene per frame: a scene rendered through several views, which is
		// what a split screen is, shares one snapshot, so the per scene shadow, probe and image
		// based lighting work grouped on the snapshot downstream runs once rather than per
		// view. Scenes must not mutate between the renders of one frame, which is the bracket's
		// contract.
		ExtractedScene snapshot = null;
		for (int i < mSceneCount)
		{
			if (mSnapshotOwners[i] === scene)
			{
				snapshot = mScenes[i];
				break;
			}
		}

		let firstSight = (snapshot == null);

		// The view's camera, resolved BEFORE extraction: its position rides on the snapshot for
		// the producers that thin by distance (vegetation's fade).
		var camera = ViewCamera();
		// The camera's entity; none when the host gives its own.
		var cameraEntity = EntityHandle.Invalid;
		// The default backdrop, for a scene with no primary camera: linear, as the cameras'
		// authored colours are decoded.
		var clearColor = CameraOverride().ClearColor;
		if (cameraOverride != null)
		{
			camera = cameraOverride.Camera;
			clearColor = cameraOverride.ClearColor;
		}
		else
		{
			// The clear comes from the camera.
			// The projection takes the shape of what the scene draws at: its own size, else
			// the viewport, else the whole target.
			var aspectWidth = (float)width;
			var aspectHeight = (float)height;
			if (sceneSize.IsSet)
			{
				aspectWidth = sceneSize.Width;
				aspectHeight = sceneSize.Height;
			}
			else if (!viewport.IsFullTarget && (viewport.Height > 0))
			{
				aspectWidth = viewport.Width;
				aspectHeight = viewport.Height;
			}
			if (RenderExtract.ExtractPrimaryCamera(scene, ref camera, &clearColor,
				(aspectHeight > 0.0f) ? (aspectWidth / aspectHeight) : 0.0f, &cameraEntity))
				mDrawnCameras[scene] = camera; // a script's view ray goes through it
		}

		if (firstSight)
		{
			snapshot = AcquireScene();
			while (mSnapshotOwners.Count < mSceneCount)
				mSnapshotOwners.Add(null);
			mSnapshotOwners[mSceneCount - 1] = scene;

			using (ProfileScope("Render.Extract"))
			{
				if (mMeshScenesOn)
				{
					// The scene's plain meshes are its mesh scene's, brought up to date from what
					// changed; only the parts it does not draw (blended slots) are extracted as items.
					snapshot.Reset();
					SyncMeshScene(scene);
					if (mMeshScenes.TryGetValue(scene, let retained))
						RenderExtract.ExtractMeshItemsInto(scene, retained.Feeder.ItemMeshes, snapshot);
				}
				else
				{
					// Parallel where the job system is up, and it resets the snapshot itself.
					RenderExtract.ExtractSceneInto(scene, snapshot, mRenderContext);
				}
				// After the reset, before the providers read it.
				snapshot.SetViewOrigin(camera.Position);
				// The instanced sets: one item each, so O(1) a frame rather than per instance.
				RenderExtract.ExtractInstancedMeshesInto(scene, snapshot);
				// Billboards, into the same snapshot and after the meshes.
				if (mSpriteRenderer != null)
					RenderExtract.ExtractSpritesInto(scene, snapshot, mSpriteRenderer.RendererId);
				// Screen space decals, which are the decal pass rather than the renderer path.
				RenderExtract.ExtractDecalsInto(scene, snapshot);
				// Lights are shading inputs, not draws.
				RenderExtract.ExtractLightsInto(scene, snapshot);
				RenderExtract.ExtractReflectionProbesInto(scene, snapshot);
				RenderExtract.ExtractEnvironmentInto(scene, snapshot);
				// The level's shadows over the scene's.
				QualityApply.Apply(snapshot, QualityFor(viewportKey));
				// A new scene restarts the views' history (the auto exposure snaps to it).
				snapshot.SetSceneSerial(scene.Serial);

				// Downstream systems, particles and world space UI among them, registered for
				// THIS scene contribute into the same snapshot, which is what keeps the
				// renderer ignorant of their types.
				for (let provider in mProviders)
				{
					if ((provider.Scene === scene) && (provider.Provider != null))
						provider.Provider.ExtractRenderData(snapshot);
				}
				// Past the view's budget, the least of the lights are the ones cut.
				snapshot.RankLights();

				// Maps the probes onto persistent array slots; the capture itself is later.
				if (mProbeSystem != null)
					mProbeSystem.Assign(snapshot, snapshot.ReflectionProbes);
			}
		}

		// After extraction, so the snapshot this frame's views share exists, and before this
		// view, so what samples a target this frame sees this frame's image.
		RenderTargetCameras(scene);

		var settings = ViewSettings();
		settings.Clear = .(clearColor.R, clearColor.G, clearColor.B, clearColor.A);
		settings.SceneOverlays = !mRenderingTargets;
		settings.ViewportX = viewport.X;
		settings.ViewportY = viewport.Y;
		settings.ViewportWidth = viewport.Width;
		settings.ViewportHeight = viewport.Height;
		settings.Scene = sceneSize;
		// The picker matches requests to views by this key.
		settings.ViewportKey = viewportKey;
		// Who this view is from frame to frame, for the state it carries between frames (the
		// motion vectors' previous camera, the TAA, SSR, SSGI and exposure histories): its
		// viewport's key (an editor page, the Game tab), or a render texture's own view (target
		// cameras), with the scene and the viewport's corner (split screen). Not the window's
		// target: its view changes with the swapchain image.
		settings.HistoryKey = HistoryKeyFor(viewportKey, mRenderingTargets ? target : .Invalid, scene.Serial,
			viewport.X, viewport.Y);
		// The camera entity the view is drawn from: when the scene's pick moves to another (a
		// switch in a game, a cut in a sequence), the view's history starts fresh.
		settings.CameraKey = cameraEntity.IsAssigned ? ((((uint64)cameraEntity.Generation << 32) | cameraEntity.Index) + 1) : 0;
		settings.TargetTexture = targetState.Texture;
		settings.TargetCurrentState = targetState.CurrentState;
		settings.TargetFinalState = targetState.FinalState;
		settings.TargetAlternateView = targetState.AlternateView;
		settings.EncodedBlending = RenderExtract.CameraBlendsEncoded(scene, cameraEntity,
			(cameraOverride != null) && !mRenderingTargets);

		// This view's post processing: a sample's debug panel override once touched, else the
		// scene's authored settings (the exposure authored in stops resolved to the tonemap's
		// linear multiplier), under the view's quality level either way.
		settings.Post = ViewPost(scene, viewportKey);

		// An editor viewport's show flags: ephemeral per view overrides that strip effects for
		// editing clarity, layered ON TOP of the resolved settings and never written back.
		if (postOverride != null)
		{
			ScenePost.ApplyOverride(ref settings.Post, *postOverride);
			settings.FrustumCull = !postOverride.DisableCulling;
		}

		// The editor's debug view: a pass through selection, validated per view at declare
		// time, so an unknown resource name simply shows the final image.
		if (debugView != null)
			settings.Debug = debugView;

		// The motion vector requirement settles AFTER the overrides. The reflection temporal flag
		// is frame global, which is why it is resolved here rather than in the resolve.
		settings.Post.NeedsMotion = ScenePost.NeedsMotion(settings.Post, mSsrParams.Temporal);

		// The scene pass's multisampling: the AUTHORED intent snapped to what the device does.
		// The supported set is NOT one through the ceiling, the web backend supporting only one
		// and four and never two, so this clamps to the ceiling and then snaps DOWN to the
		// nearest supported count. An unsupported count reaching texture or pipeline creation
		// aborts the device, so it is the snap rather than the clamp that keeps a request for
		// two from taking the web down.
		{
			var samples = (uint32)settings.Post.MsaaSamples;
			if (samples < 1)
				samples = 1;
			if (samples > mMaxMsaaSamples)
				samples = mMaxMsaaSamples;
			while ((samples > 1) && !mDevice.SupportsSampleCount(samples))
				samples >>= 1;
			settings.Post.MsaaSamples = (uint8)samples;
		}

		// Binds the view and builds and sorts its draw list.
		using (ProfileScope("Render.AddView"))
		{
			// EVERY view of a scene draws that scene's own list, which is the physics and
			// navigation debugging a play session shows. A KEYED view ADDITIONALLY draws its
			// own list, the editor's grid and selection gizmos, which never appears in another
			// view of the same scene. Either may be null when nothing was drawn this frame,
			// and the debug pass checks.
			// A target camera's view (a minimap, a monitor) is the game's picture, not a debug
			// view: the scene's debug lines stay out of it.
			void* sceneDebug = null;
			if (!mRenderingTargets && (mDebugScenes.GetValue(scene) case .Ok(let debug)))
				sceneDebug = Internal.UnsafeCastToPtr(debug);

			void* viewDebug = null;
			if (viewportKey != null)
			{
				if (mDebugViews.GetValue(viewportKey) case .Ok(let keyed))
					viewDebug = Internal.UnsafeCastToPtr(keyed);
			}

			let view = mFrame.AddView(snapshot, camera, settings, target, targetFormat, width, height,
				sceneDebug, scene.Key, viewDebug);
			if ((view != null) && mMeshScenesOn)
			{
				if (mMeshScenes.TryGetValue(scene, let retained))
					view.SetMeshScene(retained.Meshes);
			}
		}
	}

	/// Renders `scene`'s target cameras (a camera with a render texture target) into their
	/// textures, once per scene per frame, before the view that asked: the first view of a
	/// scene in a frame calls it after extraction. Hosts change nothing: the player, the Game
	/// tab and the scene page all get target cameras.
	private void RenderTargetCameras(Scene scene)
	{
		if (mRenderingTargets)
			return; // a target's own view: its scene is already being handled
		if (mTargetScenes.Contains(scene))
			return;
		mTargetScenes.Add(scene);
		RenderExtract.CollectTargetCameras(scene, mFrameNumber, mTargetViews);
		if (mTargetViews.IsEmpty)
			return;
		mRenderingTargets = true; // the views below render no targets of their own
		defer { mRenderingTargets = false; }
		for (var view in ref mTargetViews)
		{
			// The factory leaves a render texture shader readable, and so does every render
			// into it, so each render starts and ends there.
			let state = TargetState(view.Target.GpuTexture, .ShaderRead, .ShaderRead);
			// No TAA, bloom, AO or SSR: a small second view stays cheap and out of the per view
			// history (exposure and the tonemap stay, so it still displays).
			var post = ViewPostOverride();
			post.DisablePost = true;
			RenderScene(scene, view.Target.View, view.Target.Format, view.Target.Width,
				view.Target.Height, .(), &view.Camera, state, &post);
		}
	}

	/// Composes every collected view into the frame's encoder.
	public void EndRendering()
	{
		using (ProfileScope("Render.Compose"))
		{
			if (mFrame != null)
			{
				mFrame.End();
				// The graph's texture inventory, taken while the graph still holds it, since
				// the next begin rebuilds it. The editor's debug view picker reads this copy.
				mFrame.CollectDebugResources(mDebugResourceSnapshot);
			}
		}

		// Immediate mode: the debug lists clear AFTER rendering, so the next frame's drawing
		// starts empty. Also at the end of every host iteration (EndFrame), so a host that
		// renders outside the loop (a tool, a test) still finds them empty.
		ClearDebugLists();
	}

	/// The end of every host iteration, whether or not a frame rendered: a minimised window
	/// renders nothing, so EndRendering alone left the lists growing by every update's grid,
	/// gizmos and wireframes until the window came back with gigabytes of lines to draw.
	public override void EndFrame()
	{
		ClearDebugLists();
	}

	/// Empties every debug list: the global, the screen, each scene's and each view's.
	private void ClearDebugLists()
	{
		mDebugGlobal.Clear();
		mDebugScreen.Clear();
		for (let debug in mDebugScenes.Values)
			debug.Clear();
		for (let debug in mDebugViews.Values)
			debug.Clear();
	}

	/// The previous frame's inventory, COPIED: the caller owns the rows it receives.
	public void GetDebugResources(List<DebugResourceInfo> outResources)
	{
		ClearAndDeleteItems!(outResources);
		for (let row in mDebugResourceSnapshot)
			outResources.Add(new .(row.Name, row.Width, row.Height, row.Samples, row.IsDepth));
	}

	// ---- the overlay registries --------------------------------------------------------------

	/// The scene tier: drawn per view inside the compose, after the post stack and before the
	/// debug drawing, matched to views by their scene. Idempotent and NON OWNING.
	public void RegisterOverlay(ISceneOverlay overlay) => mSceneOverlays.Add(overlay);

	public void UnregisterOverlay(ISceneOverlay overlay) => mSceneOverlays.Remove(overlay);

	/// The screen tier: window space chrome, drawn once per target after the scene composed.
	public void RegisterOverlay(IScreenOverlay overlay) => mScreenOverlays.Add(overlay);

	public void UnregisterOverlay(IScreenOverlay overlay) => mScreenOverlays.Remove(overlay);

	/// One shared load op pass against the target, which must be in the render target state and
	/// is left there, with every registered source drawing into it in order. The HOST calls
	/// this once per window target, after the scene composed.
	public void RenderOverlays(ICommandEncoder encoder, TextureViewHandle target,
		TextureFormat targetFormat, uint32 width, uint32 height, uint32 frameIndex,
		TextureViewHandle encodedTarget = .Invalid, Rectangle safeArea = .(), ContentRotation preRotation = .None)
	{
		if ((!target.IsValid) || (width == 0) || (height == 0) || mScreenOverlays.IsEmpty)
			return;

		if (!mOverlayDsProbed)
		{
			mOverlayDsFormat = StencilFormatProbe.PickStencilFormat(mDevice);
			mOverlayDsProbed = true;
		}

		if ((mOverlayDsFormat != .Undefined)
			&& ((!mOverlayDsTexture.IsValid) || (mOverlayDsWidth != width)
				|| (mOverlayDsHeight != height)))
		{
			// The device keeps the old one while a frame in flight uses it.
			if (mOverlayDsView.IsValid)
				mDevice.DestroyTextureView(ref mOverlayDsView);
			if (mOverlayDsTexture.IsValid)
				mDevice.DestroyTexture(ref mOverlayDsTexture);

			var desc = TextureDesc();
			desc.Dimension = .Texture2D;
			desc.Format = mOverlayDsFormat;
			desc.Width = width;
			desc.Height = height;
			desc.Depth = 1;
			desc.Usage = .DepthStencil;
			desc.Label = "screen.overlay.ds";
			if (mDevice.CreateTexture(desc) case .Ok(let texture))
			{
				mOverlayDsTexture = texture;
				if (mDevice.CreateTextureView(texture, .()) case .Ok(let view))
				{
					mOverlayDsView = view;
				}
				else
				{
					mDevice.DestroyTexture(ref mOverlayDsTexture);
				}
			}

			mOverlayDsWidth = width;
			mOverlayDsHeight = height;
		}

		// Drawn through the target's UNORM view when the host gave one: the overlays blend encoded.
		let encoded = (encodedTarget.IsValid) && (TextureFormats.SrgbTwin(targetFormat) != .Undefined);
		var pass = RenderPassDesc();
		var color = ColorAttachment();
		color.View = encoded ? encodedTarget : target;
		color.LoadOp = .Load;
		color.StoreOp = .Store;
		pass.ColorAttachments.Add(color);

		let haveDs = (mOverlayDsView.IsValid);
		if (haveDs)
		{
			// The backend does not transition a pass's attachments itself. The buffer clears
			// fully, so its previous contents are discardable and Undefined is the right
			// source state.
			encoder.TransitionTexture(mOverlayDsTexture, .Undefined, .DepthStencilWrite);

			var depthStencil = DepthStencilAttachment();
			depthStencil.View = mOverlayDsView;
			depthStencil.DepthLoadOp = .Clear;
			depthStencil.DepthStoreOp = .DontCare;
			// Stencil then cover expects nought.
			depthStencil.StencilLoadOp = .Clear;
			depthStencil.StencilStoreOp = .DontCare;
			depthStencil.StencilClearValue = 0;
			pass.DepthStencilAttachment = depthStencil;
		}

		var view = ScreenOverlayView();
		view.Width = width;
		view.Height = height;
		view.TargetFormat = encoded ? TextureFormats.SrgbTwin(targetFormat) : targetFormat;
		view.EncodedTarget = encoded;
		view.DepthStencilFormat = haveDs ? mOverlayDsFormat : .Undefined;
		view.FrameIndex = frameIndex;
		view.SafeArea = safeArea;
		view.PreRotation = preRotation;
		let timer = OverlayTimer();
		timer.Begin(mDevice, encoder, frameIndex, mFramesInFlight);
		// Each overlay's work that needs passes of its own goes first, outside the shared one.
		for (let overlay in mScreenOverlays.Items)
			overlay.PrepareOverlay(encoder, view);

		if (let renderPass = encoder.BeginRenderPass(pass))
		{
			for (let overlay in mScreenOverlays.Items)
				overlay.Render(renderPass, view);

			renderPass.End();
		}
		timer.End(encoder);
	}

	/// This RenderOverlays call's timer: the frame's next, made when first needed.
	private GpuPassTimer OverlayTimer()
	{
		// Without a profiler nothing is measured and one timer serves every call.
		let profiler = GlobalProfiler();
		let frame = (profiler != null) ? profiler.CurrentFrameNumber : 0;
		if ((profiler == null) || (frame != mOverlayTimerFrame))
		{
			mOverlayTimerFrame = frame;
			mOverlayTimersUsed = 0;
		}
		if (mOverlayTimersUsed == mOverlayTimers.Count)
			mOverlayTimers.Add(new GpuPassTimer("gui.screen"));
		return mOverlayTimers[mOverlayTimersUsed++];
	}

	/// The per frame snapshot pool: one per scene rendered, kept alive, and its arena chunks
	/// reused, until the next begin.
	private ExtractedScene AcquireScene()
	{
		if (mSceneCount == mScenes.Count)
			mScenes.Add(new .());

		let snapshot = mScenes[mSceneCount++];
		snapshot.Reset();
		return snapshot;
	}
}
