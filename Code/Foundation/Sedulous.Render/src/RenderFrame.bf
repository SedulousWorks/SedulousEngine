using Sedulous.Profiler;
using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Scene;
using Sedulous.RenderGraph;

namespace Sedulous.Render;

/// The SINGLE per frame driver.
///
/// Not a per view object: beginning resets the shared state, adding a view collects it, and
/// ending sizes the renderers' transients once for the whole frame and composes every view
/// into ONE graph. That is what lets several scenes and views share a frame's state without
/// clobbering each other.
class RenderFrame
{
	private RendererRegistry mRegistry;
	private ForwardPass mPass ~ delete _;
	/// ONE graph per frame, composing every view.
	private RenderGraph mGraph ~ delete _;

	// Borrowed systems. Any of them may be absent, and the composition adapts.
	private ClusterSystem mClusters = null;
	private TonemapPass mTonemap = null;
	private ShadowSystem mShadows = null;
	private IBLSystem mIbl = null;
	private SkyPass mSky = null;
	private BloomPass mBloom = null;
	private TaaPass mTaa = null;
	private AoPass mAo = null;
	private FxaaPass mFxaa = null;
	private ExposurePass mExposurePass = null;
	private DebugBlitPass mDebugBlit = null;
	private DecalPass mDecalPass = null;
	private DistortionPass mDistortion = null;
	private SsrPass mSsr = null;
	private SsgiPass mSsgi = null;
	private MsaaResolvePass mMsaaResolve = null;
	private ReflectionProbeSystem mProbeSystem = null;
	private DebugDrawPass mDebugPass = null;
	private DebugDraw mDebugGlobal = null;
	private DebugDraw mDebugScreen = null;
	private List<ISceneOverlay> mSceneOverlays = null;

	private IDevice mDevice;
	private ICommandEncoder mEncoder = null;
	private uint32 mFrameIndex = 0;

	private bool mSsrEnabled = false;
	private SsrParams mSsrParams = .();

	/// The six persistent capture views, which outlive the graph's execute.
	private RenderView[6] mCaptureViews;
	/// Round robin: which dirty probe to capture this frame.
	private uint32 mProbeCaptureCursor = 0;

	/// A stencil capable format for the overlay pass, probed once. Undefined means the device
	/// has none and the pass stays colour only.
	private TextureFormat mOverlayStencilFormat = .Undefined;
	private bool mOverlayStencilProbed = false;

	private float mExposure = 1.0f;
	/// The WIND sway's clock: this frame's seconds, and last frame's.
	private float mTimeSeconds = 0.0f;
	private float mPrevTimeSeconds = 0.0f;
	private bool mFxaaEnabled = false;
	private float mFxaaSubpixel = 0.75f;
	/// Sharing the prepass's instance data with the forward, which is on by default. Off
	/// re-fills in the forward, for comparison.
	private bool mInstanceSharing = true;
	/// View frustum culling of the camera draw lists, on by default.
	private bool mViewCulling = true;


	private AoMode mAoMode = .Off;
	private int32 mAoDebug = 0;
	private float mAoStrength = 0.6f;
	private float mAoRadius = 0.5f;
	private float mAoIntensity = 1.0f;

	private float mBloomIntensity = 0.05f;
	private float mBloomThreshold = 1.0f;
	private float mBloomKnee = 0.6f;

	private bool mTaaEnabled = false;
	private float mTaaBlend = 0.97f;
	private float mTaaGamma = 1.25f;
	/// Per pixel of motion a frame (taa.ps.hlsl): the history halves at one over this many pixels.
	private float mTaaMotionScale = 1.0f / 32.0f;

	private float mDeltaSeconds = 1.0f / 60.0f;
	/// The jitter's phase, advancing once per frame.
	private uint32 mJitterIndex = 0;
	/// A MONOTONIC frame counter for the stochastic passes' noise.
	///
	/// The frame index the host passes in is the ring slot, and feeding that to a trace gives
	/// its noise only as many patterns as there are slots, so the accumulator converges on an
	/// average of those few and stays speckled forever.
	private uint32 mNoiseFrame = 0;
	private bool mAnyViewTaa = false;

	/// Indexed by history slot (HistorySlotFor).
	private List<Float4x4> mPrevViewProj = new .() ~ delete _;
	private List<Float4x4> mCurViewProj = new .() ~ delete _;
	/// The sky's view-projection by history slot (the view's, or an orthographic view's perspective
	/// stand-in: SkyProjection), for its motion vectors.
	private List<Float4x4> mPrevSkyViewProj = new .() ~ delete _;
	private List<Float4x4> mCurSkyViewProj = new .() ~ delete _;
	private List<Float2> mPrevJitter = new .() ~ delete _;
	private List<Float2> mCurJitter = new .() ~ delete _;

	/// Frames a history slot goes unseen before a newcomer may take it.
	public const uint32 cHistoryStaleFrames = 60;

	private struct HistorySlot
	{
		public uint64 Key;
		/// The camera the view was last drawn from.
		public uint64 CameraKey;
		/// The noise frame a view last took it in.
		public uint32 LastFrame;
		public bool Used;
	}

	/// Grows to the most views one frame draws.
	private List<HistorySlot> mHistorySlots = new .() ~ delete _;

	private List<ResolvedDraw> mPrepassResolved = new .() ~ delete _;
	private List<ResolvedDraw> mShadowResolved = new .() ~ delete _;
	/// The id draws of the pick passes, reused across them.
	private List<ResolvedDraw> mPickResolved = new .() ~ delete _;
	/// BORROWED: the subsystem owns it. Null means no pick passes.
	private PickSystem mPick = null;
	private PickRecordDelegate mPickRecord = new => RecordPickIds ~ delete _;

	/// Slot k is the k-th distinct scene this frame.
	private List<SceneShadowContext> mSceneShadowPool = new .() ~ DeleteContainerAndItems!(_);
	/// The pool's scenes, in order: what the skinning upload is given.
	private List<ExtractedScene> mFrameScenes = new .() ~ delete _;
	/// The retained mesh scenes this frame's camera views draw from, each once (BORROWED).
	private List<MeshScene> mFrameMeshScenes = new .() ~ delete _;
	/// Per view, the index into the pool.
	private List<int> mViewSceneIndex = new .() ~ delete _;
	/// The scenes' entries CONCATENATED, in caster order within each scene.
	private List<GpuLocalShadow> mLocalShadows = new .() ~ delete _;

	/// The realtime atlas layer, re-rendered every frame.
	private List<AtlasDraw> mRealtimeAtlasDraws = new .() ~ delete _;
	/// The static layer's tiles, all of them, which is the cache's source.
	private List<AtlasDraw> mStaticAtlasDraws = new .() ~ delete _;
	/// The static tiles dirty THIS frame, which are the ones that render.
	private List<AtlasDraw> mStaticRenderDraws = new .() ~ delete _;
	/// The per tile culled subset, reused.
	private List<DrawItem> mShadowCullScratch = new .() ~ delete _;
	/// Per shadow view and cascade (view * ShadowCascades.Count + cascade), the scene's casters
	/// whose shadow can land on what that cascade shades, and their bounds, aligned: what it draws
	/// (after its own frustum cull). Filled as the cascades are declared, read as they record.
	private List<List<DrawItem>> mCascadeCasters = new .() ~ DeleteContainerAndItems!(_);
	private List<List<Float4>> mCascadeCasterBounds = new .() ~ DeleteContainerAndItems!(_);
	/// The same choice for each shadow view's scene's mesh scene casters: per object index, a bit
	/// per cascade.
	private List<List<uint8>> mCascadeMeshCasters = new .() ~ DeleteContainerAndItems!(_);
	/// The profiler's counters of them, over the frame's views: the casters whose shadow reaches
	/// a view ("Shadow casters"), then those each cascade draws ("Shadow casters cascade N").
	private uint32[1 + ShadowCascades.Count] mShadowCounterIds = default;
	private Sedulous.Profiler.Profiler mShadowCountersProfiler = null;
	private double[1 + ShadowCascades.Count] mShadowCasterSums = default;

	private List<ViewShadowDebug> mViewShadowDebug = new .() ~ delete _;
	private List<ShadowBinding> mViewShadows = new .() ~ delete _;

	private RenderViewPool mViews = new .() ~ delete _;
	/// The sort's ping pong buffer, reused.
	private List<DrawItem> mSortScratch = new .() ~ delete _;

	/// The distinct targets imported this frame, so several views into one target share a
	/// single imported resource.
	private List<TargetImport> mImported = new .() ~ delete _;

	private struct TargetImport
	{
		public TextureViewHandle Target;
		public RGHandle Handle;
		public uint32 Width;
		public uint32 Height;
		public TextureFormat Format;
	}

	public this(IDevice device, RendererRegistry registry, uint32 framesInFlight,
		ClusterSystem clusters = null, TonemapPass tonemap = null, ShadowSystem shadows = null,
		IBLSystem ibl = null, SkyPass sky = null, BloomPass bloom = null, TaaPass taa = null,
		AoPass ao = null, FxaaPass fxaa = null, ExposurePass exposure = null,
		DebugBlitPass debugBlit = null)
	{
		mDevice = device;
		mRegistry = registry;
		mPass = new .(device, framesInFlight);
		// The graph's deletion ring is as deep as the frames in flight: built with its default (two),
		// a third frame in flight still used a transient the ring had freed.
		mGraph = new .(device, RenderGraphConfig((int32)Math.Max(framesInFlight, (uint32)1)));
		mClusters = clusters;
		mTonemap = tonemap;
		mShadows = shadows;
		mIbl = ibl;
		mSky = sky;
		mBloom = bloom;
		mTaa = taa;
		mAo = ao;
		mFxaa = fxaa;
		mExposurePass = exposure;
		mDebugBlit = debugBlit;

		for (int i < 6)
			mCaptureViews[i] = new RenderView();
	}

	public ~this()
	{
		for (int i < 6)
			delete mCaptureViews[i];
	}

	// ==================== Configuration ====================

	/// The frame's own elapsed time, which the eye adaptation advances by.
	public void SetDeltaSeconds(float seconds) => mDeltaSeconds = seconds;

	/// The per frame debug lists: the pass, the GLOBAL one drawn in every view, and the SCREEN
	/// one drawn once over the whole window. A scene's own list rides on each view.
	public void SetDebug(DebugDrawPass pass, DebugDraw global, DebugDraw screen)
	{
		mDebugPass = pass;
		mDebugGlobal = global;
		mDebugScreen = screen;
	}

	/// The scene tier overlay sources, borrowed. Null or empty means no overlay pass.
	public void SetSceneOverlays(List<ISceneOverlay> overlays) => mSceneOverlays = overlays;

	public void SetDecal(DecalPass pass) => mDecalPass = pass;
	/// The pass that bends the lit image by the view's distortion draws, borrowed; null leaves
	/// those draws out.
	public void SetDistortion(DistortionPass pass) => mDistortion = pass;
	public void SetSsr(SsrPass pass) => mSsr = pass;
	public void SetSsgi(SsgiPass pass) => mSsgi = pass;

	/// The history slot a view keeps its between frame state in (its previous camera and
	/// jitter, the TAA, SSR, SSGI and exposure histories), from its ViewSettings.HistoryKey;
	/// nought is the view's place in this frame's list, `viewIndex`. The same key gets the same
	/// slot every frame, wherever the view falls in the list; a key new to the frame takes a
	/// free slot, the stale one seen longest ago or a new one, and `fresh` says so (reused state
	/// is the last owner's, to be reset). `cameraKey` names the camera the view is drawn from
	/// (nought for none): a known view drawn from another camera than last time is a cut, and is
	/// fresh too.
	public uint32 HistorySlotFor(uint64 historyKey, uint32 viewIndex, out bool fresh, uint64 cameraKey = 0)
	{
		fresh = false;
		// An unkeyed view is known by its place in the list, as before keys: a key of its own
		// that no real key (a hash) is expected to meet.
		let key = (historyKey != 0) ? historyKey : (0xFFFFFFFF00000000UL | viewIndex);
		let count = (uint32)mHistorySlots.Count;
		for (uint32 slot = 0; slot < count; slot++)
		{
			if (mHistorySlots[(int)slot].Used && (mHistorySlots[(int)slot].Key == key))
			{
				mHistorySlots[(int)slot].LastFrame = mNoiseFrame;
				// Another camera than last frame: what the history holds is another shot.
				fresh = (mHistorySlots[(int)slot].CameraKey != cameraKey);
				mHistorySlots[(int)slot].CameraKey = cameraKey;
				return slot;
			}
		}

		// New to the slots: a free one, else the one seen longest ago once it has gone stale,
		// else a new one. A view drawn only now and then keeps its history between draws, and
		// every view a frame draws has a slot of its own.
		var pick = count;
		var oldestAge = cHistoryStaleFrames;
		for (uint32 slot = 0; slot < count; slot++)
		{
			if (!mHistorySlots[(int)slot].Used)
			{
				pick = slot;
				break;
			}
			let age = (uint32)(mNoiseFrame &- mHistorySlots[(int)slot].LastFrame);
			if (age > oldestAge)
			{
				oldestAge = age;
				pick = slot;
			}
		}
		if (pick == count)
			mHistorySlots.Add(default);

		mHistorySlots[(int)pick] = .() { Key = key, CameraKey = cameraKey, LastFrame = mNoiseFrame, Used = true };
		fresh = true;
		return pick;
	}
	public void SetMsaaResolve(MsaaResolvePass pass) => mMsaaResolve = pass;
	public void SetProbes(ReflectionProbeSystem probes) => mProbeSystem = probes;

	public void SetSsrParams(bool enabled, SsrParams parameters)
	{
		mSsrEnabled = enabled;
		mSsrParams = parameters;
	}


	public void SetExposure(float exposure) => mExposure = exposure;

	/// The frame's time in seconds, which is the application's run clock and the WIND
	/// vertex sway's phase. Set once per frame before the frame begins; last frame's value
	/// rides along for the motion vectors.
	public void SetTime(float seconds)
	{
		mPrevTimeSeconds = mTimeSeconds;
		mTimeSeconds = seconds;
	}

	public float TimeSeconds => mTimeSeconds;

	public void SetBloom(float intensity, float threshold, float knee)
	{
		mBloomIntensity = intensity;
		mBloomThreshold = threshold;
		mBloomKnee = knee;
	}

