using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Screen space projected decals: a sticker sprayed onto whatever the depth buffer says is
/// under the box.
///
/// The world position under each pixel is reconstructed from the scene's depth, transformed
/// into the decal's oriented unit box, clipped to it, and the decal's texture alpha blended
/// onto the lit scene. Reading the depth rather than the geometry is what lets a decal land on
/// a skinned mesh as readily as on a wall.
///
/// It runs after the forward and the sky and BEFORE the ambient occlusion and the temporal
/// resolve, so the decals are resolved along with everything else.
///
/// A decal draws a FULLSCREEN triangle rather than its own box: that is robust across a split
/// screen's sub rectangles and has no winding or culling to get wrong, and the box test lives
/// in the fragment shader anyway. The receiving surface's normal, which the angle fade needs,
/// comes from the derivatives of the reconstructed position.
class DecalPass
{
	/// What the scene is, and so what the decals blend into.
	public const TextureFormat cHdrFormat = .RGBA16Float;

	/// The ring's capacity across all the frame's views, reserved once.
	private const uint32 cMaxDecalsPerFrame = 256;

	private struct Draw
	{
		public uint32 Offset;
		public TextureViewHandle Texture;
	}

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private DynamicUniformRing mDecalRing ~ delete _;

	private BindGroupLayoutHandle mDepthLayout = .Invalid;
	private BindGroupLayoutHandle mUboLayout = .Invalid;
	private BindGroupLayoutHandle mTexLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	/// One pipeline per sample count: views of one frame can draw decals at different counts,
	/// and each declared pass draws with the pipeline it was declared with.
	private struct Pipeline
	{
		public uint32 Samples;
		public RenderPipelineHandle Handle;
	}
	private List<Pipeline> mPipelines = new .() ~ delete _;
	/// The shader version they were built at (hot reload).
	private uint64 mPipelineShaderVersion = 0;

	private SamplerHandle mDepthSampler = .Invalid;
	private SamplerHandle mTexSampler = .Invalid;

	private BindGroupHandle mUboBindGroup = .Invalid;
	private uint32 mUboBindGroupGeneration = 0xFFFFFFFF;
	private BindGroupHandle mDepthBindGroup = .Invalid;
	private TextureViewHandle mDepthView = .Invalid;
	private uint64 mDepthGeneration = 0;

	private bool mReserved = false;
	/// Keyed by the view's handle, which never names another view once its own is destroyed. A
	/// destroyed view's group goes when the next group is made (DropGroupsOfDestroyedViews).
	private Dictionary<TextureViewHandle, BindGroupHandle> mTexBindGroups = new .() ~ delete _;

