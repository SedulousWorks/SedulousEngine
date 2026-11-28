using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Ambient occlusion: how much of the sky each pixel can actually see.
///
/// Owns both estimators and the blur and composite they share. The result is applied to the
/// scene BEFORE the temporal resolve, so the resolve stabilises the occlusion; applying it
/// afterwards leaves it wobbling under the jitter.
class AoPass
{
	public const TextureFormat AoFormat = .R8Unorm;
	/// Matches the scene's own.
	private const TextureFormat cHdrFormat = .RGBA16Float;
	/// Frames of headroom before a replaced group is certainly idle.
	private const uint32 cRetireFrames = 4;

	private struct Entry
	{
		public BindGroupHandle BindGroup;
		public TextureViewHandle Second;
		public uint64 Generation;
	}

	private struct Retired
	{
		public BindGroupHandle BindGroup;
		public uint32 FramesLeft;
	}

	private IDevice mDevice;
	private ShaderSystem mShaders;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mGtaoLayout = .Invalid;
	private PipelineLayoutHandle mSsaoLayout = .Invalid;
	private PipelineLayoutHandle mBlurLayout = .Invalid;
	private PipelineLayoutHandle mApplyLayout = .Invalid;

	private RenderPipelineHandle mGtaoPipeline = .Invalid;
	private RenderPipelineHandle mSsaoPipeline = .Invalid;
	private RenderPipelineHandle mBlurPipeline = .Invalid;
	private RenderPipelineHandle mApplyPipeline = .Invalid;
	private uint64 mPipelineShaderVersion = 0;

	private SamplerHandle mSampler = .Invalid;

	/// Keyed by the first texture's handle, with the second and the combined generation
	/// beside it. The graph ALIASES its transients, so a cache on the handles alone
	/// thrashes mid frame; a replaced group is retired rather than freed, because the frame
	/// that used it may still be in flight.
	private Dictionary<TextureViewHandle, Entry> mBindGroups = new .() ~ delete _;
	private List<Retired> mRetired = new .() ~ delete _;
	private uint32 mLastFrame = 0xFFFFFFFF;