	public void SetTaa(bool on, float blend, float gamma, float motionScale)
	{
		mTaaEnabled = on;
		mTaaBlend = blend;
		mTaaGamma = gamma;
		mTaaMotionScale = motionScale;
	}

	public void SetAo(AoMode mode, float strength, float radius, float intensity,
		int32 debugMode = 0)
	{
		mAoMode = mode;
		mAoStrength = strength;
		mAoRadius = radius;
		mAoIntensity = intensity;
		mAoDebug = debugMode;
	}

	public void SetFxaa(bool on, float subpixelQuality)
	{
		mFxaaEnabled = on;
		mFxaaSubpixel = subpixelQuality;
	}

	public void SetInstanceSharing(bool on) => mInstanceSharing = on;
	public bool InstanceSharing => mInstanceSharing;

	public void SetViewCulling(bool on) => mViewCulling = on;
	public bool ViewCulling => mViewCulling;

	/// Last frame's cull totals summed over the active views. Read BEFORE beginning, which
	/// rewinds the pool.
	public void CullStats(out uint32 culled, out uint32 total)
	{
		culled = 0;
		total = 0;
		for (int i < mViews.ActiveCount)
		{
			culled += mViews.At(i).CulledCount;
			total += mViews.At(i).SceneItemCount;
		}
	}

	/// This scene's shadow caster count, and how many of them are skinned, from the last frame
	/// that built the scene's context. Diagnostics, and what the caster list's tests read.
	public int ShadowCasterCount(ExtractedScene scene)
	{
		for (let context in mSceneShadowPool)
		{
			if ((context.Scene == scene) && (scene != null))
				return context.Casters.Count;
		}
		return 0;
	}

	/// How many of this scene's casters moved, from the last frame that built its shadow
	/// context: the skinned ones, and while the scene has cached shadows any that moved,
	/// appeared or went since the last frame.
	public int MovingShadowCasterCount(ExtractedScene scene)
	{
		for (let context in mSceneShadowPool)
		{
			if ((context.Scene == scene) && (scene != null))
				return context.MovingCasters;
		}
		return 0;
	}

	/// The LAST composition's per view shadow state, for the tests and the tools.
	public Span<ViewShadowDebug> ViewShadowInfo => mViewShadowDebug;
	public Span<GpuLocalShadow> LocalShadowEntries => mLocalShadows;

	public int ViewCount => mViews.ActiveCount;
	/// The frame's graph, for introspection. Valid from the end of a frame until the next
	/// begin rebuilds it.
	public RenderGraph Graph => mGraph;

	// ==================== The frame ====================

	/// Opens the frame against the caller's encoder, which the caller owns along with the
	/// targets.
	public void Begin(ICommandEncoder encoder, uint32 frameIndex)
	{
		mEncoder = encoder;
		mFrameIndex = frameIndex;
		mNoiseFrame++;
		mViews.Begin();

		// The motion vectors are consumed only by the temporal antialiasing and the temporal
		// reflections; with neither active the forward skips the per instance previous world
		// lookup, which at scale is a whole scene's worth of work per frame.
		mPass.SetMotionNeeded(mTaaEnabled
			|| ((mSsr != null) && mSsrEnabled && mSsrParams.Temporal));
		mPass.SetTime(mTimeSeconds, mPrevTimeSeconds);

		mGraph.BeginFrame((int32)frameIndex);
		if (mPick != null)
			mPick.BeginFrame(frameIndex); // retire and decode the completed pick readbacks
	}

	/// GPU picking. Begin retires its readbacks; a view whose settings carry a viewport key
	/// with pending requests declares its pick passes.
	public void SetPick(PickSystem pick) => mPick = pick;

	/// The pick system's record entry: re-emits a view's opaque, masked and blended draws as
	/// pick id writers with the cropped world to clip.
	private void RecordPickIds(IRenderPassEncoder pass, Float4x4 viewProj, PickRect rect,
		Object viewContext)
	{
		let view = viewContext as RenderView;
		if (view == null)
			return;
		uint32 viewIndex = 0;
		for (int k < mViews.ActiveCount)
		{
			if (mViews.At(k) === view)
			{
				viewIndex = (uint32)k;
				break;
			}
		}

		var context = RenderRecordContext.ForCamera(view, mTimeSeconds, mPrevTimeSeconds);
		context.Pass = pass;
		context.ViewProj = viewProj; // the CROPPED camera projection
		context.ColorFormat = PickSystem.cIdFormat;
		context.DepthFormat = mPass.DepthFormat;
		context.SampleCount = 1;
		context.DepthPrepass = false;
		context.FrameIndex = mFrameIndex;
		context.ViewIndex = viewIndex;
		context.FillInstanceCache = false; // never feeds the forward
		context.NeedsMotion = false;

		mPickResolved.Clear();
		// A view drawn from a retained mesh scene picks its batches' meshes there, not from the
		// items.
		let meshScene = view.MeshSceneToDraw;
		let items = view.DrawList;
		var i = 0;
		while (i < items.Length)
		{
			if ((meshScene != null) && MeshScene.DrawnFromMeshScene(items[i].Data))
			{
				i++;
				continue;
			}
			// Grouped by category AND renderer, the prepass rule: a run never crosses renderers.
			let category = items[i].Data.Category;
			let rendererId = items[i].Data.RendererId;
			var j = i + 1;
			while ((j < items.Length) && (items[j].Data.Category == category)
				&& (items[j].Data.RendererId == rendererId)
				&& ((meshScene == null) || !MeshScene.DrawnFromMeshScene(items[j].Data)))
				j++;
			let renderer = mRegistry.ById(rendererId);
			if (renderer != null)
				renderer.ResolvePickIds(context, .(items.Ptr + i, j - i), mPickResolved);
			i = j;
		}
		if (meshScene != null)
		{
			for (let renderer in mRegistry.Unique)
				renderer.ResolveMeshSceneDepth(context, meshScene, .Pick, mPickResolved);
		}
		var state = DrawEmitState();
		for (let draw in mPickResolved)
			DrawEmitter.EmitDraw(pass, draw, ref state);
	}

	/// Collects a view over a scene. Its sorted draw list is built NOW; the recording is
	/// deferred to the end, so the transient buffers are sized once for the frame.
	///
	/// The scene list draws in every view of that scene; the view list draws ONLY here, which
	/// is what keeps a camera preview's chrome out of the main view.
	public RenderView AddView(ExtractedScene scene, ViewCamera camera, ViewSettings settings,
		TextureViewHandle target, TextureFormat targetFormat, uint32 width, uint32 height,
		void* debugScene = null, SceneKey sceneKey = .(), void* debugView = null)
	{
		let view = mViews.Acquire();
		view.Bind(scene, camera, settings, target, targetFormat, width, height);
		view.SetDebugScene(debugScene);
		view.SetDebugView(debugView);
		view.SetSceneKey(sceneKey);
		view.BuildDrawList(mSortScratch, mViewCulling && settings.FrustumCull);
		return view;
	}

	// ==================== The depth and shadow bodies ====================

	/// The depth prepass: this view's OPAQUE draws, depth only from the camera, with NO bias so
	/// the depth equals the forward's exactly and the equal test accepts the redrawn fragments.
	///
	/// Masked geometry is not prepassed, the depth only shader having no way to discard, and
	/// blended geometry writes no depth at all.
	private void RecordDepthPrepass(IRenderPassEncoder encoder, RenderView view,
		RendererRegistry registry, uint32 viewIndex)
	{
		// The view keys the share cache (the prepass fills it and the forward reuses it); the
		// camera's matrix and position are the forward's, or the prepass selects other levels
		// and fades from another place, and the two surfaces' depths fight.
		var context = RenderRecordContext.ForCamera(view, mTimeSeconds, mPrevTimeSeconds);
		context.ViewProj = view.Camera.ViewProjection;
		context.DepthFormat = mPass.DepthFormat;
		context.DepthPrepass = true;
		// The prepass runs at the view's sample count, so the early rejection matches the
		// forward exactly.
		context.SampleCount = (view.Settings.Post.MsaaSamples > 1)
			? view.Settings.Post.MsaaSamples
			: (uint8)1;
		context.FrameIndex = mFrameIndex;
		context.ViewIndex = viewIndex;
		// Build the FULL per instance data here, once, and record each group's range for the
		// forward to reuse. It needs the same previous world the forward would use, so the
		// motion condition is mirrored.
		context.FillInstanceCache = mInstanceSharing;
		context.NeedsMotion = view.Settings.Post.NeedsMotion;

		mPrepassResolved.Clear();
		let meshScene = view.MeshSceneToDraw;
		let items = view.DrawList;
		var i = 0;
		while (i < items.Length)
		{
			// Grouped by CATEGORY AND RENDERER. An opaque run can interleave renderers, meshes
			// and terrain in one scene, and handing a whole category run to the first item's
			// renderer makes it read foreign data as its own.
			let category = items[i].Data.Category;
			let rendererId = items[i].Data.RendererId;
			var j = i + 1;
			while ((j < items.Length) && (items[j].Data.Category == category)
				&& (items[j].Data.RendererId == rendererId))
				j++;

			if (category == RenderCategories.Opaque)
			{
				let renderer = registry.ById(rendererId);
				if (renderer != null)
				{
					// The runs of the span the retained mesh scene does not draw (all of it
					// without one).
					var k = i;
					while (k < j)
					{
						if ((meshScene != null) && MeshScene.DrawnFromMeshScene(items[k].Data))
						{
							k++;
							continue;
						}
						var end = k + 1;
						while ((end < j) && ((meshScene == null) || !MeshScene.DrawnFromMeshScene(items[end].Data)))
							end++;
						renderer.ResolveDepthOnly(context, .(items.Ptr + k, end - k), mPrepassResolved);
						k = end;
					}
				}
			}

			i = j;
		}
		if (meshScene != null)
		{
			for (let renderer in registry.Unique)
				renderer.ResolveMeshSceneDepth(context, meshScene, .Prepass, mPrepassResolved);
		}

		var state = DrawEmitState();
		for (let draw in mPrepassResolved)
			DrawEmitter.EmitDraw(encoder, draw, ref state);
	}

	/// Re-emits a caster list as depth only draws from a light's point of view.
	///
	/// The casters are camera independent for a local light, being that scene's whole list, or
	/// the view's own list for a cascade. A positive cull radius rejects a caster whose sphere
	/// does not meet the light's.
	///
	/// The level view is the CAMERA whose selection the casters follow: a cascade passes its
	/// owning view, so the shadow matches what that view draws; a camera independent tile
	/// passes null, which takes each chain's coarsest level, shadows never needing to be finer
	/// than anything on screen.
	private void RecordShadowCasters(IRenderPassEncoder encoder, Span<DrawItem> casters,
		RendererRegistry registry, Float4x4 lightViewProj, Float3 cullCenter = .(0, 0, 0),
		float cullRadius = 0.0f, bool frustumCull = false, Span<Float4> cullBounds = default,
		RenderView lodView = null, ExtractedScene scene = null, bool clampCasters = false,
		MeshScene meshScene = null, Span<uint8> meshSceneCascades = default, uint8 cascadeBit = 0)
	{
		var context = RenderRecordContext();
		context.ClampShadowCasters = clampCasters;
		context.MeshSceneCascades = meshSceneCascades;
		context.CascadeBit = cascadeBit;
		// The WIND clock: the CASTERS' scene clock, else the frame's fallback. A caster sways
		// with the scene it belongs to, which need not be the one the level view came from.
		context.TimeSeconds = mTimeSeconds;
		context.PrevTimeSeconds = mPrevTimeSeconds;
		if ((scene != null) && scene.HasTime)
		{
			context.TimeSeconds = scene.TimeSeconds;
			context.PrevTimeSeconds = scene.PrevTimeSeconds;
		}
		// The level coupling only; the light's own matrices follow.
		context.View = lodView;
		if (lodView != null)
		{
			// The owning camera's matrices, for the coverage maths ALONE. The light's matrix
			// below still drives the culling and the draw itself.
			context.ViewMatrix = lodView.Camera.View;
			context.CameraPos = lodView.Camera.Position;
		}
		context.ViewProj = lightViewProj;
		context.DepthFormat = (mShadows != null) ? mShadows.Format : TextureFormat.Depth32Float;
		context.FrameIndex = mFrameIndex;
		context.ViewIndex = 0;

		var items = casters;

		if (frustumCull)
		{
			// A cascade: reject a caster whose sphere does not meet THIS cascade's frustum.
			// The cascade's matrix already reaches back toward the light, so its frustum is the
			// right assignment volume and each caster lands in about one cascade rather than
			// being drawn into all of them.
			var scopeToken = ProfileScope("shadow.cull"); // the per cascade frustum scan
			defer scopeToken.Dispose();

			let frustum = BoundingFrustum(lightViewProj);
			mShadowCullScratch.Clear();

			if (cullBounds.Length == casters.Length)
			{
				// The compact bounds stream linearly, four to a cache line, rather than
				// chasing each item's own allocation. This is the hot path at scale.
				for (int k < casters.Length)
				{
					let bounds = cullBounds[k];
					let center = Float3(bounds.X, bounds.Y, bounds.Z);

					// Inline, with an early exit: outside ANY plane is out. The normals point
					// outward, so a positive distance beyond the radius rejects.
					var inside = true;
					for (int p < BoundingFrustum.PlaneCount)
					{
						if ((Dot(frustum.Planes[p].Normal, center) + frustum.Planes[p].D)
							> bounds.W)
						{
							inside = false;
							break;
						}
					}
					if (inside)
						mShadowCullScratch.Add(casters[k]);
				}
			}
			else
			{
				for (let item in casters)
				{
					if (Intersects(frustum, BoundingSphere(item.Data.WorldCenter,
						item.Data.WorldRadius)))
						mShadowCullScratch.Add(item);
				}
			}

			items = mShadowCullScratch;
		}
		else if (cullRadius > 0.0f)
		{
			mShadowCullScratch.Clear();
			for (let item in casters)
			{
				let delta = item.Data.WorldCenter - cullCenter;
				let reach = cullRadius + item.Data.WorldRadius;
				if (Dot(delta, delta) <= (reach * reach))
					mShadowCullScratch.Add(item);
			}
			items = mShadowCullScratch;
		}

		// Grouped by RENDERER rather than by category: the caster list can be a view's draw
		// list, whose blended span mixes transparent meshes and sprites interleaved by depth,
		// and handing a whole category run to the first item's renderer would give one
		// renderer another's data to read as its own. A sprite's depth only resolve does
		// nothing, sprites casting no shadows.
		var scopeToken = ProfileScope("shadow.resolve"); // the per survivor resolve and emit
		defer scopeToken.Dispose();

		mShadowResolved.Clear();
		var i = 0;
		while (i < items.Length)
		{
			let rendererId = items[i].Data.RendererId;
			var j = i + 1;
			while ((j < items.Length) && (items[j].Data.RendererId == rendererId))
				j++;

			let renderer = registry.ById(rendererId);
			if (renderer != null)
				renderer.ResolveDepthOnly(context, .(items.Ptr + i, j - i), mShadowResolved);

			i = j;
		}
		// The casters a retained mesh scene draws, from its batches, culled against the light's
		// frustum.
		if (meshScene != null)
		{
			for (let renderer in registry.Unique)
				renderer.ResolveMeshSceneDepth(context, meshScene, .Shadow, mShadowResolved);
		}

		var state = DrawEmitState();
		for (let draw in mShadowResolved)
			DrawEmitter.EmitDraw(encoder, draw, ref state);
	}

