using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Temporal antialiasing: this frame's jittered image blended with the accumulated history,
/// reprojected through the motion vectors.
///
/// Each view keeps a PING PONG pair of history targets: the resolve reads one and writes the
/// other, because a target cannot be both at once.
class TaaPass
{
	public const TextureFormat HistoryFormat = .RGBA16Float;

	/// One view's pair, and which of them is next to be written.
	private struct ViewHistory
	{
		public TextureHandle[2] Textures;
		public TextureViewHandle[2] Views;
		public ResourceState[2] States;
		public uint32 Width;
		public uint32 Height;
		public uint32 Current;
		/// False until something has been accumulated, and again after a resize.
		public bool Valid;
	}

	private IDevice mDevice;
	private ShaderSystem mShaders;
	/// BORROWED. Null: the GPU is idled before a replaced bind group is destroyed.
	private GpuRetireQueue mRetire = null;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private RenderPipelineHandle mPipeline = .Invalid;
	private uint64 mPipelineShaderVersion = 0;

	private SamplerHandle mPointSampler = .Invalid;
	private SamplerHandle mLinearSampler = .Invalid;

	/// Per history slot (RenderFrame.HistorySlotFor), grown to however many a frame has.
	private List<ViewHistory> mViews = new .() ~ delete _;
	/// One bind group per history view being READ, rebuilt when ANY of the frame's transient
	/// inputs (the jittered colour, motion, depth) is a different view or texture.
	private BindGroupCache<3> mBindGroups = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders)
	{
		mDevice = device;
		mShaders = shaders;
	}

	public ~this()
	{
		Shutdown();
	}

	public TextureFormat Format => HistoryFormat;

	/// The queue a replaced bind group is retired into, since a frame in flight may still use it.
	public void SetRetireQueue(GpuRetireQueue retire) => mRetire = retire;

	public Result<void> Initialize()
	{
		var entries = BindGroupLayoutEntry[6](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.SampledTexture(1, .Fragment),
			BindGroupLayoutEntry.SampledTexture(2, .Fragment),
			BindGroupLayoutEntry.SampledTexture(3, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment),
			BindGroupLayoutEntry.Sampler(1, .Fragment));

		// The depth is read through the POINT sampler only, and a depth format may not be
		// declared filterable. One backend ignores the annotation; another rejects the pair.
		entries[3].TextureSampleType = .UnfilterableFloat;
		entries[4].SamplerNonFiltering = true;

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 6);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pushRange = PushConstantRange();
		pushRange.Stages = .Fragment;
		pushRange.Offset = 0;
		pushRange.Size = sizeof(TaaPush);

		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);
		pipelineLayoutDesc.PushConstantRanges = .(&pushRange, 1);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		if (!(MakeSampler(.Nearest) case .Ok(let point)))
			return .Err;
		mPointSampler = point;
		if (!(MakeSampler(.Linear) case .Ok(let linear)))
			return .Err;
		mLinearSampler = linear;

		mPipeline = MakePipeline();
		if (!mPipeline.IsValid)
			return .Err;

		return .Ok;
	}

	/// Forgets history slot `slot`'s accumulated state, the frame having handed the slot to
	/// another view (RenderFrame.HistorySlotFor): its next frame starts fresh rather than
	/// blending in what the slot's previous view saw.
	public void InvalidateHistory(uint32 slot)
	{
		if (slot < (uint32)mViews.Count)
			mViews[slot].Valid = false;
	}

	/// Resolves one view: reads this frame's jittered image, the previous history, the motion
	/// and the depth; writes the resolved image and the next frame's history.
	///
	/// The input comes back unchanged when the view cannot be resolved, so the frame carries
	/// on with an aliased image rather than a missing one.
	public RGHandle DeclareTaa(RenderGraph graph, RGHandle current, RGHandle motion,
		RGHandle depth, uint32 viewIndex, uint32 width, uint32 height, int32 viewportX, int32 viewportY,
		uint32 viewportWidth, uint32 viewportHeight, float blendFactor, float varianceGamma, float motionScale, float nearPlane, float farPlane, bool orthographic)
	{
		if ((width == 0) || (height == 0))
			return current;
		while (mViews.Count <= (int)viewIndex)
			mViews.Add(default); // one per history slot, however many

		let shaderVersion = mShaders.Version("taa");
		if (shaderVersion != mPipelineShaderVersion)
		{
			if (mPipeline.IsValid)
				mDevice.DestroyRenderPipeline(ref mPipeline);

			mPipeline = MakePipeline();
			mPipelineShaderVersion = shaderVersion;
		}

		if (!mPipeline.IsValid)
			return current;

		if (!EnsureHistory(ref mViews[viewIndex], width, height))
			return current;

		let currentSlot = mViews[viewIndex].Current;
		let previousSlot = currentSlot ^ 1;

		let resolved = graph.CreateTransient("taa.resolved", .(HistoryFormat, width, height));

		let historyPrevious = graph.ImportTarget("taa.histPrev",
			mViews[viewIndex].Textures[previousSlot], mViews[viewIndex].Views[previousSlot],
			ResourceState.ShaderRead, mViews[viewIndex].States[previousSlot]);
		mViews[viewIndex].States[previousSlot] = .ShaderRead;

		let historyCurrent = graph.ImportTarget("taa.histCur",
			mViews[viewIndex].Textures[currentSlot], mViews[viewIndex].Views[currentSlot],
			ResourceState.RenderTarget, mViews[viewIndex].States[currentSlot]);
		mViews[viewIndex].States[currentSlot] = .RenderTarget;

		var push = TaaPush();
		push.TexelSize = .(1.0f / (float)width, 1.0f / (float)height);
		push.BlendFactor = blendFactor;
		push.HistoryValid = mViews[viewIndex].Valid ? 1.0f : 0.0f;
		push.VarianceGamma = varianceGamma;
		push.MotionScale = motionScale;
		push.NearPlane = nearPlane;
		push.FarPlane = (farPlane > nearPlane) ? farPlane : 1000.0f;
		push.Orthographic = orthographic ? 1 : 0;
		push.VpMin = .((float)viewportX / (float)width, (float)viewportY / (float)height);
		push.VpSize = .((float)((viewportWidth == 0) ? width : viewportWidth) / (float)width,
			(float)((viewportHeight == 0) ? height : viewportHeight) / (float)height);

		let previousView = mViews[viewIndex].Views[previousSlot];

		graph.AddRenderPass("taa", scope (builder) =>
			{
				builder.SetColorTarget(0, resolved, .Clear, .Store, .Black);
				builder.SetColorTarget(1, historyCurrent, .Clear, .Store, .Black);

				builder.ReadTexture(current);
				// Last frame's history, which orders this after whatever wrote it.
				builder.ReadTexture(historyPrevious);
				builder.ReadTexture(motion);
				builder.ReadTexture(depth);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						var inputs = BindGroupInputs<3>();
						inputs.Set(0, graph.GetTextureView(current), graph.GetTextureGeneration(current));
						inputs.Set(1, graph.GetTextureView(motion), graph.GetTextureGeneration(motion));
						inputs.Set(2, graph.GetTextureView(depth), graph.GetTextureGeneration(depth));
						let bindGroup = EnsureBindGroup(previousView, inputs);
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(mPipeline);
						encoder.SetBindGroup(0, bindGroup);

						var constants = push;
						encoder.SetPushConstants(.Fragment, 0, sizeof(TaaPush), &constants);
						encoder.Draw(3, 1, 0, 0);
					});
			});

		// What was written this frame is what the next one reads.
		mViews[viewIndex].Current = previousSlot;
		mViews[viewIndex].Valid = true;
		return resolved;
	}

	private Result<SamplerHandle> MakeSampler(FilterMode filter)
	{
		var desc = SamplerDesc();
		desc.MinFilter = filter;
		desc.MagFilter = filter;
		desc.MipmapFilter = (filter == .Nearest) ? .Nearest : .Linear;
		desc.AddressU = .ClampToEdge;
		desc.AddressV = .ClampToEdge;
		desc.AddressW = .ClampToEdge;

		if (!(mDevice.CreateSampler(desc) case .Ok(let sampler)))
			return .Err;
		return .Ok(sampler);
	}

	/// A view's pair of history targets, recreated when the size changes.
	private bool EnsureHistory(ref ViewHistory history, uint32 width, uint32 height)
	{
		if ((history.Textures[0].IsValid) && (history.Width == width) && (history.Height == height))
			return true;

		DestroyHistory(ref history);

		for (int i < 2)
		{
			// rgb is the accumulated colour; alpha is NOT colour: it holds the previous frame's
			// linear view depth, which taa.ps reads back for the disocclusion test (a texture
			// channel rather than a second depth ping pong; nothing downstream reads it).
			var textureDesc = TextureDesc();
			textureDesc.Format = HistoryFormat;
			textureDesc.Width = width;
			textureDesc.Height = height;
			textureDesc.Usage = .RenderTarget | .Sampled;
			textureDesc.Label = "taa.history";

			if (!(mDevice.CreateTexture(textureDesc) case .Ok(let texture)))
			{
				DestroyHistory(ref history);
				return false;
			}
			history.Textures[i] = texture;

			var viewDesc = TextureViewDesc();
			viewDesc.Format = HistoryFormat;
			viewDesc.Dimension = .Texture2D;

			if (!(mDevice.CreateTextureView(texture, viewDesc) case .Ok(let view)))
			{
				DestroyHistory(ref history);
				return false;
			}
			history.Views[i] = view;
			history.States[i] = .Undefined;
		}

		history.Width = width;
		history.Height = height;
		history.Current = 0;
		// The size changed, so what was accumulated describes a different image.
		history.Valid = false;
		return true;
	}

	private void DestroyHistory(ref ViewHistory history)
	{
		for (int i < 2)
		{
			if (history.Views[i].IsValid)
				mDevice.DestroyTextureView(ref history.Views[i]);
			if (history.Textures[i].IsValid)
				mDevice.DestroyTexture(ref history.Textures[i]);
		}

		history.Width = 0;
		history.Height = 0;
		history.Valid = false;
	}

	private RenderPipelineHandle MakePipeline()
	{
		let vertex = mShaders.GetVariant("taa", .Vertex, .None);
		let fragment = mShaders.GetVariant("taa", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		// The resolved image and the history it becomes, written in one pass.
		var targets = ColorTargetState[2](.(), .());
		targets[0].Format = HistoryFormat;
		targets[1].Format = HistoryFormat;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&targets[0], 2);

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = "taa";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		return pipeline;
	}

	private BindGroupHandle EnsureBindGroup(TextureViewHandle historyPrevious, BindGroupInputs<3> inputs)
	{
		if ((!historyPrevious.IsValid) || !inputs.Complete)
			return .Invalid;

		let cached = mBindGroups.Find(historyPrevious, inputs, var stale);
		if (cached.IsValid)
			return cached;
		BindGroups.Retire(mDevice, mRetire, ref stale); // a frame in flight may still use it

		var entries = BindGroupEntry[6](
			BindGroupEntry.TextureEntry(inputs.Views[0]),
			BindGroupEntry.TextureEntry(historyPrevious),
			BindGroupEntry.TextureEntry(inputs.Views[1]),
			BindGroupEntry.TextureEntry(inputs.Views[2]),
			BindGroupEntry.SamplerEntry(mPointSampler),
			BindGroupEntry.SamplerEntry(mLinearSampler));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 6);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mBindGroups.Store(historyPrevious, inputs, bindGroup);
		return bindGroup;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		mBindGroups.Release(scope (bindGroup) => { var group = bindGroup; mDevice.DestroyBindGroup(ref group); });

		for (var history in ref mViews)
			DestroyHistory(ref history);
		mViews.Clear();

		if (mPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPipeline);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mPointSampler.IsValid)
			mDevice.DestroySampler(ref mPointSampler);
		if (mLinearSampler.IsValid)
			mDevice.DestroySampler(ref mLinearSampler);
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
