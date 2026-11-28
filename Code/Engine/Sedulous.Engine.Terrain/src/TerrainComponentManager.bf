using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Heightfield;
using Sedulous.Profiler;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.Scene;
using Sedulous.Terrain;
using Sedulous.Terrain.Resource;

namespace Sedulous.Engine.Terrain;

/// The pool of terrains, which is also a render data provider.
///
/// It owns the GPU side: the height, splat and palette caches, and the chunk model built per
/// heightfield.
class TerrainComponentManager : ResourceBindingComponentManager<TerrainComponent>,
	IRenderDataProvider, IStaticGeometrySource
{
	/// DESCENDING coverage thresholds over the chunk levels. The first is one, which is the
	/// level nought fallback.
	private static float[7] cDefaultThresholds = .(1.0f, 0.25f, 0.08f, 0.03f, 0.012f, 0.005f,
		0.002f);

	/// BORROWED: the scene outlives its systems.
	private Scene mScene = null;
	/// BORROWED, wired by the subsystem once the render systems exist.
	private IDevice mDevice = null;
	private uint16 mRendererId = 0;

	private TerrainHeightTextureCache mHeightTextures = new .() ~ delete _;
	/// The holed chunks' own index buffers, which only a terrain with a cut sample has.
	private TerrainHoledMeshCache mHoledMeshes = new .() ~ delete _;
	/// The R8 hole mask the HOLES shaders sample, which only a cut terrain has.
	private TerrainHoleTextureCache mHoleTextures = new .() ~ delete _;
	private TerrainSplatTextureCache mSplatTextures = new .() ~ delete _;
	private TerrainPaletteTextureCache mPaletteTextures = new .() ~ delete _;

	/// The chunk model per heightfield, shared by every terrain referencing it. Keyed by the
	/// heightfield's UID for the same reason the texture caches are.
	private Dictionary<uint64, TerrainChunkCache> mChunkCache
		= new .() ~ DeleteDictionaryAndValues!(_);

	private List<float> mScaleScratch = new .() ~ delete _;

	public override void OnSceneCreate(Scene scene)
	{
		mScene = scene;
	}

	public override IStaticGeometrySource AsStaticGeometrySource => this;

	/// A terrain is level ground: its surface, holes left open, is static geometry, sampled no
	/// finer than `detail` (Recast re-voxelises to its own cells anyway), so navigation walks it
	/// whether or not a heightfield collider covers it too: the same surface twice rasterises
	/// the same.
	public void CollectStaticGeometry(Scene scene, AABB bounds, float detail, List<Float3> outTriangles)
	{
		for (let entity in Owners)
		{
			let terrain = Get(entity).Terrain.Get;
			let field = (terrain != null) ? terrain.Heightfield.Get : null;
			if ((field == null) || (field.Size < 2) || !scene.IsEffectivelyActive(entity))
				continue;
			let terrainWorld = scene.GetWorldMatrix(entity);
			let footprint = field.WorldSize;
			let localBox = AABB(.(-footprint.X * 0.5f, field.MinY, -footprint.Y * 0.5f),
				.(footprint.X * 0.5f, field.MaxY, footprint.Y * 0.5f));
			if (!TransformAABB(localBox, terrainWorld).Intersects(bounds))
				continue;

			// The box in terrain local space bounds the grid range to triangulate.
			let boundsLocal = TransformAABB(bounds, Inverse(terrainWorld));
			let last = field.Size - 1;
			let g0 = field.WorldToGrid(boundsLocal.Min.X, boundsLocal.Min.Z);
			let g1 = field.WorldToGrid(boundsLocal.Max.X, boundsLocal.Max.Z);
			let x0 = Math.Clamp((int32)Math.Floor(g0.X), 0, last);
			let z0 = Math.Clamp((int32)Math.Floor(g0.Y), 0, last);
			let x1 = Math.Clamp((int32)Math.Ceiling(g1.X), 0, last);
			let z1 = Math.Clamp((int32)Math.Ceiling(g1.Y), 0, last);
			if ((x1 <= x0) || (z1 <= z0))
				continue;

			// The sample coordinates along each axis: stride steps, the last row and column
			// always included so the surface reaches the edge of the range.
			let spacing = footprint.X / (float)last;
			let stride = Math.Max(1, (int32)(detail / Math.Max(spacing, 0.0001f)));
			let xs = scope List<int32>();
			let zs = scope List<int32>();
			for (int32 gx = x0; gx < x1; gx += stride)
				xs.Add(gx);
			xs.Add(x1);
			for (int32 gz = z0; gz < z1; gz += stride)
				zs.Add(gz);
			zs.Add(z1);

			for (int row = 0; row + 1 < zs.Count; row++)
			{
				for (int col = 0; col + 1 < xs.Count; col++)
				{
					// A hole anywhere in this block, the stride square with its interior, is no
					// surface: its two triangles are left out, so the navmesh opens there.
					if (field.BlockHasHole(xs[col], zs[row], xs[col + 1], zs[row + 1]))
						continue;
					let v00 = SurfacePoint(field, terrainWorld, xs[col], zs[row]);
					let v10 = SurfacePoint(field, terrainWorld, xs[col + 1], zs[row]);
					let v01 = SurfacePoint(field, terrainWorld, xs[col], zs[row + 1]);
					let v11 = SurfacePoint(field, terrainWorld, xs[col + 1], zs[row + 1]);
					// Counter clockwise seen from above: the faces point up.
					outTriangles.AddRange(scope Float3[](v00, v01, v11, v00, v11, v10));
				}
			}
		}
	}

	/// A grid sample's world position.
	private static Float3 SurfacePoint(Heightfield field, Float4x4 terrainWorld, int32 gx, int32 gz)
	{
		let xz = field.GridToWorld((float)gx, (float)gz);
		return TransformPoint(Float3(xz.X, field.GetHeightAtGrid(gx, gz), xz.Y), terrainWorld);
	}

	/// Terrain draws in an editor as well as in a player, so this is NOT simulation gated.
	public override bool IsSimulationOnly => false;

	/// Wired by the subsystem after it creates and registers the renderer: the device the
	/// uploads go through, the dispatch id stamped on each item, and the frame aged queue so
	/// a rebuild never destroys a texture a frame in flight still samples.
	public void SetRenderContext(IDevice device, uint16 rendererId, GpuRetireQueue retire = null)
	{
		mDevice = device;
		mRendererId = rendererId;
		mHeightTextures.SetRetireQueue(retire);
		mHoledMeshes.SetRetireQueue(retire);
		mHoleTextures.SetRetireQueue(retire);
		mSplatTextures.SetRetireQueue(retire);
		mPaletteTextures.SetRetireQueue(retire);
	}

	/// Tears down the GPU state THROUGH the wired device.
	///
	/// The destructor cannot do this: a scene's teardown can outlive the render device, and
	/// destroying a texture through a dead device is how the device itself leaks. The
	/// subsystem calls this at both points where the device is still alive. Safe to repeat,
	/// since a later extract finds no device and does nothing.
	public void ClearGpu()
	{
		if (mDevice == null)
			return;

		mHeightTextures.Clear(mDevice);
		mHoledMeshes.Clear(mDevice);
		mHoleTextures.Clear(mDevice);
		mSplatTextures.Clear(mDevice);
		mPaletteTextures.Clear(mDevice);
		mDevice = null;
	}

	public int HeightTextureCount => mHeightTextures.Size;

	/// The holed chunk meshes cached for a heightfield, which is the holes test's observable.
	public int HoledMeshCount(uint64 heightfieldUid) => mHoledMeshes.MeshCount(heightfieldUid);
	/// The hole masks cached, one per cut heightfield.
	public int HoleTextureCount => mHoleTextures.Size;
	public int SplatTextureCount => mSplatTextures.Size;
	public int PaletteTextureCount => mPaletteTextures.Size;

	/// One item per visible terrain: the WHOLE terrain is a single draw list entry, and the
	/// renderer culls and picks levels for its chunks per view.
	public void ExtractRenderData(ExtractedScene snapshot)
	{
		// No device means a headless consumer, which has nothing to draw.
		if (mDevice == null)
			return;

		using (ProfileScope("Terrain.Extract"))
		{
			ForEach(scope [&] (component, owner) =>
				{
					ExtractTerrain(component, owner, snapshot);
				});
		}
	}

	private void ExtractTerrain(TerrainComponent* component, EntityHandle owner,
		ExtractedScene snapshot)
	{
		if (!component.Visible
			|| ((mScene != null) && !mScene.IsEffectivelyActive(owner)))
			return;

		let resource = component.Terrain.Get;
		if (resource == null)
			return;

		let heightfield = resource.Heightfield.Get;
		if ((heightfield == null) || heightfield.IsEmpty)
			return;

		let cache = GetOrBuildChunks(heightfield);
		if (cache.Chunks.IsEmpty)
			return;

		let heightView = mHeightTextures.GetOrCreate(mDevice, heightfield, heightfield.Version);
		if (!heightView.IsValid)
			return;

		// COPY the grid and the tree into the frame's arena. The snapshot is read at record
		// time, after arbitrary mid frame mutation, so a borrowed pointer into the cache
		// would be reading storage a rebuild had already freed.
		let chunkCopy = snapshot.AddArray<TerrainChunk>(cache.Chunks);
		let nodeCopy = snapshot.AddArray<TerrainQuadtreeNode>(cache.Quadtree.Nodes);
		// The arena is exhausted: skip rather than snapshot something dangling.
		if (chunkCopy.IsEmpty || nodeCopy.IsEmpty)
			return;

		let data = snapshot.Add<TerrainRenderData>();
		if (data == null)
			return;

		data.Category = RenderCategories.Opaque;
		data.RendererId = mRendererId;
		data.Chunks = chunkCopy.Ptr;
		data.Nodes = nodeCopy.Ptr;
		data.ChunkCount = (uint32)chunkCopy.Length;
		data.NodeCount = (uint32)nodeCopy.Length;
		data.HeightView = heightView;

		// The holed chunks' own buffers, none for the common terrain, copied into the arena
		// too: the records are by value and the buffers outlive the frame through the queue.
		let holed = mHoledMeshes.GetOrBuild(mDevice, heightfield, cache.Chunks,
			heightfield.Version);
		if (!holed.IsEmpty)
		{
			let holedCopy = snapshot.AddArray<HoledChunkMesh>(holed);
			data.HoledMeshes = holedCopy.Ptr;
			data.HoledMeshCount = (uint32)holedCopy.Length;
		}

		// The mask the rim is cut against, asked for only where there is something to cut.
		if (heightfield.HasHoles)
			data.HoleView = mHoleTextures.GetOrCreate(mDevice, heightfield, heightfield.Version);

		data.ChunkToWorld = (mScene != null) ? mScene.GetWorldMatrix(owner) : Float4x4.Identity();
		data.EntityId = EntityTag.Pack(owner.Index, owner.Generation); // the GPU pick's tag
		data.GridSize = heightfield.Size;
		data.WorldSizeXZ = heightfield.WorldSize;
		data.MinY = heightfield.MinY;
		data.MaxY = heightfield.MaxY;

		let thresholdCount = Math.Min(cDefaultThresholds.Count, TerrainRenderData.cMaxLodThresholds);
		for (int i < thresholdCount)
			data.Thresholds[i] = cDefaultThresholds[i];
		data.ThresholdCount = (uint32)thresholdCount;
		data.LodBias = component.LodBias;

		ExtractMaterial(resource, data);

		// The WHOLE terrain's bounds, so the framework does not cull it while any chunk of it
		// is still visible.
		data.WorldCenter = TransformPoint(cache.LocalBounds.Center(), data.ChunkToWorld);
		data.WorldRadius = Length(cache.LocalBounds.Extents());
		data.WorldBounds = TransformAABB(cache.LocalBounds, data.ChunkToWorld);
	}

	private void ExtractMaterial(TerrainResource resource, TerrainRenderData data)
	{
		// The painted weights are the source of truth, and the texture pair derives from them.
		// A paint bumps the version, which re-uploads and rebuilds the renderer's cached
		// binding on the new view identities.
		if (let weights = resource.Weights.Get)
		{
			let views = mSplatTextures.GetOrCreate(mDevice, weights, weights.Version);
			data.WeightView = views.WeightView;
			data.IndexView = views.IndexView;
		}

		if (let albedo = resource.Base.Albedo.Get)
			data.BaseAlbedoView = albedo.View;
		if (let normal = resource.Base.Normal.Get)
			data.BaseNormalView = normal.View;
		if (let orm = resource.Base.Orm.Get)
			data.BaseOrmView = orm.View;
		if (let height = resource.Base.Height.Get)
			data.BaseHeightView = height.View;

		data.BaseTileScale = resource.Base.TileScale;
		data.HeightBlendContrast = resource.HeightBlendContrast;

		let palette = resource.PaletteData;
		if ((palette == null) || !palette.IsValid)
		{
			// No cooked palette, so the base layer alone covers it.
			data.PaletteCount = 0;
			return;
		}

		mScaleScratch.Clear();
		for (let layer in resource.Palette)
			mScaleScratch.Add(layer.TileScale);

		let gpu = mPaletteTextures.GetOrCreate(mDevice, palette, mScaleScratch);
		data.PaletteArrayView = gpu.ArrayView;
		data.NormalArrayView = gpu.NormalArrayView;
		data.OrmArrayView = gpu.OrmArrayView;
		data.HeightArrayView = gpu.HeightArrayView;
		data.MaskArrayView = gpu.MaskArrayView;
		data.TileScaleBuffer = gpu.TileScaleBuffer;
		data.TileScaleGeneration = gpu.Generation;
		data.PaletteCount = palette.SliceCount;
	}

	/// The chunk model for a heightfield, built on first sight.
	///
	/// Keyed by the heightfield's UID rather than its address, for the same reason the texture
	/// caches are. A hot reload swaps the object, which is a new identity, and a sculpt bumps
	/// the version; either rebuilds, because the chunk bounds move with the heights and both
	/// culling and level selection read them.
	private TerrainChunkCache GetOrBuildChunks(Heightfield heightfield)
	{
		if (mChunkCache.TryGetValue(heightfield.Uid, let found))
		{
			if (found.Version == heightfield.Version)
				return found;

			delete found;
			mChunkCache.Remove(heightfield.Uid);
		}

		let cache = new TerrainChunkCache();
		cache.Version = heightfield.Version;

		TerrainChunks.BuildChunks(heightfield, cache.Chunks);
		cache.Quadtree.Build(cache.Chunks, TerrainChunks.ChunksPerSide(heightfield.Size));

		for (let chunk in cache.Chunks)
			cache.LocalBounds = Sedulous.Core.Merge(cache.LocalBounds, chunk.Bounds);

		mChunkCache[heightfield.Uid] = cache;
		return cache;
	}
}