	/// Builds a scene's camera INDEPENDENT caster list, opaque and masked, grouped so the depth
	/// pass batches. Shared by that scene's cascades and its local tiles alike, which is what
	/// keeps view frustum culling from ever dropping a caster whose shadow is visible.
	/// The profiler's counters of the casters a view's shadows draw (set as each view adds its
	/// share: the frame keeps the last, the total), which show how many each cascade draws.
	private void CountShadowCasters(uint32 reaching, int view, uint32 cascadeCount)
	{
		if (!HasGlobalProfiler())
			return;
		let profiler = GlobalProfiler();
		if (mShadowCountersProfiler !== profiler)
		{
			mShadowCounterIds[0] = profiler.RegisterCounter("Shadow casters", .Count);
			for (int c < ShadowCascades.Count)
				mShadowCounterIds[1 + c] = profiler.RegisterCounter(scope String()..AppendF("Shadow casters cascade {}", c + 1), .Count);
			mShadowCountersProfiler = profiler;
		}
		mShadowCasterSums[0] += (double)reaching;
		profiler.SetCounter(mShadowCounterIds[0], mShadowCasterSums[0]);
		for (uint32 c = 0; c < cascadeCount; c++)
		{
			mShadowCasterSums[1 + c] += (double)mCascadeCasters[view * ShadowCascades.Count + (int)c].Count;
			profiler.SetCounter(mShadowCounterIds[1 + c], mShadowCasterSums[1 + c]);
		}
	}

	private void BuildShadowCasterList(ExtractedScene scene, SceneShadowContext context)
	{
		context.Casters.Clear();
		context.AnimatedSpheres.Clear();
		context.MovingCasters = 0;
		// Moved casters matter only to the cached (static) atlas tiles; without any, nothing is
		// kept.
		var cached = false;
		for (let caster in scene.LocalShadowCasters)
			cached = cached || caster.IsStatic;
		context.BoundsFrame ^= 1;
		let bounds = context.CasterBoundsById[context.BoundsFrame];
		let lastBounds = context.CasterBoundsById[context.BoundsFrame ^ 1];
		bounds.Clear();
		context.ReceiverBounds = AABB.Empty();

		for (let data in scene.Items)
		{
			if (data == null)
				continue;
			// Everything drawn can receive a shadow, caster or not (a grass filler, a blended
			// glass): by its box where its producer gave one, which a flat ground keeps flat, else
			// its sphere. Bounds that are not finite would make the box meaningless.
			if (data.WorldBounds.IsValid())
			{
				context.ReceiverBounds.Expand(data.WorldBounds.Min);
				context.ReceiverBounds.Expand(data.WorldBounds.Max);
			}
			else if (data.WorldRadius.IsFinite && data.WorldCenter.X.IsFinite && data.WorldCenter.Y.IsFinite
				&& data.WorldCenter.Z.IsFinite)
			{
				let r = Float3(data.WorldRadius, data.WorldRadius, data.WorldRadius);
				context.ReceiverBounds.Expand(data.WorldCenter - r);
				context.ReceiverBounds.Expand(data.WorldCenter + r);
			}
			if ((data.Category != RenderCategories.Opaque)
				&& (data.Category != RenderCategories.Masked))
				continue;
			if (!data.CastShadows)
				continue; // the producer opted out, vegetation fillers
			// Drawn from the scene's retained meshes: kept out of the list, still tracked below
			// for the cached tiles (a mesh that moved redraws the tiles it touches either way).
			let retained = (context.MeshScene != null) && MeshScene.DrawnFromMeshScene(data);

			// The list is HETEROGENEOUS: any renderer, terrain or an external one, can produce
			// a caster. Only the GENERIC base fields are read here, SortBatchKey included:
			// every producer sets it at extraction with the same BatchKey the draw list builder
			// sorts by, so there is nothing to recompute.
			let stateBits = data.SortBatchKey & ((1u << SortKeys.StateBits) - 1);

			// The one mesh specific need, a skinned caster's sphere, asks the data what it IS.
			// It used to gate on RendererId == 0, which is only the first REGISTERED renderer:
			// the terrain probe registers terrain alone, so that read bones out of terrain
			// fields, and the checked cast trapped on it.
			if (data.Kind == .Mesh)
			{
				let mesh = (MeshRenderData)data;
				// A skinned caster deforms every frame, so its sphere is remembered and only
				// the static tiles whose light volume it overlaps are re-rendered.
				if ((mesh.BoneMatrices != null) && (mesh.BoneCount > 0))
				{
					context.AnimatedSpheres.Add(.(mesh.WorldCenter, mesh.WorldRadius));
					context.MovingCasters++;
					if (!retained)
						context.Casters.Add(.(SortKeys.MakeSortKey(data.Category, stateBits, 0), data));
					continue;
				}
			}

			if (cached && (data.EntityId != 0))
			{
				// Any other caster is still unless its bounds changed since the last frame, or
				// it is new: then where it is and where it was both redraw, so its old shadow
				// leaves the cache.
				let sphere = BoundingSphere(data.WorldCenter, data.WorldRadius);
				bounds[data.EntityId] = sphere;
				let had = lastBounds.TryGetValue(data.EntityId, let was);
				if (!had || (was.Center.X != sphere.Center.X) || (was.Center.Y != sphere.Center.Y)
					|| (was.Center.Z != sphere.Center.Z) || (was.Radius != sphere.Radius))
				{
					context.AnimatedSpheres.Add(sphere);
					if (had)
						context.AnimatedSpheres.Add(was);
					context.MovingCasters++;
				}
			}

			if (!retained)
				context.Casters.Add(.(SortKeys.MakeSortKey(data.Category, stateBits, 0), data));
		}

		if (cached)
		{
			for (let entry in lastBounds)
			{
				// Gone: its shadow leaves the cache.
				if (!bounds.ContainsKey(entry.key))
				{
					context.AnimatedSpheres.Add(entry.value);
					context.MovingCasters++;
				}
			}
		}

		if (context.MeshScene != null)
		{
			// The retained meshes receive shadows too, wherever they are drawn; and the casters
			// among them that appeared, moved or went this frame redraw the cached tiles they touch
			// (where they were and where they are), from the mesh scene's own list, not a map by
			// entity.
			for (let worldBox in context.MeshScene.WorldBoxes)
			{
				if (worldBox.IsValid())
				{
					context.ReceiverBounds.Expand(worldBox.Min);
					context.ReceiverBounds.Expand(worldBox.Max);
				}
			}
			if (cached)
			{
				let changes = context.MeshScene.CasterChanges;
				for (let sphere in changes)
					context.AnimatedSpheres.Add(BoundingSphere(Float3(sphere.X, sphere.Y, sphere.Z), sphere.W));
				context.MovingCasters += changes.Length;
				// A posed caster deforms every frame though its sphere may stay where it was (a
				// character animating in place): the tiles under it are drawn again each frame, as
				// for every skinned caster among the items above.
				let spheres = context.MeshScene.Spheres;
				let casterFlags = context.MeshScene.Casters;
				for (let posed in context.MeshScene.Posed)
				{
					let index = (int)posed;
					if ((posed < (uint32)casterFlags.Length) && (casterFlags[index] != 0) && (spheres[index].W >= 0.0f))
					{
						let sphere = spheres[index];
						context.AnimatedSpheres.Add(BoundingSphere(Float3(sphere.X, sphere.Y, sphere.Z), sphere.W));
						context.MovingCasters++;
					}
				}
			}
		}

		DrawItemSorter.RadixSortDrawItems(context.Casters, mSortScratch);

		// The compact bounds, aligned to the SORTED order, so the per cascade cull streams them
		// rather than chasing each item.
		context.CasterBounds.Clear();
		for (let item in context.Casters)
		{
			context.CasterBounds.Add(.(item.Data.WorldCenter.X, item.Data.WorldCenter.Y,
				item.Data.WorldCenter.Z, item.Data.WorldRadius));
		}
	}

	/// A signature over the STATIC casters' quantised transforms and their count. When it
	/// moves, the cached static layer re-renders for one cycle of frames in flight.
	///
	/// Only the lights themselves feed this: a caster that moves, appears or goes redraws the
	/// tiles it touches on its own (BuildShadowCasterList's moving spheres).
	private static uint64 StaticCasterSignature(ExtractedScene scene)
	{
		if (scene == null)
			return 0;

		var signature = FnvOffsetBasis;

		mixin Mix(float value)
		{
			// About a millimetre, which is finer than any change that ought to matter.
			let quantised = (uint64)(int64)(value * 1000.0f);
			signature = (signature ^ quantised) &* FnvPrime;
		}

		for (let caster in scene.LocalShadowCasters)
		{
			if (!caster.IsStatic)
				continue;

			Mix!((float)caster.Type);
			Mix!(caster.PositionWS.X);
			Mix!(caster.PositionWS.Y);
			Mix!(caster.PositionWS.Z);
			Mix!(caster.DirectionWS.X);
			Mix!(caster.DirectionWS.Y);
			Mix!(caster.DirectionWS.Z);
			Mix!(caster.Range);
			Mix!(caster.OuterAngle);
		}

		return signature;
	}

	// ==================== Composition ====================

	/// Pools this frame's DISTINCT scenes in order of first appearance and records which one
	/// each view reads. Returns how many there are.
	private int BuildSceneContexts()
	{
		mViewSceneIndex.Clear();
		for (int i < mViews.ActiveCount)
			mViewSceneIndex.Add(-1);

		var sceneCount = 0;
		for (int i < mViews.ActiveCount)
		{
			let scene = mViews.At(i).Scene;
			if (scene == null)
				continue;

			var slot = sceneCount;
			for (int k < sceneCount)
			{
				if (mSceneShadowPool[k].Scene == scene)
				{
					slot = k;
					break;
				}
			}

			if (slot == sceneCount)
			{
				while (mSceneShadowPool.Count <= slot)
					mSceneShadowPool.Add(new SceneShadowContext());

				let context = mSceneShadowPool[slot];
				context.Scene = scene;
				context.MeshScene = null;
				context.Casters.Clear();
				context.CasterBounds.Clear();
				// Last frame's moving casters, kept to redraw what they left.
				context.PrevAnimatedSpheres.Clear();
				context.PrevAnimatedSpheres.AddRange(context.AnimatedSpheres);
				context.AnimatedSpheres.Clear();
				context.StaticTiles.Clear();
				context.StaticRenderTiles.Clear();
				context.EntryBase = 0;
				context.Ibl = null;
				sceneCount++;
			}

			mViewSceneIndex[i] = slot;
			let meshScene = mViews.At(i).MeshSceneToDraw;
			if (meshScene != null)
				mSceneShadowPool[slot].MeshScene = meshScene; // the scene's views draw from it
		}

		// A stale slot must not alias a fresh frame's set of scenes.
		for (int k = sceneCount; k < mSceneShadowPool.Count; k++)
			mSceneShadowPool[k].Scene = null;

		return sceneCount;
	}

