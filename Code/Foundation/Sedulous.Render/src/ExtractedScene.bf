using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Render;

/// The per scene, once per frame, IMMUTABLE snapshot pushed to the renderer.
///
/// Every view of a scene shares it read only, so a scene seen through four cameras is
/// extracted once rather than four times. It carries the renderables, the lights and the
/// environment, all in world space.
class ExtractedScene
{
	private FrameArena mArena = new .() ~ delete _;
	private List<RenderData> mItems = new .() ~ delete _;
	// The items' index (EnsureIndexed), built on first use after the items last changed.
	private List<Float4> mItemBounds = new .() ~ delete _;
	private List<ItemSortInput> mItemSortInputs = new .() ~ delete _;
	private List<uint32> mSkinnedMeshItems = new .() ~ delete _;
	private List<uint32> mMultiMeshItems = new .() ~ delete _;
	private bool mIndexed = false;
	private List<GpuLight> mLights = new .() ~ delete _;
	private List<LocalShadowCaster> mLocalCasters = new .() ~ delete _;
	private List<DecalInstance> mDecals = new .() ~ delete _;
	private List<ReflectionProbe> mProbes = new .() ~ delete _;

	private Float3 mAmbient = .(0.03f, 0.03f, 0.03f);
	/// The world position of the FIRST view that renders this snapshot, set by the render
	/// subsystem before the scene's providers extract: a producer that thins by distance, the
	/// vegetation fade prefix, reads it. One snapshot serves every view of the scene, so a
	/// second view sees the first view's thinning; a per view prefix is a follow on.
	private Float3 mViewOrigin = .(0, 0, 0);
	/// False for a headless extraction, where nothing is thinned.
	private bool mHasViewOrigin = false;
	private float mTimeSeconds = 0.0f;
	private float mPrevTimeSeconds = 0.0f;
	private bool mHasTime = false;
	private SkySnapshot mSky = .();
	private DirectionalShadow mShadow = .();
	private SceneShadowSettings mShadowSettings = .();

	/// Allocates a render data type from the arena and registers it in the snapshot.
	///
	/// The arena owns it, so it is never deleted individually: it lives until the reset.
	public T Add<T>() where T : RenderData, new
	{
		let item = new:mArena T();
		if (item != null)
		{
			mItems.Add(item);
			mIndexed = false;
		}
		return item;
	}

	/// Copies an array INTO the arena and hands back the frame owned view of it.
	///
	/// For render data that has to be SELF CONTAINED. The snapshot is read at record time,
	/// after arbitrary scene mutations have had their chance, so a pointer into a producer's
	/// own storage is a use after free waiting for the next rebuild. An empty or failed copy
	/// answers an empty span, which a producer treats as an item to skip.
	public Span<T> AddArray<T>(Span<T> source) where T : struct
	{
		if (source.IsEmpty)
			return .();

		// STRIDE, not size: sizeof leaves a struct's tail padding out, and a copy measured by
		// it drops the last element's final bytes, which then read as whatever the arena held.
		let bytes = source.Length * strideof(T);
		let memory = mArena.Allocate(bytes, alignof(T));
		if (memory == null)
			return .();

		Internal.MemCpy(memory, source.Ptr, bytes);
		return .((T*)memory, source.Length);
	}

	/// Adopts render data allocated ELSEWHERE, which must outlive this snapshot's use.
	///
	/// What parallel extraction merges with: each worker fills its own arena, and the merge
	/// adopts the pointers here on one thread.
	public void AddExternal(RenderData data)
	{
		if (data != null)
		{
			mItems.Add(data);
			mIndexed = false;
		}
	}

	public void AddLight(GpuLight light) => mLights.Add(light);

