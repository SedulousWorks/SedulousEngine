using System;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Null;

/// A device that creates real objects holding no GPU state.
///
/// Everything it hands out is heap allocated and freed through the matching Destroy, so a
/// headless test exercises the same create and destroy pairing a real backend needs and a
/// leak shows up as a leak.
class NullDevice : IDevice
{
	private NullQueue mGraphicsQueue = new .() ~ delete _;
	private NullQueue mComputeQueue = new .() ~ delete _;
	private NullQueue mTransferQueue = new .() ~ delete _;
	/// What its encoders recorded and its resources hold, though nothing reaches a GPU: the
	/// profiler's counters read the same on the headless backend.
	private DeviceCounterBlock mCounters = new .() ~ delete _;
	/// When a destroyed buffer may be freed: once nothing recorded before its destroy is still
	/// open. A submission completes as it is made here.
	private SubmissionTracker mTracker = new .() ~ delete _;
	private ResourceTable<BufferTag, NullBuffer> mBuffers ~ delete _;
	private ResourceTable<TextureTag, NullTexture> mTextures ~ delete _;
	private ResourceTable<TextureViewTag, NullTextureView> mViews ~ delete _;
	private ResourceTable<SamplerTag, NullSampler> mSamplers ~ delete _;
	private ResourceTable<ShaderModuleTag, NullShaderModule> mShaderModules ~ delete _;
	private ResourceTable<BindGroupLayoutTag, NullBindGroupLayout> mBindGroupLayouts ~ delete _;
	private ResourceTable<BindGroupTag, NullBindGroup> mBindGroups ~ delete _;
	private ResourceTable<PipelineLayoutTag, NullPipelineLayout> mPipelineLayouts ~ delete _;
	private ResourceTable<PipelineCacheTag, NullPipelineCache> mPipelineCaches ~ delete _;
	private ResourceTable<RenderPipelineTag, NullRenderPipeline> mRenderPipelines ~ delete _;
	private ResourceTable<ComputePipelineTag, NullComputePipeline> mComputePipelines ~ delete _;
	private ResourceTable<MeshPipelineTag, NullMeshPipeline> mMeshPipelines ~ delete _;
	private ResourceTable<QuerySetTag, NullQuerySet> mQuerySets ~ delete _;
	private ResourceTable<AccelStructTag, NullAccelStruct> mAccelStructs ~ delete _;
	private ResourceTable<RayTracingPipelineTag, NullRayTracingPipeline> mRayTracingPipelines ~ delete _;

	/// Its textures and views by handle; a swap chain's images join them while it holds them.
	public ResourceTable<TextureTag, NullTexture> Textures => mTextures;
	public ResourceTable<TextureViewTag, NullTextureView> Views => mViews;

	public this()
	{
		let context = Internal.UnsafeCastToPtr(this);
		mBuffers = new .(mTracker, => FreeBuffer, context, "Buffer");
		mTextures = new .(mTracker, => FreeTexture, context, "Texture");
		mViews = new .(mTracker, => FreeObject, context, "TextureView");
		mSamplers = new .(mTracker, => FreeObject, context, "Sampler");
		mShaderModules = new .(mTracker, => FreeObject, context, "ShaderModule");
		mBindGroupLayouts = new .(mTracker, => FreeObject, context, "BindGroupLayout");
		mBindGroups = new .(mTracker, => FreeObject, context, "BindGroup");
		mPipelineLayouts = new .(mTracker, => FreeObject, context, "PipelineLayout");
		mPipelineCaches = new .(mTracker, => FreeObject, context, "PipelineCache");
		mRenderPipelines = new .(mTracker, => FreeObject, context, "RenderPipeline");
		mComputePipelines = new .(mTracker, => FreeObject, context, "ComputePipeline");
		mMeshPipelines = new .(mTracker, => FreeObject, context, "MeshPipeline");
		mQuerySets = new .(mTracker, => FreeObject, context, "QuerySet");
		mAccelStructs = new .(mTracker, => FreeObject, context, "AccelStruct");
		mRayTracingPipelines = new .(mTracker, => FreeObject, context, "RayTracingPipeline");
		mGraphicsQueue.Track(this, mTracker, mTracker.AddQueue());
		mComputeQueue.Track(this, mTracker, mTracker.AddQueue());
		mTransferQueue.Track(this, mTracker, mTracker.AddQueue());
		mGraphicsQueue.Initialize(.Graphics, mCounters);
		mComputeQueue.Initialize(.Compute, mCounters);
		mTransferQueue.Initialize(.Transfer, mCounters);
	}

