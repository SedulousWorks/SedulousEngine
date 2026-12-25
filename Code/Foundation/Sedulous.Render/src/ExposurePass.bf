using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Automatic exposure: the eye adapting to the scene.
///
/// One single pixel pass per view measures the frame's geometric mean luminance over a fixed
/// sixteen by sixteen grid of samples across the view's sub rectangle, and eases the PREVIOUS
/// adapted value towards it. The adapted pixel is a persistent per view ping pong, imported
/// into the graph so the tonemap reads it along a real edge, and the tonemap is what turns it
/// into a multiplier clamped to the authored exposure window.
class ExposurePass
{
	public const TextureFormat cFormat = .R16Float;

	private struct ViewState
	{
		public TextureHandle[2] Textures;
		public TextureViewHandle[2] Views;
		public ResourceState[2] States;
		public uint32 Current;
		public bool Valid;
		public uint64 Generation;
		/// The last declared pass took the measured value outright rather than easing.
		public bool Snapped;
		/// The scene the history belongs to (ExtractedScene.SceneSerial).
		public uint64 SceneSerial;
	}

	private struct Entry
	{
		public BindGroupHandle BindGroup;
		public TextureViewHandle Hdr;
		public TextureViewHandle Previous;
		public uint64 Generation;
	}

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private uint32 mFramesInFlight;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private RenderPipelineHandle mPipeline = .Invalid;
	private uint64 mPipelineShaderVersion = 0;
	private SamplerHandle mSampler = .Invalid;

	/// Per history slot (RenderFrame.HistorySlotFor), grown to however many a frame has.
	private List<ViewState> mViews = new .() ~ delete _;
	/// Per (history slot, frame in flight).
	private ViewSlots<Entry> mBindGroups = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;
		mFramesInFlight = (framesInFlight < 1) ? 1 : framesInFlight;
		mBindGroups.SetFramesInFlight(mFramesInFlight);
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		var entries = BindGroupLayoutEntry[3](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.SampledTexture(1, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 3);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pushRange = PushConstantRange();
		pushRange.Stages = .Fragment;
		pushRange.Offset = 0;
		pushRange.Size = sizeof(ExposurePush);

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
		samplerDesc.Label = "exposure.sampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mSampler = sampler;

		return .Ok;
	}

	/// Whether `viewIndex`'s last declared pass took the measured value outright (its first
	/// frame, or the first of another scene) instead of easing from the last frame.
	public bool Snapped(uint32 viewIndex) => (viewIndex < (uint32)mViews.Count) && mViews[(int)viewIndex].Snapped;

	/// Forgets history slot `slot`'s accumulated state, the frame having handed the slot to
	/// another view (RenderFrame.HistorySlotFor): its next frame starts fresh rather than
	/// blending in what the slot's previous view saw.
	public void InvalidateHistory(uint32 slot)
	{
		if (slot < (uint32)mViews.Count)
			mViews[(int)slot].Valid = false;
	}

