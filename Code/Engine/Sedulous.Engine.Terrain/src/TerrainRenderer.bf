using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.Shaders;
using Sedulous.Terrain;

namespace Sedulous.Engine.Terrain;

/// The chunked geo mipmap terrain drawer.
///
/// ONE 65 by 65 grid vertex buffer and one index buffer PER LEVEL are uploaded once; every
/// chunk draws that shared grid, placed and height displaced in the vertex shader from a per
/// chunk uniform and the height texture. Resolving is where the per view work lives, since
/// resolving alone holds the camera: it replays the foundation's chunk extract, which is the
/// same tested quadtree cull and coverage level selection the CPU path uses, and emits one
/// indexed draw per visible chunk at its level.
///
/// The bind sets are the view, the chunk, the height texture, and the splat material.
class TerrainRenderer : Renderer
{
	/// A terrain allocates a view slot per PASS, so this bounds how many terrains a scene
	/// draws before the ring runs dry.
	/// The view ring's start: terrains a frame draws before it grows.
	private const uint32 cMaxTerrains = 8;
	/// Matches ShadowCascades.Count.
	private const uint32 cCascadeCount = 4;
	/// GpuTerrainView (672 bytes; the pick pass's GpuTerrainPickView, 144, shares the slot),
	/// padded up to the dynamic uniform alignment.
	private const uint64 cViewSlotSize = 768;
	/// GpuTerrainChunk, six pairs and two scalars (56 bytes), padded the same way.
	private const uint64 cChunkSlotSize = 256;

	/// A chunk with holes draws its OWN buffers, which the render data carries per chunk; a
	/// chunk cut everywhere draws nothing; every other chunk draws the shared grid the caller
	/// already put in `mesh`.
	///
	/// False means there is nothing to draw for this chunk at this level.
	private static bool SelectChunkMesh(TerrainRenderData data, uint32 chunkIndex, uint32 lod,
		ref LodMesh mesh)
	{
		let chunk = data.Chunks[chunkIndex];
		if (chunk.AllCut)
			return false;
		if (!chunk.HasHoles)
			return true;

		for (uint32 i = 0; i < data.HoledMeshCount; i++)
		{
			let holed = data.HoledMeshes[i];
			if (holed.ChunkIndex != chunkIndex)
				continue;

			mesh.IndexBuffer = holed.IndexBuffers[lod];
			mesh.IndexCount = holed.IndexCounts[lod];
			mesh.SurfaceIndexCount = holed.SurfaceIndexCounts[lod];
			return (mesh.IndexBuffer.IsValid) && (mesh.IndexCount != 0);
		}
		// A holed chunk without its buffers, which a failed upload leaves, draws nothing.
		return false;
	}

	private struct LodMesh
	{
		public BufferHandle IndexBuffer = .Invalid;
		/// The surface plus the skirt walls.
		public uint32 IndexCount = 0;
		/// The surface prefix alone, which is the skirtless draw range.
		public uint32 SurfaceIndexCount = 0;

		public this() {}
	}

	private struct DepthPso
	{
		public RenderPipelineHandle Pso = .Invalid;
		public TextureFormat Format = .Undefined;
		public uint32 Samples = 1;
		public uint64 ShaderVersion = 0;

		public this() {}
	}

	private struct ColorPso
	{
		public RenderPipelineHandle Pso = .Invalid;
		public TextureFormat Format = .Undefined;
		public uint32 Samples = 1;
		public uint64 ShaderVersion = 0;

		public this() {}
	}

	private struct PickPso
	{
		public RenderPipelineHandle Pso = .Invalid;
		public TextureFormat ColorFormat = .Undefined;
		public TextureFormat DepthFormat = .Undefined;
		public uint64 ShaderVersion = 0;

		public this() {}
	}

	/// Keyed by the view's handle, which never names another view once its own is destroyed.
	private struct HeightBindGroup
	{
		public BindGroupHandle BindGroup;
	}

	/// The holed twin, keyed by the MASK view and validated by the height view it was built with.
	private struct HeightHoleBindGroup
	{
		public BindGroupHandle BindGroup;
		public TextureViewHandle Height;
	}

	/// The same contract over the whole splat set: index, weight, base albedo, palette, then
	/// the base and array normal, ORM, height, and the coverage mask.
	private struct MaterialBindGroup
	{
		public BindGroupHandle BindGroup;
		public TextureViewHandle[11] Views;
		public uint64 TileGeneration;
	}

	private static uint16[1] sCategories = .(RenderCategories.Opaque);

	private IDevice mDevice;
	private ShaderSystem mShaders;

	private DynamicUniformRing mViewRing ~ delete _;
	private DynamicUniformRing mChunkRing ~ delete _;

	private BindGroupLayoutHandle mViewLayout = .Invalid;
	private BindGroupLayoutHandle mChunkLayout = .Invalid;
	private BindGroupLayoutHandle mHeightLayout = .Invalid;
	/// Set two for a holed chunk: the height texture plus the mask and its sampler.
	private BindGroupLayoutHandle mHeightHoleLayout = .Invalid;
	private BindGroupLayoutHandle mMaterialLayout = .Invalid;
	/// The colour pass binds all four sets.
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	/// The depth pass leaves the material out, so the backend's rule that every declared set
	/// is bound holds without a spurious bind.
	private PipelineLayoutHandle mDepthPipelineLayout = .Invalid;
	/// The HOLES twins of both, set two carrying the mask.
	private PipelineLayoutHandle mHolePipelineLayout = .Invalid;
	private PipelineLayoutHandle mHoleDepthPipelineLayout = .Invalid;

	private BufferHandle mGridVertexBuffer = .Invalid;
	private uint32 mGridVertexCount = 0;
	private LodMesh[TerrainMesh.MaxChunkLod + 1] mLodMeshes = .();

	private BindGroupHandle mViewBindGroup = .Invalid;
	private uint32 mViewBindGroupGeneration = 0;
	private TextureViewHandle mViewBindGroupShadow = .Invalid;
	private uint64 mViewBindGroupShadowGeneration = 0;

	/// The depth and shadow cast pass keeps its OWN view group, bound to the stand in shadow
	/// map rather than the live cascade being written: a cascade cast would otherwise sample
	/// its own render attachment.
	private BindGroupHandle mDepthViewBindGroup = .Invalid;
	private uint32 mDepthViewBindGroupGeneration = 0;
	private TextureViewHandle mDepthViewBindGroupShadow = .Invalid;
	private uint64 mDepthViewBindGroupShadowGeneration = 0;

	private BindGroupHandle mChunkBindGroup = .Invalid;
	private uint32 mChunkBindGroupGeneration = 0;

	private Dictionary<TextureViewHandle, HeightBindGroup> mHeightBindGroups = new .() ~ delete _;
	private Dictionary<TextureViewHandle, HeightHoleBindGroup> mHeightHoleBindGroups = new .() ~ delete _;
	private Dictionary<TextureViewHandle, MaterialBindGroup> mMaterialBindGroups = new .() ~ delete _;

	/// Repeat and trilinear, for the base and the palette slices. The splat rasters are read
	/// exactly, so they have no sampler at all.
	private SamplerHandle mAlbedoSampler = .Invalid;
	/// The hole mask's bilinear clamp sampler: the rim is that mask's half iso line.
	private SamplerHandle mHoleSampler = .Invalid;
	/// The stand ins an absent slot binds: zero weights read as pure base, and a white base
	/// leaves the albedo untinted.
	private TextureHandle mWhiteTexture = .Invalid;
	private TextureViewHandle mWhiteView = .Invalid;
	private TextureHandle mZeroWeightTexture = .Invalid;
	private TextureViewHandle mZeroWeightView = .Invalid;
	private TextureHandle mZeroIndexTexture = .Invalid;
	private TextureViewHandle mZeroIndexView = .Invalid;
	private TextureHandle mWhiteArrayTexture = .Invalid;
	private TextureViewHandle mWhiteArrayView = .Invalid;
	private TextureHandle mFlatNormalTexture = .Invalid;
	private TextureViewHandle mFlatNormalView = .Invalid;
	private TextureHandle mFlatNormalArrayTexture = .Invalid;
	private TextureViewHandle mFlatNormalArrayView = .Invalid;
	private TextureHandle mDefaultOrmTexture = .Invalid;
	private TextureViewHandle mDefaultOrmView = .Invalid;
	private TextureHandle mDefaultOrmArrayTexture = .Invalid;
	private TextureViewHandle mDefaultOrmArrayView = .Invalid;
	private TextureHandle mMidHeightTexture = .Invalid;
	private TextureViewHandle mMidHeightView = .Invalid;
	private TextureHandle mMidHeightArrayTexture = .Invalid;
	private TextureViewHandle mMidHeightArrayView = .Invalid;
	private TextureHandle mOpaqueMaskArrayTexture = .Invalid;
	private TextureViewHandle mOpaqueMaskArrayView = .Invalid;
	/// One float, holding a tile scale of one.
	private BufferHandle mDummyTileBuffer = .Invalid;

	/// BORROWED: the render subsystem owns and ticks it.
	private GpuRetireQueue mRetire = null;

