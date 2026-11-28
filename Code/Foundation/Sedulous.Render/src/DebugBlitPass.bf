using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// The editor's debug view: ANY named graph texture, shown in the viewport.
///
/// A fullscreen pass declared after the compose chain and before the overlays, so it
/// overwrites the view's sub rectangle with the chosen resource run through a channel select,
/// a range remap and, for a depth source, a linearisation. The gizmos and overlays still draw
/// over the top.
///
/// Reading the source is a REAL graph edge, so the transient aliasing keeps that resource
/// alive as far as this pass with nothing special asked of it. The source binds as
/// unfilterable and the shader reads it by load rather than by sampling, so every format
/// works; a depth resource binds through its depth only view.
class DebugBlitPass
{
	private const int cMaxPipelineFormats = 4;

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private uint32 mFramesInFlight;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private PipelineEntry[cMaxPipelineFormats] mPipelines = .();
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
		mFramesInFlight = (framesInFlight < 1) ? 1 : framesInFlight;
		mSlots.SetFramesInFlight(mFramesInFlight);
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// Read by load, with no sampler: unfilterable accepts every colour format, and a
		// depth source binds through its depth only view.
		var textureEntry = BindGroupLayoutEntry.SampledTexture(0, .Fragment);
		textureEntry.TextureSampleType = .UnfilterableFloat;

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&textureEntry, 1);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pushRange = PushConstantRange();
		pushRange.Stages = .Fragment;
		pushRange.Offset = 0;
		pushRange.Size = sizeof(DebugBlitPush);

		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);
		pipelineLayoutDesc.PushConstantRanges = .(&pushRange, 1);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		return .Ok;
	}

	/// Reads any single sampled graph texture and overwrites the view's sub rectangle of the
	/// final image with its visualisation. A depth source selects the depth only view and the
	/// linearisation the configuration asks for.
	public void DeclareDebugBlit(RenderGraph graph, RGHandle source, RGHandle ldr,
		TextureFormat ldrFormat, int32 viewportX, int32 viewportY, uint32 viewportWidth,
		uint32 viewportHeight, uint32 frameIndex, uint32 viewIndex, float sourceWidth,
		float sourceHeight, bool sourceIsDepth, ViewDebugView config)
	{
		let pipeline = EnsurePipeline(ldrFormat);
		if (!pipeline.IsValid)
			return;


		var push = DebugBlitPush();
		push.UvScaleX = 1.0f;
		push.UvScaleY = 1.0f;
		push.UvOffsetX = 0.0f;
		push.UvOffsetY = 0.0f;
		push.SourceWidth = sourceWidth;
		push.SourceHeight = sourceHeight;
		push.RangeMin = config.RangeMin;
		push.RangeMax = config.RangeMax;
		push.NearZ = config.NearZ;
		push.FarZ = config.FarZ;
		push.Mode = (uint32)(config.Channel & 7);
		if (sourceIsDepth && config.LinearizeDepth)
			push.Mode |= 16;

		graph.AddRenderPass("debug.blit", scope (builder) =>
			{
				builder.SetColorTarget(0, ldr, .Load, .Store);
				builder.ReadTexture(source);
				builder.SetViewport(viewportX, viewportY, viewportWidth, viewportHeight);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						var view = sourceIsDepth
							? graph.GetDepthOnlyTextureView(source)
							: graph.GetTextureView(source);
						if (!view.IsValid)
							view = graph.GetTextureView(source);

						let bindGroup = EnsureBindGroup(viewIndex, frameIndex, view,
							graph.GetTextureGeneration(source));
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(DebugBlitPush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});
	}

	private RenderPipelineHandle EnsurePipeline(TextureFormat format)
	{
		let shaderVersion = mShaders.Version("debug_blit");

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

		let vertex = mShaders.GetVariant("debug_blit", .Vertex, .None);
		let fragment = mShaders.GetVariant("debug_blit", .Fragment, .None);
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

		// More formats than the cache holds: the first is the one to evict.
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
		desc.Label = "debug.blit";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		mPipelines[index].Pipeline = pipeline;
		mPipelines[index].Format = format;
		mPipelines[index].ShaderVersion = shaderVersion;
		return pipeline;
	}

	private BindGroupHandle EnsureBindGroup(uint32 viewIndex, uint32 frameIndex, TextureViewHandle source, uint64 generation)
	{
		if (!source.IsValid)
			return .Invalid;

		ref Slot slot = ref mSlots.At(viewIndex, frameIndex);
		if ((slot.Group.IsValid) && (slot.View == source) && (slot.Generation == generation))
			return slot.Group;

		if (slot.Group.IsValid)
			mDevice.DestroyBindGroup(ref slot.Group);

		var entries = BindGroupEntry[1](BindGroupEntry.TextureEntry(source));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 1);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		slot.Group = bindGroup;
		slot.View = source;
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
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