	public ~this()
	{
		// Everything left is freed while the counters it reports to are still here; views before
		// the textures they are of.
		mRayTracingPipelines.FreeAll();
		mAccelStructs.FreeAll();
		mQuerySets.FreeAll();
		mMeshPipelines.FreeAll();
		mComputePipelines.FreeAll();
		mRenderPipelines.FreeAll();
		mPipelineCaches.FreeAll();
		mPipelineLayouts.FreeAll();
		mBindGroups.FreeAll();
		mBindGroupLayouts.FreeAll();
		mShaderModules.FreeAll();
		mSamplers.FreeAll();
		mViews.FreeAll();
		mTextures.FreeAll();
		mBuffers.FreeAll();
		mTracker.FreeAll();
	}

	private static void FreeBuffer(void* context, Object held)
	{
		let device = (NullDevice)Internal.UnsafeCastToObject(context);
		let buffer = (NullBuffer)held;
		device.mCounters.BufferFreed(buffer.Desc.Size);
		delete buffer;
	}

	private static void FreeTexture(void* context, Object held)
	{
		let device = (NullDevice)Internal.UnsafeCastToObject(context);
		let texture = (NullTexture)held;
		device.mCounters.TextureFreed(DeviceCounterBlock.EstimateTextureBytes(texture.Desc), DeviceCounterBlock.CountsAsRenderTarget(texture.Desc));
		delete texture;
	}

	private static void FreeObject(void* context, Object held)
	{
		delete held;
	}

	/// Everything submitted is complete: frees what no open recording can still use.
	public void CollectRetired()
	{
		uint64[SubmissionTracker.cMaxQueues] completed = .();
		for (int queue < SubmissionTracker.cMaxQueues)
			completed[queue] = mTracker.LastSubmission(queue);
		mTracker.Collect(completed);
	}

	/// How many destroyed buffers wait to be freed.
	public int RetiredCount => mTracker.RetiredCount;
	/// How many of each are live: a destroyed one leaves its table at once.
	public uint32 LiveRenderPipelineCount => mRenderPipelines.Count;
	public uint32 LiveBufferCount => mBuffers.Count;
	public uint32 LiveBindGroupCount => mBindGroups.Count;

	/// The turn its display presents at, as a phone's surface reports one held away from its
	/// natural orientation (a test sets it): a swap chain asked to pre-rotate takes it, its images
	/// the window's size turned; one not asked is drawn as the window stands.
	public ContentRotation DisplayTurn = .None;
	/// A present mode the device refuses a swap chain in, as a surface without it (or a driver
	/// without tearing) would. A test sets it; off, every mode is taken.
	public bool RefusePresentMode = false;
	public PresentMode RefusedPresentMode = .Immediate;

	public DeviceType Type => .Null;
	public DeviceFeatures Features { get; set; } = .();

	/// SPIR-V, matching Vulkan, so a cooked shader set built for the null backend is the
	/// one Vulkan would take.
	public ShaderFormat PreferredShaderFormat => .SpirV;

	/// False: there is no viewport to flip, and reporting true would make every screen
	/// space reconstruction test negate a Y it did not need to.
	public bool NeedsClipSpaceYFlip => false;

	/// No statistics: a statistics result takes no room and reads as nought.
	public uint32 QueryResultSize(QueryType type) => (type == .PipelineStatistics) ? 0 : 8;
	public PipelineStatistics DecodePipelineStatistics(void* result) => .();

	public DeviceCounters Counters() => mCounters.Snapshot();

	/// No driver to ask.
	public bool MemoryBudget(out uint64 budgetBytes, out uint64 usedBytes)
	{
		budgetBytes = 0;
		usedBytes = 0;
		return false;
	}