	/// Lays out this frame's local light tiles across the ONE atlas, per scene, and decides
	/// which static tiles are dirty enough to re-render.
	private uint32 BuildLocalShadowTiles(int sceneCount)
	{
		let capacity = mShadows.AtlasTileCapacity;
		let atlasResolution = mShadows.AtlasResolution;
		let tileResolution = mShadows.AtlasTileResolution;
		let framesInFlight = mShadows.FramesInFlight;

		// The per layer tile counters are GLOBAL, running across the scenes: one physical
		// atlas, its tile space handed out to whoever asks.
		uint32 realtimeTile = 0;
		uint32 staticTile = 0;
		uint32 staticTileCount = 0;

		for (int k < sceneCount)
		{
			let context = mSceneShadowPool[k];
			context.EntryBase = (uint32)mLocalShadows.Count;
			let sceneStaticTileBase = staticTile;

			for (let caster in context.Scene.LocalShadowCasters)
			{
				// A point light needs all six faces; a spot needs one.
				let need = (caster.Type == 1) ? (uint32)6 : (uint32)1;

				var tileCounter = caster.IsStatic ? staticTile : realtimeTile;

				// Extraction already gave this caster an index within its own scene; whether it
				// FITS depends on the whole frame's budget. One that does not fit still
				// consumes its slots, as DEGENERATE entries the shading reads as unshadowed, so
				// every later caster's index stays aligned.
				let fits = ((tileCounter + need) <= capacity)
					&& (((uint32)mLocalShadows.Count + need) <= RenderLimits.MaxLocalShadowEntries);

				if (!fits)
				{
					for (uint32 f = 0; (f < need)
						&& ((uint32)mLocalShadows.Count < RenderLimits.MaxLocalShadowEntries); f++)
					{
						var dead = GpuLocalShadow();
						// The shader's own guard reads this as unshadowed.
						dead.AtlasScaleBias = .(0, 0, 0, 0);
						mLocalShadows.Add(dead);
					}
					continue;
				}

				let destination = caster.IsStatic ? mStaticAtlasDraws : mRealtimeAtlasDraws;
				for (uint32 f = 0; f < need; f++)
				{
					let tileIndex = tileCounter + f;
					var entry = (need == 6)
						? ShadowMath.BuildPointShadowFace(caster, f, tileIndex, atlasResolution,
							tileResolution)
						: ShadowMath.BuildSpotShadow(caster, tileIndex, atlasResolution,
							tileResolution);
					entry.AtlasSelect = caster.IsStatic ? 1.0f : 0.0f;

					let rect = ShadowMath.AtlasTileRect(tileIndex, atlasResolution, tileResolution);

					var tile = LocalShadowTile();
					tile.ViewProjection = entry.ViewProjection;
					tile.X = rect.X;
					tile.Y = rect.Y;
					tile.Width = rect.Width;
					tile.Height = rect.Height;
					// A point and a spot share their position and reach, so one sphere culls
					// the casters for either.
					tile.CullCenter = caster.PositionWS;
					tile.CullRadius = Max(0.1f, caster.Range);

					destination.Add(.(tile, context));
					mLocalShadows.Add(entry);
				}

				tileCounter += need;
				if (caster.IsStatic)
					staticTile = tileCounter;
				else
					realtimeTile = tileCounter;
			}

			// The static layer, per scene: each tile is cached and re-rendered only when it has
			// to be, tracked by a COUNTDOWN so a dirtied tile refreshes every frame in flight's
			// copy. It is dirtied by the scene's static set changing, by the scene landing on a
			// different slot or tile range, which shifts the layout under it, by a new atlas (its
			// size changed, so its static layer starts empty), or by an animated caster
			// overlapping it.
			context.StaticTiles.Clear();
			for (let draw in mStaticAtlasDraws)
			{
				if (draw.Context == context)
					context.StaticTiles.Add(draw.Tile);
			}

			while (context.StaticTileDirty.Count < context.StaticTiles.Count)
				context.StaticTileDirty.Add(0);

			let signature = StaticCasterSignature(context.Scene);
			if ((signature != context.StaticSignature) || (context.Scene != context.LastStaticScene)
				|| (sceneStaticTileBase != context.StaticTileBase)
				|| (mShadows.AtlasGeneration != context.StaticAtlasGeneration))
			{
				context.StaticSignature = signature;
				context.LastStaticScene = context.Scene;
				context.StaticTileBase = sceneStaticTileBase;
				context.StaticAtlasGeneration = mShadows.AtlasGeneration;
				for (int t < context.StaticTileDirty.Count)
					context.StaticTileDirty[t] = framesInFlight;
			}

			for (int t < context.StaticTiles.Count)
			{
				if (ShadowMath.MovingCasterTouchesTile(context.StaticTiles[t].CullCenter,
					context.StaticTiles[t].CullRadius, context.AnimatedSpheres, context.PrevAnimatedSpheres))
					context.StaticTileDirty[t] = framesInFlight;
			}

			context.StaticRenderTiles.Clear();
			for (int t < context.StaticTiles.Count)
			{
				if (context.StaticTileDirty[t] > 0)
				{
					context.StaticRenderTiles.Add(context.StaticTiles[t]);
					context.StaticTileDirty[t]--;
				}
			}

			staticTileCount += (uint32)context.StaticTiles.Count;
		}

		return staticTileCount;
	}

	/// Composes every collected view into the frame's encoder.
	public void End()
	{
		if (mEncoder == null)
			return;

		var phase = ProfileScope("Compose.Head");
		uint32 totalDraws = 0;
		for (int i < mViews.ActiveCount)
		{
			totalDraws += (uint32)mViews.At(i).DrawList.Length;
			// A view drawn from a mesh scene draws at most each of its objects once a pass.
			let meshScene = mViews.At(i).MeshSceneToDraw;
			if (meshScene != null)
				totalDraws += meshScene.ObjectCount;
		}

		// ---- The per scene shadow composition ----
		//
		// Views can show DIFFERENT scenes in one frame. Every shadow input comes from the
		// VIEW'S OWN scene through these contexts; sourcing them from one primary scene bleeds
		// one scene's shadows into another and never renders the other's at all.
		let viewCount = (uint32)mViews.ActiveCount;
		let sceneCount = BuildSceneContexts();

		var anyDirectional = false;
		var anyLocalCasters = false;
		for (int k < sceneCount)
		{
			let context = mSceneShadowPool[k];
			anyDirectional = anyDirectional || context.Scene.DirectionalShadowData.Valid;
			anyLocalCasters = anyLocalCasters || !context.Scene.LocalShadowCasters.IsEmpty;
		}

		// ONE array shared by every view, sized for their cascades. Each view fits and renders
		// its OWN cascades into its own layer range, and samples them.
		let hasShadow = (mShadows != null) && anyDirectional;
		let shadowMap = hasShadow ? mShadows.PrepareFrame(mFrameIndex, viewCount) : TextureViewHandle.Invalid;
		let shadowGeneration = (mShadows != null) ? mShadows.Generation : 0;

		for (int k < sceneCount)
		{
			let context = mSceneShadowPool[k];
			if (context.Scene.DirectionalShadowData.Valid
				|| !context.Scene.LocalShadowCasters.IsEmpty)
				BuildShadowCasterList(context.Scene, context);
		}

		mLocalShadows.Clear();
		mRealtimeAtlasDraws.Clear();
		mStaticAtlasDraws.Clear();

		TextureViewHandle atlasView = .Invalid;
		uint32 staticTileCount = 0;
		if ((mShadows != null) && anyLocalCasters)
			atlasView = mShadows.PrepareAtlas(mFrameIndex);
		if (atlasView.IsValid)
			staticTileCount = BuildLocalShadowTiles(sceneCount);

		let atlasGeneration = (mShadows != null) ? mShadows.Generation : 0;

		mStaticRenderDraws.Clear();
		for (int k < sceneCount)
		{
			let context = mSceneShadowPool[k];
			for (let tile in context.StaticRenderTiles)
				mStaticRenderDraws.Add(.(tile, context));
		}
		// The static layer's pass loads the layer and clears each tile it redraws. Without the
		// tile clear it must clear the whole layer, so a dirty tile redraws every static tile
		// with it.
		let staticTileClear = ((mShadows != null) && !mStaticRenderDraws.IsEmpty) ? mShadows.TileClearPipeline() : RenderPipelineHandle.Invalid;
		if (!mStaticRenderDraws.IsEmpty && (!staticTileClear.IsValid))
		{
			mStaticRenderDraws.Clear();
			for (int k < sceneCount)
			{
				let context = mSceneShadowPool[k];
				for (let tile in context.StaticTiles)
					mStaticRenderDraws.Add(.(tile, context));
			}
		}
		let renderStatic = !mStaticRenderDraws.IsEmpty;

		// Only the atlas passes that actually re-emit casters this frame count toward the
		// renderers' ring sizing.
		let localPassCount = (uint32)(mRealtimeAtlasDraws.Count + mStaticRenderDraws.Count);

		phase.Dispose();
		phase = ProfileScope("Compose.Prepare");
		PrepareRenderers(totalDraws, sceneCount, shadowMap, shadowGeneration, atlasView,
			atlasGeneration, localPassCount);

		phase.Dispose();
		phase = ProfileScope("Compose.Declare");
		DeclareFrame(sceneCount, hasShadow, shadowMap, atlasView, staticTileCount, renderStatic,
			staticTileClear);

		// Unmap the decal ring before the graph executes.
		if (mDecalPass != null)
			mDecalPass.EndFrame();

		phase.Dispose();
		phase = ProfileScope("Compose.Execute");
		mGraph.Execute(mEncoder).IgnoreError();
		phase.Dispose();
		// Age out the transient pool. Executing only RETURNS transients to it; this is what
		// destroys the entries nothing has used for a while. Without it the pool keeps every
		// size ever seen, which is invisible while one size recurs and an unbounded leak once
		// a viewport starts resizing.
		phase = ProfileScope("Compose.GraphEndFrame");
		mGraph.EndFrame();
		phase.Dispose();

		phase = ProfileScope("Compose.FinishFrame");
		for (let renderer in mRegistry.Unique)
			renderer.FinishFrame();
		phase.Dispose();

		// This frame's matrices become next frame's previous ones.
		mPrevViewProj.Clear();
		for (let value in mCurViewProj)
			mPrevViewProj.Add(value);
		mPrevSkyViewProj.Clear();
		for (let value in mCurSkyViewProj)
			mPrevSkyViewProj.Add(value);
		mPrevJitter.Clear();
		for (let value in mCurJitter)
			mPrevJitter.Add(value);

		// The jitter's phase advances once per frame, if any view used it.
		if (mAnyViewTaa)
			mJitterIndex = (mJitterIndex + 1) % 8;
		mAnyViewTaa = false;

		mEncoder = null;
	}

	/// Hands the renderers this frame's shared state and sizes their transients ONCE.
	private void PrepareRenderers(uint32 totalDraws, int sceneCount, TextureViewHandle shadowMap,
		uint64 shadowGeneration, TextureViewHandle atlasView, uint64 atlasGeneration,
		uint32 localPassCount)
	{
		for (let renderer in mRegistry.Unique)
			renderer.SetShadowMap(shadowMap, shadowGeneration);
		for (let renderer in mRegistry.Unique)
			renderer.SetShadowAtlas(atlasView, atlasGeneration, localPassCount);

		// A probe capture re-emits the draws once per face, and those passes count into the per
		// object rings or they starve the forward and its draws silently disappear.
		let captureFaces = ((mProbeSystem != null) && !mProbeSystem.Captures.IsEmpty) ? (uint32)6 : 0;
		for (let renderer in mRegistry.Unique)
			renderer.SetCaptureFacePasses(captureFaces);
		let pickPasses = (mPick != null) ? mPick.PendingTotal() : 0;
		for (let renderer in mRegistry.Unique)
			renderer.SetPickPasses(pickPasses);
		// Each scene's lights go up once a frame, whatever views and passes draw it.
		uint32 sceneLights = 0;
		for (int k < sceneCount)
			sceneLights += (uint32)mSceneShadowPool[k].Scene.Lights.Length;
		for (let renderer in mRegistry.Unique)
		{
			renderer.SetSceneLights(sceneLights);
			renderer.SetViewCount((uint32)mViews.ActiveCount);
		}
		// Each view draws its own cascades from its scene's caster list, so the shadow passes'
		// draws are every view's scene's casters together.
		uint32 casterDraws = 0;
		for (int i < mViews.ActiveCount)
		{
			if (mViewSceneIndex[i] >= 0)
			{
				let sceneContext = mSceneShadowPool[mViewSceneIndex[i]];
				// The retained meshes' casters draw from its batches, at most one each per pass.
				casterDraws += (uint32)sceneContext.Casters.Count
					+ ((sceneContext.MeshScene != null) ? sceneContext.MeshScene.ObjectCount : 0);
			}
		}
		for (let renderer in mRegistry.Unique)
			renderer.SetShadowCasterDraws(casterDraws);

		if ((mProbeSystem != null) && (mProbeSystem.ActiveCount > 0))
		{
			mProbeSystem.Upload();
			for (let renderer in mRegistry.Unique)
				renderer.SetProbes(mProbeSystem.PrefilterArrayView, mProbeSystem.ProbeBuffer,
					mProbeSystem.ActiveCount);
		}
		else
		{
			for (let renderer in mRegistry.Unique)
				renderer.SetProbes(.Invalid, .Invalid, 0);
		}

		// Any pending programmatic environment source, before the graph executes.
		if ((mIbl != null) && mIbl.Ready)
			mIbl.Upload(mEncoder);

		for (let renderer in mRegistry.Unique)
			renderer.PrepareFrame(totalDraws, mFrameIndex);
		for (let renderer in mRegistry.Unique)
			renderer.UploadLocalShadows(mLocalShadows, mFrameIndex);

		// The skinning: each distinct skeleton's matrices written ONCE into the pool and copied
		// to the device, before any pass reads them. Every distinct scene at once (a scene's
		// instances cover every view of it): uploaded one scene at a time, each upload lost the one
		// before it, and every page but the last drew its skinned meshes in their bind pose.
		mFrameScenes.Clear();
		for (int k < sceneCount)
			mFrameScenes.Add(mSceneShadowPool[k].Scene);
		// The retained mesh scenes the camera views draw from, each once: their records, and what
		// the skinning upload then gives bones (their skinned objects' palettes).
		mFrameMeshScenes.Clear();
		for (int v < mViews.ActiveCount)
		{
			let meshScene = mViews.At(v).MeshSceneToDraw;
			if ((meshScene != null) && !mFrameMeshScenes.Contains(meshScene))
				mFrameMeshScenes.Add(meshScene);
		}
		if (!mFrameMeshScenes.IsEmpty)
		{
			for (let renderer in mRegistry.Unique)
				renderer.UploadMeshScenes(mFrameMeshScenes, mEncoder);
		}
		for (let renderer in mRegistry.Unique)
			renderer.UploadSkinning(mFrameScenes, mEncoder);

		if (mClusters != null)
			mClusters.PrepareFrame(mFrameIndex, (uint32)mViews.ActiveCount);

		// The per worker pools are reset once, before any view.
		mPass.BeginFrame(mFrameIndex);
	}