	/// The shadow receive pair: the comparison sampler, and a one by one array depth map bound
	/// when no caster exists this frame, so the set stays complete.
	private SamplerHandle mShadowSampler = .Invalid;
	private TextureHandle mDummyShadowTexture = .Invalid;
	private TextureViewHandle mDummyShadowView = .Invalid;
	/// BORROWED: the cascade array, or the stand in.
	private TextureViewHandle mActiveShadowView = .Invalid;
	private uint64 mActiveShadowGeneration = 0;
	/// The stand in depth left its undefined layout once, so a caster less frame never samples
	/// an image that was never written.
	private bool mDummyDepthInitialized = false;

	/// The colour pass, and its HOLES twin for a holed chunk.
	private ColorPso mColorPso = .();
	private ColorPso mHoleColorPso = .();
	/// Nought is the camera prepass, which takes no bias; one is the shadow cascade, biased and
	/// clamped; two is a local light's shadow, biased and not clamped.
	private DepthPso[3] mDepthPso = .();
	private DepthPso[3] mHoleDepthPso = .();
	private PickPso mPickPso = .();
	private PickPso mHolePickPso = .();
	private TextureFormat mDepthFormat = .Undefined;

	/// Scratch, reused per terrain: resolving is single threaded.
	private List<ChunkDraw> mDraws = new .() ~ delete _;

	private uint32 mFrameChunks = 0;
	private uint32 mMaxChunksSeen = 0;
	/// Chunk ring allocations ASKED FOR this frame across all passes, which sizes the ring.
	private uint32 mFrameChunkAllocations = 0;
	private uint32 mMaxChunkAllocations = 0;
	/// View ring allocations asked for this frame, which sizes the ring.
	private uint32 mFrameViewAllocations = 0;
	private uint32 mMaxViewAllocations = 0;
	private bool mOverflowLogged = false;
	private bool mSkirtsEnabled = true;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;

		mViewRing = new .(device, framesInFlight, cViewSlotSize, .Uniform | .CopyDst,
			"terrain.view");
		mChunkRing = new .(device, framesInFlight, cChunkSlotSize, .Uniform | .CopyDst,
			"terrain.chunk");
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		if (CreateLayouts() case .Err)
			return .Err;
		if (CreateGridBuffers() case .Err)
			return .Err;
		if (CreateShadowResources() case .Err)
			return .Err;
		if (CreateMaterialFallbacks() case .Err)
			return .Err;