	public IQueue GetQueue(QueueType type, uint32 index)
	{
		switch (type)
		{
		case .Graphics: return mGraphicsQueue;
		case .Compute: return mComputeQueue;
		case .Transfer: return mTransferQueue;
		}
	}

	public uint32 GetQueueCount(QueueType type) => 1;

	/// Claims the uses a render target needs, and nothing more. Not everything: a caller
	/// asking whether a format can be a storage image should get an honest no rather than a
	/// yes it cannot rely on.
	public FormatSupport GetFormatSupport(TextureFormat format)
		=> .Texture | .ColorAttachment | .DepthStencil;

	// ---- creation ----

	public Result<BufferHandle> CreateBuffer(BufferDesc desc)
	{
		let buffer = new NullBuffer();
		buffer.Initialize(desc);
		let handle = mBuffers.Add(buffer, desc.Label);
		if (!handle.IsValid)
		{
			delete buffer;
			return .Err;
		}
		mCounters.BufferMade(desc.Size);
		return .Ok(handle);
	}

	// ---- buffers ----

	public BufferDesc* Describe(BufferHandle buffer)
	{
		let held = mBuffers.Get(buffer);
		return (held != null) ? held.DescPtr : null;
	}

	public void* Map(BufferHandle buffer) => mBuffers.Get(buffer)?.Map();

	public void Unmap(BufferHandle buffer) => mBuffers.Get(buffer)?.Unmap();

	/// Nothing to flush: the mapping is the buffer's own memory.
	public void FlushRange(BufferHandle buffer, uint64 offset, uint64 size) {}

	public Result<TextureHandle> CreateTexture(TextureDesc desc)
	{
		let texture = new NullTexture();
		texture.Initialize(desc);
		let handle = mTextures.Add(texture, desc.Label);
		if (!handle.IsValid)
		{
			delete texture;
			return .Err;
		}
		mCounters.TextureMade(DeviceCounterBlock.EstimateTextureBytes(desc), DeviceCounterBlock.CountsAsRenderTarget(desc));
		return .Ok(handle);
	}

	/// Refused for a texture that is not live: there is nothing to view.
	public Result<TextureViewHandle> CreateTextureView(TextureHandle texture, TextureViewDesc desc)
	{
		if (mTextures.Get(texture) == null)
			return .Err;
		let view = new NullTextureView();
		view.Initialize(texture, desc);
		let handle = mViews.Add(view, desc.Label);
		if (!handle.IsValid)
		{
			delete view;
			return .Err;
		}
		return .Ok(handle);
	}

	public Result<SamplerHandle> CreateSampler(SamplerDesc desc)
	{
		let sampler = new NullSampler();
		sampler.Initialize(desc);
		let handle = mSamplers.Add(sampler, desc.Label);
		if (!handle.IsValid)
		{
			delete sampler;
			return .Err;
		}
		return .Ok(handle);
	}


	/// Names `made` in `table`; frees it and fails when the table is full.
	private static Result<Handle<TTag>> Name<TTag, TImpl>(ResourceTable<TTag, TImpl> table, TImpl made, StringView label) where TImpl : class
		=> table.AddOrFree(made, label);

	/// The null backend's own bind group a handle names, or null: for tests that read what it was
	/// made with.
	public NullBindGroup BindGroupOf(BindGroupHandle group) => mBindGroups.Get(group);

	/// The null backend's own render pipeline a handle names, or null: for tests that read what
	/// it was made with.
	public NullRenderPipeline RenderPipelineOf(RenderPipelineHandle pipeline) => mRenderPipelines.Get(pipeline);

	// ---- shaders, bindings, pipelines and queries ----

	public StringView EntryPointOf(ShaderModuleHandle module)
	{
		let held = mShaderModules.Get(module);
		return (held != null) ? held.EntryPoint : default;
	}

	public Span<BindGroupLayoutEntry> LayoutEntries(BindGroupLayoutHandle layout)
	{
		let held = mBindGroupLayouts.Get(layout);
		return (held != null) ? held.Entries : default;
	}

