using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.Shaders;

namespace Particles;

/// Draws particles: batched billboards, and trail ribbons.
///
/// Both kinds ride ONE renderer id and are told apart by their kind, which is what keeps a
/// second copy of this whole pipeline set from existing for what is a branch.
///
/// Particles register for the TRANSPARENT category, so they interleave with transparent meshes
/// by depth in the blended forward pass: depth tested against the scene but never written, and
/// never culled. A system that distorts rides the DISTORTION category instead: its draws write
/// how far to move the picture behind them.
///
/// A BATCH is one draw item holding many instances, unlike the sprite path's item per sprite.
/// A particle count would otherwise flood the draw list's sort.
class ParticleRenderer : Renderer
{
	/// The view ring's start; it grows to the views a frame has.
	private const uint32 cMinViews = 8;
	/// Two matrices and a vector, padded up to the dynamic uniform alignment.
	private const uint64 cViewSlotSize = 256;
	/// The identity index buffer's cap, which is the largest single ribbon.
	private const uint32 cTrailMaxIndices = 262144;
	/// The soft dot's edge, in pixels.
	private const uint32 cDotSize = 64;
	private static uint16[2] sCategories = .(RenderCategories.Transparent, RenderCategories.Distortion);

	private IDevice mDevice;
	private ShaderSystem mShaders;

	private DynamicUniformRing mInstanceRing ~ delete _;
	private DynamicUniformRing mTrailRing ~ delete _;
	/// A distorting ribbon's settings, per frame.
	private DynamicUniformRing mTrailDistortionRing ~ delete _;
	private ViewUniformRing mViewRing ~ delete _;

	private BindGroupLayoutHandle mViewLayout = .Invalid;
	private BindGroupLayoutHandle mTexLayout = .Invalid;
	private BindGroupLayoutHandle mDepthLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private PipelineLayoutHandle mTrailPipelineLayout = .Invalid;
	private SamplerHandle mSampler = .Invalid;
	private BufferHandle mIndexBuffer = .Invalid;
	private BufferHandle mTrailIndexBuffer = .Invalid;

	/// The fallback: a soft radial dot, so an untextured particle reads as a glowing spark
	/// rather than a hard square.
	private TextureHandle mWhiteTexture = .Invalid;
	private TextureViewHandle mWhiteView = .Invalid;

	private BindGroupHandle mViewBindGroup = .Invalid;
	private uint32 mViewBindGroupGeneration = 0xFFFFFFFF;

	/// Keyed by the view's handle, which never names another view once its own is destroyed. A
	/// destroyed view's group goes when the next group is made (DropGroupsOfDestroyedViews).
	private Dictionary<TextureViewHandle, BindGroupHandle> mTexBindGroups = new .() ~ delete _;
	/// This frame's scene depth groups.
	private List<BindGroupHandle> mDepthGroups = new .() ~ delete _;

	/// One per blend mode and colour format (PipelineSlot).
	private List<ParticlePipelineEntry> mBillboard = new .() ~ delete _;
	/// The ribbons' pipelines, as mBillboard.
	private List<ParticlePipelineEntry> mTrail = new .() ~ delete _;

	private TextureFormat mDepthFormat = .Depth32Float;

	// The ring sizing: a batch is one ITEM holding many INSTANCES, and every system allocates
	// from the one ring within a frame, since the cursor only resets at the frame's end. So
	// the size follows the frame's SUM rather than its largest single system, or the systems
	// later in the sorted list fail to allocate and simply vanish.
	private uint32 mFrameInstances = 0;
	private uint32 mFrameTrailVertices = 0;
	private uint32 mMaxInstancesSeen = 0;
	private uint32 mMaxTrailVerticesSeen = 0;
	/// Distorting ribbons drawn this frame, and the most a frame has drawn, which sizes their ring.
	private uint32 mFrameDistortingTrails = 0;
	private uint32 mMaxDistortingTrailsSeen = 0;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;