	/// With more lights than a view shades (RenderLimits.MaxLightsPerView), orders them by what each
	/// brings to the view, so the cut drops the least: directional lights first, then the rest by
	/// intensity over distance from the view origin, measured against the light's reach. Stable,
	/// and called once the lights are extracted; the order is otherwise extraction order. Each
	/// light carries its own ShadowIndex, so nothing else refers to its place in the list.
	public void RankLights()
	{
		if (mLights.Count <= (int)RenderLimits.MaxLightsPerView)
			return; // every light is shaded: keep extraction order

		let ranked = scope List<(float Contribution, int Index)>(mLights.Count);
		for (int i < mLights.Count)
			ranked.Add((Contribution(mLights[i]), i));
		// The extraction index breaks ties, which is what keeps the order stable.
		ranked.Sort(scope (a, b) =>
			{
				if (a.Contribution != b.Contribution)
					return (a.Contribution > b.Contribution) ? -1 : 1;
				return a.Index <=> b.Index;
			});
		let original = scope List<GpuLight>(mLights.Count);
		original.AddRange(mLights);
		for (int i < ranked.Count)
			mLights[i] = original[ranked[i].Index];
	}

	/// What a light brings to the view: its strongest channel times its intensity, over the
	/// distance to the view against its reach (a light whose reach covers the view counts in
	/// full, one far off falls with the square of its distance).
	private float Contribution(GpuLight light)
	{
		if (light.Type == 0.0f)
			return float.MaxValue; // directional: lights everything
		let strength = Math.Max(light.Intensity, 0.0f)
			* Math.Max(Math.Max(light.Color.X, light.Color.Y), light.Color.Z);
		let reach = Math.Max(light.Range, 1.0e-3f);
		if (!mHasViewOrigin)
			return strength * reach * reach;
		let offset = light.PositionWS - mViewOrigin;
		return strength * reach * reach / (reach * reach + Dot(offset, offset));
	}

	/// Registers a spot or point light as a shadow caster. The shadow system builds its
	/// atlas tile and matrix at frame time and patches the light's own shadow index once the
	/// slot is known.
	public void AddLocalShadowCaster(LocalShadowCaster caster) => mLocalCasters.Add(caster);

	public void AddDecal(DecalInstance decal) => mDecals.Add(decal);
	public void AddReflectionProbe(ReflectionProbe probe) => mProbes.Add(probe);

	/// The flat indirect term, premultiplied by its intensity, applied as a multiple of the
	/// albedo in the forward shading.
	public void SetAmbient(Float3 ambient) => mAmbient = ambient;

	public void SetViewOrigin(Float3 origin)
	{
		mViewOrigin = origin;
		mHasViewOrigin = true;
	}
	public Float3 ViewOrigin => mViewOrigin;
	public bool HasViewOrigin => mHasViewOrigin;

	/// The scene this snapshot was extracted from (Scene.Serial; nought, none stamped: a probe).
	/// Snapshots are pooled and reused across scenes, so this rather than the snapshot's address
	/// tells a view's history passes that the scene changed under them.
	public uint64 SceneSerial { get; private set; }
	public void SetSceneSerial(uint64 serial) => SceneSerial = serial;

	/// The SCENE's clock, this frame's seconds and last frame's, stamped by the environment
	/// extraction from a clock that accumulates the scene's OWN delta, so the context, group
	/// and scene time scales, and a pause, all reach it: a paused world's grass stands still,
	/// and the editor's Simulate ticks the editing scene, so it sways there.
	///
	/// This is the WIND sway's phase. A snapshot no scene stamped, a probe, has none, and the
	/// frame's own clock stands in.
	public void SetTime(float seconds, float prevSeconds)
	{
		mTimeSeconds = seconds;
		mPrevTimeSeconds = prevSeconds;
		mHasTime = true;
	}
	public float TimeSeconds => mTimeSeconds;
	public float PrevTimeSeconds => mPrevTimeSeconds;
	public bool HasTime => mHasTime;
	public Float3 Ambient => mAmbient;

	public void SetSky(SkySnapshot sky) => mSky = sky;
	public SkySnapshot Sky => mSky;

	public void SetDirectionalShadow(DirectionalShadow shadow) => mShadow = shadow;
	public DirectionalShadow DirectionalShadowData => mShadow;

	/// The scene's cascade reach (its environment settings), so two scenes in one frame keep
	/// their own.
	public void SetShadowSettings(SceneShadowSettings settings) => mShadowSettings = settings;
	public SceneShadowSettings ShadowSettings => mShadowSettings;

	/// Draws no shadows this frame (a quality level whose shadows are off): no sun cascades, no
	/// spot or point tiles, and no light reads a shadow. After the lights are extracted.
	public void DisableShadows()
	{
		mShadow.Valid = false;
		mLocalCasters.Clear();
		for (var light in ref mLights)
			light.ShadowIndex = -1.0f;
	}