	public BindGroupLayoutHandle LayoutOf(BindGroupHandle group)
	{
		let held = mBindGroups.Get(group);
		return (held != null) ? held.LayoutHandle : .Invalid;
	}

	public void UpdateBindless(BindGroupHandle group, Span<BindlessUpdateEntry> entries) => mBindGroups.Get(group)?.UpdateBindless(entries);

	public uint32 PipelineCacheDataSize(PipelineCacheHandle cache)
	{
		let held = mPipelineCaches.Get(cache);
		return (held != null) ? held.GetDataSize() : 0;
	}

	public Result<void> PipelineCacheData(PipelineCacheHandle cache, Span<uint8> outData)
	{
		let held = mPipelineCaches.Get(cache);
		return (held != null) ? held.GetData(outData) : .Err;
	}

	public QuerySetDesc* Describe(QuerySetHandle querySet)
	{
		let held = mQuerySets.Get(querySet);
		return (held != null) ? held.DescPtr : null;
	}

	public uint64 DeviceAddress(AccelStructHandle accelStruct)
	{
		let held = mAccelStructs.Get(accelStruct);
		return (held != null) ? held.DeviceAddress : 0;
	}

	// ---- textures, views and samplers ----

	public TextureDesc* Describe(TextureHandle texture)
	{
		let held = mTextures.Get(texture);
		return (held != null) ? held.DescPtr : null;
	}

	public TextureViewDesc* Describe(TextureViewHandle view)
	{
		let held = mViews.Get(view);
		return (held != null) ? held.DescPtr : null;
	}

	public bool IsLive(TextureViewHandle view) => mViews.Find(view) != null;

	public void GetLabel(BufferHandle buffer, String outLabel) => mBuffers.GetLabel(buffer, outLabel);
	public void GetLabel(TextureHandle texture, String outLabel) => mTextures.GetLabel(texture, outLabel);
	public void GetLabel(TextureViewHandle view, String outLabel) => mViews.GetLabel(view, outLabel);
	public void GetLabel(SamplerHandle sampler, String outLabel) => mSamplers.GetLabel(sampler, outLabel);
	public void GetLabel(ShaderModuleHandle module, String outLabel) => mShaderModules.GetLabel(module, outLabel);
	public void GetLabel(BindGroupLayoutHandle layout, String outLabel) => mBindGroupLayouts.GetLabel(layout, outLabel);
	public void GetLabel(BindGroupHandle group, String outLabel) => mBindGroups.GetLabel(group, outLabel);
	public void GetLabel(PipelineLayoutHandle layout, String outLabel) => mPipelineLayouts.GetLabel(layout, outLabel);
	public void GetLabel(PipelineCacheHandle cache, String outLabel) => mPipelineCaches.GetLabel(cache, outLabel);
	public void GetLabel(RenderPipelineHandle pipeline, String outLabel) => mRenderPipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(ComputePipelineHandle pipeline, String outLabel) => mComputePipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(MeshPipelineHandle pipeline, String outLabel) => mMeshPipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(QuerySetHandle querySet, String outLabel) => mQuerySets.GetLabel(querySet, outLabel);
	public void GetLabel(AccelStructHandle accelStruct, String outLabel) => mAccelStructs.GetLabel(accelStruct, outLabel);
	public void GetLabel(RayTracingPipelineHandle pipeline, String outLabel) => mRayTracingPipelines.GetLabel(pipeline, outLabel);

	public TextureHandle TextureOf(TextureViewHandle view)
	{
		let held = mViews.Get(view);
		return (held != null) ? held.Texture : .Invalid;
	}

	public SamplerDesc* Describe(SamplerHandle sampler)
	{
		let held = mSamplers.Get(sampler);
		return (held != null) ? held.DescPtr : null;
	}

	public Result<ShaderModuleHandle> CreateShaderModule(ShaderModuleDesc desc)
		=> Name(mShaderModules, new NullShaderModule(desc.EntryPoint), desc.Label);

	public Result<BindGroupLayoutHandle> CreateBindGroupLayout(BindGroupLayoutDesc desc)
		=> Name(mBindGroupLayouts, new NullBindGroupLayout(desc.Entries), desc.Label);

