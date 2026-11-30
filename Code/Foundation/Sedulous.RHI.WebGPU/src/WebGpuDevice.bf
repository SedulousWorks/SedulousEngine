#if !BF_PLATFORM_ANDROID
using System;
using System.Collections;
using wgpu_Beef;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// The device.
///
/// Handles the device and queue lifecycle - creation, the loss latch, WaitIdle, fences,
/// destruction - and is the factory for everything else. A factory WebGPU cannot support
/// returns an HONEST error: callers get failures, never silent fakes.
sealed class WebGpuDevice : IDevice
{
	private WGPUInstance mInstance;
	private WGPUAdapter mAdapter;
	private WGPUDevice mDevice;
	private DeviceFeatures mFeatures = .();

	private WebGpuBlitHelper mBlitHelper = new .() ~ delete _;
	private WebGpuBufferRegistry mBufferRegistry = new .() ~ delete _;
	/// What its encoders recorded and its resources hold (IDevice.Counters).
	private DeviceCounterBlock mCounters = new .() ~ delete _;
	/// The tracker its buffer table retires through. No recordings are registered: what an
	/// encoder recorded and what a submission uses hold their own references, so a destroyed
	/// buffer is freed at once (see DestroyBuffer).
	private SubmissionTracker mTracker = new .() ~ delete _;
	/// Its buffers by handle; encoders, bind groups and transfer batches look their handles up
	/// in it as they record.
	private WebGpuTables mTables ~ delete _;

	private static void FreeBuffer(void* context, Object held)
	{
		let device = (WebGpuDevice)Internal.UnsafeCastToObject(context);
		let buffer = (WebGpuBuffer)held;
		device.mBufferRegistry.Remove(buffer);
		device.mCounters.BufferFreed(buffer.Desc.Size);
		delete buffer;
	}

	private static void FreeTexture(void* context, Object held)
	{
		let device = (WebGpuDevice)Internal.UnsafeCastToObject(context);
		let texture = (WebGpuTexture)held;
		device.mCounters.TextureFreed(DeviceCounterBlock.EstimateTextureBytes(texture.Desc), DeviceCounterBlock.CountsAsRenderTarget(texture.Desc));
		delete texture;
	}

	/// A view or a sampler: its destructor releases the WebGPU object.
	private static void FreeObject(void* context, Object held)
	{
		delete held;
	}

	/// Its tables: the swap chain's images join them while it holds them.
	public WebGpuTables Tables => mTables;

	// ONE WebGPU queue, three RHI typed views of it. See WebGpuQueue.
	private WebGpuQueue mGraphicsQueue = new .() ~ delete _;
	private WebGpuQueue mComputeQueue = new .() ~ delete _;
	private WebGpuQueue mTransferQueue = new .() ~ delete _;

	/// The adapter's lost callback record. OWNED from AdoptLostRoute onward.
	private WebGpuDeviceLostRoute mLostRoute = null;

	private bool mLost = false;
	private bool mImmediatesSupported = false;
	private bool mForceUniformPushConstants = false;
	/// ENV_WEBGPU_WGSL: take the browser's WGSL path on desktop.
	private bool mForceWgsl = false;
	private bool mDestroyed = false;

	public WGPUDevice Handle => mDevice;
	public WGPUInstance Instance => mInstance;
	public WebGpuBlitHelper BlitHelper => mBlitHelper;