	/// Measures and adapts for one view. Answers the ADAPTED single pixel, left in ShaderRead
	/// for the tonemap to read, or an empty result when the pass cannot run. `sceneSerial` names
	/// the scene the view shows: when it changes the history is dropped and the new scene's
	/// exposure snaps, rather than easing from the old scene's over a second or two.
	public ExposureResult DeclareExposure(RenderGraph graph, RGHandle hdr, uint32 viewIndex,
		uint32 frameIndex, Float2 uvScale, Float2 uvOffset, float deltaSeconds, float adaptSpeed,
		uint64 sceneSerial = 0)
	{
		var result = ExposureResult();

		let pipeline = EnsurePipeline();
		if (!pipeline.IsValid)
			return result;

		let view = (int)viewIndex;
		while (mViews.Count <= view)
			mViews.Add(default); // one per history slot, however many
		if (!EnsureState(ref mViews[view]))
			return result;
		// Another scene in this view (a level loaded, or the slot taken by another view's scene):
		// its exposure starts at its own level, where easing from the old scene's read as a dim
		// and brighten at every level start.
		if (mViews[view].SceneSerial != sceneSerial)
		{
			mViews[view].Valid = false;
			mViews[view].SceneSerial = sceneSerial;
		}
		mViews[view].Snapped = !mViews[view].Valid;

		let currentSlot = mViews[view].Current;
		let previousSlot = currentSlot ^ 1;

		let previousHandle = graph.ImportTarget("exposure.prev",
			mViews[view].Textures[previousSlot], mViews[view].Views[previousSlot],
			ResourceState.ShaderRead, mViews[view].States[previousSlot]);
		mViews[view].States[previousSlot] = .ShaderRead;

		let currentHandle = graph.ImportTarget("exposure.cur",
			mViews[view].Textures[currentSlot], mViews[view].Views[currentSlot],
			ResourceState.ShaderRead, mViews[view].States[currentSlot]);
		mViews[view].States[currentSlot] = .ShaderRead;

		var push = ExposurePush();
		push.UvScale = uvScale;
		push.UvOffset = uvOffset;
		push.DtSpeed = Max(deltaSeconds, 0.0f) * Max(adaptSpeed, 0.0f);
		push.HistoryValid = mViews[view].Valid ? 1.0f : 0.0f;

		let previousView = mViews[view].Views[previousSlot];

		// A slot PER VIEW AND FRAME. The previous view ping pongs every frame, so a slot keyed
		// on the view alone mismatches every frame, and rebuilding it then frees a set the
		// previous frame's command buffer is still reading. Folding the frame in means a slot
		// is only rewritten once that many frames have passed, its buffer long since done.

		graph.AddRenderPass("exposure.measure", scope (builder) =>
			{
				builder.SetColorTarget(0, currentHandle, .Clear, .Store, .Black);
				builder.ReadTexture(hdr);
				builder.ReadTexture(previousHandle);
				builder.SetViewport(0, 0, 1, 1);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						let bindGroup = EnsureBindGroup(viewIndex, frameIndex, graph.GetTextureView(hdr),
							previousView, graph.GetTextureGeneration(hdr));
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(ExposurePush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});

		mViews[view].Valid = true;
		// Next frame writes the other slot.
		mViews[view].Current = previousSlot;

		result.Handle = currentHandle;
		result.View = mViews[view].Views[currentSlot];
		result.Generation = mViews[view].Generation + currentSlot;
		return result;
	}

	private bool EnsureState(ref ViewState state)
	{
		if (state.Textures[0].IsValid)
			return true;

		for (int i < 2)
		{
			var textureDesc = TextureDesc();
			textureDesc.Format = cFormat;
			textureDesc.Width = 1;
			textureDesc.Height = 1;
			textureDesc.Usage = .RenderTarget | .Sampled;
			textureDesc.Label = "exposure.adapted";

			if (!(mDevice.CreateTexture(textureDesc) case .Ok(let texture)))
			{
				DestroyState(ref state);
				return false;
			}
			state.Textures[i] = texture;

			var viewDesc = TextureViewDesc();
			viewDesc.Format = cFormat;
			viewDesc.Dimension = .Texture2D;

			if (!(mDevice.CreateTextureView(texture, viewDesc) case .Ok(let view)))
			{
				DestroyState(ref state);
				return false;
			}
			state.Views[i] = view;
			state.States[i] = .Undefined;
		}

		state.Current = 0;
		state.Valid = false;
		state.Generation += 2;
		return true;
	}

	private void DestroyState(ref ViewState state)
	{
		for (int i < 2)
		{
			if (state.Views[i].IsValid)
				mDevice.DestroyTextureView(ref state.Views[i]);
			if (state.Textures[i].IsValid)
				mDevice.DestroyTexture(ref state.Textures[i]);
		}

		state.Valid = false;
	}

	private RenderPipelineHandle EnsurePipeline()
	{
		let shaderVersion = mShaders.Version("exposure_measure");
		if ((mPipeline.IsValid) && (mPipelineShaderVersion == shaderVersion))
			return mPipeline;

		let vertex = mShaders.GetVariant("exposure_measure", .Vertex, .None);
		let fragment = mShaders.GetVariant("exposure_measure", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		if (mPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPipeline);

		var color = ColorTargetState();
		color.Format = cFormat;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = "exposure.measure";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		mPipeline = pipeline;
		mPipelineShaderVersion = shaderVersion;
		return mPipeline;
	}

	private BindGroupHandle EnsureBindGroup(uint32 view, uint32 frameIndex, TextureViewHandle hdr, TextureViewHandle previous,
		uint64 generation)
	{
		if ((!hdr.IsValid) || (!previous.IsValid))
			return .Invalid;
		ref Entry slot = ref mBindGroups.At(view, frameIndex);

		if ((slot.BindGroup.IsValid) && (slot.Hdr == hdr)
			&& (slot.Previous == previous)
			&& (slot.Generation == generation))
			return slot.BindGroup;

		if (slot.BindGroup.IsValid)
			mDevice.DestroyBindGroup(ref slot.BindGroup);

		var entries = BindGroupEntry[3](
			BindGroupEntry.TextureEntry(hdr),
			BindGroupEntry.TextureEntry(previous),
			BindGroupEntry.SamplerEntry(mSampler));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 3);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		slot.BindGroup = bindGroup;
		slot.Hdr = hdr;
		slot.Previous = previous;
		slot.Generation = generation;
		return bindGroup;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		for (var slot in ref mBindGroups.All)
		{
			if (slot.BindGroup.IsValid)
				mDevice.DestroyBindGroup(ref slot.BindGroup);
		}

		for (var state in ref mViews)
			DestroyState(ref state);
		mViews.Clear();

		if (mPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPipeline);
		if (mSampler.IsValid)
			mDevice.DestroySampler(ref mSampler);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