	/// Refused against a layout that is not live.
	public Result<BindGroupHandle> CreateBindGroup(BindGroupDesc desc)
	{
		if (mBindGroupLayouts.Get(desc.Layout) == null)
			return .Err;
		let group = new NullBindGroup();
		group.Initialize(desc.Entries, desc.Layout);
		return Name(mBindGroups, group, desc.Label);
	}

	public Result<PipelineLayoutHandle> CreatePipelineLayout(PipelineLayoutDesc desc)
		=> Name(mPipelineLayouts, new NullPipelineLayout(), desc.Label);

	public Result<PipelineCacheHandle> CreatePipelineCache(PipelineCacheDesc desc)
		=> Name(mPipelineCaches, new NullPipelineCache(), desc.Label);

	/// No MSAA: views clamp to single sample.
	public uint32 MaxColorDepthSampleCount => 1;
	public bool SupportsSampleCount(uint32 count) => count <= 1;

	public Result<RenderPipelineHandle> CreateRenderPipeline(RenderPipelineDesc desc)
	{
		let pipeline = new NullRenderPipeline();
		pipeline.Layout = mPipelineLayouts.Get(desc.Layout);
		pipeline.Primitive = desc.Primitive;
		pipeline.Multisample = desc.Multisample;
		if (desc.Fragment.HasValue && (desc.Fragment.Value.Targets.Length > 0))
			pipeline.FirstBlend = desc.Fragment.Value.Targets[0].Blend;
		return Name(mRenderPipelines, pipeline, desc.Label);
	}

	public Result<ComputePipelineHandle> CreateComputePipeline(ComputePipelineDesc desc)
	{
		let pipeline = new NullComputePipeline();
		pipeline.Layout = mPipelineLayouts.Get(desc.Layout);
		return Name(mComputePipelines, pipeline, desc.Label);
	}

	public Result<ICommandPool> CreateCommandPool(QueueType queueType)
		=> .Ok(new NullCommandPool(mCounters, mTracker, mRenderPipelines));

	public Result<IFence> CreateFence(uint64 initialValue)
	{
		let fence = new NullFence();
		fence.Signal(initialValue);
		return .Ok(fence);
	}

	public Result<QuerySetHandle> CreateQuerySet(QuerySetDesc desc)
	{
		let querySet = new NullQuerySet();
		querySet.Initialize(desc);
		return Name(mQuerySets, querySet, desc.Label);
	}

	public Result<ISwapChain> CreateSwapChain(ISurface surface, SwapChainDesc desc)
	{
		if (RefusePresentMode && (desc.PresentMode == RefusedPresentMode))
			return .Err;
		let swapChain = new NullSwapChain();
		swapChain.Initialize(this, desc, desc.PreRotate ? DisplayTurn : .None);
		return .Ok(swapChain);
	}

	// ---- destruction ----
	//
	// Each nulls the caller's handle as well as freeing, so a stale variable cannot be
	// used again.

	/// Stale at once; freed as soon as no open recording began before it (submissions complete
	/// as they are made).
	public void DestroyBuffer(ref BufferHandle buffer)
	{
		if (mBuffers.Retire(ref buffer))
			CollectRetired();
	}

	public void DestroyTexture(ref TextureHandle texture)
	{
		if (mTextures.Retire(ref texture))
			CollectRetired();
	}
	public void DestroyTextureView(ref TextureViewHandle view)
	{
		if (mViews.Retire(ref view))
			CollectRetired();
	}
	public void DestroySampler(ref SamplerHandle sampler)
	{
		if (mSamplers.Retire(ref sampler))
			CollectRetired();
	}
	public void DestroyShaderModule(ref ShaderModuleHandle module) => Retire(mShaderModules, ref module);
	public void DestroyBindGroupLayout(ref BindGroupLayoutHandle layout) => Retire(mBindGroupLayouts, ref layout);
	public void DestroyBindGroup(ref BindGroupHandle group) => Retire(mBindGroups, ref group);
	public void DestroyPipelineLayout(ref PipelineLayoutHandle layout) => Retire(mPipelineLayouts, ref layout);
	public void DestroyPipelineCache(ref PipelineCacheHandle cache) => Retire(mPipelineCaches, ref cache);
	public void DestroyRenderPipeline(ref RenderPipelineHandle pipeline) => Retire(mRenderPipelines, ref pipeline);
	public void DestroyComputePipeline(ref ComputePipelineHandle pipeline) => Retire(mComputePipelines, ref pipeline);
	public void DestroyCommandPool(ref ICommandPool pool) { delete pool; pool = null; }
	public void DestroyFence(ref IFence fence) { delete fence; fence = null; }
	public void DestroyQuerySet(ref QuerySetHandle querySet) => Retire(mQuerySets, ref querySet);