		mInstanceRing = new .(device, framesInFlight, sizeof(ParticleBillboardInstance),
			.Vertex | .CopyDst, "particle.instances");
		mTrailRing = new .(device, framesInFlight, sizeof(TrailVertex),
			.Vertex | .CopyDst, "particle.trailverts");
		mTrailDistortionRing = new .(device, framesInFlight, sizeof(TrailDistortion),
			.Vertex | .CopyDst, "particle.traildistortion");
		mViewRing = new .(device, framesInFlight, cViewSlotSize, cMinViews, "particle.view");
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// Group nought is the view's constants at a dynamic offset, group one the texture and
		// its sampler, and group two the opaque scene depth the soft fade reads.
		var viewEntry = BindGroupLayoutEntry.UniformBuffer(0, .Vertex | .Fragment);
		viewEntry.HasDynamicOffset = true;

		var viewLayoutDesc = BindGroupLayoutDesc();
		viewLayoutDesc.Entries = .(&viewEntry, 1);
		if (!(mDevice.CreateBindGroupLayout(viewLayoutDesc) case .Ok(let viewLayout)))
			return .Err;
		mViewLayout = viewLayout;

		var texEntries = BindGroupLayoutEntry[2](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var texLayoutDesc = BindGroupLayoutDesc();
		texLayoutDesc.Entries = .(&texEntries[0], 2);
		if (!(mDevice.CreateBindGroupLayout(texLayoutDesc) case .Ok(let texLayout)))
			return .Err;
		mTexLayout = texLayout;

		var depthEntry = BindGroupLayoutEntry.SampledTexture(0, .Fragment);
		// The DEPTH view is read as data rather than filtered. The web backend needs saying
		// so; the others ignore it.
		depthEntry.TextureSampleType = .UnfilterableFloat;

		var depthLayoutDesc = BindGroupLayoutDesc();
		depthLayoutDesc.Entries = .(&depthEntry, 1);
		if (!(mDevice.CreateBindGroupLayout(depthLayoutDesc) case .Ok(let depthLayout)))
			return .Err;
		mDepthLayout = depthLayout;

		var layouts = BindGroupLayoutHandle[3](mViewLayout, mTexLayout, mDepthLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 3);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		// The ribbons carry no depth set, so they get their own two group layout.
		var trailLayouts = BindGroupLayoutHandle[2](mViewLayout, mTexLayout);
		var trailLayoutDesc = PipelineLayoutDesc();
		trailLayoutDesc.BindGroupLayouts = .(&trailLayouts[0], 2);
		if (!(mDevice.CreatePipelineLayout(trailLayoutDesc) case .Ok(let trailPipelineLayout)))
			return .Err;
		mTrailPipelineLayout = trailPipelineLayout;

		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Linear;
		samplerDesc.MagFilter = .Linear;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mSampler = sampler;

		if (CreateQuadIndices() case .Err)
			return .Err;
		if (CreateTrailIndices() case .Err)
			return .Err;
		if (CreateSoftDot() case .Err)
			return .Err;

		return .Ok;
	}

	public override Span<uint16> SupportedCategories => .(&sCategories[0], 2);

	public override void PrepareFrame(uint32 maxDraws, uint32 frameIndex)
	{
		// Rounded up in chunks. A frame that needs more than this grows the ring before its first
		// write (Resolve's MakeRoom).
		const uint32 cChunk = 8192;
		let want = (uint32)Math.Max(maxDraws, ((mMaxInstancesSeen + cChunk - 1) / cChunk) * cChunk);
		mInstanceRing.Reserve((want == 0) ? 1 : want);

		let trailWant = ((mMaxTrailVerticesSeen + cChunk - 1) / cChunk) * cChunk;
		mTrailRing.Reserve((trailWant == 0) ? 1 : (uint32)trailWant);
		mTrailDistortionRing.Reserve(Math.Max(mMaxDistortingTrailsSeen, 1));

		mInstanceRing.BeginFrame(frameIndex);
		mTrailRing.BeginFrame(frameIndex);
		mTrailDistortionRing.BeginFrame(frameIndex);
		// A slot per view, grown to the views a frame has.
		mViewRing.BeginFrame(frameIndex);

		mFrameInstances = 0;
		mFrameTrailVertices = 0;
		mFrameDistortingTrails = 0;

		// Last frame's scene depth groups: the device keeps them while that frame runs.
		for (var group in ref mDepthGroups)
			mDevice.DestroyBindGroup(ref group);
		mDepthGroups.Clear();
	}

