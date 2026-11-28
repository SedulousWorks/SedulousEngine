using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Maps a high dynamic range image down to what a display can show, compositing the bloom and
/// the occlusion on the way.
///
/// Declared once per view, after that view's forward pass.
class TonemapPass
{
	private const TextureFormat cHdrFormat = .RGBA16Float;

	/// One frame can hold views with DIFFERENT target formats, an offscreen thumbnail beside
	/// the window say, so the pipelines are cached per format. Destroying one on a format
	/// mismatch would destroy a pipeline an earlier view of the same frame still refers to.
	private const int cMaxPipelineFormats = 4;

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private uint32 mFramesInFlight = 2;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private PipelineEntry[cMaxPipelineFormats] mPipelines = .();

	/// Linear and clamped, for the bloom composite.
	private SamplerHandle mSampler = .Invalid;

	/// A view's bind group for one frame in flight, and what it was built from.
	private struct Slot
	{
		public BindGroupHandle Group;
		public BindGroupInputs<5> Inputs;
	}
	/// Per (view and use, frame in flight), however many views a frame has. Two uses per view a
	/// frame: the scene's tone map, and a scaled view's present copy.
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

	public TextureFormat HdrFormat => cHdrFormat;

	public Result<void> Initialize()
	{
		// The scene, the bloom, the occlusion, the adapted luminance and the grading table,
		// all sampled through one linear sampler.
		var entries = BindGroupLayoutEntry[6](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.SampledTexture(1, .Fragment),
			BindGroupLayoutEntry.SampledTexture(2, .Fragment),
			BindGroupLayoutEntry.SampledTexture(3, .Fragment),
			BindGroupLayoutEntry.SampledTexture(4, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 6);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pushRange = PushConstantRange();
		pushRange.Stages = .Fragment;
		pushRange.Offset = 0;
		pushRange.Size = sizeof(TonemapPush);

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
		samplerDesc.Label = "tonemap.bloomSampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mSampler = sampler;

		return .Ok;
	}

	/// Declares the pass: read the scene, the bloom and the occlusion, and write the display
	/// image into this view's sub rectangle.
	///
	/// The bind group is built at EXECUTE time, because the inputs are transients the graph
	/// only resolves then.
	public void DeclareTonemap(RenderGraph graph, RGHandle hdr, RGHandle bloom, RGHandle ao,
		RGHandle ldr, bool clearColor, ClearColor clear, TextureFormat ldrFormat, int32 viewportX,
		int32 viewportY, uint32 viewportWidth, uint32 viewportHeight, uint32 frameIndex,
		uint32 viewIndex, float exposure = 1.0f, float bloomIntensity = 0.0f,
		Float2 uvScale = .(1, 1), Float2 uvOffset = .(0, 0), float aoStrength = 0.0f,
		bool debugShowAo = false, bool agx = true, bool sceneYFlipped = false,
		TonemapAutoExposure autoExposure = .(), TonemapGrading grading = .(), bool copyOnly = false,
		ContentRotation turn = .None, Float4 fade = .(0, 0, 0, 0))
	{
		let pipeline = EnsurePipeline(ldrFormat);
		if (!pipeline.IsValid)
			return;

		// The present copy has slots of its own: the tone map's group for this view is still
		// referenced by commands recorded earlier in the frame.
		let use = copyOnly ? 1 : 0;
		let viewUse = viewIndex * 2 + (uint32)use;

		// The scene input is mirrored on a backend that flips clip space, unless the temporal
		// resolve already unmirrored it; the shader compensates here when it did not.
		let flipSceneY = sceneYFlipped && mDevice.NeedsClipSpaceYFlip;

		// Both are optional, and an unbound slot falls back to the scene view: any valid
		// texture will do, because the shader gates on the flags rather than on the binding.
		let autoOn = (autoExposure.View.IsValid) && autoExposure.Enabled;
		let gradeOn = (grading.View.IsValid) && (grading.LutSize >= 2.0f);

		var push = TonemapPush();
		push.Exposure = exposure;
		push.BloomIntensity = bloomIntensity;
		push.UvScale = uvScale;
		push.UvOffset = uvOffset;
		push.AoStrength = aoStrength;
		push.DebugShowAo = debugShowAo ? 1.0f : 0.0f;
		push.Operator = copyOnly ? 2.0f : (agx ? 1.0f : 0.0f);
		push.FlipSceneY = flipSceneY ? 1.0f : 0.0f;
		push.AutoExposure = autoOn ? 1.0f : 0.0f;
		push.AutoKey = autoExposure.Key;
		push.AutoMin = autoExposure.MinExposure;
		push.AutoMax = autoExposure.MaxExposure;
		push.GradeIntensity = gradeOn ? grading.Intensity : 0.0f;
		push.LutSize = gradeOn ? grading.LutSize : 0.0f;
		push.EncodeOutput = EncodesOnWrite(ldrFormat) ? 0.0f : 1.0f;
		push.Rotation = (float)(uint32)turn;
		// The present copy's image is already faded.
		push.Fade = copyOnly ? .(0, 0, 0, 0) : fade;

		let load = clearColor ? LoadOp.Clear : LoadOp.Load;
		let autoView = autoOn ? autoExposure.View : TextureViewHandle.Invalid;
		let autoGeneration = autoOn ? autoExposure.Generation : 0;
		let autoHandle = autoExposure.Handle;
		let lutView = gradeOn ? grading.View : TextureViewHandle.Invalid;
		let lutUid = gradeOn ? grading.Uid : 0;

		graph.AddRenderPass("tonemap", scope (builder) =>
			{
				builder.SetColorTarget(0, ldr, load, .Store, clear);
				builder.ReadTexture(hdr);
				builder.ReadTexture(bloom);
				builder.ReadTexture(ao);
				if ((autoView.IsValid) && autoHandle.IsValid)
					builder.ReadTexture(autoHandle);

				builder.SetViewport(viewportX, viewportY, viewportWidth, viewportHeight);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						let hdrView = graph.GetTextureView(hdr);
						let hdrGeneration = graph.GetTextureGeneration(hdr);
						var inputs = BindGroupInputs<5>();
						inputs.Set(0, hdrView, hdrGeneration);
						inputs.Set(1, graph.GetTextureView(bloom), graph.GetTextureGeneration(bloom));
						inputs.Set(2, graph.GetTextureView(ao), graph.GetTextureGeneration(ao));
						// Unused bindings take the HDR view, as the layout needs a texture there.
						inputs.Set(3, (autoView.IsValid) ? autoView : hdrView, (autoView.IsValid) ? autoGeneration : hdrGeneration);
						inputs.Set(4, (lutView.IsValid) ? lutView : hdrView, (lutView.IsValid) ? lutUid : hdrGeneration);
						let bindGroup = EnsureBindGroup(viewUse, frameIndex, inputs);
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(TonemapPush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});
	}

	/// Whether the target turns what the shader writes into display values by itself: an sRGB
	/// format encodes on write, and a float target is linear and encoded wherever it is shown.
	/// Only a plain UNORM target takes the display encoding as written.
	private static bool EncodesOnWrite(TextureFormat format) =>
		TextureFormats.IsSrgb(format) || TextureFormats.IsFloat(format);

	/// The pipeline for a target format, built once and rebuilt only when the shader reloads.
	///
	/// NEVER destroyed on a format mismatch: a frame can hold views with different formats,
	/// and an earlier view's commands still refer to their pipeline.
	private RenderPipelineHandle EnsurePipeline(TextureFormat format)
	{
		let shaderVersion = mShaders.Version("tonemap");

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

		let vertex = mShaders.GetVariant("tonemap", .Vertex, .None);
		let fragment = mShaders.GetVariant("tonemap", .Fragment, .None);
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
		// More distinct formats in one run than slots is not a real case, so the first is
		// evicted rather than the cache growing.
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
		desc.Label = "tonemap";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		mPipelines[index].Pipeline = pipeline;
		mPipelines[index].Format = format;
		mPipelines[index].ShaderVersion = shaderVersion;
		return pipeline;
	}

	/// One group per (view, frame) slot, kept while EVERY input is the same view of the same
	/// texture (BindGroupInputs: the HDR, bloom and AO transients, the adapted exposure and the
	/// grading LUT, each with its generation). One generation folded from them all collided: the
	/// exposure's two ping pong textures, folded in with the transients', could land on last
	/// frame's value, and the group kept the other exposure texture, so every other frame showed
	/// a stale exposure.
	private BindGroupHandle EnsureBindGroup(uint32 viewUse, uint32 frameIndex, BindGroupInputs<5> inputs)
	{
		if (!inputs.Complete)
			return .Invalid;

		ref Slot slot = ref mSlots.At(viewUse, frameIndex);
		if ((slot.Group.IsValid) && slot.Inputs.Matches(inputs))
			return slot.Group;

		if (slot.Group.IsValid)
			mDevice.DestroyBindGroup(ref slot.Group);

		var entries = BindGroupEntry[6](
			BindGroupEntry.TextureEntry(inputs.Views[0]),
			BindGroupEntry.TextureEntry(inputs.Views[1]),
			BindGroupEntry.TextureEntry(inputs.Views[2]),
			BindGroupEntry.TextureEntry(inputs.Views[3]),
			BindGroupEntry.TextureEntry(inputs.Views[4]),
			BindGroupEntry.SamplerEntry(mSampler));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 6);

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