	/// Declares every pass of the frame into the one graph.
	private void DeclareFrame(int sceneCount, bool hasShadow, TextureViewHandle shadowMap,
		TextureViewHandle atlasView, uint32 staticTileCount, bool renderStatic,
		RenderPipelineHandle staticTileClear)
	{
		if (mViews.ActiveCount > 0)
			mGraph.SetOutputSize(mViews.At(0).Width, mViews.At(0).Height);

		let cascadeCount = (mShadows != null) ? mShadows.CascadeCount : 4;
		let shadowResolution = (mShadows != null) ? mShadows.Resolution : 1024;

		// The environment precompute, PER SCENE: each scene's authored sky builds into ITS
		// context's persistent products when dirty, and each view samples its own set. The
		// procedural sky follows that scene's key light, so its disc and its ambient agree.
		if ((mIbl != null) && mIbl.Ready)
		{
			mIbl.BeginFrame(mGraph);
			for (int k < sceneCount)
			{
				let context = mSceneShadowPool[k];
				let directional = context.Scene.DirectionalShadowData;
				let sun = directional.Valid ? directional.Direction : Float3(0.0f, -1.0f, 0.0f);
				context.Ibl = mIbl.Prepare(context.Scene, context.Scene.Sky, sun, mGraph);
			}
		}

		// The local light atlas is a two layer array. The realtime layer re-renders every
		// frame; the static one only its dirty tiles. Each pass targets its own layer and
		// renders its tiles at their own viewports. The realtime pass clears its layer; the
		// static pass loads its layer, which holds the clean tiles, and clears each tile it
		// redraws (staticTileClear), or clears whole when it redraws every tile. Every forward
		// pass reads the array, which orders both ahead of it and barriers it readable.
		var atlasHandle = RGHandle.Invalid;
		let atlasActive = (atlasView.IsValid)
			&& (!mRealtimeAtlasDraws.IsEmpty || (staticTileCount > 0));

		if (atlasActive)
		{
			atlasHandle = mShadows.ImportAtlas(mGraph, mFrameIndex);
			DeclareAtlasLayer(atlasHandle, 0, mRealtimeAtlasDraws, .Invalid);
			if (renderStatic)
				DeclareAtlasLayer(atlasHandle, 1, mStaticRenderDraws, staticTileClear);
		}

		var shadowHandle = RGHandle.Invalid;
		let shadowActive = hasShadow && (shadowMap.IsValid);
		if (shadowActive)
			shadowHandle = mShadows.ImportTarget(mGraph, mFrameIndex);

		// EVERY view's cascade passes are declared up front, before any forward pass. The
		// array is one imported resource: a forward pass sampling the whole of it declared
		// before a later view's cascade writes would find those layers still in the attachment
		// state rather than readable. Fitting them all first means every layer is written and
		// barriered before the first sample.
		mViewShadows.Clear();
		mViewShadowDebug.Clear();
		for (var sum in ref mShadowCasterSums)
			sum = 0.0;
		while (mCascadeCasters.Count < (int)ShadowSystem.MaxShadowViews * ShadowCascades.Count)
		{
			mCascadeCasters.Add(new .());
			mCascadeCasterBounds.Add(new .());
		}
		while (mCascadeMeshCasters.Count < (int)ShadowSystem.MaxShadowViews)
			mCascadeMeshCasters.Add(new .());
		for (int i < mViews.ActiveCount)
		{
			mViewShadows.Add(.());
			mViewShadowDebug.Add(.());
		}

		for (int i < mViews.ActiveCount)
		{
			// Every view, shadowed or not, carries its scene's entry base: its lights' scene
			// relative indices offset into the frame's concatenated buffer.
			let context = (mViewSceneIndex[i] >= 0) ? mSceneShadowPool[mViewSceneIndex[i]] : null;
			mViewShadows[i].LocalShadowEntryBase = (context != null) ? context.EntryBase : 0;
			mViewShadowDebug[i].LocalEntryBase = mViewShadows[i].LocalShadowEntryBase;

			if (!shadowActive)
				continue;

			// The map exists this frame, so EVERY view binds and declares it, the views whose
			// scenes cast nothing and the views past the cascade budget included.
			mViewShadows[i].SampleView = shadowMap;
			mViewShadows[i].Handle = shadowHandle;
			mViewShadowDebug[i].MapBound = true;

			if (i >= (int)ShadowSystem.MaxShadowViews)
				continue;

			// THIS view's scene must have a caster of its own: another scene's key light must
			// never shadow, or leak light into, this one.
			if ((context == null) || !context.Scene.DirectionalShadowData.Valid)
				continue;

			let view = mViews.At(i);
			let lightDirection = context.Scene.DirectionalShadowData.Direction;
			// The scene's reach (its environment settings), from the view's eye (ShadowReach).
			let reach = context.Scene.ShadowSettings;
			let distance = ShadowMath.ShadowReach(view.Camera, reach.Distance);
			// Fitted to what the scene draws: a slice over its edge shrinks to the overlap, and one
			// with nothing in it (up into the sky) draws no casters.
			var receiverBounds = context.ReceiverBounds;
			var cascades = ShadowMath.ComputeCascades(view.Camera, lightDirection, distance,
				shadowResolution, Math.Clamp(reach.CascadeSplit, 0.0f, 1.0f), &receiverBounds);
			for (uint32 c = 0; c < cascadeCount; c++)
				mViewShadowDebug[i].CascadesWithReceivers += cascades.HasReceivers[c] ? 1 : 0;
			cascades.FarFade = reach.FadeDistance;
			// The caster light's own biases and strength ride with its cascades.
			let caster = context.Scene.DirectionalShadowData;
			cascades.NormalBias = caster.NormalBias;
			cascades.DepthBias = caster.DepthBias;
			cascades.Strength = caster.Strength;
			let layerBase = (uint32)i * cascadeCount;

			// The casters whose shadow can reach this view. They come from the view's SCENE's
			// camera independent list, not this view's culled draw list, since an off camera
			// caster can shadow what the view sees; but one whose shadow, swept along the light as
			// far as a cascade carries it, misses everything the view receives shadows on is
			// dropped here. Each cascade then draws only the casters whose shadow lands on what it
			// shades: its slice of the view and the blend band before it (CascadeReceiverDepths).
			// Without this every cascade whose box holds a forest draws all of it, four times over.
			using (ProfileScope("shadow.viewCull"))
			{
				let receivers = ShadowMath.ShadowReceiverFrustum(view.Camera, distance);
				let lightDir = Normalized(lightDirection);
				// A shadow lookup reaches past its texel (the PCF kernel, the normal offset): the
				// caster's sphere is widened by that much in the cascade's texels.
				BoundingFrustum[ShadowCascades.Count] slices = default;
				float[ShadowCascades.Count] margins = default;
				for (uint32 c = 0; c < cascadeCount; c++)
				{
					ShadowMath.CascadeReceiverDepths(cascades, view.Camera.NearPlane, (int)c, let nearDepth, let farDepth);
					slices[c] = ShadowMath.ShadowSliceFrustum(view.Camera, nearDepth, farDepth);
					margins[c] = cascades.TexelWorldSize[c] * (2.0f + cascades.NormalBias);
					mCascadeCasters[i * ShadowCascades.Count + (int)c].Clear();
					mCascadeCasterBounds[i * ShadowCascades.Count + (int)c].Clear();
				}
				uint32 reaching = 0;
				for (int k < context.Casters.Count)
				{
					let casterBounds = context.CasterBounds[k];
					// Its shadow runs along the light no further than the scene's bounds: past
					// them there is nothing to land on (a tree's shadow ends at the ground).
					let sweep = ShadowMath.ShadowSweepLength(casterBounds, lightDir, cascades.CasterReach, context.ReceiverBounds);
					if (!ShadowMath.CasterShadowReachesView(receivers, lightDir, sweep, casterBounds))
						continue;
					reaching++;
					for (uint32 c = 0; c < cascadeCount; c++)
					{
						let widened = Float4(casterBounds.X, casterBounds.Y, casterBounds.Z, casterBounds.W + margins[c]);
						if (cascades.HasReceivers[c]
							&& ShadowMath.CasterShadowReachesView(slices[c], lightDir, sweep + margins[c], widened))
						{
							mCascadeCasters[i * ShadowCascades.Count + (int)c].Add(context.Casters[k]);
							mCascadeCasterBounds[i * ShadowCascades.Count + (int)c].Add(casterBounds);
						}
					}
				}
				// The mesh scene's casters, chosen the same way: a bit per cascade, per object.
				let meshCascades = mCascadeMeshCasters[i];
				meshCascades.Clear();
				if (context.MeshScene != null)
				{
					let spheres = context.MeshScene.Spheres;
					let casts = context.MeshScene.Casters;
					meshCascades.Resize(spheres.Length, 0);
					for (int k < spheres.Length)
					{
						let casterBounds = spheres[k];
						if ((casterBounds.W < 0.0f) || (casts[k] == 0))
							continue;
						let sweep = ShadowMath.ShadowSweepLength(casterBounds, lightDir, cascades.CasterReach, context.ReceiverBounds);
						if (!ShadowMath.CasterShadowReachesView(receivers, lightDir, sweep, casterBounds))
							continue;
						reaching++;
						uint8 mask = 0;
						for (uint32 c = 0; c < cascadeCount; c++)
						{
							let widened = Float4(casterBounds.X, casterBounds.Y, casterBounds.Z, casterBounds.W + margins[c]);
							if (cascades.HasReceivers[c]
								&& ShadowMath.CasterShadowReachesView(slices[c], lightDir, sweep + margins[c], widened))
								mask |= (uint8)(1U << c);
						}
						meshCascades[k] = mask;
					}
				}
				mViewShadowDebug[i].DirectionalCasters = reaching;
				for (uint32 c = 0; c < cascadeCount; c++)
					mViewShadowDebug[i].CascadeCasters[c] = (uint32)mCascadeCasters[i * ShadowCascades.Count + (int)c].Count;
				CountShadowCasters(reaching, i, cascadeCount);
			}

			for (uint32 c = 0; c < cascadeCount; c++)
			{
				let cascadeViewProj = cascades.ViewProjection[c];
				let layer = layerBase + c;
				// Still cleared when it has nothing to shadow, so its layer never holds an old frame.
				let draws = cascades.HasReceivers[c];
				let kept = mCascadeCasters[i * ShadowCascades.Count + (int)c];
				let keptBounds = mCascadeCasterBounds[i * ShadowCascades.Count + (int)c];
				let meshCascades = mCascadeMeshCasters[i];
				let cascadeBit = (uint8)(1U << c);

				mGraph.AddRenderPass("shadow.cascade", scope (builder) =>
					{
						builder.SetDepthTarget(shadowHandle, .Clear, .Store, Depth.ClearValue,
							.(0, 0, layer, 1));
						builder.SetViewport(0, 0, shadowResolution, shadowResolution);

						builder.SetExecute(new (encoder) =>
							{
								if (!draws)
									return;
								// A cascade follows its OWNING view's level selection, so the
								// shadow matches what that view draws.
								RecordShadowCasters(encoder, kept, mRegistry,
									cascadeViewProj, .(0, 0, 0), 0.0f, true, keptBounds,
									view, context.Scene, true, context.MeshScene,
									.(meshCascades.Ptr, meshCascades.Count), cascadeBit);
							});
					});
			}

			mViewShadows[i].Cascades = cascades;
			mViewShadows[i].LayerBase = layerBase;
			mViewShadows[i].Valid = true;
			mViewShadowDebug[i].Directional = true;
		}

		// The probe arrays: the captured one's layout is initialised once, so the slices no
		// probe has claimed are readable rather than undefined under the whole array binding,
		// and both are imported ONCE so the capture passes and the forward share one resource,
		// which is what orders the capture ahead of the shading.
		var probeCaptured = RGHandle.Invalid;
		var probePrefiltered = RGHandle.Invalid;
		var probeActive = false;
		if ((mProbeSystem != null) && (mProbeSystem.ActiveCount > 0))
		{
			mProbeSystem.InitLayouts(mEncoder);
			probeCaptured = mProbeSystem.ImportCaptured(mGraph);
			probePrefiltered = mProbeSystem.ImportPrefiltered(mGraph);
			probeActive = true;
		}

		if (probeActive)
			DeclareProbeCapture(sceneCount, probeCaptured, probePrefiltered, atlasHandle,
				atlasActive);

		// The frame global resources end here; the debug lookup searches a view's own range
		// first, names repeating per view, and falls back to this prefix.
		let frameGlobalResourceEnd = mGraph.Resources.Length;

		mImported.Clear();
		// The decal ring brackets the WHOLE view loop once, each view accumulating its own
		// slots within it.
		if (mDecalPass != null)
			mDecalPass.BeginFrame(mFrameIndex);

		for (int i < mViews.ActiveCount)
			DeclareView(i, atlasHandle, atlasActive, probePrefiltered, probeActive,
				frameGlobalResourceEnd);

		// The view independent screen overlay: drawn ONCE per distinct target at its full
		// extent rather than per viewport, so a whole window overlay is not duplicated across a
		// split screen. Declared after every view's passes, so it composites on top.
		if ((mDebugPass != null) && (mDebugScreen != null))
		{
			var overlayIndex = (uint32)mViews.ActiveCount;
			for (let import in mImported)
			{
				mDebugPass.DeclareScreen(mGraph, import.Handle, Float4x4.Identity(), mDebugScreen,
					null, null, import.Format, 0, 0, import.Width, import.Height, mFrameIndex,
					overlayIndex);
				overlayIndex++;
			}
		}
	}

	/// One atlas layer's depth pass over a list of tiles, which can span several scenes: each
	/// draw records ITS OWN scene's casters. With `tileClear` the pass loads the layer and
	/// clears each tile it draws to the far depth first; without it the pass clears the layer.
	private void DeclareAtlasLayer(RGHandle atlasHandle, uint32 layer, List<AtlasDraw> draws,
		RenderPipelineHandle tileClear)
	{
		if (draws.IsEmpty)
			return;

		let atlasResolution = mShadows.AtlasResolution;

		mGraph.AddRenderPass("shadow.atlas", scope (builder) =>
			{
				builder.SetDepthTarget(atlasHandle, (tileClear.IsValid) ? LoadOp.Load : LoadOp.Clear, .Store,
					Depth.ClearValue, .(0, 0, layer, 1));
				// The pass's default; each tile sets its own below.
				builder.SetViewport(0, 0, atlasResolution, atlasResolution);

				builder.SetExecute(new (encoder) =>
					{
						for (let draw in draws)
						{
							let tile = draw.Tile;
							encoder.SetViewport(tile.X, tile.Y, tile.Width, tile.Height);
							encoder.SetScissor((int32)tile.X, (int32)tile.Y, tile.Width,
								tile.Height);
							if (tileClear.IsValid)
							{
								// This tile to the far depth.
								encoder.SetPipeline(tileClear);
								encoder.Draw(3, 1, 0, 0);
							}
							RecordShadowCasters(encoder, draw.Context.Casters, mRegistry,
								tile.ViewProjection, tile.CullCenter, tile.CullRadius, false,
								default, null, draw.Context.Scene, false, draw.Context.MeshScene);
						}
					});
			});
	}