	public override void Resolve(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		if (items.IsEmpty)
			return;

		// Match the blended pass's own depth attachment, which the pipeline must agree with.
		mDepthFormat = context.DepthFormat;

		let viewBindGroup = EnsureViewBindGroup();
		if (!viewBindGroup.IsValid)
			return;

		let projection = (context.View != null) ? context.View.Camera.Projection : Float4x4.Identity();

		var viewUniforms = GpuParticleView();
		viewUniforms.ViewProj = context.ViewProj;
		viewUniforms.View = context.ViewMatrix;
		// The projection's depth terms (M[2][3] is nought for an orthographic projection, which the
		// shader linearizes as such).
		viewUniforms.ProjZScale = projection.M[2][2];
		viewUniforms.ProjZOffset = projection.M[3][2];
		viewUniforms.ProjWScale = projection.M[2][3];
		// Once a frame per view, however many runs it resolves.
		uint32 viewOffset = 0;
		if (!mViewRing.SlotFor(&viewUniforms, (uint32)sizeof(GpuParticleView), out viewOffset))
			return;

		// The scene depth the soft fade reads. The transparent pass hands over the opaque
		// depth already in a readable state; with none, the fallback stands in so the set is
		// still complete and the shader simply finds nothing to fade against.
		let depthBindGroup = AcquireDepthBindGroup((context.SceneDepthView.IsValid)
			? context.SceneDepthView : mWhiteView);
		if (!depthBindGroup.IsValid)
			return;

		// Room for this view's instances and trail vertices before the first write: the rings
		// are sized from earlier frames, so the frame a scene first shows (or grows) its
		// particles would otherwise lose them while the rings catch up. Only a ring nothing has
		// written this frame can grow (a second view's need waits for the next frame).
		{
			uint32 instances = 0;
			uint32 trailVertices = 0;
			uint32 distortingTrails = 0;
			for (let item in items)
			{
				let data = (ParticleRenderDataBase)item.Data;
				if (data.ParticleKind == 1)
				{
					let trail = (ParticleTrailRenderData)data;
					trailVertices += Math.Min(trail.VertexCount, cTrailMaxIndices);
					distortingTrails += (trail.Blend == .Distortion) ? 1 : 0;
				}
				else
					instances += ((ParticleBillboardRenderData)data).Count;
			}
			const uint32 cChunk = 8192;
			if (instances > 0)
				mInstanceRing.MakeRoom(((instances + cChunk - 1) / cChunk) * cChunk);
			if (trailVertices > 0)
				mTrailRing.MakeRoom(((trailVertices + cChunk - 1) / cChunk) * cChunk);
			if (distortingTrails > 0)
				mTrailDistortionRing.MakeRoom(distortingTrails);
		}

		var i = 0;
		while (i < items.Length)
		{
			let head = (ParticleRenderDataBase)items[i].Data;

			if (head.ParticleKind == 1)
			{
				EmitTrailDraw(context, (ParticleTrailRenderData)head, viewBindGroup, viewOffset,
					outDraws);
				i++;
				continue;
			}

			// Consecutive billboards sharing a texture and a blend mode fuse into one
			// instanced draw.
			let batch = (ParticleBillboardRenderData)head;
			var j = i + 1;
			var total = batch.Count;
			while (j < items.Length)
			{
				let next = (ParticleRenderDataBase)items[j].Data;
				if (next.ParticleKind != 0)
					break;

				let candidate = (ParticleBillboardRenderData)next;
				if ((candidate.Texture !== batch.Texture) || (candidate.Blend != batch.Blend))
					break;

				total += candidate.Count;
				j++;
			}

			if (total > 0)
				EmitBillboardDraw(context, items, i, j, total, batch, viewBindGroup, viewOffset,
					depthBindGroup, outDraws);

			i = j;
		}
	}

	public override void FinishFrame()
	{
		mMaxInstancesSeen = Math.Max(mMaxInstancesSeen, mFrameInstances);
		mMaxTrailVerticesSeen = Math.Max(mMaxTrailVerticesSeen, mFrameTrailVertices);
		mMaxDistortingTrailsSeen = Math.Max(mMaxDistortingTrailsSeen, mFrameDistortingTrails);

		mInstanceRing.EndFrame();
		mTrailRing.EndFrame();
		mTrailDistortionRing.EndFrame();
		mViewRing.EndFrame();
	}