	public this(WGPUInstance instance, WGPUAdapter adapter, WGPUDevice device)
	{
		mInstance = instance;
		mAdapter = adapter;
		mDevice = device;
		mTables = new .(mTracker, Internal.UnsafeCastToPtr(this), => FreeBuffer, => FreeTexture, => FreeObject);

		let queue = wgpuDeviceGetQueue(mDevice);
		mGraphicsQueue.Initialize(instance, device, queue, .Graphics, mBufferRegistry);
		mComputeQueue.Initialize(instance, device, queue, .Compute, mBufferRegistry);
		mTransferQueue.Initialize(instance, device, queue, .Transfer, mBufferRegistry);
		mGraphicsQueue.Counters = mCounters;
		mComputeQueue.Counters = mCounters;
		mTransferQueue.Counters = mCounters;
		mGraphicsQueue.Tables = mTables;
		mComputeQueue.Tables = mTables;
		mTransferQueue.Tables = mTables;
		mBlitHelper.Initialize(device);

		// DEBUG: force the FULL browser shader path on desktop wgpu-native - WGSL text AND
		// push constant emulation. See PreferredShaderFormat. The WGSL cook always emulates
		// push constants, browsers rejecting var<push_constant>, so the layout has to
		// emulate too or the emulated group N binding zero block mismatches a layout built
		// for native immediates.
		let raw = scope String();
		mForceWgsl = (Environment.GetEnvironmentVariable("ENV_WEBGPU_WGSL", raw) case .Ok);
		if (mForceWgsl)
			mForceUniformPushConstants = true;

		// Said out loud, the way the swap chain names its format: which shader path a run
		// took is otherwise invisible.
		//
		// This is what the device PREFERS, which is not always what it is handed. The
		// shader system honours it only on the cooked pack path; its on demand compile
		// emits SPIR-V for anything that is not DX12, whatever this says. So a forced WGSL
		// run with no pack present still runs SPIR-V, and only works because ingestion is
		// available - which it will not be in a browser.
		Console.WriteLine("[webgpu] shaders: prefers {} (SPIR-V ingestion {})",
			mForceWgsl ? "WGSL with push constants emulated (ENV_WEBGPU_WGSL)" :
				(PreferredShaderFormat == .SpirV ? "SPIR-V" : "WGSL"),
			WebGpuApi.SpirvIngestion ? "available" : "unavailable");
	}

	public ~this()
	{
		Destroy();
	}

	/// The device lost callback, registered at creation by the adapter, lands here.
	public void MarkLost()
	{
		mLost = true;
	}

	/// Takes ownership of the adapter's lost callback record. Freed in Destroy, after the
	/// wgpu device is released and pending callbacks are flushed; see the ordering note
	/// there.
	public void AdoptLostRoute(WebGpuDeviceLostRoute route)
	{
		mLostRoute = route;
	}

	/// Set by the adapter: whether the device carries the Immediates feature, which is
	/// push constant support. A pipeline layout with ranges fails without it.
	public void SetImmediatesSupported(bool supported)
	{
		mImmediatesSupported = supported;
	}

	/// Set by the adapter, which stamps what the adapter reported.
	public void SetFeatures(DeviceFeatures features)
	{
		mFeatures = features;
	}

	/// Forces the uniform buffer push constant fallback even where immediates exist. Web
	/// always emulates, Dawn having no immediates, and this lets a desktop test exercise
	/// the same path against a real GPU. See WebGpuPipelineLayout and the pass encoders.
	public void SetForceUniformPushConstants(bool force)
	{
		mForceUniformPushConstants = force;
	}

	/// Whether push constants are emulated as a bound uniform buffer on this device - no
	/// immediates, or the fallback forced - rather than issued through SetImmediates.
	public bool EmulatesPushConstants => mForceUniformPushConstants || !mImmediatesSupported;

	public DeviceType Type => .WebGPU;
	public DeviceFeatures Features => mFeatures;

	/// SPIR-V ingestion is a wgpu-native instance feature that a browser never exposes, so
	/// there the cook has to feed WGSL text instead.
	///
	/// DEBUG override: ENV_WEBGPU_WGSL forces the WGSL path on desktop wgpu-native, so a
	/// desktop run exercises the EXACT browser shaders - WGSL through naga's frontend -
	/// instead of SPIR-V ingestion. A faithful, fast repro for a web render bug. Needs a
	/// WGSL shader pack.
	public ShaderFormat PreferredShaderFormat
	{
		get
		{
			if (mForceWgsl)
				return .WGSL;

			return WebGpuApi.SpirvIngestion ? .SpirV : .WGSL;
		}
	}

	/// False: WebGPU's raster orientation matches Vulkan's on BOTH shader paths, which the
	/// render backend probes prove. wgpu's runtime SPIR-V frontend applies no clip space
	/// adjustment, and the WGSL cook passes naga --keep-coordinate-space so the cooked WGSL
	/// carries the same convention. No pass needs a Y compensation on this backend.
	public bool NeedsClipSpaceYFlip => false;

	public DeviceCounters Counters() => mCounters.Snapshot();

