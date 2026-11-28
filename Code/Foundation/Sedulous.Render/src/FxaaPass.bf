using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Fast approximate antialiasing: one pass over the tone mapped image that finds the edges by
/// their luminance and blends along them.
///
/// The cheap alternative to the temporal resolve, and the one a view falls back to when it
/// cannot keep a history: no reprojection, no ghosting, and no accumulated detail either.
class FxaaPass
{
	/// One frame can hold views with different target formats, so the pipelines are cached
	/// per format rather than destroyed on a mismatch.
	private const int cMaxPipelineFormats = 4;

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private uint32 mFramesInFlight = 2;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private PipelineEntry[cMaxPipelineFormats] mPipelines = .();
	private SamplerHandle mSampler = .Invalid;

	/// A view's bind group for one frame in flight, and the source it was built over.
	private struct Slot
	{
		public BindGroupHandle Group;
		public TextureViewHandle View;
		public uint64 Generation;
	}
	/// Per (view, frame in flight), however many views a frame has.
	private ViewSlots<Slot> mSlots = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;
		mFramesInFlight = Max(framesInFlight, (uint32)1);
		mSlots.SetFramesInFlight(mFramesInFlight);
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		var entries = BindGroupLayoutEntry[2](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 2);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pushRange = PushConstantRange();
		pushRange.Stages = .Fragment;
		pushRange.Offset = 0;
		pushRange.Size = sizeof(FxaaPush);

		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);
		pipelineLayoutDesc.PushConstantRanges = .(&pushRange, 1);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Linear;
		samplerDesc.MagFilter = .Linear;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		samplerDesc.Label = "fxaa.sampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mSampler = sampler;

		return .Ok;
	}

	/// Declares the pass: read the tone mapped image and write the final one, into this
	/// view's sub rectangle.
	public void DeclareFxaa(RenderGraph graph, RGHandle source, RGHandle ldr, bool clearColor,
		ClearColor clear, TextureFormat ldrFormat, int32 viewportX, int32 viewportY,
		uint32 viewportWidth, uint32 viewportHeight, uint32 frameIndex, uint32 viewIndex,
		Float2 texelSize, Float2 uvScale, Float2 uvOffset, float subpixelQuality = 0.75f)
	{
		let pipeline = EnsurePipeline(ldrFormat);
		if (!pipeline.IsValid)
			return;


		// The edge thresholds: the relative one, and the absolute floor below which a difference
		// is noise rather than an edge. Then whether the source is linear: it is the tonemap's
		// intermediate in the target's format, and an sRGB target decodes to linear on sampling
		// while a float one holds linear values, so the luma is told which it reads.
		let linearInput = TextureFormats.IsSrgb(ldrFormat) || TextureFormats.IsFloat(ldrFormat);
		var push = FxaaPush();
		push.TexelSize = texelSize;
		push.UvScale = uvScale;
		push.UvOffset = uvOffset;
		push.SubpixelQuality = subpixelQuality;
		push.EdgeThreshold = 0.166f;
		push.EdgeThresholdMin = 0.0312f;
		push.LinearInput = linearInput ? 1.0f : 0.0f;

		let load = clearColor ? LoadOp.Clear : LoadOp.Load;

		graph.AddRenderPass("fxaa", scope (builder) =>
			{
				builder.SetColorTarget(0, ldr, load, .Store, clear);
				builder.ReadTexture(source);
				builder.SetViewport(viewportX, viewportY, viewportWidth, viewportHeight);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						let bindGroup = EnsureBindGroup(viewIndex, frameIndex, graph.GetTextureView(source),
							graph.GetTextureGeneration(source));
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(FxaaPush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});
	}

	private RenderPipelineHandle EnsurePipeline(TextureFormat format)
	{
		let shaderVersion = mShaders.Version("fxaa");

		var index = -1;
		for (int i < cMaxPipelineFormats)
		{
			if ((mPipelines[i].Pipeline.IsValid) && (mPipelines[i].Format == format))
			{
				index = i;
				break;
			}
		}

		if ((index >= 0) && (mPipelines[index].ShaderVersion == shaderVersion))
			return mPipelines[index].Pipeline;

		let vertex = mShaders.GetVariant("fxaa", .Vertex, .None);
		let fragment = mShaders.GetVariant("fxaa", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		if (index < 0)
		{
			for (int i < cMaxPipelineFormats)
			{
				if (!mPipelines[i].Pipeline.IsValid)
				{
					index = i;
					break;
				}
			}
		}
		if (index < 0)
			index = 0;

		if (mPipelines[index].Pipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPipelines[index].Pipeline);

		var color = ColorTargetState();
		color.Format = format;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = "fxaa";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		mPipelines[index].Pipeline = pipeline;
		mPipelines[index].Format = format;
		mPipelines[index].ShaderVersion = shaderVersion;
		return pipeline;
	}

	private BindGroupHandle EnsureBindGroup(uint32 viewIndex, uint32 frameIndex, TextureViewHandle sourceView, uint64 generation)
	{
		if (!sourceView.IsValid)
			return .Invalid;

		ref Slot slot = ref mSlots.At(viewIndex, frameIndex);
		if ((slot.Group.IsValid) && (slot.View == sourceView) && (slot.Generation == generation))
			return slot.Group;

		if (slot.Group.IsValid)
			mDevice.DestroyBindGroup(ref slot.Group);

		var entries = BindGroupEntry[2](
			BindGroupEntry.TextureEntry(sourceView),
			BindGroupEntry.SamplerEntry(mSampler));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		slot.Group = bindGroup;
		slot.View = sourceView;
		slot.Generation = generation;
		return bindGroup;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		for (var slot in ref mSlots.All)
		{
			if (slot.Group.IsValid)
				mDevice.DestroyBindGroup(ref slot.Group);
		}

		for (int i < cMaxPipelineFormats)
		{
			if (mPipelines[i].Pipeline.IsValid)
				mDevice.DestroyRenderPipeline(ref mPipelines[i].Pipeline);
		}

		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mSampler.IsValid)
			mDevice.DestroySampler(ref mSampler);
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