	/// View slots the ring holds per frame, and those this frame took.
	public uint32 ViewSlotsPerFrame => mViewRing.SlotsPerFrame;
	public uint32 ViewSlotsUsed => mViewRing.FrameSlots;

	private void EmitBillboardDraw(RenderRecordContext context, Span<DrawItem> items, int first,
		int last, uint32 total, ParticleBillboardRenderData head, BindGroupHandle viewBindGroup,
		uint32 viewOffset, BindGroupHandle depthBindGroup, List<ResolvedDraw> outDraws)
	{
		// The frame's SUM is what sizes the ring next frame.
		mFrameInstances += total;

		let range = mInstanceRing.AllocateRange(total);
		if (!range.Ok)
			return;

		var destination = (ParticleBillboardInstance*)range.Ptr;
		uint32 written = 0;
		for (int k = first; k < last; k++)
		{
			let batch = (ParticleBillboardRenderData)items[k].Data;
			if ((batch.Count == 0) || (batch.Instances == null))
				continue;

			Internal.MemCpy(destination + written, batch.Instances,
				(int)batch.Count * sizeof(ParticleBillboardInstance));
			if (batch.Blend == .Distortion)
				FillDistortion(destination + written, batch.Count, batch.Distortion, context.TimeSeconds);
			written += batch.Count;
		}

		if (written == 0)
			return;

		let pso = EnsurePipeline(context.ColorFormat, head.Blend, Encodes(context, head.Blend));
		let texBindGroup = EnsureTextureBindGroup((head.Texture.IsValid) ? head.Texture
			: mWhiteView);
		if ((!pso.IsValid) || (!texBindGroup.IsValid))
			return;

		var draw = ResolvedDraw();
		draw.Pso = pso;
		draw.ViewSet = viewBindGroup;
		draw.ViewDynamic = true;
		draw.ViewOffset = viewOffset;
		draw.DrawSet = texBindGroup;
		draw.MaterialSet = depthBindGroup;
		draw.VertexBuffer0 = mInstanceRing.Buffer;
		draw.VertexOffset0 = range.ByteOffset;
		draw.IndexBuffer = mIndexBuffer;
		draw.IndexFormat = .UInt16;
		draw.IndexCount = 6;
		draw.InstanceCount = written;
		outDraws.Add(draw);
	}

	/// One system's ribbon: upload its already oriented vertices and draw them as a triangle
	/// list through the identity index buffer, a resolved draw always being indexed.
	private void EmitTrailDraw(RenderRecordContext context, ParticleTrailRenderData batch,
		BindGroupHandle viewBindGroup, uint32 viewOffset, List<ResolvedDraw> outDraws)
	{
		if ((batch.VertexCount == 0) || (batch.Vertices == null))
			return;

		let count = (uint32)Math.Min(batch.VertexCount, cTrailMaxIndices);
		mFrameTrailVertices += count;

		let range = mTrailRing.AllocateRange(count);
		if (!range.Ok)
			return;

		Internal.MemCpy(range.Ptr, batch.Vertices, (int)count * sizeof(TrailVertex));

		let pso = EnsureTrailPipeline(context.ColorFormat, batch.Blend, Encodes(context, batch.Blend));
		let texBindGroup = EnsureTextureBindGroup((batch.Texture.IsValid) ? batch.Texture
			: mWhiteView);
		if ((!pso.IsValid) || (!texBindGroup.IsValid))
			return;

		var draw = ResolvedDraw();
		draw.Pso = pso;
		draw.ViewSet = viewBindGroup;
		draw.ViewDynamic = true;
		draw.ViewOffset = viewOffset;
		draw.DrawSet = texBindGroup;
		draw.VertexBuffer0 = mTrailRing.Buffer;
		draw.VertexOffset0 = range.ByteOffset;
		draw.IndexBuffer = mTrailIndexBuffer;
		draw.IndexFormat = .UInt32;
		draw.IndexCount = count;
		draw.InstanceCount = 1;

		// A distorting ribbon's settings ride a second stream at the instance rate, read once by
		// its single instance.
		if (batch.Blend == .Distortion)
		{
			mFrameDistortingTrails++;
			let settings = mTrailDistortionRing.AllocateRange(1);
			if (!settings.Ok)
				return;
			var distortion = TrailDistortion();
			distortion.Strength = batch.Distortion.Strength;
			distortion.Slid = batch.Distortion.SlidAt(context.TimeSeconds);
			Internal.MemCpy(settings.Ptr, &distortion, sizeof(TrailDistortion));
			draw.VertexBuffer1 = mTrailDistortionRing.Buffer;
			draw.VertexOffset1 = settings.ByteOffset;
		}
		outDraws.Add(draw);
	}