	/// WebGPU has no way to ask the driver.
	public bool MemoryBudget(out uint64 budgetBytes, out uint64 usedBytes)
	{
		budgetBytes = 0;
		usedBytes = 0;
		return false;
	}

	/// No pipeline statistics on WebGPU: a statistics result takes no room and reads as nought.
	public uint32 QueryResultSize(QueryType type) => (type == .PipelineStatistics) ? 0 : 8;
	public PipelineStatistics DecodePipelineStatistics(void* result) => .();

	// Ray tracing has no WebGPU shape at all, so the handle sizes are zero and every
	// creation path takes IDevice's refusing default.
	public uint32 ShaderGroupHandleSize => 0;
	public uint32 ShaderGroupHandleAlignment => 0;
	public uint32 ShaderGroupBaseAlignment => 0;

	// ---- queries ----
	public IQueue GetQueue(QueueType type, uint32 index)
	{
		if (index != 0)
			return null;

		switch (type)
		{
		case .Graphics: return mGraphicsQueue;
		case .Compute: return mComputeQueue;
		case .Transfer: return mTransferQueue;
		}
	}

	public uint32 GetQueueCount(QueueType type)
	{
		return 1;
	}

	/// WebGPU guarantees 4x for the colour and depth formats the renderer uses; 8x is not
	/// a WebGPU capability. So the engine's ceiling is always available here.
	public uint32 MaxColorDepthSampleCount => 4;

	/// WebGPU guarantees ONLY 1 and 4 for the renderer's colour and depth formats. 2x is
	/// NOT guaranteed - it needs the adapter specific format features, which are not
	/// enabled - so creating a 2 sample texture or pipeline aborts the device. Callers snap
	/// 2x to 1x off this.
	public bool SupportsSampleCount(uint32 count)
	{
		return (count == 1) || (count == 4);
	}

	public FormatSupport GetFormatSupport(TextureFormat format)
	{
		// WebGPU's per format capabilities are SPEC tables rather than driver queries, so
		// this encodes the classes the renderer asks about.
		switch (format)
		{
		case .Undefined:
			return .Unsupported;

		// Depth and stencil family.
		case .Depth16Unorm, .Depth24Plus, .Depth24PlusStencil8, .Depth32Float,
			.Depth32FloatStencil8, .Stencil8:
			return .Texture | .DepthStencil;

		// BC block formats: sampled only, feature gated.
		case .BC1RGBAUnorm, .BC1RGBAUnormSrgb, .BC2RGBAUnorm, .BC2RGBAUnormSrgb,
			.BC3RGBAUnorm, .BC3RGBAUnormSrgb, .BC4RUnorm, .BC4RSnorm, .BC5RGUnorm,
			.BC5RGSnorm, .BC6HRGBUfloat, .BC6HRGBFloat, .BC7RGBAUnorm, .BC7RGBAUnormSrgb:
			return mFeatures.TextureCompressionBC ? (.Texture | .LinearFilter) : .Unsupported;

		// ASTC block formats, which is the mobile browser family: sampled only, feature
		// gated.
		case .ASTC4x4Unorm, .ASTC4x4UnormSrgb, .ASTC5x5Unorm, .ASTC5x5UnormSrgb,
			.ASTC6x6Unorm, .ASTC6x6UnormSrgb, .ASTC8x8Unorm, .ASTC8x8UnormSrgb:
			return mFeatures.TextureCompressionASTC ? (.Texture | .LinearFilter)
				: .Unsupported;

		// 16 bit norm formats have no core WebGPU equivalent at all.
		case .RGBA16Unorm, .RGBA16Snorm:
			return .Unsupported;

		// 32 bit float family: renderable and storage, NOT filterable in core.
		case .R32Float, .RG32Float, .RGBA32Float:
			return .Texture | .ColorAttachment | .StorageTexture;

		// Integer formats: renderable, never blendable or filterable.
		case .R8Uint, .R8Sint, .R16Uint, .R16Sint, .R32Uint, .R32Sint, .RG8Uint, .RG8Sint,
			.RG16Uint, .RG16Sint, .RG32Uint, .RG32Sint, .RGBA8Uint, .RGBA8Sint, .RGBA16Uint,
			.RGBA16Sint, .RGBA32Uint, .RGBA32Sint, .RGB10A2Uint:
			return .Texture | .ColorAttachment;

		// Snorm, shared exponent and packed float oddballs: sampled and filterable.
		// RG11B10 is additionally renderable through a feature on some runtimes, so this
		// stays conservatively sampled only.
		case .R8Snorm, .RG8Snorm, .RGBA8Snorm, .RGB9E5Float, .RG11B10Float:
			return .Texture | .LinearFilter;

		// Everything else in the RHI's list is the classic filterable, renderable,
		// blendable colour family.
		default:
			return .Texture | .ColorAttachment | .BlendableColor | .LinearFilter;
		}
	}

