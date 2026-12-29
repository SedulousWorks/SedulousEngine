using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Bends the lit image by the view's distortion offsets: one full screen pass, declared only
/// when the view has something that distorts (ForwardPass.DeclareDistortion answers the offsets,
/// or an invalid handle). After the blended pass and before bloom and the tone map, so the bent
/// picture holds the blended work and is still in high range for the passes after it.
class DistortionPass
{
	/// Matches the scene's own.
	public const TextureFormat cHdrFormat = .RGBA16Float;

	private IDevice mDevice;
	private ShaderSystem mShaders;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private RenderPipelineHandle mPipeline = .Invalid;
	private uint64 mPipelineShaderVersion = 0;
	private SamplerHandle mLinearSampler = .Invalid;
	private SamplerHandle mPointSampler = .Invalid;

	/// A view's bind group for one frame in flight, and the views it was built from.
	private struct Slot
	{
		public BindGroupHandle Group;
		public BindGroupInputs<3> Inputs;
	}
	/// Per (view, frame in flight), however many views a frame has.
	private ViewSlots<Slot> mSlots = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;
		mSlots.SetFramesInFlight(Max(framesInFlight, (uint32)1));
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// The scene sampled linearly, so a fraction of a pixel of offset moves the picture
		// smoothly; the offsets and the depth sampled by point, and declared unfilterable, as one
		// backend requires for a depth.
		var entries = BindGroupLayoutEntry[5](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.SampledTexture(1, .Fragment),
			BindGroupLayoutEntry.SampledTexture(2, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment),
			BindGroupLayoutEntry.Sampler(1, .Fragment));
		entries[1].TextureSampleType = .UnfilterableFloat;
		entries[2].TextureSampleType = .UnfilterableFloat;
		entries[4].SamplerNonFiltering = true;

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 5);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pushRange = PushConstantRange();
		pushRange.Stages = .Fragment;
		pushRange.Offset = 0;
		pushRange.Size = sizeof(DistortionApplyPush);

		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);
		pipelineLayoutDesc.PushConstantRanges = .(&pushRange, 1);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		var linear = SamplerDesc();
		linear.MinFilter = .Linear;
		linear.MagFilter = .Linear;
		linear.MipmapFilter = .Nearest;
		linear.AddressU = .ClampToEdge;
		linear.AddressV = .ClampToEdge;
		linear.AddressW = .ClampToEdge;
		linear.Label = "distortion.linear";
		if (!(mDevice.CreateSampler(linear) case .Ok(let linearSampler)))
			return .Err;
		mLinearSampler = linearSampler;

		// Nearest THROUGHOUT, the mip filter included: a linear mip filter counts as filtering,
		// which an unfilterable binding refuses.
		var point = linear;
		point.MinFilter = .Nearest;
		point.MagFilter = .Nearest;
		point.Label = "distortion.point";
		if (!(mDevice.CreateSampler(point) case .Ok(let pointSampler)))
			return .Err;
		mPointSampler = pointSampler;

		return .Ok;
	}

	/// Bends `scene` by `offsets` into a fresh image of its size, which it answers; `scene`
	/// itself when `offsets` is invalid. `depth` is the single sampled scene depth the offsets
	/// were drawn against. The viewport is the view's rectangle of the width by height images.
	public RGHandle DeclareApply(RenderGraph graph, RGHandle scene, RGHandle offsets, RGHandle depth,
		uint32 width, uint32 height, int32 viewportX, int32 viewportY, uint32 viewportWidth,
		uint32 viewportHeight, uint32 frameIndex, uint32 viewIndex)
	{
		if ((width == 0) || (height == 0) || !offsets.IsValid)
			return scene;
		let pipeline = EnsurePipeline();
		if (!pipeline.IsValid)
			return scene;

		let bent = graph.CreateTransient("distortion.applied", .(cHdrFormat, width, height));

		// Half a texel inside the view's rectangle, so a linear sample at its edge does not blend
		// in a neighbour's.
		let texel = Float2(1.0f / (float)width, 1.0f / (float)height);
		var push = DistortionApplyPush();
		push.ViewportMin = .(((float)viewportX + 0.5f) * texel.X, ((float)viewportY + 0.5f) * texel.Y);
		push.ViewportMax = .(((float)viewportX + (float)viewportWidth - 0.5f) * texel.X,
			((float)viewportY + (float)viewportHeight - 0.5f) * texel.Y);

		graph.AddRenderPass("distortion.apply", scope (builder) =>
			{
				builder.SetColorTarget(0, bent, .Clear, .Store, .(0, 0, 0, 0));
				builder.ReadTexture(scene);
				builder.ReadTexture(offsets);
				builder.ReadTexture(depth);
				builder.SetViewport(0, 0, width, height);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						var inputs = BindGroupInputs<3>();
						inputs.Set(0, graph.GetTextureView(scene), graph.GetTextureGeneration(scene));
						inputs.Set(1, graph.GetTextureView(offsets), graph.GetTextureGeneration(offsets));
						inputs.Set(2, graph.GetTextureView(depth), graph.GetTextureGeneration(depth));
						let bindGroup = EnsureBindGroup(viewIndex, frameIndex, inputs);
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(DistortionApplyPush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});
		return bent;
	}

	private RenderPipelineHandle EnsurePipeline()
	{
		// Hot reload bumps the version, which rebuilds the pipeline.
		let shaderVersion = mShaders.Version("distortion_apply");
		if ((mPipeline.IsValid) && (mPipelineShaderVersion == shaderVersion))
			return mPipeline;

		let vertex = mShaders.GetVariant("distortion_apply", .Vertex, .None);
		let fragment = mShaders.GetVariant("distortion_apply", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		if (mPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPipeline);

		var color = ColorTargetState();
		color.Format = cHdrFormat;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = "distortion_apply";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		mPipeline = pipeline;
		mPipelineShaderVersion = shaderVersion;
		return pipeline;
	}

	private BindGroupHandle EnsureBindGroup(uint32 viewIndex, uint32 frameIndex, BindGroupInputs<3> inputs)
	{
		if (!inputs.Complete)
			return .Invalid;

		ref Slot slot = ref mSlots.At(viewIndex, frameIndex);
		if ((slot.Group.IsValid) && slot.Inputs.Matches(inputs))
			return slot.Group;

		if (slot.Group.IsValid)
			mDevice.DestroyBindGroup(ref slot.Group);

		var entries = BindGroupEntry[5](
			BindGroupEntry.TextureEntry(inputs.Views[0]),
			BindGroupEntry.TextureEntry(inputs.Views[1]),
			BindGroupEntry.TextureEntry(inputs.Views[2]),
			BindGroupEntry.SamplerEntry(mLinearSampler),
			BindGroupEntry.SamplerEntry(mPointSampler));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 5);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		slot.Group = bindGroup;
		slot.Inputs = inputs;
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

		if (mPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPipeline);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mLinearSampler.IsValid)
			mDevice.DestroySampler(ref mLinearSampler);
		if (mPointSampler.IsValid)
			mDevice.DestroySampler(ref mPointSampler);
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