	private BindGroupHandle EnsureViewBindGroup()
	{
		let generation = mViewRing.Generation;
		if ((mViewBindGroup.IsValid) && (mViewBindGroupGeneration == generation))
			return mViewBindGroup;

		// The ring grew: a frame in flight may still use the old group, which the device keeps.
		if (mViewBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mViewBindGroup);

		if (!mViewRing.Buffer.IsValid)
			return .Invalid;

		var entry = BindGroupEntry.BufferEntry(mViewRing.Buffer, 0, cViewSlotSize);
		var desc = BindGroupDesc();
		desc.Layout = mViewLayout;
		desc.Entries = .(&entry, 1);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mViewBindGroup = bindGroup;
		mViewBindGroupGeneration = generation;
		return mViewBindGroup;
	}

	/// A FRESH group over the scene depth each resolve, destroyed at the next frame's start
	/// (the device keeps it while this frame runs). One group a resolve is cheap.
	private BindGroupHandle AcquireDepthBindGroup(TextureViewHandle depth)
	{
		if (!depth.IsValid)
			return .Invalid;

		var entry = BindGroupEntry.TextureEntry(depth);
		var desc = BindGroupDesc();
		desc.Layout = mDepthLayout;
		desc.Entries = .(&entry, 1);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mDepthGroups.Add(bindGroup);
		return bindGroup;
	}

	private BindGroupHandle EnsureTextureBindGroup(TextureViewHandle texture)
	{
		if (!texture.IsValid)
			return .Invalid;

		if (mTexBindGroups.TryGetValue(texture, let found))
			return found;

		var entries = BindGroupEntry[2](BindGroupEntry.TextureEntry(texture),
			BindGroupEntry.SamplerEntry(mSampler));
		var desc = BindGroupDesc();
		desc.Layout = mTexLayout;
		desc.Entries = .(&entries[0], 2);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		BindGroups.DropGroupsOfDestroyedViews(mDevice, mTexBindGroups);
		mTexBindGroups[texture] = bindGroup;
		return bindGroup;
	}

	/// Additive weights the source by its alpha (AlphaAdditive) rather than adding it plainly: an
	/// un premultiplied soft dot still reads as a glow instead of blowing out.
	private static BlendState BlendFor(ParticleBlendMode mode)
	{
		switch (mode)
		{
		case .Additive: return BlendState.AlphaAdditive;
		case .Premultiplied: return BlendState.PremultipliedAlpha;
		case .Multiply: return BlendState.Multiply;
		// Offsets add, so overlapping distortions sum in any order; the alpha keeps the nearest
		// one's depth.
		case .Distortion: return BlendState.AdditiveMaxAlpha;
		default: return BlendState.AlphaBlend;
		}
	}

	/// The pixel shader a blend mode draws with: multiply has its own, which leaves the scene alone
	/// where the particle is clear (the Multiply blend multiplies by whatever it outputs),
	/// distortion has its own, which writes an offset rather than a colour, and premultiplied has
	/// its own, which encodes the colour rather than the colour times its alpha when the pass
	/// blends encoded.
	private static StringView PixelShaderFor(bool trail, ParticleBlendMode mode)
	{
		switch (mode)
		{
		case .Multiply: return trail ? "particletrail_multiply" : "particle_multiply";
		case .Premultiplied: return trail ? "particletrail_premultiplied" : "particle_premultiplied";
		case .Distortion: return trail ? "particletrail_distortion" : "particle_distortion";
		default: return trail ? "particletrail" : "particle";
		}
	}

	/// The vertex stage a blend mode draws with: distortion's hands its pixel shader what it needs
	/// to measure an offset on the screen.
	private static StringView VertexShaderFor(bool trail, ParticleBlendMode mode)
	{
		if (mode == .Distortion)
			return trail ? "particletrail_distortion" : "particle_distortion";
		return trail ? "particletrail" : "particle";
	}