	// ---- creation ----
	public Result<BufferHandle> CreateBuffer(BufferDesc desc)
	{
		let buffer = new WebGpuBuffer();
		if (buffer.Initialize(mInstance, mDevice, mGraphicsQueue.Handle, desc) case .Err)
		{
			delete buffer;
			return .Err;
		}
		let handle = mTables.Buffers.Add(buffer, desc.Label);
		if (!handle.IsValid)
		{
			delete buffer;
			return .Err;
		}

		mBufferRegistry.Add(buffer);
		mCounters.BufferMade(desc.Size);
		return .Ok(handle);
	}

	// ---- buffers ----

	/// The backend's own buffer a handle names, or null: for tests that read its state (its
	/// shadow's uploads).
	public WebGpuBuffer BufferOf(BufferHandle buffer) => mTables.Buffers.Get(buffer);

	public BufferDesc* Describe(BufferHandle buffer)
	{
		let held = mTables.Buffers.Get(buffer);
		return (held != null) ? held.DescPtr : null;
	}

	public void* Map(BufferHandle buffer) => mTables.Buffers.Get(buffer)?.Map();

	public void Unmap(BufferHandle buffer) => mTables.Buffers.Get(buffer)?.Unmap();

	public void FlushRange(BufferHandle buffer, uint64 offset, uint64 size) => mTables.Buffers.Get(buffer)?.FlushRange(offset, size);

	public Result<TextureHandle> CreateTexture(TextureDesc desc)
	{
		let texture = new WebGpuTexture();
		if (texture.Initialize(mDevice, desc) case .Err)
		{
			delete texture;
			return .Err;
		}
		let handle = mTables.Textures.Add(texture, desc.Label);
		if (!handle.IsValid)
		{
			delete texture;
			return .Err;
		}

		mCounters.TextureMade(DeviceCounterBlock.EstimateTextureBytes(desc), DeviceCounterBlock.CountsAsRenderTarget(desc));
		return .Ok(handle);
	}

	/// Refused for a texture that is not live.
	public Result<TextureViewHandle> CreateTextureView(TextureHandle texture, TextureViewDesc desc)
	{
		let wgpuTexture = mTables.Textures.Get(texture);
		if (wgpuTexture == null)
			return .Err;

		let view = new WebGpuTextureView();
		if (view.Initialize(wgpuTexture.Handle, texture, wgpuTexture.Desc, desc) case .Err)
		{
			delete view;
			return .Err;
		}
		let handle = mTables.Views.Add(view, desc.Label);
		if (!handle.IsValid)
		{
			delete view;
			return .Err;
		}
		return .Ok(handle);
	}

	public Result<SamplerHandle> CreateSampler(SamplerDesc desc)
	{
		let sampler = new WebGpuSampler();
		if (sampler.Initialize(mDevice, desc) case .Err)
		{
			delete sampler;
			return .Err;
		}
		let handle = mTables.Samplers.Add(sampler, desc.Label);
		if (!handle.IsValid)
		{
			delete sampler;
			return .Err;
		}
		return .Ok(handle);
	}

	// ---- shaders, bindings, pipelines and queries ----

	public StringView EntryPointOf(ShaderModuleHandle module)
	{
		let held = mTables.ShaderModules.Get(module);
		return (held != null) ? held.EntryPoint : default;
	}

	public Span<BindGroupLayoutEntry> LayoutEntries(BindGroupLayoutHandle layout)
	{
		let held = mTables.BindGroupLayouts.Get(layout);
		return (held != null) ? held.Entries : default;
	}