	public Span<RenderData> Items => .(mItems.Ptr, mItems.Count);

	/// What a view sorts an item by, read from a flat array in place of the item.
	public struct ItemSortInput
	{
		public uint16 Category = 0;
		public uint32 BatchKey = 0;

		public this()
		{
		}

		public this(uint16 category, uint32 batchKey)
		{
			Category = category;
			BatchKey = batchKey;
		}
	}

	/// The items' arrays, in the order of Items, built once on first use after the items last
	/// changed: the views cull over the bounds and sort over the sort inputs without following a
	/// pointer per item, and the mesh uploads visit their own kinds of item only. Built on the
	/// first ask, after every producer has filled its items, so whoever made the snapshot (the
	/// render subsystem, a thumbnail, a probe capture, a test) need not call anything; asked on
	/// the main thread only.
	public void EnsureIndexed()
	{
		if (mIndexed)
			return;
		let count = mItems.Count;
		mItemBounds.Count = count;
		mItemSortInputs.Count = count;
		mSkinnedMeshItems.Clear();
		mMultiMeshItems.Clear();
		for (int i < count)
		{
			let data = mItems[i];
			if (data == null)
			{
				mItemBounds[i] = .(0.0f, 0.0f, 0.0f, -1.0f); // no item: never visible
				mItemSortInputs[i] = .();
				continue;
			}
			mItemBounds[i] = .(data.WorldCenter.X, data.WorldCenter.Y, data.WorldCenter.Z, data.WorldRadius);
			mItemSortInputs[i] = .(data.Category, data.SortBatchKey);
			if (data.Kind == .Mesh)
			{
				let mesh = (MeshRenderData)data;
				if (mesh.MultiMesh)
					mMultiMeshItems.Add((uint32)i);
				else if ((mesh.BoneMatrices != null) && (mesh.BoneCount > 0))
					mSkinnedMeshItems.Add((uint32)i);
			}
		}
		mIndexed = true;
	}

	/// xyz the world centre, w the world radius, per item.
	public Span<Float4> ItemBounds
	{
		get
		{
			EnsureIndexed();
			return .(mItemBounds.Ptr, mItemBounds.Count);
		}
	}

	public Span<ItemSortInput> ItemSortInputs
	{
		get
		{
			EnsureIndexed();
			return .(mItemSortInputs.Ptr, mItemSortInputs.Count);
		}
	}

	/// Indices of the mesh items with a skinning palette (not instanced sets).
	public Span<uint32> SkinnedMeshItems
	{
		get
		{
			EnsureIndexed();
			return .(mSkinnedMeshItems.Ptr, mSkinnedMeshItems.Count);
		}
	}

	/// Indices of the instanced sets (MultiMeshRenderData).
	public Span<uint32> MultiMeshItems
	{
		get
		{
			EnsureIndexed();
			return .(mMultiMeshItems.Ptr, mMultiMeshItems.Count);
		}
	}
	public Span<GpuLight> Lights => .(mLights.Ptr, mLights.Count);
	public Span<LocalShadowCaster> LocalShadowCasters => .(mLocalCasters.Ptr, mLocalCasters.Count);
	public Span<DecalInstance> Decals => .(mDecals.Ptr, mDecals.Count);
	public Span<ReflectionProbe> ReflectionProbes => .(mProbes.Ptr, mProbes.Count);

	public int Size => mItems.Count;
	public bool IsEmpty => mItems.IsEmpty;

	/// Drops the lists and REWINDS the arena, which keeps its chunks for the next frame.
	public void Reset()
	{
		SceneSerial = 0;
		mItems.Clear();
		mIndexed = false;
		mLights.Clear();
		mLocalCasters.Clear();
		mDecals.Clear();
		mProbes.Clear();
		mArena.Reset();

		mAmbient = .(0.03f, 0.03f, 0.03f);
		mViewOrigin = .(0, 0, 0);
		mHasViewOrigin = false;
		mTimeSeconds = 0.0f;
		mPrevTimeSeconds = 0.0f;
		mHasTime = false;
		mSky = .();
		mShadow = .();
		mShadowSettings = .();
	}
}