	/// Writes a system's distortion into its instances as they go up, each system's own, so
	/// distorting systems sharing a texture still draw together.
	private static void FillDistortion(ParticleBillboardInstance* run, uint32 count, Distortion distortion,
		float seconds)
	{
		let shape = (float)(uint32)distortion.Shape;
		let slid = distortion.SlidAt(seconds);
		for (uint32 n < count)
		{
			var instance = ref run[n];
			instance.DistortionShape = shape;
			instance.DistortionScroll = slid;
			instance.DistortionStrength = distortion.Strength;
			instance.DistortionRadius = distortion.Radius;
			instance.DistortionWidth = distortion.Width;
		}
	}

	private static StringView BlendLabel(ParticleBlendMode mode)
	{
		switch (mode)
		{
		case .Additive: return "particle.additive";
		case .Premultiplied: return "particle.premultiplied";
		case .Multiply: return "particle.multiply";
		case .Distortion: return "particle.distortion";
		default: return "particle.alpha";
		}
	}

	/// Whether a draw writes encoded colour: in a pass that blends encoded, every mode but
	/// distortion, whose offsets are not a colour.
	private static bool Encodes(RenderRecordContext context, ParticleBlendMode mode) =>
		context.EncodedTarget && (mode != .Distortion);

	private RenderPipelineHandle EnsurePipeline(TextureFormat colorFormat, ParticleBlendMode mode, bool encoded)
	{
		var entry = ref PipelineSlot(mBillboard, colorFormat, mode, encoded);
		let vertexShader = VertexShaderFor(false, mode);
		let pixelShader = PixelShaderFor(false, mode);
		// A reload of either stage bumps the version, which is what rebuilds a stale pipeline.
		let shaderVersion = mShaders.Version(vertexShader) + mShaders.Version(pixelShader);
		if ((entry.Pso.IsValid) && (entry.ShaderVersion == shaderVersion))
			return entry.Pso;

		if (entry.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.Pso);

		let vs = mShaders.GetVariant(vertexShader, .Vertex, .None);
		let ps = mShaders.GetVariant(pixelShader, .Fragment, encoded ? .EncodedOutput : .None);
		if ((!vs.IsValid) || (!ps.IsValid))
			return .Invalid;

		// Seven float4s, each carrying four of ParticleBillboardInstance's named fields (its layout
		// test); particle_common.hlsli unpacks them by name.
		var attributes = VertexAttribute[7](
			.(.Float32x4, 0, 0),
			.(.Float32x4, 16, 1),
			.(.Float32x4, 32, 2),
			.(.Float32x4, 48, 3),
			.(.Float32x4, 64, 4),
			.(.Float32x4, 80, 5),
			.(.Float32x4, 96, 6));

		var layout = VertexBufferLayout();
		layout.Stride = sizeof(ParticleBillboardInstance);
		layout.StepMode = .Instance;
		layout.Attributes = .(&attributes[0], 7);

		let pso = CreatePipeline(mPipelineLayout, vs, ps, &layout, 1, colorFormat, mode);
		if (!pso.IsValid)
			return .Invalid;

		entry.Pso = pso;
		entry.ShaderVersion = shaderVersion;
		return pso;
	}

	/// The pipeline slot for a blend mode drawing into a colour format, encoded or not, made empty
	/// the first time. One per format, not one rebuilt when the format changes: an effect drawn before
	/// tonemap (the HDR colour) and one after it (the target's) in the same frame each keep
	/// theirs, and a pipeline an earlier pass recorded is never destroyed under it.
	private static ref ParticlePipelineEntry PipelineSlot(List<ParticlePipelineEntry> slots, TextureFormat colorFormat,
		ParticleBlendMode mode, bool encoded)
	{
		for (int i < slots.Count)
		{
			if ((slots[i].Format == colorFormat) && (slots[i].Mode == mode) && (slots[i].Encoded == encoded))
				return ref slots[i];
		}
		var fresh = ParticlePipelineEntry();
		fresh.Format = colorFormat;
		fresh.Mode = mode;
		fresh.Encoded = encoded;
		slots.Add(fresh);
		return ref slots[slots.Count - 1];
	}