	public BindGroupLayoutHandle LayoutOf(BindGroupHandle group)
	{
		let held = mTables.BindGroups.Get(group);
		return (held != null) ? held.LayoutHandle : .Invalid;
	}

	public void UpdateBindless(BindGroupHandle group, Span<BindlessUpdateEntry> entries) => mTables.BindGroups.Get(group)?.UpdateBindless(entries);

	public uint32 PipelineCacheDataSize(PipelineCacheHandle cache)
	{
		let held = mTables.PipelineCaches.Get(cache);
		return (held != null) ? held.GetDataSize() : 0;
	}

	public Result<void> PipelineCacheData(PipelineCacheHandle cache, Span<uint8> outData)
	{
		let held = mTables.PipelineCaches.Get(cache);
		return (held != null) ? held.GetData(outData) : .Err;
	}

	public QuerySetDesc* Describe(QuerySetHandle querySet)
	{
		let held = mTables.QuerySets.Get(querySet);
		return (held != null) ? held.DescPtr : null;
	}

	/// No acceleration structures here.
	public uint64 DeviceAddress(AccelStructHandle accelStruct) => 0;

	// ---- textures, views and samplers ----

	public TextureDesc* Describe(TextureHandle texture)
	{
		let held = mTables.Textures.Get(texture);
		return (held != null) ? held.DescPtr : null;
	}

	public TextureViewDesc* Describe(TextureViewHandle view)
	{
		let held = mTables.Views.Get(view);
		return (held != null) ? held.DescPtr : null;
	}

	public bool IsLive(TextureViewHandle view) => mTables.Views.Find(view) != null;

	public void GetLabel(BufferHandle buffer, String outLabel) => mTables.Buffers.GetLabel(buffer, outLabel);
	public void GetLabel(TextureHandle texture, String outLabel) => mTables.Textures.GetLabel(texture, outLabel);
	public void GetLabel(TextureViewHandle view, String outLabel) => mTables.Views.GetLabel(view, outLabel);
	public void GetLabel(SamplerHandle sampler, String outLabel) => mTables.Samplers.GetLabel(sampler, outLabel);
	public void GetLabel(ShaderModuleHandle module, String outLabel) => mTables.ShaderModules.GetLabel(module, outLabel);
	public void GetLabel(BindGroupLayoutHandle layout, String outLabel) => mTables.BindGroupLayouts.GetLabel(layout, outLabel);
	public void GetLabel(BindGroupHandle group, String outLabel) => mTables.BindGroups.GetLabel(group, outLabel);
	public void GetLabel(PipelineLayoutHandle layout, String outLabel) => mTables.PipelineLayouts.GetLabel(layout, outLabel);
	public void GetLabel(PipelineCacheHandle cache, String outLabel) => mTables.PipelineCaches.GetLabel(cache, outLabel);
	public void GetLabel(RenderPipelineHandle pipeline, String outLabel) => mTables.RenderPipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(ComputePipelineHandle pipeline, String outLabel) => mTables.ComputePipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(MeshPipelineHandle pipeline, String outLabel) { } // none made here
	public void GetLabel(QuerySetHandle querySet, String outLabel) => mTables.QuerySets.GetLabel(querySet, outLabel);
	public void GetLabel(AccelStructHandle accelStruct, String outLabel) { } // none made here
	public void GetLabel(RayTracingPipelineHandle pipeline, String outLabel) { } // none made here

	public TextureHandle TextureOf(TextureViewHandle view)
	{
		let held = mTables.Views.Get(view);
		return (held != null) ? held.Texture : .Invalid;
	}

	public SamplerDesc* Describe(SamplerHandle sampler)
	{
		let held = mTables.Samplers.Get(sampler);
		return (held != null) ? held.DescPtr : null;
	}

	public Result<ShaderModuleHandle> CreateShaderModule(ShaderModuleDesc desc)
	{
		let module = new WebGpuShaderModule();
		if (module.Initialize(mDevice, desc) case .Err)
		{
			delete module;
			return .Err;
		}

		return mTables.ShaderModules.AddOrFree(module, desc.Label);
	}