	/// Renders one dirty probe's six faces into its slices, BEFORE the main views, which then
	/// sample the result.
	///
	/// Feedback safe: the capture's own shading samples its scene's environment only, never the
	/// probe array it is writing.
	private void DeclareProbeCapture(int sceneCount, RGHandle captured, RGHandle prefiltered,
		RGHandle atlasHandle, bool atlasActive)
	{
		if ((mIbl == null) || !mIbl.Ready || (mSky == null))
			return;
		let captures = mProbeSystem.Captures;
		if (captures.IsEmpty)
			return;

		// The arrays' size: BeginFrame keeps them at it.
		let resolution = mProbeSystem.Resolution;
		let nearZ = ReflectionProbeSystem.cCaptureNear;
		let farZ = ReflectionProbeSystem.cCaptureFar;

		// Round robin: ONE dirty probe per frame, cycling. That keeps a capture to six faces a
		// frame and spreads a multi probe scene's work out.
		let task = captures[(int)(mProbeCaptureCursor % (uint32)captures.Length)];
		mProbeCaptureCursor++;

		// The capture renders the probe's OWNING scene, a probe in one scene never baking
		// another's geometry, and lights it with ITS scene's environment.
		let captureScene = task.Scene;
		IblContext captureIbl = null;
		MeshScene captureMeshes = null; // the scene's retained meshes, if its views draw them
		for (int k < sceneCount)
		{
			if (mSceneShadowPool[k].Scene == captureScene)
			{
				captureIbl = mSceneShadowPool[k].Ibl;
				captureMeshes = mSceneShadowPool[k].MeshScene;
				break;
			}
		}

		if ((captureScene == null) || (captureIbl == null))
			return;

		var ibl = IblBinding();
		ibl.PrefilterHandle = captureIbl.PrefilterHandle;
		ibl.BrdfHandle = mIbl.BrdfHandle;
		ibl.ShHandle = captureIbl.ShHandle;
		ibl.ShBuffer = captureIbl.ShBuffer;
		ibl.PrefilterView = captureIbl.PrefilterView;
		ibl.BrdfView = mIbl.BrdfView;
		ibl.MaxLod = mIbl.MaxLod;
		ibl.Generation = captureIbl.Generation;
		ibl.Valid = true;

		// The primary view's cascade binding is reused, along with the local atlas. The capture
		// shading samples both depth textures statically, so the binding MUST be valid or the
		// graph never barriers them readable and they stay in their attachment state. The
		// cascades are geometrically the main camera's, which is an approximation for a face.
		var shadow = mViewShadows.IsEmpty ? ShadowBinding() : mViewShadows[0];
		shadow.AtlasHandle = atlasHandle;
		shadow.AtlasValid = atlasActive;

		let layerBase = ReflectionProbeSystem.LayerBase(task.Slot);
		let sunIntensity = captureIbl.HasSunDisc ? captureIbl.Sky.SunIntensity : 0.0f;

		for (uint32 face = 0; face < 6; face++)
		{
			let camera = ProbeCapture.FaceCamera(task.Center, face, nearZ, farZ);
			let view = mCaptureViews[face];
			view.Bind(captureScene, camera, .(), .Invalid, ReflectionProbeSystem.cCubeFormat,
				resolution, resolution);
			view.SetMeshScene(captureMeshes); // a face draws what the scene's cameras draw from
			view.BuildDrawList(mSortScratch);

			let depth = mGraph.CreateTransient("probe.depth",
				.(mPass.DepthFormat, resolution, resolution));
			let normal = mGraph.CreateTransient("probe.normal",
				.(RenderFormats.GNormal, resolution, resolution));
			let velocity = mGraph.CreateTransient("probe.velocity",
				.(RenderFormats.GVelocity, resolution, resolution));
			let material = mGraph.CreateTransient("probe.material",
				.(RenderFormats.GMaterial, resolution, resolution));
			let albedo = mGraph.CreateTransient("probe.albedo",
				.(RenderFormats.GAlbedo, resolution, resolution));

			let subresource = RGSubresourceRange(0, 0, layerBase + face, 1);
			let faceViewProj = camera.ViewProjection;

			// Lit forward, with no cluster binding, so the shading falls back to looping every
			// light rather than building a grid per face; the depth clears, there being no
			// prepass; and only the first colour slot writes, into this cube face.
			mPass.DeclarePass(view, mRegistry, mGraph, mFrameIndex,
				ProbeCapture.cViewIndexBase + face, captured, depth, true,
				ReflectionProbeSystem.cCubeFormat, normal, velocity, material, albedo, faceViewProj,
				.(0, 0), .(0, 0), .(), shadow, ibl, .Clear, subresource);

			// The sky into the same face, after the forward, loading the captured depth. It takes
			// the capture's own view indices (the forward's, above): never a main view's, so the
			// capture never shares the sky's per-view slot with one, or with another face; the last
			// recorder would otherwise win the slot and the captured sky would read another view's
			// camera.
			mSky.DeclareSky(mGraph, captured, velocity, depth, captureIbl.EnvHandle,
				captureIbl.EnvView, ReflectionProbeSystem.cCubeFormat, mPass.DepthFormat,
				Inverse(faceViewProj), faceViewProj, .(0, 0), .(0, 0), task.Center,
				captureIbl.Sky.BackgroundIntensity, captureIbl.SunDir,
				captureIbl.Sky.SunAngularSize, .(1.0f, 0.98f, 0.92f), sunIntensity, 0, 0,
				resolution, resolution, mFrameIndex, ProbeCapture.cViewIndexBase + face, captureIbl.Uid, 1, subresource);
		}

		// Bridge the captured faces into the prefiltered array's first level, correcting the
		// mirror, so the shading samples a SEPARATE texture and never the cube just written;
		// then convolve that level into the rougher ones.
		mProbeSystem.DeclareBlit(mGraph, captured, prefiltered, task.Slot);
		mProbeSystem.DeclarePrefilter(mGraph, prefiltered, task.Slot);
		mProbeSystem.MarkCaptured(task.Slot);
	}