	private RenderPipelineHandle EnsureTrailPipeline(TextureFormat colorFormat, ParticleBlendMode mode,
		bool encoded)
	{
		var entry = ref PipelineSlot(mTrail, colorFormat, mode, encoded);
		let vertexShader = VertexShaderFor(true, mode);
		let pixelShader = PixelShaderFor(true, mode);
		// A reload of either stage rebuilds.
		let shaderVersion = mShaders.Version(vertexShader) + mShaders.Version(pixelShader);
		if ((entry.Pso.IsValid) && (entry.ShaderVersion == shaderVersion))
			return entry.Pso;

		if (entry.Pso.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.Pso);

		let vs = mShaders.GetVariant(vertexShader, .Vertex, .None);
		let ps = mShaders.GetVariant(pixelShader, .Fragment, encoded ? .EncodedOutput : .None);
		if ((!vs.IsValid) || (!ps.IsValid))
			return .Invalid;

		var attributes = VertexAttribute[3](
			.(.Float32x3, 0, 0),
			.(.Float32x2, 12, 1),
			.(.Float32x4, 20, 2));

		var buffers = VertexBufferLayout[2]();
		buffers[0].Stride = sizeof(TrailVertex);
		buffers[0].StepMode = .Vertex;
		buffers[0].Attributes = .(&attributes[0], 3);
		// A distorting ribbon's settings, at the instance rate (TrailDistortion).
		var distortionAttributes = VertexAttribute[1](.(.Float32x4, 0, 3));
		buffers[1].Stride = sizeof(TrailDistortion);
		buffers[1].StepMode = .Instance;
		buffers[1].Attributes = .(&distortionAttributes[0], 1);
		let bufferCount = (mode == .Distortion) ? 2 : 1;

		let pso = CreatePipeline(mTrailPipelineLayout, vs, ps, &buffers[0], bufferCount, colorFormat, mode);
		if (!pso.IsValid)
			return .Invalid;

		entry.Pso = pso;
		entry.ShaderVersion = shaderVersion;
		return pso;
	}