	public Result<BindGroupLayoutHandle> CreateBindGroupLayout(BindGroupLayoutDesc desc)
	{
		let layout = new WebGpuBindGroupLayout();
		if (layout.Initialize(mDevice, desc) case .Err)
		{
			delete layout;
			return .Err;
		}

		return mTables.BindGroupLayouts.AddOrFree(layout, desc.Label);
	}

	public Result<BindGroupHandle> CreateBindGroup(BindGroupDesc desc)
	{
		let group = new WebGpuBindGroup();
		group.Tables = mTables;
		if (group.Initialize(mDevice, desc) case .Err)
		{
			delete group;
			return .Err;
		}

		return mTables.BindGroups.AddOrFree(group, desc.Label);
	}

	public Result<PipelineLayoutHandle> CreatePipelineLayout(PipelineLayoutDesc desc)
	{
		let layout = new WebGpuPipelineLayout();
		layout.Tables = mTables;
		if (layout.Initialize(mDevice, desc, EmulatesPushConstants) case .Err)
		{
			delete layout;
			return .Err;
		}

		return mTables.PipelineLayouts.AddOrFree(layout, desc.Label);
	}

	/// No cache object exists in WebGPU, so a benign empty stand in keeps callers happy.
	public Result<PipelineCacheHandle> CreatePipelineCache(PipelineCacheDesc desc)
	{
		return mTables.PipelineCaches.AddOrFree(new WebGpuPipelineCache(), desc.Label);
	}

	/// WebGPU has no mesh shaders and no ray tracing: each refuses, and a destroy has nothing to
	/// let go.
	public Result<MeshPipelineHandle> CreateMeshPipeline(MeshPipelineDesc desc) => .Err;
	public void DestroyMeshPipeline(ref MeshPipelineHandle pipeline) { }
	public Result<AccelStructHandle> CreateAccelStruct(AccelStructDesc desc) => .Err;
	public void DestroyAccelStruct(ref AccelStructHandle accelStruct) { }
	public Result<RayTracingPipelineHandle> CreateRayTracingPipeline(RayTracingPipelineDesc desc) => .Err;
	public void DestroyRayTracingPipeline(ref RayTracingPipelineHandle pipeline) { }
	public Result<void> GetShaderGroupHandles(RayTracingPipelineHandle pipeline, uint32 firstGroup, uint32 groupCount, Span<uint8> outData) => .Err;

	public Result<RenderPipelineHandle> CreateRenderPipeline(RenderPipelineDesc desc)
	{
		let pipeline = new WebGpuRenderPipeline();
		pipeline.Tables = mTables;
		if (pipeline.Initialize(mDevice, desc) case .Err)
		{
			delete pipeline;
			return .Err;
		}

		return mTables.RenderPipelines.AddOrFree(pipeline, desc.Label);
	}

	public Result<ComputePipelineHandle> CreateComputePipeline(ComputePipelineDesc desc)
	{
		let pipeline = new WebGpuComputePipeline();
		pipeline.Tables = mTables;
		if (pipeline.Initialize(mDevice, desc) case .Err)
		{
			delete pipeline;
			return .Err;
		}

		return mTables.ComputePipelines.AddOrFree(pipeline, desc.Label);
	}

	/// Every queue type funnels into the ONE WebGPU queue, so a pool is bookkeeping.
	public Result<ICommandPool> CreateCommandPool(QueueType queueType)
	{
		let pool = new WebGpuCommandPool();
		pool.Initialize(mDevice, mBlitHelper);
		pool.Counters = mCounters;
		pool.Tables = mTables;
		return .Ok(pool);
	}

	public Result<IFence> CreateFence(uint64 initialValue)
	{
		return .Ok(new WebGpuFence(mInstance, mDevice, initialValue));
	}

	public Result<QuerySetHandle> CreateQuerySet(QuerySetDesc desc)
	{
		let querySet = new WebGpuQuerySet();
		if (querySet.Initialize(mDevice, desc) case .Err)
		{
			delete querySet;
			return .Err;
		}

		return mTables.QuerySets.AddOrFree(querySet, desc.Label);
	}