	public this(IDevice device, ShaderSystem shaders)
	{
		mDevice = device;
		mShaders = shaders;
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// Two sampled textures and a sampler, shared by every one of these passes.
		var entries = BindGroupLayoutEntry[3](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.SampledTexture(1, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		// Every one of these samples through the POINT sampler, and the slots take depth as
		// well as colour across the passes, so both are declared unfilterable and the sampler
		// non filtering: one backend requires that pairing, and the others ignore it.
		entries[0].TextureSampleType = .UnfilterableFloat;
		entries[1].TextureSampleType = .UnfilterableFloat;
		entries[2].SamplerNonFiltering = true;

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 3);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		mGtaoLayout = MakePipelineLayout(sizeof(GtaoPush));
		mSsaoLayout = MakePipelineLayout(sizeof(SsaoPush));
		mBlurLayout = MakePipelineLayout(sizeof(AoBlurPush));
		mApplyLayout = MakePipelineLayout(sizeof(AoApplyPush));
		if ((!mGtaoLayout.IsValid) || (!mSsaoLayout.IsValid) || (!mBlurLayout.IsValid)
			|| (!mApplyLayout.IsValid))
			return .Err;

		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Nearest;
		samplerDesc.MagFilter = .Nearest;
		// Nearest THROUGHOUT, the mip filter included: a linear mip filter counts as
		// filtering, which an unfilterable binding refuses.
		samplerDesc.MipmapFilter = .Nearest;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		samplerDesc.Label = "ao.sampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mSampler = sampler;

		if (!RebuildPipelines())
			return .Err;

		mPipelineShaderVersion = ShaderVersion();
		return .Ok;
	}

	public TextureFormat Format => AoFormat;

	/// Declares the occlusion for one view, and answers the blurred result. An invalid handle
	/// means the mode is off. `budget` is what it may cost (a quality level's tier). The viewport
	/// is the view's rectangle of the width x height targets: the projection covers that
	/// rectangle, not the whole texture (split screen).
	public RGHandle DeclareAo(RenderGraph graph, RGHandle depth, RGHandle normal, uint32 width,
		uint32 height, int32 viewportX, int32 viewportY, uint32 viewportWidth, uint32 viewportHeight,
		Float4x4 invProj, Float4x4 proj, float radius, float intensity,
		uint32 frameIndex, AoMode mode, AoBudget budget, int32 debugMode = 0)
	{
		if ((mode == .Off) || (width == 0) || (height == 0))
			return .Invalid;

		// A hot reload rebuilds all four: they share their common shader code, so any change
		// bumps every version at once.
		let shaderVersion = ShaderVersion();
		if (shaderVersion != mPipelineShaderVersion)
		{
			DestroyPipelines();
			RebuildPipelines();
			mPipelineShaderVersion = shaderVersion;
		}

		if ((!mGtaoPipeline.IsValid) || (!mSsaoPipeline.IsValid) || (!mBlurPipeline.IsValid)
			|| (!mApplyPipeline.IsValid))
			return .Invalid;

		Tick(frameIndex);

		let texel = Float2(1.0f / (float)width, 1.0f / (float)height);
		// The view's rectangle in full-texture uv: the projection maps it, not the whole texture.
		let vpMin = Float2((float)viewportX / (float)width, (float)viewportY / (float)height);
		let vpSize = Float2((float)((viewportWidth == 0) ? width : viewportWidth) / (float)width,
			(float)((viewportHeight == 0) ? height : viewportHeight) / (float)height);
		let raw = graph.CreateTransient("ao.raw", .(AoFormat, width, height));
		let temporary = graph.CreateTransient("ao.tmp", .(AoFormat, width, height));
		let blurred = graph.CreateTransient("ao.ao", .(AoFormat, width, height));

		if (mode == .GTAO)
		{
			var push = GtaoPush();
			push.InvProj = invProj;
			push.TexelSize = texel;
			push.Radius = radius;
			push.Intensity = intensity;
			push.ProjScaleY = proj[1, 1];
			push.FrameMod = (int32)(frameIndex & 63);
			push.DebugMode = debugMode;
			push.Orthographic = proj.IsOrthographic ? 1 : 0;
			push.Slices = (int32)Math.Clamp(budget.GtaoSlices, (uint32)1, (uint32)8);
			push.Steps = (int32)Math.Clamp(budget.GtaoSteps, (uint32)1, (uint32)16);
			push.VpMin = vpMin;
			push.VpSize = vpSize;

			DeclareGenerate(graph, depth, normal, raw, width, height, mGtaoPipeline, &push,
				sizeof(GtaoPush));
		}
		else
		{
			var push = SsaoPush();
			push.InvProj = invProj;
			push.TexelSize = texel;
			push.ProjXX = proj[0, 0];
			push.ProjYY = proj[1, 1];
			// The projection's own jitter, so the back projection matches the jittered depth.
			push.Jitter = Projection.JitterOf(proj);
			push.Orthographic = proj.IsOrthographic ? 1 : 0;
			push.Radius = radius;
			push.Intensity = intensity;
			push.Bias = 0.05f;
			push.SampleCount = (int32)Math.Clamp(budget.SsaoSamples, (uint32)1, (uint32)16); // the kernel's size
			push.DebugMode = debugMode;
			push.VpMin = vpMin;
			push.VpSize = vpSize;

			DeclareGenerate(graph, depth, normal, raw, width, height, mSsaoPipeline, &push,
				sizeof(SsaoPush));
		}

		// A debug channel is a raw per pixel value, so the blur that would smear it is
		// skipped.
		if (debugMode >= 2)
			return raw;

		// Separable: across, then down.
		DeclareBlur(graph, raw, depth, temporary, width, height, texel, .(1.0f, 0.0f), vpMin, vpSize);
		DeclareBlur(graph, temporary, depth, blurred, width, height, texel, .(0.0f, 1.0f), vpMin, vpSize);
		return blurred;
	}

	/// Multiplies the occlusion into the scene, into a fresh transient.
	public RGHandle DeclareApply(RenderGraph graph, RGHandle hdr, RGHandle ao, uint32 width,
		uint32 height, float strength)
	{
		if ((width == 0) || (height == 0))
			return hdr;

		let applied = graph.CreateTransient("ao.applied", .(cHdrFormat, width, height));

		var push = AoApplyPush();
		push.Strength = strength;
		// The generate passes store the occlusion mirrored against the scene on a backend
		// that flips clip space, so the sample is flipped back here.
		push.FlipAoY = mDevice.NeedsClipSpaceYFlip ? 1.0f : 0.0f;

		graph.AddRenderPass("ao.apply", scope (builder) =>
			{
				builder.SetColorTarget(0, applied, .Clear, .Store, .Black);
				builder.ReadTexture(hdr);
				builder.ReadTexture(ao);
				builder.SetViewport(0, 0, width, height);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						let bindGroup = EnsureBindGroup(graph.GetTextureView(hdr),
							graph.GetTextureView(ao), graph.GetTextureGeneration(hdr)
							^ (graph.GetTextureGeneration(ao) &* 1099511628211UL));
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(mApplyPipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(AoApplyPush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});

		return applied;
	}

	private void DeclareGenerate(RenderGraph graph, RGHandle depth, RGHandle normal, RGHandle raw,
		uint32 width, uint32 height, RenderPipelineHandle pipeline, void* push, int pushSize)
	{
		// Copied by value, so the pass body owns what it pushes rather than pointing at a
		// caller's stack that is long gone by execute time.
		uint8[128] pushData = default;
		Internal.MemCpy(&pushData[0], push, pushSize);
		let pushBytes = pushSize;

		graph.AddRenderPass("ao.gen", scope (builder) =>
			{
				// Cleared to WHITE, which is no occlusion: an unwritten pixel must not
				// darken the scene.
				builder.SetColorTarget(0, raw, .Clear, .Store, .White);
				builder.ReadTexture(depth);
				builder.ReadTexture(normal);
				builder.SetViewport(0, 0, width, height);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						let bindGroup = EnsureBindGroup(graph.GetTextureView(depth),
							graph.GetTextureView(normal), graph.GetTextureGeneration(depth)
							^ (graph.GetTextureGeneration(normal) &* 1099511628211UL));
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = pushData;
						encoder.SetPushConstants(.Fragment, 0, (uint32)pushBytes, &constants[0]);
						encoder.Draw(3, 1, 0, 0);
					});
			});
	}

	/// One direction of the bilateral blur, which stops at depth discontinuities so the
	/// occlusion does not bleed across an edge.
	private void DeclareBlur(RenderGraph graph, RGHandle ao, RGHandle depth, RGHandle result,
		uint32 width, uint32 height, Float2 texel, Float2 direction, Float2 vpMin, Float2 vpSize)
	{
		var push = AoBlurPush();
		push.Direction = direction;
		push.TexelSize = texel;
		push.VpMin = vpMin;
		push.VpSize = vpSize;

		graph.AddRenderPass("ao.blur", scope (builder) =>
			{
				builder.SetColorTarget(0, result, .Clear, .Store, .White);
				builder.ReadTexture(ao);
				builder.ReadTexture(depth);
				builder.SetViewport(0, 0, width, height);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						let bindGroup = EnsureBindGroup(graph.GetTextureView(ao),
							graph.GetTextureView(depth), graph.GetTextureGeneration(ao)
							^ (graph.GetTextureGeneration(depth) &* 14695981039346656037UL));
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(mBlurPipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(AoBlurPush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});
	}

	private uint64 ShaderVersion() =>
		mShaders.Version("ao_gtao") + mShaders.Version("ao_ssao") + mShaders.Version("ao_blur")
		+ mShaders.Version("ao_apply");

	private bool RebuildPipelines()
	{
		mGtaoPipeline = MakePipeline("ao_gtao", mGtaoLayout);
		mSsaoPipeline = MakePipeline("ao_ssao", mSsaoLayout);
		mBlurPipeline = MakePipeline("ao_blur", mBlurLayout);
		mApplyPipeline = MakePipeline("ao_apply", mApplyLayout, cHdrFormat);

		return (mGtaoPipeline.IsValid) && (mSsaoPipeline.IsValid) && (mBlurPipeline.IsValid)
			&& (mApplyPipeline.IsValid);
	}

	private void DestroyPipelines()
	{
		if (mGtaoPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mGtaoPipeline);
		if (mSsaoPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mSsaoPipeline);
		if (mBlurPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mBlurPipeline);
		if (mApplyPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mApplyPipeline);
	}

	private PipelineLayoutHandle MakePipelineLayout(int pushSize)
	{
		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pushRange = PushConstantRange();
		pushRange.Stages = .Fragment;
		pushRange.Offset = 0;
		pushRange.Size = (uint32)pushSize;

		var desc = PipelineLayoutDesc();
		desc.BindGroupLayouts = .(&layouts[0], 1);
		desc.PushConstantRanges = .(&pushRange, 1);

		if (!(mDevice.CreatePipelineLayout(desc) case .Ok(let layout)))
			return .Invalid;
		return layout;
	}

	private RenderPipelineHandle MakePipeline(StringView name, PipelineLayoutHandle layout,
		TextureFormat format = AoFormat)
	{
		let vertex = mShaders.GetVariant(name, .Vertex, .None);
		let fragment = mShaders.GetVariant(name, .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		var color = ColorTargetState();
		color.Format = format;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var desc = RenderPipelineDesc();
		desc.Layout = layout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = name;

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		return pipeline;
	}

	/// Frees the groups that have waited out their frames. Once per frame.
	private void Tick(uint32 frameIndex)
	{
		if (frameIndex == mLastFrame)
			return;

		mLastFrame = frameIndex;
		for (int i = mRetired.Count - 1; i >= 0; i--)
		{
			var retired = mRetired[i];
			if (retired.FramesLeft <= 1)
			{
				mDevice.DestroyBindGroup(ref retired.BindGroup);
				mRetired.RemoveAt(i);
				continue;
			}

			retired.FramesLeft--;
			mRetired[i] = retired;
		}
	}

	private BindGroupHandle EnsureBindGroup(TextureViewHandle first, TextureViewHandle second, uint64 generation)
	{
		if ((!first.IsValid) || (!second.IsValid))
			return .Invalid;

		let key = first;
		if (mBindGroups.TryGetValue(key, var existing))
		{
			if ((existing.Generation == generation) && (existing.Second == second)
				&& (existing.BindGroup.IsValid))
				return existing.BindGroup;

			// Deferred rather than freed: the frame that bound it may still be in flight.
			if (existing.BindGroup.IsValid)
				mRetired.Add(.() { BindGroup = existing.BindGroup, FramesLeft = cRetireFrames });
		}

		var entries = BindGroupEntry[3](
			BindGroupEntry.TextureEntry(first),
			BindGroupEntry.TextureEntry(second),
			BindGroupEntry.SamplerEntry(mSampler));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 3);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mBindGroups[key] = .() { BindGroup = bindGroup, Second = second, Generation = generation };
		return bindGroup;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		for (var entry in ref mBindGroups.Values)
		{
			if (entry.BindGroup.IsValid)
				mDevice.DestroyBindGroup(ref entry.BindGroup);
		}
		mBindGroups.Clear();

		for (var retired in ref mRetired)
		{
			if (retired.BindGroup.IsValid)
				mDevice.DestroyBindGroup(ref retired.BindGroup);
		}
		mRetired.Clear();

		DestroyPipelines();

		if (mGtaoLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mGtaoLayout);
		if (mSsaoLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mSsaoLayout);
		if (mBlurLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mBlurLayout);
		if (mApplyLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mApplyLayout);

		if (mSampler.IsValid)
			mDevice.DestroySampler(ref mSampler);
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