	/// What both pipelines share: blended, depth tested against the scene but never writing to
	/// it, and never culled.
	private RenderPipelineHandle CreatePipeline(PipelineLayoutHandle pipelineLayout, ShaderModuleHandle vs,
		ShaderModuleHandle ps, VertexBufferLayout* vertexLayouts, int vertexLayoutCount,
		TextureFormat colorFormat, ParticleBlendMode mode)
	{
		var target = ColorTargetState();
		target.Format = colorFormat;
		target.Blend = BlendFor(mode);

		var fragment = FragmentState();
		fragment.Shader = .(ps, .Fragment);
		fragment.Targets = .(&target, 1);

		var depthStencil = DepthStencilState();
		depthStencil.Format = mDepthFormat;
		depthStencil.DepthTestEnabled = true;
		depthStencil.DepthWriteEnabled = false;
		depthStencil.DepthCompare = Depth.NearerOrEqual;

		var desc = RenderPipelineDesc();
		desc.Layout = pipelineLayout;
		desc.Vertex.Shader = .(vs, .Vertex);
		desc.Vertex.Buffers = .(vertexLayouts, vertexLayoutCount);
		desc.Fragment = fragment;
		desc.DepthStencil = depthStencil;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = BlendLabel(mode);

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pso)))
			return .Invalid;
		return pso;
	}

	/// Six indices, so the shader generated quad draws through an indexed draw.
	private Result<void> CreateQuadIndices()
	{
		var indices = uint16[6](0, 1, 2, 3, 4, 5);

		var desc = BufferDesc();
		desc.Size = sizeof(uint16) * 6;
		desc.Usage = .Index | .CopyDst;
		desc.Memory = .CpuToGpu;
		desc.Label = "particle.indices";
		if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
			return .Err;
		mIndexBuffer = buffer;

		let mapped = mDevice.Map(mIndexBuffer);
		if (mapped != null)
		{
			Internal.MemCpy(mapped, &indices[0], sizeof(uint16) * 6);
			mDevice.Unmap(mIndexBuffer);
		}
		return .Ok;
	}

	/// An IDENTITY index buffer, which is what lets a ribbon's triangle list go through the
	/// indexed draw a resolved draw always is.
	private Result<void> CreateTrailIndices()
	{
		var desc = BufferDesc();
		desc.Size = (uint64)cTrailMaxIndices * sizeof(uint32);
		desc.Usage = .Index | .CopyDst;
		desc.Memory = .CpuToGpu;
		desc.Label = "particle.trailindices";
		if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
			return .Err;
		mTrailIndexBuffer = buffer;

		let mapped = mDevice.Map(mTrailIndexBuffer);
		if (mapped != null)
		{
			var indices = (uint32*)mapped;
			for (uint32 k < cTrailMaxIndices)
				indices[k] = k;
			mDevice.Unmap(mTrailIndexBuffer);
		}
		return .Ok;
	}

	/// The default texture: white with a squared falloff to the edge, generated once. A
	/// component can still supply its own atlas over it.
	private Result<void> CreateSoftDot()
	{
		let pixels = scope uint8[cDotSize * cDotSize * 4];
		for (uint32 y < cDotSize)
		{
			for (uint32 x < cDotSize)
			{
				let fx = ((float)x + 0.5f) / cDotSize * 2.0f - 1.0f;
				let fy = ((float)y + 0.5f) / cDotSize * 2.0f - 1.0f;
				// Nought at the centre through one at the edge.
				let distance = Math.Sqrt(fx * fx + fy * fy);
				var alpha = 1.0f - distance;
				alpha = (alpha < 0.0f) ? 0.0f : alpha * alpha;

				let i = (int)(y * cDotSize + x) * 4;
				pixels[i + 0] = 255;
				pixels[i + 1] = 255;
				pixels[i + 2] = 255;
				pixels[i + 3] = (uint8)(alpha * 255.0f);
			}
		}

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8Unorm;
		textureDesc.Width = cDotSize;
		textureDesc.Height = cDotSize;
		textureDesc.Usage = .Sampled | .CopyDst;
		textureDesc.Label = "particle.softdot";
		if (!(mDevice.CreateTexture(textureDesc) case .Ok(let texture)))
			return .Err;
		mWhiteTexture = texture;

		var viewDesc = TextureViewDesc();
		viewDesc.Format = .RGBA8Unorm;
		viewDesc.Dimension = .Texture2D;
		if (!(mDevice.CreateTextureView(mWhiteTexture, viewDesc) case .Ok(let view)))
			return .Err;
		mWhiteView = view;

		let queue = mDevice.GetQueue(.Graphics);
		if (queue == null)
			return .Ok;

		if (queue.CreateTransferBatch() case .Ok(var batch))
		{
			var layout = TextureDataLayout();
			layout.BytesPerRow = cDotSize * 4;
			layout.RowsPerImage = cDotSize;
			batch.WriteTexture(mWhiteTexture, pixels, layout, .(cDotSize, cDotSize, 1));
			batch.Submit().IgnoreError();
			queue.DestroyTransferBatch(ref batch);
		}
		return .Ok;
	}

	private void Shutdown()
	{
		for (var pair in mTexBindGroups)
		{
			var bindGroup = pair.value;
			if (bindGroup.IsValid)
				mDevice.DestroyBindGroup(ref bindGroup);
		}
		mTexBindGroups.Clear();

		for (var group in ref mDepthGroups)
			mDevice.DestroyBindGroup(ref group);
		mDepthGroups.Clear();

		if (mViewBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mViewBindGroup);

		for (int i = 0; i < mBillboard.Count; i++)
		{
			if (mBillboard[i].Pso.IsValid)
				mDevice.DestroyRenderPipeline(ref mBillboard[i].Pso);
		}
		mBillboard.Clear();
		for (int i = 0; i < mTrail.Count; i++)
		{
			if (mTrail[i].Pso.IsValid)
				mDevice.DestroyRenderPipeline(ref mTrail[i].Pso);
		}
		mTrail.Clear();

		if (mTrailIndexBuffer.IsValid)
			mDevice.DestroyBuffer(ref mTrailIndexBuffer);
		if (mIndexBuffer.IsValid)
			mDevice.DestroyBuffer(ref mIndexBuffer);
		if (mTrailPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mTrailPipelineLayout);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mWhiteView.IsValid)
			mDevice.DestroyTextureView(ref mWhiteView);
		if (mWhiteTexture.IsValid)
			mDevice.DestroyTexture(ref mWhiteTexture);
		if (mSampler.IsValid)
			mDevice.DestroySampler(ref mSampler);
		if (mDepthLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mDepthLayout);
		if (mTexLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mTexLayout);
		if (mViewLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mViewLayout);
	}
}