	/// Declares one view's whole chain: the prepass, the forward, the sky, the post stack, the
	/// overlays and the debug work.
	private void DeclareView(int index, RGHandle atlasHandle, bool atlasActive,
		RGHandle probePrefiltered, bool probeActive, int frameGlobalResourceEnd)
	{
		let view = mViews.At(index);
		let target = view.Target;
		if (!target.IsValid)
			return;

		let viewResourceBase = mGraph.Resources.Length;
		let viewIndex = (uint32)index;
		// The view's between frame state lives in its history slot, found by its key rather
		// than its place in the list, which a render texture drawn only on some frames shifts.
		// A slot new to this view starts clean, and so does a view drawn from another camera than
		// last frame (a cut).
		let historySlot = HistorySlotFor(view.Settings.HistoryKey, viewIndex, let historyFresh, view.Settings.CameraKey);
		if (historyFresh)
		{
			if (mTaa != null)
				mTaa.InvalidateHistory(historySlot);
			if (mSsr != null)
				mSsr.InvalidateHistory(historySlot);
			if (mSsgi != null)
				mSsgi.InvalidateHistory(historySlot);
			if (mExposurePass != null)
				mExposurePass.InvalidateHistory(historySlot);
		}

		// Each distinct target is imported ONCE, so the graph orders and barriers every view
		// writing it as one resource. The first view to a target clears it; a later one loads,
		// preserving the earlier views' regions.
		var colorHandle = RGHandle.Invalid;
		var found = false;
		for (let import in mImported)
		{
			if (import.Target == target)
			{
				colorHandle = import.Handle;
				found = true;
				break;
			}
		}

		if (!found)
		{
			// A backbuffer, whose texture is null, is left alone: the host brought it into the
			// render state and will present it, so the graph touches no barrier. An offscreen
			// target the graph barriers from its current state through the render state to
			// whatever final one the caller then samples or copies from.
			let settings = view.Settings;
			colorHandle = mGraph.ImportTarget("forward.color", settings.TargetTexture, target,
				settings.TargetFinalState, settings.TargetCurrentState);
			if (settings.TargetAlternateView.IsValid)
				mGraph.SetAlternateView(colorHandle, settings.TargetAlternateView);
			mImported.Add(.()
				{
					Target = target, Handle = colorHandle, Width = view.OutputWidth,
					Height = view.OutputHeight, Format = view.TargetFormat
				});
		}
		// A view drawn at a scene size of its own renders the whole chain into a scene sized
		// image of the target's format, every pass unchanged at that size, and a last pass
		// scales the finished image into the view's rectangle of the real target
		// (DeclareScaledPresent), which is where the target's clear then happens.
		let targetHandle = colorHandle;
		let clearTarget = !found;
		let scaled = view.IsScaled && (mTonemap != null);
		// A camera that blends encoded draws its post tone map pass through the target's UNORM
		// twin; an intermediate standing in for the target is made with one.
		let encodedBlending = view.Settings.EncodedBlending && TextureFormats.IsSrgb(view.TargetFormat);
		if (scaled)
			colorHandle = mGraph.CreateTransient("view.scene", IntermediateDesc(view, encodedBlending));
		let clearColor = scaled || clearTarget;

		// The cluster build is declared before the forward, so the graph orders the binning
		// write ahead of the shading's read. The view index isolates the per view buffers.
		var cluster = ClusterBinding();
		if (mClusters != null)
			cluster = mClusters.DeclareBuild(mGraph, view, mFrameIndex, viewIndex);

		var shadow = mViewShadows[index];
		// The atlas is frame global, one pass for every view, so every view depends on it.
		shadow.AtlasHandle = atlasHandle;
		shadow.AtlasValid = atlasActive;

		let sceneContext = (mViewSceneIndex[index] >= 0)
			? mSceneShadowPool[mViewSceneIndex[index]]
			: null;

		// This view's scene's probe range, the records being the scenes' ranges concatenated.
		var probeRange = ProbeRange();
		if ((mProbeSystem != null) && probeActive)
			probeRange = mProbeSystem.RangeFor(view.Scene);

		// This view's SCENE's environment products for the shading to sample and the graph to
		// order; the lookup table is the shared piece.
		var ibl = IblBinding();
		let viewIbl = (sceneContext != null) ? sceneContext.Ibl : null;
		if (viewIbl != null)
		{
			ibl.PrefilterHandle = viewIbl.PrefilterHandle;
			ibl.BrdfHandle = mIbl.BrdfHandle;
			ibl.ShHandle = viewIbl.ShHandle;
			ibl.ShBuffer = viewIbl.ShBuffer;
			ibl.PrefilterView = viewIbl.PrefilterView;
			ibl.BrdfView = mIbl.BrdfView;
			ibl.MaxLod = mIbl.MaxLod;
			ibl.Generation = viewIbl.Generation;
			ibl.Valid = true;
		}

		// Multisampling engages only on the HIGH DYNAMIC RANGE path, where it resolves into a
		// single sampled image the post stack consumes. Without the tone map the forward writes
		// the final target directly, where a multisampled depth would not match, so it stays
		// single sampled.
		let msaaSamples = ((mMsaaResolve != null) && (mTonemap != null)
			&& (view.Settings.Post.MsaaSamples > 1))
			? view.Settings.Post.MsaaSamples
			: (uint8)1;

		RGTextureDesc MsaaDesc(TextureFormat format, uint32 width, uint32 height)
		{
			var desc = RGTextureDesc(format, width, height);
			desc.SampleCount = msaaSamples;
			return desc;
		}

		// The per view depth, shared by the forward and the sky, which depth tests against it.
		let depth = mGraph.CreateTransient("forward.depth",
			MsaaDesc(mPass.DepthFormat, view.Width, view.Height));
		let normalTarget = mGraph.CreateTransient("forward.normal",
			MsaaDesc(RenderFormats.GNormal, view.Width, view.Height));
		let velocityTarget = mGraph.CreateTransient("forward.velocity",
			MsaaDesc(RenderFormats.GVelocity, view.Width, view.Height));
		let materialTarget = mGraph.CreateTransient("forward.material",
			MsaaDesc(RenderFormats.GMaterial, view.Width, view.Height));
		// The diffuse albedo, which screen space GI tints the bounce it gathers by.
		let albedoTarget = mGraph.CreateTransient("forward.albedo",
			MsaaDesc(RenderFormats.GAlbedo, view.Width, view.Height));

		// The depth a SINGLE SAMPLED overlay tests against after the post stack: the scene's own
		// when multisampling is off, but the resolved one when it is on, a single sampled
		// overlay having no way to test a multisampled attachment.
		var overlayDepth = depth;

		let post = view.Settings.Post;

		// The jitter offsets the projection so the temporal resolve accumulates subsamples. It
		// is applied BEFORE the matrix is read, so the prepass, the forward and the sky all use
		// the SAME jittered one: a mismatch would break the early rejection.
		let unjitteredViewProj = view.Camera.ViewProjection;
		// The sky's own view-projection. A perspective view's is the view's; an orthographic view's
		// rays are parallel, which would paint the whole background one colour, so the sky draws as
		// a 60 degree perspective with the same view would see it, and its motion comes from that
		// stand-in turning.
		let skyViewProj = SkyProjection.SkyViewProjection(view.Camera);
		// GPU picking: a view whose viewport has pending requests re-emits its draws as id
		// writers into per request rect sized targets. Declared BEFORE the jitter below moves
		// the camera: a pick must see the unjittered pixel grid, or a one texel crop slides by
		// up to half a pixel.
		if ((mPick != null) && (view.Settings.ViewportKey != null)
			&& (mPick.PendingCount(view.Settings.ViewportKey) > 0))
		{
			mPick.DeclarePasses(mGraph, view.Settings.ViewportKey, view.Camera.View,
				view.Camera.Projection, view.ViewportWidth, view.ViewportHeight, mPass.DepthFormat,
				mFrameIndex, mPickRecord, view);
		}
		var jitter = Float2(0.0f, 0.0f);
		if (post.TaaEnabled && (mTaa != null))
		{
			jitter = TaaJitter.HaltonJitter(mJitterIndex, view.Width, view.Height);
			view.ApplyProjectionJitter(jitter.X, jitter.Y);
			mAnyViewTaa = true;
		}

		// This view's previous matrix and jitter, for the motion vectors; nothing moves on
		// first sight. This frame's are recorded for the next.
		let currentViewProj = view.Camera.ViewProjection;
		let slot = (int)historySlot;
		let prevViewProj = (!historyFresh && (slot < mPrevViewProj.Count)) ? mPrevViewProj[slot] : currentViewProj;
		while (mCurViewProj.Count <= slot)
			mCurViewProj.Add(currentViewProj);
		mCurViewProj[slot] = currentViewProj;

		let prevSkyViewProj = (!historyFresh && (slot < mPrevSkyViewProj.Count)) ? mPrevSkyViewProj[slot] : skyViewProj;
		while (mCurSkyViewProj.Count <= slot)
			mCurSkyViewProj.Add(skyViewProj);
		mCurSkyViewProj[slot] = skyViewProj;

		let prevJitter = (!historyFresh && (slot < mPrevJitter.Count)) ? mPrevJitter[slot] : jitter;
		while (mCurJitter.Count <= slot)
			mCurJitter.Add(jitter);
		mCurJitter[slot] = jitter;

		// The depth prepass: opaque only, clearing and writing the camera depth so the forward
		// shades each opaque pixel once. Declared before the forward, which loads it.
		mGraph.AddRenderPass("depth.prepass", scope (builder) =>
			{
				builder.SetDepthTarget(depth, .Clear, .Store);
				builder.SetViewport(view.ViewportX, view.ViewportY, view.ViewportWidth,
					view.ViewportHeight);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						RecordDepthPrepass(encoder, view, mRegistry, viewIndex);
					});
			});

		// The visible sky, declared into a colour target after the forward.
		void DeclareSky(RGHandle colorTarget, RGHandle velocityTarget, TextureFormat colorFormat)
		{
			if ((mSky == null) || (viewIbl == null))
				return;

			// The ray is reconstructed from the UNJITTERED matrix. The background is at
			// infinity, so jittering its sampling buys no antialiasing worth having and makes
			// it oscillate below a pixel each frame, which the temporal resolve can only partly
			// cancel. Unjittered leaves a still camera's sky still; the pass still writes a
			// geometric motion vector, so a rotation reprojects.
			let invViewProj = Inverse(skyViewProj);
			// The crisp disc is for the untextured skies; a textured environment carries its own.
			let sunIntensity = viewIbl.HasSunDisc ? viewIbl.Sky.SunIntensity : 0.0f;
			// An orthographic view's stand-in is unjittered both frames: no jitter to remove.
			let standIn = view.Camera.IsOrthographic;

			mSky.DeclareSky(mGraph, colorTarget, velocityTarget, depth, viewIbl.EnvHandle,
				viewIbl.EnvView, colorFormat, mPass.DepthFormat, invViewProj, standIn ? prevSkyViewProj : prevViewProj,
				standIn ? Float2(0, 0) : jitter, standIn ? Float2(0, 0) : prevJitter, view.Camera.Position, viewIbl.Sky.BackgroundIntensity, viewIbl.SunDir,
				viewIbl.Sky.SunAngularSize, .(1.0f, 0.98f, 0.92f), sunIntensity, view.ViewportX,
				view.ViewportY, view.ViewportWidth, view.ViewportHeight, mFrameIndex, viewIndex,
				viewIbl.Uid, msaaSamples);
		}

		// A semantic debug view blits the scene RAW, the tone map having no business grading an
		// encoded term. Set on the tone mapped path; invalid means there is no blit to do.
		var debugSemanticSource = RGHandle.Invalid;

		if (mTonemap != null)
		{
			// The forward renders linear high range into a transient, and the tone map resolves
			// it into the final image.
			let hdr = mGraph.CreateTransient("forward.hdr",
				MsaaDesc(mTonemap.HdrFormat, view.Width, view.Height));

			mPass.DeclarePass(view, mRegistry, mGraph, mFrameIndex, viewIndex, hdr, depth, true,
				mTonemap.HdrFormat, normalTarget, velocityTarget, materialTarget, albedoTarget,
				prevViewProj,
				jitter, prevJitter, cluster, shadow, ibl, .Load, .(), probePrefiltered,
				probeActive, probeRange.Base, probeRange.Count);

			DeclareSky(hdr, velocityTarget, mTonemap.HdrFormat);

			// The resolve: the opaque work and the sky wrote the multisampled targets, so the
			// colour resolves through the hardware and the depth and auxiliaries through a
			// first sample pass, and the WHOLE post stack then runs single sampled exactly as
			// it does without multisampling. With one sample the handles alias the originals
			// and no resolve pass is emitted at all.
			var postHdr = hdr;
			var postDepth = depth;
			var postNormal = normalTarget;
			var postVelocity = velocityTarget;
			var postMaterial = materialTarget;
			var postAlbedo = albedoTarget;
			debugSemanticSource = hdr;

			if (msaaSamples > 1)
			{
				postHdr = mGraph.CreateTransient("forward.hdr.resolved",
					.(mTonemap.HdrFormat, view.Width, view.Height));
				let msaaHdr = hdr;
				let resolvedHdr = postHdr;

				// An EMPTY pass: the multisampled colour loads and resolves at the pass's end
				// through the fixed function resolve attachment. No draws, and never a blit.
				mGraph.AddRenderPass("msaa.colorResolve", scope (builder) =>
					{
						builder.SetColorTarget(0, msaaHdr, .Load, .Store);
						builder.SetResolveTarget(0, resolvedHdr);
						builder.NeverCull();
						builder.SetExecute(new (encoder) => {});
					});

				let resolved = mMsaaResolve.DeclareResolve(mGraph, depth, normalTarget,
					velocityTarget, materialTarget, albedoTarget, mPass.DepthFormat, view.Width,
					view.Height);
				postDepth = resolved.Depth;
				postNormal = resolved.Normal;
				postVelocity = resolved.Velocity;
				postMaterial = resolved.Material;
				postAlbedo = resolved.Albedo;
				overlayDepth = postDepth;
				debugSemanticSource = postHdr;
			}

			// The decals reconstruct the world position from the depth and blend into the lit
			// image. AFTER the resolve, so they sample the SINGLE SAMPLED depth rather than the
			// multisampled attachment, which some backends forbid sampling at all, and the
			// first sample's depth is the resolved depth anyway. Still BEFORE the reflections
			// and the temporal resolve, so decals feed the one and are steadied by the other.
			if ((mDecalPass != null) && (view.Scene != null))
			{
				mDecalPass.DeclareDecals(mGraph, postHdr, postDepth, view.Scene.Decals,
					currentViewProj, view.Width, view.Height, view.ViewportX, view.ViewportY,
					view.ViewportWidth, view.ViewportHeight, 1);
			}

			// The bounce, BEFORE the reflections, so a reflection sees it. Where a ray hits, the
			// bounce (tinted by the albedo) replaces the ambient the forward lit with, so the
			// composite is given that ambient: the same SH sky, dimmer and flat fill. It
			// produces a fresh image the rest of the chain consumes.
			var sceneHdr = postHdr;
			if ((mSsgi != null) && post.SsgiEnabled)
			{
				var parameters = SsgiParams();
				parameters.Intensity = post.SsgiIntensity;
				// The view's budget (a quality level's tier).
				parameters.RayCount = Math.Clamp((int32)post.SsgiRayCount, 1, 4);
				parameters.MaxSteps = Math.Max((int32)post.SsgiMaxSteps, 1);
				var sky = SsgiSky();
				// The forward's own test for shading with the scene's environment.
				if (ibl.Valid && (ibl.ShBuffer.IsValid) && (ibl.PrefilterView.IsValid)
					&& (ibl.BrdfView.IsValid))
				{
					sky.ShBuffer = ibl.ShBuffer;
					sky.ShHandle = ibl.ShHandle;
					sky.Generation = ibl.Generation;
				}
				if (view.Scene != null)
				{
					sky.Ambient = view.Scene.Ambient;
					sky.IblDiffuse = view.Scene.Sky.IblDiffuseIntensity;
				}
				sky.ViewToWorld = Inverse(view.Camera.View);
				sceneHdr = mSsgi.DeclareSsgi(mGraph, sceneHdr, postDepth, postNormal, postVelocity,
					postAlbedo, sky, view.Width, view.Height, view.ViewportX, view.ViewportY, view.ViewportWidth,
					view.ViewportHeight, Inverse(view.Camera.Projection), view.Camera.Projection,
					parameters, historySlot, mNoiseFrame);
			}

			// The reflections, after the decals and before the occlusion and the temporal
			// resolve, so the march is steadied by the latter. They read the roughness to gate
			// and fade, and lerp over the environment's specular where they hit.
			if ((mSsr != null) && post.SsrEnabled)
			{
				// The view's enable, intensity and step budget over the frame wide settings (a
				// lower frame wide step count, a debug panel's, stands).
				var parameters = mSsrParams;
				parameters.Intensity = post.SsrIntensity;
				parameters.MaxSteps = Math.Min(parameters.MaxSteps, Math.Max((int32)post.SsrMaxSteps, 1));
				sceneHdr = mSsr.DeclareSsr(mGraph, sceneHdr, postDepth, postNormal, postMaterial,
					postVelocity, view.Width, view.Height, view.ViewportX, view.ViewportY,
					view.ViewportWidth, view.ViewportHeight, Inverse(view.Camera.Projection),
					view.Camera.Projection, parameters, historySlot);
			}

			// The occlusion, computed from the opaque depth and normal BEFORE the temporal
			// resolve and multiplied in there, so the resolve steadies it. Applying it after
			// would wobble: it is computed from the jittered buffers and shifts each frame.
			let viewAoMode = (AoMode)post.AoMode;
			let aoActive = (viewAoMode != .Off) || (mAoDebug != 0);
			// The debug view needs something to generate.
			let aoMode = (viewAoMode != .Off) ? viewAoMode : AoMode.GTAO;

			var aoHandle = RGHandle.Invalid;
			if ((mAo != null) && aoActive)
			{
				aoHandle = mAo.DeclareAo(mGraph, postDepth, postNormal, view.Width, view.Height,
					view.ViewportX, view.ViewportY, view.ViewportWidth, view.ViewportHeight,
					Inverse(view.Camera.Projection), view.Camera.Projection, post.AoRadius,
					post.AoIntensity, mFrameIndex, aoMode,
					AoBudget(post.SsaoSamples, post.GtaoSlices, post.GtaoSteps), mAoDebug);
			}

			let showAo = aoHandle.IsValid && (mAoDebug != 0);
			var litHdr = sceneHdr;
			if (aoHandle.IsValid && (viewAoMode != .Off) && (mAoDebug == 0))
				litHdr = mAo.DeclareApply(mGraph, sceneHdr, aoHandle, view.Width, view.Height,
					post.AoStrength);

			// The temporal resolve on the opaque, sky and occlusion image. The blended work then
			// composites on the RESOLVED one, so it is never accumulated, and so never ghosts,
			// nor jittered, and so never wobbles.
			var sceneColor = litHdr;
			if (post.TaaEnabled && (mTaa != null))
			{
				sceneColor = mTaa.DeclareTaa(mGraph, litHdr, postVelocity, postDepth, historySlot,
					view.Width, view.Height, view.ViewportX, view.ViewportY, view.ViewportWidth,
					view.ViewportHeight, post.TaaBlend, post.TaaGamma, mTaaMotionScale, view.Camera.NearPlane,
					view.Camera.FarPlane, view.Camera.IsOrthographic);
			}

			// The blended work AFTER the resolve, into the resolved image, with the UNJITTERED
			// projection: colour only, depth read only against the opaque depth, back to front.
			mPass.DeclareTransparent(view, mRegistry, mGraph, mFrameIndex, viewIndex, sceneColor,
				postDepth, mTonemap.HdrFormat, unjitteredViewProj, prevViewProj, jitter,
				prevJitter, cluster, shadow, ibl, probeRange.Base, probeRange.Count);

			// The distortion AFTER the blended work, which it bends with everything behind it, and
			// before bloom and the tone map, which then see the bent picture. Nothing is declared
			// when the view has nothing that distorts.
			if (mDistortion != null)
			{
				let offsets = mPass.DeclareDistortion(view, mRegistry, mGraph, mFrameIndex, viewIndex,
					postDepth, unjitteredViewProj, prevViewProj);
				sceneColor = mDistortion.DeclareApply(mGraph, sceneColor, offsets, postDepth, view.Width,
					view.Height, view.ViewportX, view.ViewportY, view.ViewportWidth, view.ViewportHeight,
					mFrameIndex, viewIndex);
			}

			var bloomHandle = RGHandle.Invalid;
			if ((mBloom != null) && post.BloomEnabled && (post.BloomIntensity > 0.0f))
				bloomHandle = mBloom.DeclareBloom(mGraph, sceneColor, view.Width, view.Height,
					post.BloomThreshold, post.BloomKnee, post.BloomMaxLevels);

			let bloomStrength = bloomHandle.IsValid ? post.BloomIntensity : 0.0f;
			// A valid binding even when it is off.
			let bloomTexture = bloomHandle.IsValid ? bloomHandle : sceneColor;
			// The occlusion is already applied, so the tone map only needs the handle for its
			// debug view.
			let aoTexture = aoHandle.IsValid ? aoHandle : sceneColor;

			// Map the tone map's fullscreen coordinates onto this view's sub rectangle of the
			// full size image, so a split screen view resolves its own region.
			let fullWidth = (float)view.Width;
			let fullHeight = (float)view.Height;
			let uvScale = Float2((float)view.ViewportWidth / fullWidth,
				(float)view.ViewportHeight / fullHeight);
			let uvOffset = Float2((float)view.ViewportX / fullWidth,
				(float)view.ViewportY / fullHeight);

			// The fallback antialiasing runs AFTER the tone map, into the final image, and is
			// NEVER stacked with the temporal one, which already resolves the aliasing.
			let fxaa = (mFxaa != null) && post.FxaaEnabled && !post.TaaEnabled;
			let tonemapOut = fxaa
				? mGraph.CreateTransient("post.ldr", IntermediateDesc(view, encodedBlending))
				: colorHandle;

			// The eye adaptation measures and adapts the pre tone map image into this view's
			// single pixel, and the tone map then reads the adapted value along a graph edge.
			var autoExposure = TonemapAutoExposure();
			if (post.AutoExposure && (mExposurePass != null))
			{
				let adapted = mExposurePass.DeclareExposure(mGraph, sceneColor, historySlot,
					mFrameIndex, uvScale, uvOffset, mDeltaSeconds, post.AutoExposureSpeed,
					(view.Scene != null) ? view.Scene.SceneSerial : 0);
				autoExposure.Enabled = adapted.View.IsValid;
				autoExposure.Handle = adapted.Handle;
				autoExposure.View = adapted.View;
				autoExposure.Generation = adapted.Generation;
				autoExposure.Key = post.AutoExposureKey;
				autoExposure.MinExposure = post.AutoExposureMin;
				autoExposure.MaxExposure = post.AutoExposureMax;
			}

			var grading = TonemapGrading();
			grading.View = post.GradingLut;
			grading.Uid = post.GradingLutUid;
			grading.LutSize = post.GradingLutSize;
			grading.Intensity = post.GradingIntensity;

			mTonemap.DeclareTonemap(mGraph, sceneColor, bloomTexture, aoTexture, tonemapOut,
				fxaa || clearColor, view.Settings.Clear, view.TargetFormat, view.ViewportX,
				view.ViewportY, view.ViewportWidth, view.ViewportHeight, mFrameIndex, viewIndex,
				post.Exposure, bloomStrength, uvScale, uvOffset, 0.0f, showAo, post.AgxTonemap,
				!post.TaaEnabled, autoExposure, grading, false, .None, post.Fade);

			// The world space interface draws BETWEEN the tone map and the fallback
			// antialiasing: its authored colours survive, the antialiasing not grading, and its
			// silhouettes are smoothed. It renders single sampled, so it tests the RESOLVED
			// depth; the multisampled one would not match its target.
			let uiTarget = fxaa ? tonemapOut : colorHandle;
			mPass.DeclarePostTonemapUI(view, mRegistry, mGraph, mFrameIndex, viewIndex,
				uiTarget, postDepth, view.TargetFormat, unjitteredViewProj, prevViewProj,
				encodedBlending && mGraph.HasAlternateView(uiTarget));

			if (fxaa)
			{
				let texel = Float2(1.0f / fullWidth, 1.0f / fullHeight);
				mFxaa.DeclareFxaa(mGraph, tonemapOut, colorHandle, clearColor,
					view.Settings.Clear, view.TargetFormat, view.ViewportX, view.ViewportY,
					view.ViewportWidth, view.ViewportHeight, mFrameIndex, viewIndex, texel,
					uvScale, uvOffset, post.FxaaSubpixel);
			}
		}
		else
		{
			// No tone map: the forward writes the final target directly. This path is the fallback
			// for a tone map that failed to start, and it draws no distortion: the bend reads the
			// image it would write, which here is the target itself.
			mPass.DeclarePass(view, mRegistry, mGraph, mFrameIndex, viewIndex, colorHandle, depth,
				clearColor, view.TargetFormat, normalTarget, velocityTarget, materialTarget,
				albedoTarget, prevViewProj, jitter, prevJitter, cluster, shadow, ibl, .Load, .(),
				probePrefiltered, probeActive, probeRange.Base, probeRange.Count);

			DeclareSky(colorHandle, velocityTarget, view.TargetFormat);

			mPass.DeclareTransparent(view, mRegistry, mGraph, mFrameIndex, viewIndex, colorHandle,
				depth, view.TargetFormat, unjitteredViewProj, prevViewProj, jitter, prevJitter,
				cluster, shadow, ibl, probeRange.Base, probeRange.Count);

			mPass.DeclarePostTonemapUI(view, mRegistry, mGraph, mFrameIndex, viewIndex,
				colorHandle, depth, view.TargetFormat, unjitteredViewProj, prevViewProj,
				encodedBlending && mGraph.HasAlternateView(colorHandle));
		}

		DeclareDebugBlit(view, viewIndex, colorHandle, debugSemanticSource, viewResourceBase,
			frameGlobalResourceEnd);
		DeclareSceneOverlays(view, colorHandle, unjitteredViewProj, encodedBlending);
		DeclareViewDebugDraw(view, viewIndex, colorHandle, overlayDepth, unjitteredViewProj);
		if (scaled)
			DeclareScaledPresent(view, viewIndex, colorHandle, targetHandle, clearTarget);
	}

	/// A scaled view's finished image (its shown part, for a crop) scaled, filtered, and turned
	/// as its scene size says, into its rectangle of the real target: the tone map's fullscreen pass as a plain copy. The first
	/// view to the target clears it, black, which is the bars a letterbox leaves.
	/// An image of the target's format at the view's size, standing in for the target until a
	/// later pass copies it there; with the format's twin as an alternate view when the view's post
	/// tone map pass draws through it.
	private static RGTextureDesc IntermediateDesc(RenderView view, bool encodedBlending)
	{
		var desc = RGTextureDesc(view.TargetFormat, view.Width, view.Height);
		if (encodedBlending)
			desc.AlternateViewFormat = TextureFormats.SrgbTwin(view.TargetFormat);
		return desc;
	}

	private void DeclareScaledPresent(RenderView view, uint32 viewIndex, RGHandle sceneImage,
		RGHandle target, bool clearTarget)
	{
		mTonemap.DeclareTonemap(mGraph, sceneImage, sceneImage, sceneImage, target, clearTarget,
			ClearColor.Black, view.TargetFormat, view.OutputViewportX, view.OutputViewportY,
			view.OutputViewportWidth, view.OutputViewportHeight, mFrameIndex, viewIndex,
			1.0f, 0.0f, .(view.Settings.Scene.SourceWidth, view.Settings.Scene.SourceHeight),
			.(view.Settings.Scene.SourceX, view.Settings.Scene.SourceY), 0.0f, false, false, false, .(), .(), true,
			view.Settings.Scene.Rotation);
	}

	/// The editor's debug view: overwrites this view's sub rectangle with the chosen resource.
	/// Declared BEFORE the overlays, so the gizmos and the text stay above the visualisation.
	private void DeclareDebugBlit(RenderView view, uint32 viewIndex, RGHandle colorHandle,
		RGHandle debugSemanticSource, int viewResourceBase, int frameGlobalResourceEnd)
	{
		if (mDebugBlit == null)
			return;

		let debug = view.Settings.Debug;
		if (debug == null)
			return;

		if (debug.Resource.IsEmpty && (debug.Semantic != .Off) && debugSemanticSource.IsValid)
		{
			// The shading already encoded the term into the colour, so it is shown untouched.
			let raw = scope ViewDebugView();
			mDebugBlit.DeclareDebugBlit(mGraph, debugSemanticSource, colorHandle,
				view.TargetFormat, view.ViewportX, view.ViewportY, view.ViewportWidth,
				view.ViewportHeight, mFrameIndex, viewIndex, (float)view.Width,
				(float)view.Height, false, raw);
			return;
		}

		if (debug.Resource.IsEmpty)
			return;

		// This view's OWN range first, the names repeating per view, then the frame global
		// prefix.
		var foundIndex = FindDebugResource(debug.Resource, viewResourceBase,
			mGraph.Resources.Length);
		if (foundIndex < 0)
			foundIndex = FindDebugResource(debug.Resource, 0, frameGlobalResourceEnd);
		if (foundIndex < 0)
			return;

		let resource = mGraph.Resources[foundIndex];
		// A multisampled source cannot be loaded through a plain binding; its resolved twin is
		// in the list instead.
		if (resource.TextureDesc.SampleCount > 1)
			return;

		let handle = resource.Handle;
		mDebugBlit.DeclareDebugBlit(mGraph, handle, colorHandle, view.TargetFormat,
			view.ViewportX, view.ViewportY, view.ViewportWidth, view.ViewportHeight, mFrameIndex,
			viewIndex, (float)resource.TextureDesc.Width, (float)resource.TextureDesc.Height,
			TextureFormats.IsDepthFormat(resource.TextureDesc.Format), debug);
	}

	/// The index of a named, blittable transient within a range of the graph's resources, or a
	/// negative when there is none.
	private int FindDebugResource(StringView name, int first, int last)
	{
		let resources = mGraph.Resources;
		for (int r = first; (r < last) && (r < resources.Length); r++)
		{
			let resource = resources[r];
			if (resource == null)
				continue;
			if ((resource.ResourceType != .Texture) || (resource.Lifetime != .Transient))
				continue;
			if ((resource.TextureDesc.Width == 0) || (resource.TextureDesc.Height == 0))
				continue;
			if (resource.Name == name)
				return r;
		}
		return -1;
	}

	/// The scene tier overlays: ONE shared load op pass on this view's final image, after the
	/// post stack so nothing smears or grades it, and before the debug drawing so the gizmos
	/// and the diagnostics stay on top.
	private void DeclareSceneOverlays(RenderView view, RGHandle colorHandle,
		Float4x4 unjitteredViewProj, bool encodedBlending)
	{
		if ((mSceneOverlays == null) || mSceneOverlays.IsEmpty || !view.Settings.SceneOverlays)
			return;

		// A stencil attachment for the overlays' fills: a transient cleared to nought, in a
		// format the device was probed for, which the sources check against their own pipelines
		// before recording anything that needs it.
		if (!mOverlayStencilProbed)
		{
			mOverlayStencilFormat = StencilFormatProbe.PickStencilFormat(mDevice);
			mOverlayStencilProbed = true;
		}

		var overlayView = SceneOverlayView();
		overlayView.SceneKey = view.SceneKey;
		overlayView.ViewProjection = unjitteredViewProj;
		overlayView.CameraPosition = view.Camera.Position;
		overlayView.ViewportX = view.ViewportX;
		overlayView.ViewportY = view.ViewportY;
		overlayView.ViewportWidth = view.ViewportWidth;
		overlayView.ViewportHeight = view.ViewportHeight;
		overlayView.TargetWidth = view.Width;
		overlayView.TargetHeight = view.Height;
		// A camera that blends encoded has its overlays drawn through the target's UNORM twin, as
		// its post tone map pass is.
		let encodedOverlay = encodedBlending && mGraph.HasAlternateView(colorHandle);
		overlayView.TargetFormat = encodedOverlay ? TextureFormats.SrgbTwin(view.TargetFormat) : view.TargetFormat;
		overlayView.EncodedTarget = encodedOverlay;
		overlayView.DepthStencilFormat = mOverlayStencilFormat;
		overlayView.FrameIndex = mFrameIndex;

		var depthStencil = RGHandle.Invalid;
		if (mOverlayStencilFormat != .Undefined)
			depthStencil = mGraph.CreateTransient("scene.overlay.ds",
				.(mOverlayStencilFormat, view.Width, view.Height));

		let overlays = mSceneOverlays;

		// The step before the pass, on the frame's encoder: a source's offscreen layers (the GUI's
		// filters and blurs) are drawn there, since passes do not nest.
		let prepare = mGraph.AddCopyPass("scene.overlay.prepare", scope (builder) =>
			{
				builder.NeverCull();
				builder.SetCopyExecute(new (encoder) =>
					{
						for (let overlay in overlays)
							overlay.PrepareOverlay(encoder, overlayView);
					});
			});

		mGraph.AddRenderPass("scene.overlay", scope (builder) =>
			{
				// Nothing else orders the two: a prepare with no resources would sort to the
				// frame's start.
				builder.DependsOn(prepare);
				builder.SetColorTarget(0, colorHandle, .Load, .Store, .Black, .(), encodedOverlay);
				if (depthStencil.IsValid)
				{
					// The depth goes unused; the stencil clears to nought for the fills.
					builder.SetDepthTarget(depthStencil, .Clear, .DontCare, Depth.ClearValue, .(), .Clear,
						.DontCare, 0);
				}
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						for (let overlay in overlays)
							overlay.Render(encoder, overlayView);
					});
			});
	}

	/// The debug drawing for one view: the GLOBAL list, this view's SCENE list, and this view's
	/// OWN list, projected by the unjittered matrix into the final image. The scene list draws
	/// in every view of that scene; the view list only here.
	private void DeclareViewDebugDraw(RenderView view, uint32 viewIndex, RGHandle colorHandle,
		RGHandle overlayDepth, Float4x4 unjitteredViewProj)
	{
		if (mDebugPass == null)
			return;

		let sceneDebug = (DebugDraw)Internal.UnsafeCastToObject(view.DebugScene);
		let viewDebug = (DebugDraw)Internal.UnsafeCastToObject(view.DebugViewList);
		if ((mDebugGlobal == null) && (sceneDebug == null) && (viewDebug == null))
			return;

		mDebugPass.DeclareGeometry(mGraph, colorHandle, overlayDepth, unjitteredViewProj,
			mDebugGlobal, sceneDebug, viewDebug, view.TargetFormat, mPass.DepthFormat,
			view.ViewportX, view.ViewportY, view.ViewportWidth, view.ViewportHeight, mFrameIndex,
			viewIndex);

		mDebugPass.DeclareScreen(mGraph, colorHandle, unjitteredViewProj, mDebugGlobal, sceneDebug,
			viewDebug, view.TargetFormat, view.ViewportX, view.ViewportY, view.ViewportWidth,
			view.ViewportHeight, mFrameIndex, viewIndex);
	}

	/// The frame's graph texture inventory, deduplicated by name, for a debug view's picker.
	/// Valid from the end of a frame until the next begin rebuilds the graph.
	public void CollectDebugResources(List<DebugResourceInfo> outResources)
	{
		ClearAndDeleteItems!(outResources);

		for (let resource in mGraph.Resources)
		{
			// TRANSIENTS ONLY. A view's imported colour target is the blit's own write target,
			// and reading it would deadlock the layout tracking; a persistent registration
			// carries no description, so there are no dimensions to sample by. Both would list
			// as nothing at all otherwise.
			if (resource == null)
				continue;
			if ((resource.ResourceType != .Texture) || (resource.Lifetime != .Transient))
				continue;
			if ((resource.TextureDesc.Width == 0) || (resource.TextureDesc.Height == 0))
				continue;

			// The names repeat per view, every view declaring its own depth, and the picker
			// wants the SET of them; the blit resolves per view at declare time anyway.
			var seen = false;
			for (let row in outResources)
			{
				if (row.Name == resource.Name)
				{
					seen = true;
					break;
				}
			}
			if (seen)
				continue;

			outResources.Add(new DebugResourceInfo(resource.Name, resource.TextureDesc.Width,
				resource.TextureDesc.Height, (uint8)resource.TextureDesc.SampleCount,
				TextureFormats.IsDepthFormat(resource.TextureDesc.Format)));
		}
	}
}