	public Result<ISwapChain> CreateSwapChain(ISurface surface, SwapChainDesc desc)
	{
		let wgpuSurface = surface as WebGpuSurface;
		if (wgpuSurface == null)
			return .Err;

		let swapChain = new WebGpuSwapChain();
		swapChain.Tables = mTables;
		if (swapChain.Initialize(mAdapter, mDevice, mGraphicsQueue, wgpuSurface, desc) case .Err)
		{
			delete swapChain;
			return .Err;
		}

		return .Ok(swapChain);
	}

	// ---- destruction ----
	//
	// Every path tolerates the null a failed creation handed out.
	/// WebGPU frees by releasing a reference: what an encoder recorded and what a submission
	/// uses hold their own, so a destroyed buffer goes at once, nothing recorded or submitted
	/// losing it.
	public void DestroyBuffer(ref BufferHandle x)
	{
		if (mTables.Buffers.Retire(ref x))
			mTracker.Collect(.());
	}

	/// As DestroyBuffer: freed at once, since what recorded or submitted work uses holds a
	/// reference of its own.
	public void DestroyTexture(ref TextureHandle x)
	{
		if (mTables.Textures.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyTextureView(ref TextureViewHandle x)
	{
		if (mTables.Views.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroySampler(ref SamplerHandle x)
	{
		if (mTables.Samplers.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyShaderModule(ref ShaderModuleHandle x)
	{
		if (mTables.ShaderModules.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyBindGroupLayout(ref BindGroupLayoutHandle x)
	{
		if (mTables.BindGroupLayouts.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyBindGroup(ref BindGroupHandle x)
	{
		if (mTables.BindGroups.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyPipelineLayout(ref PipelineLayoutHandle x)
	{
		if (mTables.PipelineLayouts.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyPipelineCache(ref PipelineCacheHandle x)
	{
		if (mTables.PipelineCaches.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyRenderPipeline(ref RenderPipelineHandle x)
	{
		if (mTables.RenderPipelines.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyComputePipeline(ref ComputePipelineHandle x)
	{
		if (mTables.ComputePipelines.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroyCommandPool(ref ICommandPool x)
	{
		if (let resource = x as WebGpuCommandPool)
			delete resource;

		x = null;
	}

	public void DestroyFence(ref IFence x)
	{
		if (let resource = x as WebGpuFence)
			delete resource;

		x = null;
	}

	public void DestroyQuerySet(ref QuerySetHandle x)
	{
		if (mTables.QuerySets.Retire(ref x))
			mTracker.Collect(.());
	}

	public void DestroySwapChain(ref ISwapChain x)
	{
		if (let resource = x as WebGpuSwapChain)
		{
			resource.Cleanup();
			delete resource;
		}

		x = null;
	}

	/// Nothing to do, and deliberately so: the BACKEND owns every surface it made and
	/// frees them at its own teardown, the same way the Vulkan backend does. Deleting the
	/// surface here as well is a double free, and a host that calls this before Destroy
	/// hits it every time.
	public void DestroySurface(ref ISurface x)
	{
		x = null;
	}

	// ---- lifecycle ----
	public bool IsLost()
	{
		return mLost;
	}

	public void WaitIdle()
	{
		// A blocking DevicePoll drains the queue. This is the one place it is allowed to
		// block: WaitIdle waits on everything submitted, so an empty queue returns rather
		// than hanging the way a bare pending map would. On web, where the extension does
		// not exist, the queue wrapper's callback pump does the same job.
		WebGpuApi.NativeOnly.DevicePollWaitIdle(mDevice);
	}

	public void Destroy()
	{
		if (mDestroyed)
			return;

		mDestroyed = true;

		// Freed while the WebGPU device still lives.
		mTables.FreeAll();
		mTracker.FreeAll();

		mBlitHelper.Release();
		wgpuQueueRelease(mGraphicsQueue.Handle);
		wgpuDeviceRelease(mDevice);

		// The route is freed ONLY after the device is released and its pending callbacks
		// are delivered. An orderly release fires the lost callback with reason Destroyed,
		// which never reads the route, and a REAL loss queued before this point is flushed
		// by the pump below - after which no callback can target this device, so the route
		// cannot be read again.
		if (mLostRoute != null)
		{
			wgpuInstanceProcessEvents(mInstance);
			DeleteAndNullify!(mLostRoute);
		}

		mDevice = null;
	}
}

#endif // !BF_PLATFORM_ANDROID
