using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.RHI.Validation;

namespace Sedulous.RHI.Validation.Tests;

/// A validated backend over the null one, plus a capture of what it reports.
///
/// The null backend is the right thing under it: the layer must be TRANSPARENT, so what is
/// under it should do nothing interesting, and every message then comes from the layer.
class ValidationFixture
{
	public CapturedMessages Messages = new .() ~ delete _;
	private IBackend mInner ~ delete _;
	public IBackend Backend ~ delete _;
	public IDevice Device;

	// Everything handed out by the helpers below, plus whatever a test hands over with Own.
	// The null backend does not track what it creates, so an undestroyed resource is a leak;
	// the validation layer only REPORTS live ones, which is a diagnostic rather than a sweep.
	private List<BufferHandle> mBuffers = new .() ~ delete _;
	private List<TextureHandle> mTextures = new .() ~ delete _;
	private List<TextureViewHandle> mViews = new .() ~ delete _;
	private List<ICommandPool> mPools = new .() ~ delete _;
	private List<ShaderModuleHandle> mModules = new .() ~ delete _;
	private List<RenderPipelineHandle> mRenderPipelines = new .() ~ delete _;
	private List<ComputePipelineHandle> mComputePipelines = new .() ~ delete _;
	private List<IFence> mFences = new .() ~ delete _;
	private List<PipelineLayoutHandle> mPipelineLayouts = new .() ~ delete _;
	private List<SamplerHandle> mSamplers = new .() ~ delete _;
	private List<BindGroupHandle> mBindGroups = new .() ~ delete _;
	private List<BindGroupLayoutHandle> mBindGroupLayouts = new .() ~ delete _;

	public this(bool createDevice = true)
	{
		mInner = NullRhi.CreateBackend();
		Backend = ValidationRhi.Wrap(mInner);

		if (createDevice)
		{
			if (Backend.EnumerateAdapters()[0].CreateDevice(.()) case .Ok(let device))
				Device = device;
			// Whatever enumerating and creating reported is not what a test is asking
			// about, so the capture starts clean.
			Messages.Clear();
		}
	}

	/// Frees what the tests left live, in dependency order, then the device.
	///
	/// A test that wants to observe the layer's own "destroyed with N live" warning destroys
	/// nothing and still leaks nothing, which is the point of putting this here rather than in
	/// each test body.
	public ~this()
	{
		// No early return: in Beef it would skip the fields' own deletes after this body.
		if (Device != null)
			ReleaseDevice();
	}

	private void ReleaseDevice()
	{
		// A test that destroyed the device on purpose leaves the wrapper refusing every
		// operation, so the tidy-up goes to the INNER device there. Freeing through the
		// wrapper otherwise is what keeps a resource the test already destroyed from being
		// freed twice: it untracks, sees nothing, and does not forward.
		var target = Device;
		if ((Device is ValidatedDevice) && ((ValidatedDevice)Device).IsDestroyed)
			target = ((ValidatedDevice)Device).Inner;

		// Views before their textures, and pipelines before the modules they were built from.
		for (var view in ref mViews)
			target.DestroyTextureView(ref view);
		for (var texture in ref mTextures)
			target.DestroyTexture(ref texture);
		for (var pipeline in ref mRenderPipelines)
			target.DestroyRenderPipeline(ref pipeline);
		for (var pipeline in ref mComputePipelines)
			target.DestroyComputePipeline(ref pipeline);
		for (var module in ref mModules)
			target.DestroyShaderModule(ref module);
		for (var group in ref mBindGroups)
			target.DestroyBindGroup(ref group);
		for (var layout in ref mBindGroupLayouts)
			target.DestroyBindGroupLayout(ref layout);
		for (var layout in ref mPipelineLayouts)
			target.DestroyPipelineLayout(ref layout);
		for (var sampler in ref mSamplers)
			target.DestroySampler(ref sampler);
		for (var fence in ref mFences)
			target.DestroyFence(ref fence);
		for (var buffer in ref mBuffers)
			target.DestroyBuffer(ref buffer);
		for (var pool in ref mPools)
			target.DestroyCommandPool(ref pool);

		if (target == Device)
			Device.Destroy();

		Device = null;
	}

	// ---- Handing a resource over, for what a test creates itself ----

	public BufferHandle Own(BufferHandle x) { if (x.IsValid) mBuffers.Add(x); return x; }
	public TextureHandle Own(TextureHandle x) { if (x.IsValid) mTextures.Add(x); return x; }
	public TextureViewHandle Own(TextureViewHandle x) { if (x.IsValid) mViews.Add(x); return x; }
	public ICommandPool Own(ICommandPool x) { if (x != null) mPools.Add(x); return x; }
	public ShaderModuleHandle Own(ShaderModuleHandle x) { if (x.IsValid) mModules.Add(x); return x; }
	public RenderPipelineHandle Own(RenderPipelineHandle x) { if (x.IsValid) mRenderPipelines.Add(x); return x; }
	public ComputePipelineHandle Own(ComputePipelineHandle x) { if (x.IsValid) mComputePipelines.Add(x); return x; }
	public IFence Own(IFence x) { if (x != null) mFences.Add(x); return x; }
	public PipelineLayoutHandle Own(PipelineLayoutHandle x) { if (x.IsValid) mPipelineLayouts.Add(x); return x; }
	public SamplerHandle Own(SamplerHandle x) { if (x.IsValid) mSamplers.Add(x); return x; }
	public BindGroupHandle Own(BindGroupHandle x) { if (x.IsValid) mBindGroups.Add(x); return x; }
	public BindGroupLayoutHandle Own(BindGroupLayoutHandle x) { if (x.IsValid) mBindGroupLayouts.Add(x); return x; }

	/// A buffer that passes validation, for tests that need a valid argument.
	public BufferHandle MakeBuffer(uint64 size = 256)
	{
		var desc = BufferDesc();
		desc.Label = "ValidationFixture.MakeBuffer";
		desc.Size = size;
		if (Device.CreateBuffer(desc) case .Ok(let buffer))
			return Own(buffer);
		return .Invalid;
	}

	public TextureHandle MakeTexture()
	{
		var textureDesc = TextureDesc.RenderTarget(.RGBA8Unorm, 64, 64);
		textureDesc.Label = "ValidationFixture.MakeTexture";
		if (Device.CreateTexture(textureDesc) case .Ok(let t))
			return Own(t);
		return .Invalid;
	}

	/// An open render pass with one valid colour attachment, which is what most of the
	/// encoder rules need before they can be reached.
	public IRenderPassEncoder BeginPass(out ICommandPool pool, out ICommandEncoder encoder)
	{
		pool = null;
		encoder = null;
		if (!(Device.CreateCommandPool(.Graphics) case .Ok(let createdPool)))
			return null;
		pool = Own(createdPool);
		if (!(pool.CreateEncoder() case .Ok(let createdEncoder)))
			return null;
		encoder = createdEncoder;

		let texture = MakeTexture();
		if (!(Device.CreateTextureView(texture, .() { Label = "ValidationFixture.BeginPass" }) case .Ok(let view)))
			return null;

		Own(view);

		var desc = RenderPassDesc();
		var attachment = ColorAttachment();
		attachment.View = view;
		desc.ColorAttachments.Add(attachment);

		let pass = encoder.BeginRenderPass(desc);
		Messages.Clear();
		return pass;
	}
}