		UploadFallbackPixels();
		return .Ok;
	}

	public override Span<uint16> SupportedCategories => .(&sCategories[0], 1);

	public override void PrepareFrame(uint32 maxDraws, uint32 frameIndex)
	{
		const uint32 cChunk = 4096;

		// Each terrain takes a view slot PER PASS: the colour pass, the depth prepass, and one
		// per cascade. Both rings are sized from the most a frame ASKED for, failed allocations
		// included: counting only the ones that fit kept a full ring full, and the terrains or
		// chunks past it never drew.
		let perTerrainViews = (uint32)(cMaxTerrains * (2 + cCascadeCount));
		mViewRing.Reserve(Math.Max(Math.Max(perTerrainViews, (maxDraws == 0) ? 1 : maxDraws),
			mMaxViewAllocations));

		let wantChunks = (uint32)(((mMaxChunkAllocations + cChunk - 1) / cChunk) * cChunk);
		mChunkRing.Reserve((wantChunks == 0) ? cChunk : wantChunks);

		mViewRing.BeginFrame(frameIndex);
		mChunkRing.BeginFrame(frameIndex);

		mFrameChunks = 0;
		mFrameChunkAllocations = 0;
		mFrameViewAllocations = 0;
	}

	public override void Resolve(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		if (items.IsEmpty)
			return;

		mDepthFormat = context.DepthFormat;

		let pso = EnsurePipeline(context.ColorFormat, context.SampleCount);
		if (!pso.IsValid)
			return;

		let viewBindGroup = EnsureViewBindGroup();
		let chunkBindGroup = EnsureChunkBindGroup();
		if ((!viewBindGroup.IsValid) || (!chunkBindGroup.IsValid))
			return;

		let projection = (context.View != null)
			? context.View.Camera.Projection
			: Float4x4.Identity();
		let sun = FindSun(context);

		for (let item in items)
		{
			// OURS ONLY. Dispatchers group runs by renderer id, but a foreign item slipping
			// through and being cast here is silent corruption rather than a failed draw.
			if (item.Data.RendererId != RendererId)
				continue;

			let data = item.Data as TerrainRenderData;
			if ((data == null) || (data.Chunks == null) || (data.Nodes == null)
				|| (!data.HeightView.IsValid) || (data.ChunkCount == 0))
				continue;

			mFrameViewAllocations++;
			let viewRange = mViewRing.Allocate();
			if (!viewRange.Ok)
			{
				LogRingOverflow();
				continue;
			}

			// The vertex shader works in WORLD space, with the placement applied there rather
			// than folded into the view projection, so the pixel shader can shadow sample the
			// world position against the world space cascade matrices.
			var uniforms = GpuTerrainView();
			uniforms.ChunkToWorld = data.ChunkToWorld;
			uniforms.ViewProj = context.ViewProj;
			uniforms.View = context.ViewMatrix;
			uniforms.PrevViewProj = context.PrevViewProj;
			uniforms.LightDir = .(sun.X, sun.Y, sun.Z);
			uniforms.CameraPos = context.CameraPos;
			uniforms.Jitter = context.Jitter;
			uniforms.PrevJitter = context.PrevJitter;

			let uvYSign = mDevice.NeedsClipSpaceYFlip ? 1.0f : -1.0f;
			uniforms.ShadowUvYSign = uvYSign;

			// A cascade count of nought leaves the shader fully lit, which is what a scene
			// with no directional caster wants.
			if (context.Cascades.Valid)
			{
				for (int c < (int)cCascadeCount)
					uniforms.CascadeViewProj[c] = context.Cascades.ViewProjection[c];

				uniforms.CascadeSplitFar = .(context.Cascades.SplitFar[0],
					context.Cascades.SplitFar[1], context.Cascades.SplitFar[2],
					context.Cascades.SplitFar[3]);
				uniforms.CascadeTexelSize = .(context.Cascades.TexelWorldSize[0],
					context.Cascades.TexelWorldSize[1], context.Cascades.TexelWorldSize[2],
					context.Cascades.TexelWorldSize[3]);
				// The caster light's own biases (in texels, which the shader scales by the
				// cascade's world texel size) and strength.
				uniforms.CascadeCount = (float)cCascadeCount;
				uniforms.CascadeLayerBase = (float)context.CascadeLayerBase;
				uniforms.ShadowNormalBias = context.Cascades.NormalBias;
				uniforms.ShadowDepthBias = context.Cascades.DepthBias;
				uniforms.ShadowStrength = context.Cascades.Strength;
				uniforms.ShadowFarFade = context.Cascades.FarFade;
			}

			let hasWeights = (data.WeightView.IsValid) && (data.IndexView.IsValid)
				&& (data.PaletteArrayView.IsValid) && (data.PaletteCount > 0);
			uniforms.PaletteCount = (float)data.PaletteCount;
			uniforms.WeightsBound = hasWeights ? 1 : 0;
			uniforms.BaseTileScale = data.BaseTileScale;
			uniforms.BaseBound = (data.BaseAlbedoView.IsValid) ? 1 : 0;

			// Height blending off leaves the linear weighting, byte for byte.
			let heightBound = (data.BaseHeightView.IsValid) || (data.HeightArrayView.IsValid);
			uniforms.HeightBlendContrast = data.HeightBlendContrast;
			uniforms.HeightMapsBound = heightBound ? 1 : 0;

			// And the coverage multiply is skipped the same way.
			let maskBound = data.MaskArrayView.IsValid;
			uniforms.MaskMapsBound = maskBound ? 1 : 0;

			Internal.MemCpy(viewRange.Ptr, &uniforms, sizeof(GpuTerrainView));

			BuildDraws(context, data, projection);
			if (mDraws.IsEmpty)
				continue;

			let heightBindGroup = EnsureHeightBindGroup(data.HeightView);
			let materialBindGroup = EnsureMaterialBindGroup(data);
			if ((!heightBindGroup.IsValid) || (!materialBindGroup.IsValid))
				continue;

			// A cut terrain also carries the HOLES twin and the mask set, for its holed chunks.
			let holePso = (data.HoleView.IsValid) ? EnsurePipeline(context.ColorFormat, context.SampleCount, true) : RenderPipelineHandle.Invalid;
			let holeBindGroup = (data.HoleView.IsValid)
				? EnsureHeightHoleBindGroup(data.HeightView, data.HoleView)
				: BindGroupHandle.Invalid;

			for (let draw in mDraws)
			{
				let lod = Math.Min(draw.Lod, TerrainMesh.MaxChunkLod);
				// The shared grid, or a holed chunk's own buffers.
				var mesh = mLodMeshes[lod];
				if (!SelectChunkMesh(data, (uint32)draw.ChunkIndex, lod, ref mesh))
					continue;
				if ((!mesh.IndexBuffer.IsValid) || (mesh.IndexCount == 0))
					continue;

				mFrameChunkAllocations++;
				let chunkRange = mChunkRing.Allocate();
				if (!chunkRange.Ok)
				{
					LogRingOverflow();
					continue;
				}

				mFrameChunks++;

				var chunkUniforms = MakeChunkUniforms(data, data.Chunks[draw.ChunkIndex]);
				Internal.MemCpy(chunkRange.Ptr, &chunkUniforms, sizeof(GpuTerrainChunk));

				let holed = data.Chunks[draw.ChunkIndex].HasHoles && (holePso.IsValid)
					&& (holeBindGroup.IsValid);

				var resolved = ResolvedDraw();
				resolved.Pso = holed ? holePso : pso;
				resolved.ViewSet = viewBindGroup;
				resolved.ViewDynamic = true;
				resolved.ViewOffset = viewRange.ByteOffset;
				resolved.DrawSet = chunkBindGroup;
				resolved.DrawDynamic = true;
				resolved.DrawOffset = chunkRange.ByteOffset;
				resolved.MaterialSet = holed ? holeBindGroup : heightBindGroup;
				resolved.ClusterSet = materialBindGroup;
				resolved.VertexBuffer0 = mGridVertexBuffer;
				resolved.IndexBuffer = mesh.IndexBuffer;
				resolved.IndexFormat = .UInt32;
				// The skirtless pass draws the surface prefix alone, which is what proves the
				// skirts are what plug the seams.
				resolved.IndexCount = mSkirtsEnabled ? mesh.IndexCount : mesh.SurfaceIndexCount;
				resolved.InstanceCount = 1;
				outDraws.Add(resolved);
			}
		}
	}

	/// The depth only cast: the camera prepass, and each cascade. The same cull and level
	/// selection, but a vertex only pipeline and SURFACE indices alone, the skirts being a
	/// shading fix rather than geometry anything should cast from.
	public override void ResolveDepthOnly(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		ResolveDepthLike(context, items, outDraws, false);
	}

	/// The terrain as a PICK ID writer: the depth cast with the pick fragment, every chunk
	/// carrying the terrain entity's id through the view slot.
	public override void ResolvePickIds(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		ResolveDepthLike(context, items, outDraws, true);
	}

	private void ResolveDepthLike(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws, bool pick)
	{
		if (items.IsEmpty)
			return;

		if (!pick)
			mDepthFormat = context.DepthFormat;

		let pso = pick
			? EnsurePickPipeline(context.ColorFormat, context.DepthFormat)
			: EnsureDepthPipeline(context.DepthFormat, !context.DepthPrepass, context.ClampShadowCasters, DepthSamples(context));
		let viewBindGroup = EnsureDepthViewBindGroup();
		let chunkBindGroup = EnsureChunkBindGroup();
		if ((!pso.IsValid) || (!viewBindGroup.IsValid) || (!chunkBindGroup.IsValid))
			return;

		let projection = (context.View != null)
			? context.View.Camera.Projection
			: Float4x4.Identity();

		for (let item in items)
		{
			if (item.Data.RendererId != RendererId)
				continue;

			let data = item.Data as TerrainRenderData;
			if ((data == null) || (data.Chunks == null) || (data.Nodes == null)
				|| (!data.HeightView.IsValid) || (data.ChunkCount == 0))
				continue;

			mFrameViewAllocations++;
			let viewRange = mViewRing.Allocate();
			if (!viewRange.Ok)
			{
				LogRingOverflow();
				continue;
			}

			if (pick)
			{
				// The pick vertex shader's own block (TerrainPickView): the placement, the cropped
				// projection and the id, in the slot the colour pass's view uses.
				var uniforms = GpuTerrainPickView();
				uniforms.ChunkToWorld = data.ChunkToWorld;
				uniforms.ViewProj = context.ViewProj;
				uniforms.PickIndex = EntityTag.Index(data.EntityId) + 1;
				uniforms.PickGeneration = EntityTag.Generation(data.EntityId);
				Internal.MemCpy(viewRange.Ptr, &uniforms, sizeof(GpuTerrainPickView));
			}
			else
			{
				// The depth vertex shader reads the placement and the view projection alone;
				// the rest of the slot goes unread.
				var uniforms = GpuTerrainView();
				uniforms.ChunkToWorld = data.ChunkToWorld;
				uniforms.ViewProj = context.ViewProj;
				Internal.MemCpy(viewRange.Ptr, &uniforms, sizeof(GpuTerrainView));
			}

			BuildDraws(context, data, projection);
			if (mDraws.IsEmpty)
				continue;

			let heightBindGroup = EnsureHeightBindGroup(data.HeightView);
			if (!heightBindGroup.IsValid)
				continue;

			RenderPipelineHandle holePso = .Invalid;
			BindGroupHandle holeBindGroup = .Invalid;
			if (data.HoleView.IsValid)
			{
				holePso = pick
					? EnsurePickPipeline(context.ColorFormat, context.DepthFormat, true)
					: EnsureDepthPipeline(context.DepthFormat, !context.DepthPrepass, context.ClampShadowCasters, DepthSamples(context), true);
				holeBindGroup = EnsureHeightHoleBindGroup(data.HeightView, data.HoleView);
			}

			for (let draw in mDraws)
			{
				let lod = Math.Min(draw.Lod, TerrainMesh.MaxChunkLod);
				var mesh = mLodMeshes[lod];
				if (!SelectChunkMesh(data, (uint32)draw.ChunkIndex, lod, ref mesh))
					continue;
				if ((!mesh.IndexBuffer.IsValid) || (mesh.SurfaceIndexCount == 0))
					continue;

				mFrameChunkAllocations++;
				let chunkRange = mChunkRing.Allocate();
				if (!chunkRange.Ok)
				{
					LogRingOverflow();
					continue;
				}

				var chunkUniforms = MakeChunkUniforms(data, data.Chunks[draw.ChunkIndex]);
				Internal.MemCpy(chunkRange.Ptr, &chunkUniforms, sizeof(GpuTerrainChunk));

				let holed = data.Chunks[draw.ChunkIndex].HasHoles && (holePso.IsValid)
					&& (holeBindGroup.IsValid);

				var resolved = ResolvedDraw();
				resolved.Pso = holed ? holePso : pso;
				resolved.ViewSet = viewBindGroup;
				resolved.ViewDynamic = true;
				resolved.ViewOffset = viewRange.ByteOffset;
				resolved.DrawSet = chunkBindGroup;
				resolved.DrawDynamic = true;
				resolved.DrawOffset = chunkRange.ByteOffset;
				// The vertex shader displaces from the height texture, so the depth pass needs
				// it just as much as the colour one; a holed chunk's set carries the mask too.
				resolved.MaterialSet = holed ? holeBindGroup : heightBindGroup;
				resolved.VertexBuffer0 = mGridVertexBuffer;
				resolved.IndexBuffer = mesh.IndexBuffer;
				resolved.IndexFormat = .UInt32;
				resolved.IndexCount = mesh.SurfaceIndexCount;
				resolved.InstanceCount = 1;
				outDraws.Add(resolved);
			}
		}
	}

	public override void FinishFrame()
	{
		mMaxChunksSeen = Math.Max(mMaxChunksSeen, mFrameChunks);
		mMaxChunkAllocations = Math.Max(mMaxChunkAllocations, mFrameChunkAllocations);
		mMaxViewAllocations = Math.Max(mMaxViewAllocations, mFrameViewAllocations);

		mViewRing.EndFrame();
		mChunkRing.EndFrame();
	}

	/// Wires the frame aged queue in. The stale height and material groups retire through it
	/// too, a submitted frame still holding them in its descriptor bindings.
	public void SetRetireQueue(GpuRetireQueue retire)
	{
		mRetire = retire;
		mViewRing.SetRetireQueue(retire);
		mChunkRing.SetRetireQueue(retire);
	}

	/// This frame's cascade array; null means no caster, which binds the stand in and samples
	/// fully lit. Terrain takes only the directional cascades, so the local atlas hook stays
	/// as the base leaves it.
	public override void SetShadowMap(TextureViewHandle shadowMap, uint64 generation)
	{
		mActiveShadowView = (shadowMap.IsValid) ? shadowMap : mDummyShadowView;
		mActiveShadowGeneration = (shadowMap.IsValid) ? generation : 0;
	}

	/// Terrain has no skinning. It takes this hook, the only one holding the OUTER encoder
	/// before any pass opens, purely to move the stand in shadow depth out of its undefined
	/// layout ONCE: a caster less frame would otherwise sample an image that was never
	/// written, which the validation layers reject.
	public override void UploadSkinning(Span<ExtractedScene> scenes, ICommandEncoder encoder)
	{
		if (!mDummyDepthInitialized && (mDummyShadowTexture.IsValid))
		{
			encoder.TransitionTexture(mDummyShadowTexture, .Undefined, .DepthStencilRead);
			mDummyDepthInitialized = true;
		}
	}

	/// The peak chunk draw count seen so far, which is above nought only once a frame actually
	/// emitted terrain draws, and so only once the pipeline, and with it the shaders, built.
	public uint32 MaxChunksDrawn => mMaxChunksSeen;
	/// Slots the view and chunk rings hold per frame.
	public uint32 ViewSlotsPerFrame => mViewRing.SlotsPerFrame;
	public uint32 ChunkSlotsPerFrame => mChunkRing.SlotsPerFrame;

	/// A ring ran out this frame: the rest of it waits for the next frame, which holds what this
	/// one asked for. Said the first time.
	private void LogRingOverflow()
	{
		if (!mOverflowLogged)
		{
			GlobalLog(.Warning, "TerrainRenderer: the view or chunk ring is full; it grows next frame");
			mOverflowLogged = true;
		}
	}

	/// Draws the level seam skirts, on by default. Off draws the surface alone, which is what
	/// proves the skirts plug the cracks: a skirtless mixed level frame leaks the background
	/// through its seams.
	public void SetSkirtsEnabled(bool enabled)
	{
		mSkirtsEnabled = enabled;
	}

	// ==================== Per terrain draw building ====================

	/// The scene's sun, as a direction TO the light: the first directional light, falling back
	/// to a fixed key so terrain is never unlit. Point and spot lights are not read here.
	private static Float3 FindSun(RenderRecordContext context)
	{
		var sun = Normalized(Float3(0.35f, 0.82f, 0.45f));

		for (let light in context.Lights)
		{
			if (light.Type >= 0.5f)
				continue;

			let length = Length(light.DirectionWS);
			if (length > 1.0e-4f)
				sun = light.DirectionWS * (-1.0f / length);
			break;
		}

		return sun;
	}

	private void BuildDraws(RenderRecordContext context, TerrainRenderData data,
		Float4x4 projection)
	{
		// A LOCAL space frustum, with the placement folded in, matches the chunks' own local
		// bounds.
		let frustum = BoundingFrustum(data.ChunkToWorld * context.ViewProj);

		TerrainChunks.ExtractVisibleChunkDraws(.(data.Nodes, (int)data.NodeCount),
			.(data.Chunks, (int)data.ChunkCount), data.ChunkToWorld, context.ViewMatrix,
			projection, frustum, .(&data.Thresholds[0], (int)data.ThresholdCount), data.LodBias,
			mDraws);

		// A camera independent pass, which a local shadow tile is, casts every visible chunk
		// at the COARSEST level: a shadow is never finer than any view shows. The cascades
		// carry the owning camera's view, so their levels already match the main view's.
		if (context.View == null)
		{
			for (int i < mDraws.Count)
				mDraws[i].Lod = TerrainMesh.MaxChunkLod;
		}
	}

	private static GpuTerrainChunk MakeChunkUniforms(TerrainRenderData data, TerrainChunk chunk)
	{
		// How far the skirt ring drops below the surface to plug a seam, bounded by the
		// chunk's own relief, since a seam cannot mismatch by more than that, with a floor for
		// near flat ground. Only ever visible AT a crack, so being generous costs nothing.
		let skirtDepth = Math.Max(1.0f, 0.5f * (chunk.Bounds.Max.Y - chunk.Bounds.Min.Y));

		var uniforms = GpuTerrainChunk();
		uniforms.OriginXZ = .(chunk.Bounds.Min.X, chunk.Bounds.Min.Z);
		uniforms.SizeXZ = .(chunk.Bounds.Max.X - chunk.Bounds.Min.X,
			chunk.Bounds.Max.Z - chunk.Bounds.Min.Z);
		uniforms.TexelBase = .((float)chunk.GridX0, (float)chunk.GridZ0);
		uniforms.TexelSpan = .((float)TerrainMesh.ChunkQuads, (float)TerrainMesh.ChunkQuads);
		uniforms.HeightRange = .(data.MinY, data.MaxY);
		uniforms.GridSize = .((float)data.GridSize, (float)data.GridSize);
		uniforms.SkirtDepth = skirtDepth;
		return uniforms;
	}

	// ==================== Bind groups ====================

	/// The forward pass's view group, whose shadow slot is the LIVE cascade array, or the
	/// stand in when nothing cast this frame.
	private BindGroupHandle EnsureViewBindGroup()
	{
		return BuildViewBindGroup(mActiveShadowView, mActiveShadowGeneration,
			ref mViewBindGroup, ref mViewBindGroupGeneration, ref mViewBindGroupShadow,
			ref mViewBindGroupShadowGeneration);
	}

	/// The depth pass's own, whose shadow slot is ALWAYS the stand in. The depth shaders never
	/// sample it, and during a cascade cast the live cascade IS the render attachment: binding
	/// it here too is a read and write of one image in a single scope, which the backends
	/// reject. The stand in is never an attachment, so it is always safe.
	private BindGroupHandle EnsureDepthViewBindGroup()
	{
		return BuildViewBindGroup(mDummyShadowView, 0, ref mDepthViewBindGroup,
			ref mDepthViewBindGroupGeneration, ref mDepthViewBindGroupShadow,
			ref mDepthViewBindGroupShadowGeneration);
	}

	private BindGroupHandle BuildViewBindGroup(TextureViewHandle shadowView, uint64 shadowGeneration,
		ref BindGroupHandle bindGroup, ref uint32 bindGroupGeneration, ref TextureViewHandle cachedShadow,
		ref uint64 cachedShadowGeneration)
	{
		let generation = mViewRing.Generation;

		// Rebuilt on a ring roll over, or on a change of the bound shadow map. The generation
		// is checked beside the address because a freed view's address comes back around.
		if ((bindGroup.IsValid) && (bindGroupGeneration == generation)
			&& (cachedShadow === shadowView) && (cachedShadowGeneration == shadowGeneration))
			return bindGroup;

		// May sit in a submitted frame's descriptor set: retired, or with no queue wired, freed
		// once the device idles.
		if (bindGroup.IsValid)
			BindGroups.Retire(mDevice, mRetire, ref bindGroup);

		if ((!mViewRing.Buffer.IsValid) || (!shadowView.IsValid))
			return .Invalid;

		var entries = BindGroupEntry[3](
			BindGroupEntry.BufferEntry(mViewRing.Buffer, 0, cViewSlotSize),
			BindGroupEntry.TextureEntry(shadowView),
			BindGroupEntry.SamplerEntry(mShadowSampler));

		var desc = BindGroupDesc();
		desc.Layout = mViewLayout;
		desc.Entries = .(&entries[0], 3);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return .Invalid;

		bindGroup = created;
		bindGroupGeneration = generation;
		cachedShadow = shadowView;
		cachedShadowGeneration = shadowGeneration;
		return bindGroup;
	}

	private BindGroupHandle EnsureChunkBindGroup()
	{
		let generation = mChunkRing.Generation;
		if ((mChunkBindGroup.IsValid) && (mChunkBindGroupGeneration == generation))
			return mChunkBindGroup;

		// May sit in a submitted frame's descriptor set, now that the ring grows.
		if (mChunkBindGroup.IsValid)
			BindGroups.Retire(mDevice, mRetire, ref mChunkBindGroup);

		if (!mChunkRing.Buffer.IsValid)
			return .Invalid;

		var entry = BindGroupEntry.BufferEntry(mChunkRing.Buffer, 0, cChunkSlotSize);

		var desc = BindGroupDesc();
		desc.Layout = mChunkLayout;
		desc.Entries = .(&entry, 1);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return .Invalid;

		mChunkBindGroup = created;
		mChunkBindGroupGeneration = generation;
		return mChunkBindGroup;
	}

	private BindGroupHandle EnsureHeightBindGroup(TextureViewHandle view)
	{
		if (!view.IsValid)
			return .Invalid;

		if (mHeightBindGroups.TryGetValue(view, let found))
			return found.BindGroup;

		var entry = BindGroupEntry.TextureEntry(view);

		var desc = BindGroupDesc();
		desc.Layout = mHeightLayout;
		desc.Entries = .(&entry, 1);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return .Invalid;

		mHeightBindGroups[view] = .() { BindGroup = created };
		return created;
	}

	/// Set two for a HOLED chunk: the height texture, the mask and the bilinear sampler.
	///
	/// Keyed by the MASK view's handle and validated against the height view's.
	private BindGroupHandle EnsureHeightHoleBindGroup(TextureViewHandle height, TextureViewHandle hole)
	{
		if ((!height.IsValid) || (!hole.IsValid) || (!mHoleSampler.IsValid))
			return .Invalid;

		if (mHeightHoleBindGroups.TryGetValue(hole, var found))
		{
			if (found.Height == height)
				return found.BindGroup;

			if (found.BindGroup.IsValid)
				RetireBindGroup(ref found.BindGroup);
			mHeightHoleBindGroups.Remove(hole);
		}

		// Positional, in the layout's entry order: height, mask, then the sampler.
		var entries = BindGroupEntry[3](BindGroupEntry.TextureEntry(height),
			BindGroupEntry.TextureEntry(hole), BindGroupEntry.SamplerEntry(mHoleSampler));

		var desc = BindGroupDesc();
		desc.Layout = mHeightHoleLayout;
		desc.Entries = .(&entries[0], 3);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return .Invalid;

		mHeightHoleBindGroups[hole] = .() { BindGroup = created, Height = height };
		return created;
	}

	private static bool SameViews(TextureViewHandle[11] a, TextureViewHandle[11] b)
	{
		for (int i < 11)
		{
			if (a[i] != b[i])
				return false;
		}
		return true;
	}

	/// The splat material set. Keyed by the WEIGHT view's handle, but validated against EVERY
	/// view plus the tile buffer's generation.
	private BindGroupHandle EnsureMaterialBindGroup(TerrainRenderData data)
	{
		// An absent slot binds a stand in, which is what keeps the shader free of a branch per
		// map: zero weights and indices read as pure base, a white base leaves it untinted.
		let index = (data.IndexView.IsValid) ? data.IndexView : mZeroIndexView;
		let weight = (data.WeightView.IsValid) ? data.WeightView : mZeroWeightView;
		let @base = (data.BaseAlbedoView.IsValid) ? data.BaseAlbedoView : mWhiteView;
		let palette = (data.PaletteArrayView.IsValid) ? data.PaletteArrayView : mWhiteArrayView;
		let tiles = (data.TileScaleBuffer.IsValid) ? data.TileScaleBuffer : mDummyTileBuffer;
		let tileGeneration = (data.TileScaleBuffer.IsValid) ? data.TileScaleGeneration : 0;

		let baseNormal = (data.BaseNormalView.IsValid) ? data.BaseNormalView : mFlatNormalView;
		let normalArray = (data.NormalArrayView.IsValid)
			? data.NormalArrayView
			: mFlatNormalArrayView;
		let baseOrm = (data.BaseOrmView.IsValid) ? data.BaseOrmView : mDefaultOrmView;
		let ormArray = (data.OrmArrayView.IsValid) ? data.OrmArrayView : mDefaultOrmArrayView;
		let baseHeight = (data.BaseHeightView.IsValid) ? data.BaseHeightView : mMidHeightView;
		let heightArray = (data.HeightArrayView.IsValid)
			? data.HeightArrayView
			: mMidHeightArrayView;
		let maskArray = (data.MaskArrayView.IsValid) ? data.MaskArrayView : mOpaqueMaskArrayView;

		let views = TextureViewHandle[11](index, weight, @base, palette, baseNormal, normalArray, baseOrm, ormArray,
			baseHeight, heightArray, maskArray);
		if (mMaterialBindGroups.TryGetValue(weight, var found))
		{
			if (SameViews(found.Views, views) && (found.TileGeneration == tileGeneration))
				return found.BindGroup;

			if (found.BindGroup.IsValid)
				RetireBindGroup(ref found.BindGroup);
			mMaterialBindGroups.Remove(weight);
		}

		let tilesSize = (data.TileScaleBuffer.IsValid)
			? ((uint64)data.PaletteCount * sizeof(float))
			: (uint64)sizeof(float);

		var entries = BindGroupEntry[13](
			BindGroupEntry.TextureEntry(index),
			BindGroupEntry.TextureEntry(weight),
			BindGroupEntry.TextureEntry(@base),
			BindGroupEntry.TextureEntry(palette),
			BindGroupEntry.BufferEntry(tiles, 0, tilesSize),
			BindGroupEntry.TextureEntry(baseNormal),
			BindGroupEntry.TextureEntry(normalArray),
			BindGroupEntry.TextureEntry(baseOrm),
			BindGroupEntry.TextureEntry(ormArray),
			BindGroupEntry.TextureEntry(baseHeight),
			BindGroupEntry.TextureEntry(heightArray),
			BindGroupEntry.TextureEntry(maskArray),
			BindGroupEntry.SamplerEntry(mAlbedoSampler));

		var desc = BindGroupDesc();
		desc.Layout = mMaterialLayout;
		desc.Entries = .(&entries[0], 13);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return .Invalid;

		var entry = MaterialBindGroup();
		entry.BindGroup = created;
		entry.Views = views;
		entry.TileGeneration = tileGeneration;
		mMaterialBindGroups[weight] = entry;
		return created;
	}

	/// A group may still sit in a submitted frame's descriptor bindings, so it ages out
	/// through the queue where one is wired, and is destroyed in place only where none is,
	/// which a headless test is.
	private void RetireBindGroup(ref BindGroupHandle bindGroup)
	{
		if (mRetire != null)
		{
			mRetire.Retire(bindGroup);
			bindGroup = .Invalid;
			return;
		}

		mDevice.DestroyBindGroup(ref bindGroup);
	}

	// ==================== Pipelines ====================

	/// The depth pass's sample count: the camera prepass is multisampled with the scene pass (its
	/// depth is the forward's), shadow maps never are.
	private static uint32 DepthSamples(RenderRecordContext context)
	{
		return context.DepthPrepass ? Math.Max((uint32)context.SampleCount, 1) : 1;
	}

	/// `holes` selects the HOLES twin, which a holed chunk draws with: set two carries the
	/// mask and the pixel shader discards by it. `samples` is the scene pass's MSAA count: the
	/// pipeline's must equal its targets'.
	private RenderPipelineHandle EnsurePipeline(TextureFormat colorFormat, uint32 samples, bool holes = false)
	{
		let shaderVersion = mShaders.Version("terrain");
		let entry = holes ? &mHoleColorPso : &mColorPso;
		if ((entry.Pso.IsValid) && (entry.Format == colorFormat) && (entry.Samples == samples)
			&& (entry.ShaderVersion == shaderVersion))
			return entry.Pso;

		if (entry.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.Pso);

		let flags = holes ? ShaderFlags.Holes : ShaderFlags.None;
		let vs = mShaders.GetVariant("terrain", .Vertex, flags);
		let ps = mShaders.GetVariant("terrain", .Fragment, flags);
		if ((!vs.IsValid) || (!ps.IsValid))
			return .Invalid;

		var attributes = VertexAttribute[1](.(.Float32x3, 0, 0));

		var layout = VertexBufferLayout();
		layout.Stride = sizeof(Float3);
		layout.StepMode = .Vertex;
		layout.Attributes = .(&attributes[0], 1);

		// Opaque terrain writes the whole gbuffer: the shaded colour, the view space normal,
		// the motion vector, the material terms and the diffuse albedo. The forward pass binds all
		// five, so the pipeline must declare all five.
		var targets = ColorTargetState[5](.(), .(), .(), .(), .());
		targets[0].Format = colorFormat;
		targets[1].Format = RenderFormats.GNormal;
		targets[2].Format = RenderFormats.GVelocity;
		targets[3].Format = RenderFormats.GMaterial;
		targets[4].Format = RenderFormats.GAlbedo;

		var fragment = FragmentState();
		fragment.Shader = .(ps, .Fragment);
		fragment.Targets = .(&targets[0], 5);

		var depthStencil = DepthStencilState();
		depthStencil.Format = mDepthFormat;
		depthStencil.DepthTestEnabled = true;
		depthStencil.DepthWriteEnabled = true;
		// An equal depth fragment from the prepass must PASS, so each pixel shades once.
		depthStencil.DepthCompare = Depth.NearerOrEqual;

		var desc = RenderPipelineDesc();
		desc.Layout = holes ? mHolePipelineLayout : mPipelineLayout;
		desc.Vertex.Shader = .(vs, .Vertex);
		desc.Vertex.Buffers = .(&layout, 1);
		desc.Fragment = fragment;
		desc.DepthStencil = depthStencil;
		desc.Primitive.Topology = .TriangleList;
		// The grid winds counter clockwise seen from above, which is the default front face,
		// so the top surface IS the front: cull the backs. Getting this the other way round
		// culls the top and the frame goes black.
		desc.Primitive.CullMode = .Back;
		desc.Multisample.Count = samples;
		desc.Label = holes ? "terrain.holes" : "terrain";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pso)))
			return .Invalid;

		entry.Pso = pso;
		entry.Format = colorFormat;
		entry.Samples = samples;
		entry.ShaderVersion = shaderVersion;
		return pso;
	}

	/// The depth only pipeline: vertex stage alone, no colour targets. `biased` adds the
	/// shadow pass's slope scaled bias.
	///
	/// INVARIANCE. The CAMERA prepass, which takes no bias, uses the MAIN terrain vertex
	/// shader, the very module the colour pass rasterizes with, so both passes produce bit
	/// identical clip positions and the colour pass's equal test never loses fragments to a
	/// last bit difference. A separately compiled twin, source identical though it is, may
	/// reassociate the transform; at distance the per pixel depth gradient falls below that
	/// difference and whole rows of fragments drop out. The extra interpolants are discarded,
	/// there being no fragment stage, and the vertex shader touches the first three sets only,
	/// so the three set layout still fits. The shadow passes keep the cheap depth shader,
	/// cascade depth never being tested against the colour pass.
	///
	/// `holes` selects the HOLES twin: the depth pass's fragment stage, which discards by the
	/// mask, so the prepass depth and the cascades open where the colour pass does.
	///
	/// That twin ALWAYS takes the main terrain vertex module, cascades included. The depth
	/// fragment stage declares that module's whole output struct, the stage interface being
	/// matched by location rather than by semantic, so a shorter one is a mismatch and not a
	/// subset. A holed chunk is rare, so the cascade's extra interpolants cost nothing that
	/// matters, and its prepass and colour draws then share one vertex bytecode.
	private RenderPipelineHandle EnsureDepthPipeline(TextureFormat depthFormat, bool biased,
		bool clamped, uint32 samples, bool holes = false)
	{
		let shaderName = (biased && !holes) ? "terrain_depth" : "terrain";
		let slot = !biased ? 0 : (clamped ? 1 : 2);
		let entry = holes ? &mHoleDepthPso[slot] : &mDepthPso[slot];

		let shaderVersion = mShaders.Version(shaderName);
		if ((entry.Pso.IsValid) && (entry.Format == depthFormat) && (entry.Samples == samples)
			&& (entry.ShaderVersion == shaderVersion))
			return entry.Pso;

		if (entry.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.Pso);

		let flags = holes ? ShaderFlags.Holes : ShaderFlags.None;
		let vs = mShaders.GetVariant(shaderName, .Vertex, flags);
		let holePs = holes ? mShaders.GetVariant("terrain_depth", .Fragment, flags) : ShaderModuleHandle.Invalid;
		if ((!vs.IsValid) || (holes && (!holePs.IsValid)))
			return .Invalid;

		var attributes = VertexAttribute[1](.(.Float32x3, 0, 0));

		var layout = VertexBufferLayout();
		layout.Stride = sizeof(Float3);
		layout.StepMode = .Vertex;
		layout.Attributes = .(&attributes[0], 1);

		var depthStencil = DepthStencilState();
		depthStencil.Format = depthFormat;
		depthStencil.DepthTestEnabled = true;
		depthStencil.DepthWriteEnabled = true;
		depthStencil.DepthCompare = Depth.Nearer;
		if (biased)
		{
			depthStencil.DepthBias = Depth.BiasAwayFromViewer(50);
			depthStencil.DepthBiasSlopeScale = Depth.SlopeBiasAwayFromViewer(1.5f);
		}

		var desc = RenderPipelineDesc();
		// Three sets, the material left out: the depth vertex shader samples none of it.
		desc.Layout = holes ? mHoleDepthPipelineLayout : mDepthPipelineLayout;
		desc.Vertex.Shader = .(vs, .Vertex);
		desc.Vertex.Buffers = .(&layout, 1);
		// No fragment stage and no colour targets is what makes it depth only; the HOLES twin
		// adds the discarding stage, still with no colour target.
		if (holes)
		{
			var holeFragment = FragmentState();
			holeFragment.Shader = .(holePs, .Fragment);
			desc.Fragment = holeFragment;
		}
		desc.DepthStencil = depthStencil;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .Back;
		// A cascade's shadow pass clamps depth where the device can: terrain rising toward the light
		// past the cascade's near plane still casts, as the mesh renderer's casters do. A spot's or
		// point's does not (RenderRecordContext.ClampShadowCasters).
		desc.Primitive.DepthClipEnabled = !(clamped && mDevice.Features.DepthClamp);
		desc.Multisample.Count = samples;
		desc.Label = holes ? "terrain.depth.holes" : "terrain.depth";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pso)))
			return .Invalid;

		entry.Pso = pso;
		entry.Format = depthFormat;
		entry.Samples = samples;
		entry.ShaderVersion = shaderVersion;
		return pso;
	}

	/// The pick pipeline: the depth cast's layout and vertex path with the id writing fragment
	/// into the single RG32Uint target, no bias, the nearest surface owning the texel.
	private RenderPipelineHandle EnsurePickPipeline(TextureFormat colorFormat,
		TextureFormat depthFormat, bool holes = false)
	{
		let shaderVersion = mShaders.Version("terrain_pick");
		let entry = holes ? &mHolePickPso : &mPickPso;
		if ((entry.Pso.IsValid) && (entry.ColorFormat == colorFormat)
			&& (entry.DepthFormat == depthFormat) && (entry.ShaderVersion == shaderVersion))
			return entry.Pso;

		if (entry.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.Pso);

		let flags = holes ? ShaderFlags.Holes : ShaderFlags.None;
		let vs = mShaders.GetVariant("terrain_pick", .Vertex, flags);
		let ps = mShaders.GetVariant("terrain_pick", .Fragment, flags);
		if ((!vs.IsValid) || (!ps.IsValid))
			return .Invalid;

		var attributes = VertexAttribute[1](.(.Float32x3, 0, 0));

		var layout = VertexBufferLayout();
		layout.Stride = sizeof(Float3);
		layout.StepMode = .Vertex;
		layout.Attributes = .(&attributes[0], 1);

		var targets = ColorTargetState[1](.());
		targets[0].Format = colorFormat;

		var fragment = FragmentState();
		fragment.Shader = .(ps, .Fragment);
		fragment.Targets = .(&targets[0], 1);

		var depthStencil = DepthStencilState();
		depthStencil.Format = depthFormat;
		depthStencil.DepthTestEnabled = true;
		depthStencil.DepthWriteEnabled = true;
		depthStencil.DepthCompare = Depth.Nearer;

		var desc = RenderPipelineDesc();
		desc.Layout = holes ? mHoleDepthPipelineLayout : mDepthPipelineLayout;
		desc.Vertex.Shader = .(vs, .Vertex);
		desc.Vertex.Buffers = .(&layout, 1);
		desc.Fragment = fragment;
		desc.DepthStencil = depthStencil;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .Back;
		desc.Label = holes ? "terrain.pick.holes" : "terrain.pick";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pso)))
			return .Invalid;

		entry.Pso = pso;
		entry.ColorFormat = colorFormat;
		entry.DepthFormat = depthFormat;
		entry.ShaderVersion = shaderVersion;
		return pso;
	}

	// ==================== Creation ====================

	private Result<void> CreateLayouts()
	{
		// Set nought: the per terrain view constants at a dynamic offset, the cascade array,
		// and the comparison sampler. The depth cast pass reads only the constants, but
		// sharing one layout keeps a single pipeline layout across both passes.
		var viewEntry = BindGroupLayoutEntry.UniformBuffer(0, .Vertex | .Fragment);
		viewEntry.HasDynamicOffset = true;

		var shadowTextureEntry = BindGroupLayoutEntry.SampledTexture(1, .Fragment,
			.Texture2DArray);
		shadowTextureEntry.TextureSampleType = .Depth;

		var shadowSamplerEntry = BindGroupLayoutEntry();
		shadowSamplerEntry.Binding = 0;
		shadowSamplerEntry.Visibility = .Fragment;
		shadowSamplerEntry.Type = .ComparisonSampler;

		var viewEntries = BindGroupLayoutEntry[3](viewEntry, shadowTextureEntry,
			shadowSamplerEntry);
		var viewDesc = BindGroupLayoutDesc();
		viewDesc.Entries = .(&viewEntries[0], 3);
		if (!(mDevice.CreateBindGroupLayout(viewDesc) case .Ok(let viewLayout)))
			return .Err;
		mViewLayout = viewLayout;

		// Set one: the per chunk placement, one slot per visible chunk.
		var chunkEntry = BindGroupLayoutEntry.UniformBuffer(0, .Vertex | .Fragment);
		chunkEntry.HasDynamicOffset = true;

		var chunkDesc = BindGroupLayoutDesc();
		chunkDesc.Entries = .(&chunkEntry, 1);
		if (!(mDevice.CreateBindGroupLayout(chunkDesc) case .Ok(let chunkLayout)))
			return .Err;
		mChunkLayout = chunkLayout;

		// Set two: the height texture, fetched exactly in the vertex shader, and again in the
		// pixel shader for the normal.
		var heightEntry = BindGroupLayoutEntry.SampledTexture(0, .Vertex | .Fragment);
		heightEntry.TextureSampleType = .Uint;

		var heightDesc = BindGroupLayoutDesc();
		heightDesc.Entries = .(&heightEntry, 1);
		if (!(mDevice.CreateBindGroupLayout(heightDesc) case .Ok(let heightLayout)))
			return .Err;
		mHeightLayout = heightLayout;

		// Set two for a HOLED chunk: the same height texture, plus the R8 hole mask and the
		// bilinear sampler the HOLES pixel shaders discard by.
		var holeMaskEntry = BindGroupLayoutEntry.SampledTexture(1, .Fragment);
		var holeEntries = BindGroupLayoutEntry[3](heightEntry, holeMaskEntry,
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var heightHoleDesc = BindGroupLayoutDesc();
		heightHoleDesc.Entries = .(&holeEntries[0], 3);
		if (!(mDevice.CreateBindGroupLayout(heightHoleDesc) case .Ok(let heightHoleLayout)))
			return .Err;
		mHeightHoleLayout = heightHoleLayout;

		// Set three: the top layer splat material. The indices and the weights are read
		// exactly; filtering a layer id would interpolate one layer into another and produce
		// a layer nobody painted.
		var indexEntry = BindGroupLayoutEntry.SampledTexture(0, .Fragment);
		indexEntry.TextureSampleType = .Uint;
		var weightEntry = BindGroupLayoutEntry.SampledTexture(1, .Fragment);
		weightEntry.TextureSampleType = .UnfilterableFloat;

		var materialEntries = BindGroupLayoutEntry[13](
			indexEntry,
			weightEntry,
			BindGroupLayoutEntry.SampledTexture(2, .Fragment),
			BindGroupLayoutEntry.SampledTexture(3, .Fragment, .Texture2DArray),
			BindGroupLayoutEntry.StorageBuffer(4, .Fragment, true, sizeof(float)),
			BindGroupLayoutEntry.SampledTexture(5, .Fragment),
			BindGroupLayoutEntry.SampledTexture(6, .Fragment, .Texture2DArray),
			BindGroupLayoutEntry.SampledTexture(7, .Fragment),
			BindGroupLayoutEntry.SampledTexture(8, .Fragment, .Texture2DArray),
			BindGroupLayoutEntry.SampledTexture(9, .Fragment),
			BindGroupLayoutEntry.SampledTexture(10, .Fragment, .Texture2DArray),
			BindGroupLayoutEntry.SampledTexture(11, .Fragment, .Texture2DArray),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var materialDesc = BindGroupLayoutDesc();
		materialDesc.Entries = .(&materialEntries[0], 13);
		if (!(mDevice.CreateBindGroupLayout(materialDesc) case .Ok(let materialLayout)))
			return .Err;
		mMaterialLayout = materialLayout;

		var colorLayouts = BindGroupLayoutHandle[4](mViewLayout, mChunkLayout, mHeightLayout,
			mMaterialLayout);
		var colorDesc = PipelineLayoutDesc();
		colorDesc.BindGroupLayouts = .(&colorLayouts[0], 4);
		if (!(mDevice.CreatePipelineLayout(colorDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		var depthLayouts = BindGroupLayoutHandle[3](mViewLayout, mChunkLayout, mHeightLayout);
		var depthDesc = PipelineLayoutDesc();
		depthDesc.BindGroupLayouts = .(&depthLayouts[0], 3);
		if (!(mDevice.CreatePipelineLayout(depthDesc) case .Ok(let depthPipelineLayout)))
			return .Err;
		mDepthPipelineLayout = depthPipelineLayout;

		// The HOLES twins, the same sets with the mask carrying set two.
		var holeColorLayouts = BindGroupLayoutHandle[4](mViewLayout, mChunkLayout, mHeightHoleLayout,
			mMaterialLayout);
		var holeColorDesc = PipelineLayoutDesc();
		holeColorDesc.BindGroupLayouts = .(&holeColorLayouts[0], 4);
		if (!(mDevice.CreatePipelineLayout(holeColorDesc) case .Ok(let holePipelineLayout)))
			return .Err;
		mHolePipelineLayout = holePipelineLayout;

		var holeDepthLayouts = BindGroupLayoutHandle[3](mViewLayout, mChunkLayout, mHeightHoleLayout);
		var holeDepthDesc = PipelineLayoutDesc();
		holeDepthDesc.BindGroupLayouts = .(&holeDepthLayouts[0], 3);
		if (!(mDevice.CreatePipelineLayout(holeDepthDesc) case .Ok(let holeDepthPipelineLayout)))
			return .Err;
		mHoleDepthPipelineLayout = holeDepthPipelineLayout;

		return .Ok;
	}

	private Result<void> CreateGridBuffers()
	{
		let vertices = scope List<Float3>();
		TerrainMesh.BuildChunkGridVertices(vertices);
		mGridVertexCount = (uint32)vertices.Count;

		var vertexDesc = BufferDesc();
		vertexDesc.Size = (uint64)vertices.Count * sizeof(Float3);
		vertexDesc.Usage = .Vertex | .CopyDst;
		vertexDesc.Memory = .CpuToGpu;
		vertexDesc.Label = "terrain.grid.verts";
		if (!(mDevice.CreateBuffer(vertexDesc) case .Ok(let vertexBuffer)))
			return .Err;
		mGridVertexBuffer = vertexBuffer;

		let mappedVertices = mDevice.Map(mGridVertexBuffer);
		if (mappedVertices != null)
		{
			Internal.MemCpy(mappedVertices, vertices.Ptr, vertices.Count * sizeof(Float3));
			mDevice.Unmap(mGridVertexBuffer);
		}

		// One index buffer per level, each a stride of two to the level over the shared grid.
		for (uint32 lod = 0; lod <= TerrainMesh.MaxChunkLod; lod++)
		{
			let indices = scope List<uint32>();
			TerrainMesh.BuildChunkGridIndices(lod, indices);

			var mesh = ref mLodMeshes[lod];
			mesh.IndexCount = (uint32)indices.Count;
			mesh.SurfaceIndexCount = TerrainMesh.ChunkLodSurfaceIndexCount(lod);
			if (mesh.IndexCount == 0)
				continue;

			var indexDesc = BufferDesc();
			indexDesc.Size = (uint64)indices.Count * sizeof(uint32);
			indexDesc.Usage = .Index | .CopyDst;
			indexDesc.Memory = .CpuToGpu;
			indexDesc.Label = "terrain.grid.indices";
			if (!(mDevice.CreateBuffer(indexDesc) case .Ok(let indexBuffer)))
				return .Err;
			mesh.IndexBuffer = indexBuffer;

			let mappedIndices = mDevice.Map(mesh.IndexBuffer);
			if (mappedIndices != null)
			{
				Internal.MemCpy(mappedIndices, indices.Ptr, indices.Count * sizeof(uint32));
				mDevice.Unmap(mesh.IndexBuffer);
			}
		}

		return .Ok;
	}

	private Result<void> CreateShadowResources()
	{
		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Linear;
		samplerDesc.MagFilter = .Linear;
		samplerDesc.MipmapFilter = .Nearest;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		// Lit where the fragment's depth is at or before the stored one.
		samplerDesc.Compare = Depth.NearerOrEqual; // lit when the receiver is at or nearer than the occluder
		samplerDesc.Label = "terrain.shadowSampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mShadowSampler = sampler;

		var textureDesc = TextureDesc();
		textureDesc.Format = .Depth32Float;
		textureDesc.Width = 1;
		textureDesc.Height = 1;
		textureDesc.ArrayLayerCount = 1;
		textureDesc.Usage = .DepthStencil | .Sampled;
		textureDesc.Label = "terrain.dummyShadow";
		if (!(mDevice.CreateTexture(textureDesc) case .Ok(let texture)))
			return .Err;
		mDummyShadowTexture = texture;

		var viewDesc = TextureViewDesc();
		viewDesc.Format = .Depth32Float;
		viewDesc.Aspect = .DepthOnly;
		viewDesc.Dimension = .Texture2DArray;
		viewDesc.ArrayLayerCount = 1;
		if (!(mDevice.CreateTextureView(mDummyShadowTexture, viewDesc) case .Ok(let view)))
			return .Err;
		mDummyShadowView = view;
		mActiveShadowView = mDummyShadowView;

		return .Ok;
	}

	private Result<void> CreateMaterialFallbacks()
	{
		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Linear;
		samplerDesc.MagFilter = .Linear;
		// Trilinear across the albedo mips, which the base and the palette slices carry.
		samplerDesc.MipmapFilter = .Linear;
		samplerDesc.AddressU = .Repeat;
		samplerDesc.AddressV = .Repeat;
		samplerDesc.AddressW = .Repeat;
		samplerDesc.Label = "terrain.albedoSampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mAlbedoSampler = sampler;

		// The hole mask's, bilinear and clamped: the rim IS the half iso line of that filter.
		var holeSamplerDesc = SamplerDesc();
		holeSamplerDesc.MinFilter = .Linear;
		holeSamplerDesc.MagFilter = .Linear;
		holeSamplerDesc.MipmapFilter = .Nearest;
		holeSamplerDesc.AddressU = .ClampToEdge;
		holeSamplerDesc.AddressV = .ClampToEdge;
		holeSamplerDesc.AddressW = .ClampToEdge;
		holeSamplerDesc.Label = "terrain.holeSampler";
		if (!(mDevice.CreateSampler(holeSamplerDesc) case .Ok(let holeSampler)))
			return .Err;
		mHoleSampler = holeSampler;

		if (CreateFallback("terrain.white", .RGBA8Unorm, false, ref mWhiteTexture,
			ref mWhiteView) case .Err)
			return .Err;
		if (CreateFallback("terrain.zeroWeights", .RGBA8Unorm, false, ref mZeroWeightTexture,
			ref mZeroWeightView) case .Err)
			return .Err;
		if (CreateFallback("terrain.zeroIndices", .RGBA8Uint, false, ref mZeroIndexTexture,
			ref mZeroIndexView) case .Err)
			return .Err;
		if (CreateFallback("terrain.whiteArray", .RGBA8Unorm, true, ref mWhiteArrayTexture,
			ref mWhiteArrayView) case .Err)
			return .Err;
		if (CreateFallback("terrain.flatNormal", .RGBA8Unorm, false, ref mFlatNormalTexture,
			ref mFlatNormalView) case .Err)
			return .Err;
		if (CreateFallback("terrain.flatNormalArray", .RGBA8Unorm, true,
			ref mFlatNormalArrayTexture, ref mFlatNormalArrayView) case .Err)
			return .Err;
		if (CreateFallback("terrain.defaultOrm", .RGBA8Unorm, false, ref mDefaultOrmTexture,
			ref mDefaultOrmView) case .Err)
			return .Err;
		if (CreateFallback("terrain.defaultOrmArray", .RGBA8Unorm, true,
			ref mDefaultOrmArrayTexture, ref mDefaultOrmArrayView) case .Err)
			return .Err;
		if (CreateFallback("terrain.midHeight", .RGBA8Unorm, false, ref mMidHeightTexture,
			ref mMidHeightView) case .Err)
			return .Err;
		if (CreateFallback("terrain.midHeightArray", .RGBA8Unorm, true,
			ref mMidHeightArrayTexture, ref mMidHeightArrayView) case .Err)
			return .Err;
		if (CreateFallback("terrain.opaqueMaskArray", .RGBA8Unorm, true,
			ref mOpaqueMaskArrayTexture, ref mOpaqueMaskArrayView) case .Err)
			return .Err;

		var bufferDesc = BufferDesc();
		bufferDesc.Size = sizeof(float);
		bufferDesc.Usage = .StorageRead | .CopyDst;
		bufferDesc.Memory = .CpuToGpu;
		bufferDesc.Label = "terrain.dummyTileScales";
		if (!(mDevice.CreateBuffer(bufferDesc) case .Ok(let buffer)))
			return .Err;
		mDummyTileBuffer = buffer;

		let mapped = mDevice.Map(mDummyTileBuffer);
		if (mapped != null)
		{
			float one = 1.0f;
			Internal.MemCpy(mapped, &one, sizeof(float));
			mDevice.Unmap(mDummyTileBuffer);
		}

		return .Ok;
	}

	private Result<void> CreateFallback(StringView label, TextureFormat format, bool array,
		ref TextureHandle outTexture, ref TextureViewHandle outView)
	{
		var textureDesc = TextureDesc();
		textureDesc.Format = format;
		textureDesc.Width = 1;
		textureDesc.Height = 1;
		textureDesc.ArrayLayerCount = 1;
		textureDesc.Usage = .Sampled | .CopyDst;
		textureDesc.Label = label;
		if (!(mDevice.CreateTexture(textureDesc) case .Ok(let texture)))
			return .Err;
		outTexture = texture;

		var viewDesc = TextureViewDesc();
		viewDesc.Format = format;
		viewDesc.Dimension = array ? .Texture2DArray : .Texture2D;
		viewDesc.ArrayLayerCount = 1;
		if (!(mDevice.CreateTextureView(texture, viewDesc) case .Ok(let view)))
			return .Err;
		outView = view;

		return .Ok;
	}

	private void UploadFallbackPixels()
	{
		let queue = mDevice.GetQueue(.Graphics);
		if (queue == null)
			return;

		if (!(queue.CreateTransferBatch() case .Ok(var batch)))
			return;

		var layout = TextureDataLayout();
		layout.BytesPerRow = 4;
		layout.RowsPerImage = 1;

		uint8[4] white = .(255, 255, 255, 255);
		uint8[4] zero = .(0, 0, 0, 0);
		// Tangent space plus Z.
		uint8[4] flatNormal = .(128, 128, 255, 255);
		// Occlusion one, roughness one, metallic nought.
		uint8[4] defaultOrm = .(255, 255, 0, 255);
		// A height of a half, read from the red channel.
		uint8[4] midHeight = .(128, 128, 128, 255);
		// Full coverage, read the same way.
		uint8[4] opaqueMask = .(255, 255, 255, 255);

		Write(batch, mWhiteTexture, ref white, layout);
		Write(batch, mZeroWeightTexture, ref zero, layout);
		Write(batch, mZeroIndexTexture, ref zero, layout);
		Write(batch, mWhiteArrayTexture, ref white, layout);
		Write(batch, mFlatNormalTexture, ref flatNormal, layout);
		Write(batch, mFlatNormalArrayTexture, ref flatNormal, layout);
		Write(batch, mDefaultOrmTexture, ref defaultOrm, layout);
		Write(batch, mDefaultOrmArrayTexture, ref defaultOrm, layout);
		Write(batch, mMidHeightTexture, ref midHeight, layout);
		Write(batch, mMidHeightArrayTexture, ref midHeight, layout);
		Write(batch, mOpaqueMaskArrayTexture, ref opaqueMask, layout);

		batch.Submit().IgnoreError();
		queue.DestroyTransferBatch(ref batch);
	}

	private static void Write(ITransferBatch batch, TextureHandle texture, ref uint8[4] pixel,
		TextureDataLayout layout)
	{
		if (!texture.IsValid)
			return;

		batch.WriteTexture(texture, .(&pixel[0], 4), layout, .(1, 1, 1));
	}

	// ==================== Teardown ====================

	private void Shutdown()
	{
		for (var pair in mHeightBindGroups)
		{
			var group = pair.value.BindGroup;
			if (group.IsValid)
				mDevice.DestroyBindGroup(ref group);
		}
		mHeightBindGroups.Clear();

		for (var pair in mHeightHoleBindGroups)
		{
			var group = pair.value.BindGroup;
			if (group.IsValid)
				mDevice.DestroyBindGroup(ref group);
		}
		mHeightHoleBindGroups.Clear();

		for (var pair in mMaterialBindGroups)
		{
			var group = pair.value.BindGroup;
			if (group.IsValid)
				mDevice.DestroyBindGroup(ref group);
		}
		mMaterialBindGroups.Clear();

		if (mViewBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mViewBindGroup);
		if (mDepthViewBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mDepthViewBindGroup);
		if (mChunkBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mChunkBindGroup);

		if (mColorPso.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref mColorPso.Pso);
		if (mHoleColorPso.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref mHoleColorPso.Pso);
		for (int i < mDepthPso.Count)
		{
			if (mDepthPso[i].Pso.IsValid)
				mDevice.DestroyRenderPipeline(ref mDepthPso[i].Pso);
			if (mHoleDepthPso[i].Pso.IsValid)
				mDevice.DestroyRenderPipeline(ref mHoleDepthPso[i].Pso);
		}
		if (mPickPso.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref mPickPso.Pso);
		if (mHolePickPso.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref mHolePickPso.Pso);

		for (int i < mLodMeshes.Count)
		{
			if (mLodMeshes[i].IndexBuffer.IsValid)
				mDevice.DestroyBuffer(ref mLodMeshes[i].IndexBuffer);
		}
		if (mGridVertexBuffer.IsValid)
			mDevice.DestroyBuffer(ref mGridVertexBuffer);

		if (mDummyShadowView.IsValid)
			mDevice.DestroyTextureView(ref mDummyShadowView);
		if (mDummyShadowTexture.IsValid)
			mDevice.DestroyTexture(ref mDummyShadowTexture);
		if (mShadowSampler.IsValid)
			mDevice.DestroySampler(ref mShadowSampler);
		mActiveShadowView = .Invalid;

		DestroyFallback(ref mWhiteTexture, ref mWhiteView);
		DestroyFallback(ref mZeroWeightTexture, ref mZeroWeightView);
		DestroyFallback(ref mZeroIndexTexture, ref mZeroIndexView);
		DestroyFallback(ref mWhiteArrayTexture, ref mWhiteArrayView);
		DestroyFallback(ref mFlatNormalTexture, ref mFlatNormalView);
		DestroyFallback(ref mFlatNormalArrayTexture, ref mFlatNormalArrayView);
		DestroyFallback(ref mDefaultOrmTexture, ref mDefaultOrmView);
		DestroyFallback(ref mDefaultOrmArrayTexture, ref mDefaultOrmArrayView);
		DestroyFallback(ref mMidHeightTexture, ref mMidHeightView);
		DestroyFallback(ref mMidHeightArrayTexture, ref mMidHeightArrayView);
		DestroyFallback(ref mOpaqueMaskArrayTexture, ref mOpaqueMaskArrayView);

		if (mDummyTileBuffer.IsValid)
			mDevice.DestroyBuffer(ref mDummyTileBuffer);
		if (mAlbedoSampler.IsValid)
			mDevice.DestroySampler(ref mAlbedoSampler);
		if (mHoleSampler.IsValid)
			mDevice.DestroySampler(ref mHoleSampler);

		if (mDepthPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mDepthPipelineLayout);
		if (mHoleDepthPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mHoleDepthPipelineLayout);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mHolePipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mHolePipelineLayout);

		if (mMaterialLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mMaterialLayout);
		if (mHeightLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mHeightLayout);
		if (mHeightHoleLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mHeightHoleLayout);
		if (mChunkLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mChunkLayout);
		if (mViewLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mViewLayout);
	}

	private void DestroyFallback(ref TextureHandle texture, ref TextureViewHandle view)
	{
		if (view.IsValid)
			mDevice.DestroyTextureView(ref view);
		if (texture.IsValid)
			mDevice.DestroyTexture(ref texture);
	}
}