	/// Stale at once; freed as soon as no open recording began before it.
	private void Retire<TTag, TImpl>(ResourceTable<TTag, TImpl> table, ref Handle<TTag> handle) where TImpl : class
	{
		if (table.Retire(ref handle))
			CollectRetired();
	}
	public void DestroySwapChain(ref ISwapChain swapChain) { delete swapChain; swapChain = null; }
	/// A NO-OP, as in Vulkan: the BACKEND owns its surfaces and frees them with itself, so
	/// deleting one here leaves a stale pointer in its list to free a second time. It went
	/// unnoticed while the backend object was itself leaked and its destructor never ran.
	public void DestroySurface(ref ISurface surface) { surface = null; }

	// ---- extensions ----
	//
	// The null backend SUPPORTS these, unlike the interface defaults that refuse. A stub
	// exists so a mesh shader or ray tracing path can be exercised where no hardware does
	// it, and refusing here would make that path untestable.

	public Result<MeshPipelineHandle> CreateMeshPipeline(MeshPipelineDesc desc)
	{
		let pipeline = new NullMeshPipeline();
		pipeline.Layout = mPipelineLayouts.Get(desc.Layout);
		return Name(mMeshPipelines, pipeline, desc.Label);
	}

	public void DestroyMeshPipeline(ref MeshPipelineHandle pipeline) => Retire(mMeshPipelines, ref pipeline);

	public Result<AccelStructHandle> CreateAccelStruct(AccelStructDesc desc)
	{
		let accelStruct = new NullAccelStruct();
		accelStruct.Initialize(desc);
		return Name(mAccelStructs, accelStruct, desc.Label);
	}

	public void DestroyAccelStruct(ref AccelStructHandle accelStruct) => Retire(mAccelStructs, ref accelStruct);

	public Result<RayTracingPipelineHandle> CreateRayTracingPipeline(RayTracingPipelineDesc desc)
	{
		let pipeline = new NullRayTracingPipeline();
		pipeline.Layout = mPipelineLayouts.Get(desc.Layout);
		return Name(mRayTracingPipelines, pipeline, desc.Label);
	}

	public void DestroyRayTracingPipeline(ref RayTracingPipelineHandle pipeline) => Retire(mRayTracingPipelines, ref pipeline);

	/// Writes zeroes. A shader binding table built from these addresses nothing, which is
	/// right for a backend that traces no rays, and the caller's sizing arithmetic is still
	/// exercised.
	public Result<void> GetShaderGroupHandles(RayTracingPipelineHandle pipeline, uint32 firstGroup,
		uint32 groupCount, Span<uint8> outData)
	{
		if (!outData.IsEmpty)
			Internal.MemSet(outData.Ptr, 0, outData.Length);
		return .Ok;
	}

	public uint32 ShaderGroupHandleSize => 32;
	public uint32 ShaderGroupHandleAlignment => 32;
	public uint32 ShaderGroupBaseAlignment => 64;

	// ---- lifecycle ----

	/// A null device cannot be lost: there is no driver to reset and no hardware to hang.
	public bool IsLost() => false;

	/// How many times WaitIdle was called: for tests that something never waits for the GPU.
	public int WaitCount { get; private set; }

	public void WaitIdle() { WaitCount++; }

	/// The adapter that made it owns it, so this does nothing. Deleting itself here would
	/// double free when the backend goes down.
	public void Destroy() {}
}