	/// This frame's draws, ACROSS all its views. A pass records a range of it, and the ring's
	/// slots are only read once the whole graph executes, so a per view list would be gone by
	/// then and a shared one clobbered.
	private List<Draw> mDraws = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;
		mDecalRing = new .(device, framesInFlight,
			(sizeof(DecalUniforms) <= 256) ? 256 : 512,
			.Uniform | .CopyDst, "decal.uniforms");
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// Group nought is the scene's depth and its sampler; group one the per decal
		// constants, at a dynamic offset; group two the decal's own texture.
		var depthEntries = BindGroupLayoutEntry[2](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		// The depth is read as DATA through the point sampler, so it is declared unfilterable
		// and that sampler non filtering.
		depthEntries[0].TextureSampleType = .UnfilterableFloat;
		depthEntries[1].SamplerNonFiltering = true;

		var depthLayoutDesc = BindGroupLayoutDesc();
		depthLayoutDesc.Entries = .(&depthEntries[0], 2);
		if (!(mDevice.CreateBindGroupLayout(depthLayoutDesc) case .Ok(let depthLayout)))
			return .Err;
		mDepthLayout = depthLayout;

		var uboEntry = BindGroupLayoutEntry.UniformBuffer(0, .Fragment);
		uboEntry.HasDynamicOffset = true;

		var uboLayoutDesc = BindGroupLayoutDesc();
		uboLayoutDesc.Entries = .(&uboEntry, 1);
		if (!(mDevice.CreateBindGroupLayout(uboLayoutDesc) case .Ok(let uboLayout)))
			return .Err;
		mUboLayout = uboLayout;

		var texEntries = BindGroupLayoutEntry[2](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var texLayoutDesc = BindGroupLayoutDesc();
		texLayoutDesc.Entries = .(&texEntries[0], 2);
		if (!(mDevice.CreateBindGroupLayout(texLayoutDesc) case .Ok(let texLayout)))
			return .Err;
		mTexLayout = texLayout;

		var layouts = BindGroupLayoutHandle[3](mDepthLayout, mUboLayout, mTexLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 3);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		mDepthSampler = MakeSampler(.Nearest);
		mTexSampler = MakeSampler(.Linear);
		if ((!mDepthSampler.IsValid) || (!mTexSampler.IsValid))
			return .Err;

		// Single sampled up front; other counts as views ask.
		mPipelineShaderVersion = mShaders.Version("decal");
		if (!PipelineFor(1).IsValid)
			return .Err;

		return .Ok;
	}

	/// Brackets the FRAME, not the view. The ring must not be reset per view: a view records
	/// its own slots but the GPU only reads them once the whole graph executes, so a reset
	/// would leave every view reading the last one's matrix, and the decals would swim.
	public void BeginFrame(uint32 frameIndex)
	{
		if (!mReserved)
			mReserved = mDecalRing.Reserve(cMaxDecalsPerFrame);
		mDecalRing.BeginFrame(frameIndex);
		mDraws.Clear();
	}

	public void EndFrame()
	{
		mDecalRing.EndFrame();
	}

	/// Blends the scene's decals into one view. The view projection given is this view's own,
	/// jitter and all, since its inverse is what reconstructs the world position.
	public void DeclareDecals(RenderGraph graph, RGHandle hdr, RGHandle depth,
		Span<DecalInstance> decals, Float4x4 viewProj, uint32 width, uint32 height,
		int32 viewportX, int32 viewportY, uint32 viewportWidth, uint32 viewportHeight,
		uint32 samples = 1)
	{
		if (decals.IsEmpty || (width == 0) || (height == 0) || (!mDecalRing.Buffer.IsValid))
			return;

		let sampleCount = (samples == 0) ? (uint32)1 : samples;

		// The decals draw into the scene's own target, so the pipeline matches its sample count.
		let pipeline = PipelineFor(sampleCount);
		if (!pipeline.IsValid)
			return;

		let invViewProj = Inverse(viewProj);
		let invSize = Float2(1.0f / (float)width, 1.0f / (float)height);

		let first = mDraws.Count;
		for (let decal in decals)
		{
			if (!decal.Texture.IsValid)
				continue;

			let range = mDecalRing.Allocate();
			if (!range.Ok)
				break;

			var uniforms = DecalUniforms();
			uniforms.World = decal.World;
			uniforms.InvWorld = Inverse(decal.World);
			uniforms.InvViewProj = invViewProj;
			uniforms.Color = .(decal.Color.R, decal.Color.G, decal.Color.B, decal.Color.A);
			uniforms.InvTargetSize = invSize;
			uniforms.FadeStartCos = Cos(decal.FadeStart);
			uniforms.FadeEndCos = Cos(decal.FadeEnd);
			// The vertical correction: under a negative viewport the emitted coordinates
			// already land on the right pixel, so the interpolant passes through untouched;
			// a flipped target mirrors it, and the negative sign un-mirrors it.
			uniforms.YFlip = mDevice.NeedsClipSpaceYFlip ? -1.0f : 1.0f;
			Internal.MemCpy(range.Ptr, &uniforms, sizeof(DecalUniforms));

			mDraws.Add(.() { Offset = range.ByteOffset, Texture = decal.Texture });
		}

		let count = mDraws.Count - first;
		if (count == 0)
			return;

		let uboBindGroup = EnsureUboBindGroup();

		graph.AddRenderPass("decal", scope (builder) =>
			{
				builder.SetColorTarget(0, hdr, .Load, .Store, .Black);
				builder.ReadTexture(depth);
				// The view's own sub rectangle, matching the forward and the sky, so the
				// fullscreen triangle's coordinates line up with the geometry's at each pixel.
				builder.SetViewport(viewportX, viewportY, viewportWidth, viewportHeight);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						let depthBindGroup = EnsureDepthBindGroup(graph.GetTextureView(depth),
							graph.GetTextureGeneration(depth));
						if ((!depthBindGroup.IsValid) || (!uboBindGroup.IsValid))
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, depthBindGroup);

						for (int i = first; i < first + count; i++)
						{
							let texBindGroup = EnsureTextureBindGroup(mDraws[i].Texture);
							if (!texBindGroup.IsValid)
								continue;

							var offset = mDraws[i].Offset;
							encoder.SetBindGroup(1, uboBindGroup, .(&offset, 1));
							encoder.SetBindGroup(2, texBindGroup);
							encoder.Draw(3, 1, 0, 0);
						}
					});
			});
	}

	private SamplerHandle MakeSampler(FilterMode filter)
	{
		var desc = SamplerDesc();
		desc.MinFilter = filter;
		desc.MagFilter = filter;
		desc.MipmapFilter = (filter == .Nearest) ? MipmapFilterMode.Nearest : .Linear;
		desc.AddressU = .ClampToEdge;
		desc.AddressV = .ClampToEdge;
		desc.AddressW = .ClampToEdge;

		if (!(mDevice.CreateSampler(desc) case .Ok(let sampler)))
			return .Invalid;
		return sampler;
	}

	private RenderPipelineHandle PipelineFor(uint32 samples)
	{
		let shaderVersion = mShaders.Version("decal");
		if (shaderVersion != mPipelineShaderVersion)
		{
			// A reload, which lands between frames: each count's pipeline is rebuilt as it is
			// asked for. The device keeps the old ones while frames in flight use them.
			DestroyPipelines();
			mPipelineShaderVersion = shaderVersion;
		}
		for (let cached in mPipelines)
		{
			if (cached.Samples == samples)
				return cached.Handle;
		}
		let made = MakePipeline(samples);
		if (made.IsValid)
			mPipelines.Add(.() { Samples = samples, Handle = made });
		return made;
	}

	private void DestroyPipelines()
	{
		for (var cached in ref mPipelines)
			mDevice.DestroyRenderPipeline(ref cached.Handle);
		mPipelines.Clear();
	}

	private RenderPipelineHandle MakePipeline(uint32 samples)
	{
		let vertex = mShaders.GetVariant("decal", .Vertex, .None);
		let fragment = mShaders.GetVariant("decal", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		var color = ColorTargetState();
		color.Format = cHdrFormat;
		color.Blend = BlendState.AlphaBlend;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		// A fullscreen triangle, with no depth attachment of its own.
		desc.Primitive.CullMode = .None;
		desc.Multisample.Count = samples;
		desc.Label = "decal";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;
		return pipeline;
	}

	/// One group over the whole ring, the decal chosen by a dynamic offset. It is only rebuilt
	/// when the ring itself is reallocated; the device keeps the old set while a frame in flight
	/// uses it.
	private BindGroupHandle EnsureUboBindGroup()
	{
		let generation = mDecalRing.Generation;
		if ((mUboBindGroup.IsValid) && (mUboBindGroupGeneration == generation))
			return mUboBindGroup;

		if (mUboBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mUboBindGroup);

		if (!mDecalRing.Buffer.IsValid)
			return .Invalid;

		var entry = BindGroupEntry.BufferEntry(mDecalRing.Buffer, 0, mDecalRing.SlotSize);

		var desc = BindGroupDesc();
		desc.Layout = mUboLayout;
		desc.Entries = .(&entry, 1);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mUboBindGroup = bindGroup;
		mUboBindGroupGeneration = generation;
		return mUboBindGroup;
	}

	/// Keyed by the view AND its generation: the depth transient is aliased and recreated. A
	/// replaced set is destroyed, the device keeping it while a frame in flight uses it.
	private BindGroupHandle EnsureDepthBindGroup(TextureViewHandle depth, uint64 generation)
	{
		if (!depth.IsValid)
			return .Invalid;

		if ((mDepthBindGroup.IsValid) && (mDepthView == depth) && (mDepthGeneration == generation))
			return mDepthBindGroup;

		if (mDepthBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mDepthBindGroup);

		var entries = BindGroupEntry[2](
			BindGroupEntry.TextureEntry(depth),
			BindGroupEntry.SamplerEntry(mDepthSampler));

		var desc = BindGroupDesc();
		desc.Layout = mDepthLayout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mDepthBindGroup = bindGroup;
		mDepthView = depth;
		mDepthGeneration = generation;
		return mDepthBindGroup;
	}

	private BindGroupHandle EnsureTextureBindGroup(TextureViewHandle texture)
	{
		if (!texture.IsValid)
			return .Invalid;

		if (mTexBindGroups.TryGetValue(texture, let existing))
			return existing;

		var entries = BindGroupEntry[2](
			BindGroupEntry.TextureEntry(texture),
			BindGroupEntry.SamplerEntry(mTexSampler));

		var desc = BindGroupDesc();
		desc.Layout = mTexLayout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		BindGroups.DropGroupsOfDestroyedViews(mDevice, mTexBindGroups);
		mTexBindGroups[texture] = bindGroup;
		return bindGroup;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		for (var group in ref mTexBindGroups.Values)
		{
			if (group.IsValid)
				mDevice.DestroyBindGroup(ref group);
		}
		mTexBindGroups.Clear();

		if (mDepthBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mDepthBindGroup);
		if (mUboBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mUboBindGroup);
		DestroyPipelines();
		if (mTexSampler.IsValid)
			mDevice.DestroySampler(ref mTexSampler);
		if (mDepthSampler.IsValid)
			mDevice.DestroySampler(ref mDepthSampler);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mTexLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mTexLayout);
		if (mUboLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mUboLayout);
		if (mDepthLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mDepthLayout);
	}
}
