using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Validation;

/// Watches a device: what it is asked to create, what it still owns, and whether it is
/// used after it is destroyed.
///
/// It TRACKS every resource it hands out. That is what turns three silent mistakes into
/// reported ones: destroying something twice, destroying it through the wrong device, and
/// letting the device go while it still owns things.
class ValidatedDevice : IDevice
{
	private IDevice mInner;
	private bool mDestroyed = false;

	private List<ValidatedQueue> mQueues = new .() ~ DeleteContainerAndItems!(_);
	private List<ValidatedCommandPool> mPools = new .() ~ DeleteContainerAndItems!(_);
	private List<ValidatedFence> mFences = new .() ~ DeleteContainerAndItems!(_);
	private List<ValidatedSwapChain> mSwapChains = new .() ~ DeleteContainerAndItems!(_);

	private List<TrackedResources> mTracked = new .() ~ DeleteContainerAndItems!(_);
	/// Resources by handle: a destroyed one's label is kept a while, so a stale use names it.
	private TrackedHandles<BufferTag> mBuffers = new .("Buffer") ~ delete _;
	private TrackedHandles<TextureTag> mTextures = new .("Texture") ~ delete _;
	private TrackedHandles<TextureViewTag> mTextureViews = new .("TextureView") ~ delete _;
	private TrackedHandles<SamplerTag> mSamplers = new .("Sampler") ~ delete _;
	private TrackedHandles<ShaderModuleTag> mShaderModules = new .("ShaderModule") ~ delete _;
	private TrackedHandles<BindGroupLayoutTag> mBindGroupLayouts = new .("BindGroupLayout") ~ delete _;
	private TrackedHandles<BindGroupTag> mBindGroups = new .("BindGroup") ~ delete _;
	private TrackedHandles<PipelineLayoutTag> mPipelineLayouts = new .("PipelineLayout") ~ delete _;
	private TrackedHandles<PipelineCacheTag> mPipelineCaches = new .("PipelineCache") ~ delete _;
	private TrackedHandles<RenderPipelineTag> mRenderPipelines = new .("RenderPipeline") ~ delete _;
	private TrackedHandles<ComputePipelineTag> mComputePipelines = new .("ComputePipeline") ~ delete _;
	private TrackedHandles<QuerySetTag> mQuerySets = new .("QuerySet") ~ delete _;
	private TrackedHandles<MeshPipelineTag> mMeshPipelines = new .("MeshPipeline") ~ delete _;
	private TrackedHandles<AccelStructTag> mAccelStructs = new .("AccelStruct") ~ delete _;
	private TrackedHandles<RayTracingPipelineTag> mRayTracingPipelines = new .("RayTracingPipeline") ~ delete _;
	/// Every kind tracked by handle, for the leak report and LiveCount.
	private List<ITrackedHandles> mHandleKinds = new .() ~ delete _;
	private TrackedResources mCommandPools, mLiveFences, mLiveSwapChains;

	public this(IDevice inner)
	{
		mInner = inner;
		mHandleKinds.Add(mBuffers);
		mHandleKinds.Add(mTextures);
		mHandleKinds.Add(mTextureViews);
		mHandleKinds.Add(mSamplers);
		mHandleKinds.Add(mShaderModules);
		mHandleKinds.Add(mBindGroupLayouts);
		mHandleKinds.Add(mBindGroups);
		mHandleKinds.Add(mPipelineLayouts);
		mHandleKinds.Add(mPipelineCaches);
		mHandleKinds.Add(mRenderPipelines);
		mHandleKinds.Add(mComputePipelines);
		mHandleKinds.Add(mQuerySets);
		mHandleKinds.Add(mMeshPipelines);
		mHandleKinds.Add(mAccelStructs);
		mHandleKinds.Add(mRayTracingPipelines);

		mCommandPools = Track("CommandPool");
		mLiveFences = Track("Fence");
		mLiveSwapChains = Track("SwapChain");
	}

	private TrackedResources Track(StringView name)
	{
		let tracker = new TrackedResources(name);
		mTracked.Add(tracker);
		return tracker;
	}

	public IDevice Inner => mInner;

	/// Whether Destroy has run. Every operation refuses past that point, so a caller tidying
	/// up afterwards has to reach the inner device instead of being told no.
	public bool IsDestroyed => mDestroyed;

	public DeviceType Type => mInner.Type;
	public DeviceFeatures Features => mInner.Features;
	public ShaderFormat PreferredShaderFormat => mInner.PreferredShaderFormat;
	public bool NeedsClipSpaceYFlip => mInner.NeedsClipSpaceYFlip;
	public uint32 MaxColorDepthSampleCount => mInner.MaxColorDepthSampleCount;
	public bool SupportsSampleCount(uint32 count) => mInner.SupportsSampleCount(count);
	public DeviceCounters Counters() => mInner.Counters();
	public bool MemoryBudget(out uint64 budgetBytes, out uint64 usedBytes) => mInner.MemoryBudget(out budgetBytes, out usedBytes);
	public uint32 QueryResultSize(QueryType type) => mInner.QueryResultSize(type);
	public PipelineStatistics DecodePipelineStatistics(void* result) => mInner.DecodePipelineStatistics(result);
	public FormatSupport GetFormatSupport(TextureFormat format) => mInner.GetFormatSupport(format);
	public uint32 GetQueueCount(QueueType type) => mInner.GetQueueCount(type);
	public uint32 ShaderGroupHandleSize => mInner.ShaderGroupHandleSize;
	public uint32 ShaderGroupHandleAlignment => mInner.ShaderGroupHandleAlignment;
	public uint32 ShaderGroupBaseAlignment => mInner.ShaderGroupBaseAlignment;

	/// Wrapped on first access and kept, so the same queue always answers with the same
	/// wrapper and its fence bookkeeping is continuous.
	public IQueue GetQueue(QueueType type, uint32 index)
	{
		let inner = mInner.GetQueue(type, index);
		if (inner == null)
			return null;
		for (let existing in mQueues)
		{
			if (existing.Inner === inner)
				return existing;
		}
		let wrapper = new ValidatedQueue(inner);
		mQueues.Add(wrapper);
		return wrapper;
	}

	// ---- creation ----

	public Result<BufferHandle> CreateBuffer(BufferDesc desc)
	{
		if (Destroyed("CreateBuffer"))
			return .Err;
		if (desc.Size == 0)
		{
			ValidationLog.Error("Device.CreateBuffer: size is zero");
			return .Err;
		}
		// A DX12 upload heap cannot allow unordered access, so read write storage on CPU
		// visible memory fails there while working elsewhere. StorageRead is the way to
		// have a mappable buffer a shader reads.
		if ((desc.Memory == .CpuToGpu) && desc.Usage.HasFlag(.Storage))
		{
			ValidationLog.Error("Device.CreateBuffer: Storage usage is not compatible with CpuToGpu memory. Use StorageRead for a read only buffer, or GpuOnly with a staging copy.");
			return .Err;
		}
		if ((desc.Memory == .GpuToCpu) && desc.Usage.HasFlag(.Storage))
		{
			ValidationLog.Error("Device.CreateBuffer: Storage usage is not compatible with GpuToCpu memory. A DX12 readback heap cannot allow unordered access.");
			return .Err;
		}
		let created = mInner.CreateBuffer(desc);
		if (created case .Ok(let buffer))
			mBuffers.Add(buffer, desc.Label);
		return created;
	}

	// ---- buffers ----

	public BufferDesc* Describe(BufferHandle buffer)
	{
		let desc = mInner.Describe(buffer);
		if ((desc == null) && buffer.IsValid)
			ReportStale("Describe", buffer);
		return desc;
	}

	public void* Map(BufferHandle buffer)
	{
		if (!Live(buffer, "Map"))
			return null;
		return mInner.Map(buffer);
	}

	public void Unmap(BufferHandle buffer)
	{
		if (Live(buffer, "Unmap"))
			mInner.Unmap(buffer);
	}

	public void FlushRange(BufferHandle buffer, uint64 offset, uint64 size)
	{
		if (!Live(buffer, "FlushRange"))
			return;
		let bufferSize = mInner.Describe(buffer).Size;
		if (offset + size > bufferSize)
			ValidationLog.Error(scope $"Device.FlushRange: [{offset}, {offset + size}) is past the buffer's {bufferSize} bytes");
		mInner.FlushRange(buffer, offset, size);
	}

	/// A stale handle, named by the label its buffer was created with.
	private void ReportStale(StringView method, BufferHandle buffer)
	{
		ReportStale(method, "buffer", mBuffers, buffer);
	}

	/// Whether `buffer` names a live buffer; reported when it does not.
	private bool Live(BufferHandle buffer, StringView method)
	{
		if (!buffer.IsValid)
		{
			ValidationLog.Error(scope $"Device.{method}: buffer handle is invalid");
			return false;
		}
		if (mInner.Describe(buffer) == null)
		{
			ReportStale(method, buffer);
			return false;
		}
		return true;
	}

	public Result<TextureHandle> CreateTexture(TextureDesc desc)
	{
		if (Destroyed("CreateTexture"))
			return .Err;
		if ((desc.Width == 0) || (desc.Height == 0))
		{
			ValidationLog.Error("Device.CreateTexture: width or height is zero");
			return .Err;
		}
		// The one alternate view format a backend can honour is the format's sRGB or UNORM twin.
		if ((desc.AlternateViewFormat != .Undefined)
			&& (desc.AlternateViewFormat != TextureFormats.SrgbTwin(desc.Format)))
		{
			ValidationLog.Error("Device.CreateTexture: AlternateViewFormat must be the format's sRGB or UNORM twin");
			return .Err;
		}
		let created = mInner.CreateTexture(desc);
		if (created case .Ok(let texture))
			mTextures.Add(texture, desc.Label);
		return created;
	}

	/// The use after destroy check: a texture the device does not know about was either already
	/// destroyed or came from somewhere else. A swap chain's images are not tracked here, so the
	/// inner device decides for them.
	public Result<TextureViewHandle> CreateTextureView(TextureHandle texture, TextureViewDesc desc)
	{
		if (Destroyed("CreateTextureView"))
			return .Err;
		if (!texture.IsValid)
		{
			ValidationLog.Error("Device.CreateTextureView: texture is null");
			return .Err;
		}
		let ownDesc = mInner.Describe(texture);
		if (ownDesc == null)
		{
			let label = mTextures.LabelOf(texture, .. scope .());
			ValidationLog.Error(scope $"Device.CreateTextureView: the texture was destroyed, or was not created by this device (last created as '{label}')");
			return .Err;
		}
		// A view in the texture's sRGB or UNORM twin needs the texture to have declared it.
		if (desc.Format != .Undefined)
		{
			let own = *ownDesc;
			if ((desc.Format != own.Format) && (desc.Format == TextureFormats.SrgbTwin(own.Format))
				&& (own.AlternateViewFormat != desc.Format))
			{
				ValidationLog.Error("Device.CreateTextureView: a view in the texture's sRGB or UNORM twin needs TextureDesc.AlternateViewFormat");
				return .Err;
			}
		}
		// A view is named after its texture, so a leaked view says whose it is.
		let owner = scope String();
		if (mTextures.Contains(texture))
			mTextures.LabelOf(texture, owner);
		else
			owner.Set(TrackedResources.cUnlabelled);
		let created = mInner.CreateTextureView(texture, desc);
		if (created case .Ok(let view))
			mTextureViews.Add(view, scope $"{owner}/view");
		return created;
	}

	public Result<SamplerHandle> CreateSampler(SamplerDesc desc)
	{
		if (Destroyed("CreateSampler"))
			return .Err;
		let created = mInner.CreateSampler(desc);
		if (created case .Ok(let sampler))
			mSamplers.Add(sampler, desc.Label);
		return created;
	}

	// ---- textures, views and samplers ----

	public TextureDesc* Describe(TextureHandle texture)
	{
		let desc = mInner.Describe(texture);
		if ((desc == null) && texture.IsValid)
			ReportStale("Describe", "texture", mTextures, texture);
		return desc;
	}

	public TextureViewDesc* Describe(TextureViewHandle view)
	{
		let desc = mInner.Describe(view);
		if ((desc == null) && view.IsValid)
			ReportStale("Describe", "texture view", mTextureViews, view);
		return desc;
	}

	/// Forwarded unchecked: asking is how a cache finds the views gone, not a stale use.
	public bool IsLive(TextureViewHandle view) => mInner.IsLive(view);

	public void GetLabel(BufferHandle buffer, String outLabel) => mInner.GetLabel(buffer, outLabel);
	public void GetLabel(TextureHandle texture, String outLabel) => mInner.GetLabel(texture, outLabel);
	public void GetLabel(TextureViewHandle view, String outLabel) => mInner.GetLabel(view, outLabel);
	public void GetLabel(SamplerHandle sampler, String outLabel) => mInner.GetLabel(sampler, outLabel);
	public void GetLabel(ShaderModuleHandle module, String outLabel) => mInner.GetLabel(module, outLabel);
	public void GetLabel(BindGroupLayoutHandle layout, String outLabel) => mInner.GetLabel(layout, outLabel);
	public void GetLabel(BindGroupHandle group, String outLabel) => mInner.GetLabel(group, outLabel);
	public void GetLabel(PipelineLayoutHandle layout, String outLabel) => mInner.GetLabel(layout, outLabel);
	public void GetLabel(PipelineCacheHandle cache, String outLabel) => mInner.GetLabel(cache, outLabel);
	public void GetLabel(RenderPipelineHandle pipeline, String outLabel) => mInner.GetLabel(pipeline, outLabel);
	public void GetLabel(ComputePipelineHandle pipeline, String outLabel) => mInner.GetLabel(pipeline, outLabel);
	public void GetLabel(MeshPipelineHandle pipeline, String outLabel) => mInner.GetLabel(pipeline, outLabel);
	public void GetLabel(QuerySetHandle querySet, String outLabel) => mInner.GetLabel(querySet, outLabel);
	public void GetLabel(AccelStructHandle accelStruct, String outLabel) => mInner.GetLabel(accelStruct, outLabel);
	public void GetLabel(RayTracingPipelineHandle pipeline, String outLabel) => mInner.GetLabel(pipeline, outLabel);

	public TextureHandle TextureOf(TextureViewHandle view)
	{
		if (view.IsValid && (mInner.Describe(view) == null))
			ReportStale("TextureOf", "texture view", mTextureViews, view);
		return mInner.TextureOf(view);
	}

	public SamplerDesc* Describe(SamplerHandle sampler)
	{
		let desc = mInner.Describe(sampler);
		if ((desc == null) && sampler.IsValid)
			ReportStale("Describe", "sampler", mSamplers, sampler);
		return desc;
	}

	// ---- shaders, bindings, pipelines and queries ----

	public StringView EntryPointOf(ShaderModuleHandle module)
	{
		if (module.IsValid && !mShaderModules.Contains(module))
			ReportStale("EntryPointOf", "shader module", mShaderModules, module);
		return mInner.EntryPointOf(module);
	}

	public Span<BindGroupLayoutEntry> LayoutEntries(BindGroupLayoutHandle layout)
	{
		if (layout.IsValid && !mBindGroupLayouts.Contains(layout))
			ReportStale("LayoutEntries", "bind group layout", mBindGroupLayouts, layout);
		return mInner.LayoutEntries(layout);
	}

	public BindGroupLayoutHandle LayoutOf(BindGroupHandle group)
	{
		if (group.IsValid && !mBindGroups.Contains(group))
			ReportStale("LayoutOf", "bind group", mBindGroups, group);
		return mInner.LayoutOf(group);
	}

	public void UpdateBindless(BindGroupHandle group, Span<BindlessUpdateEntry> entries)
	{
		if (!group.IsValid || !mBindGroups.Contains(group))
		{
			ReportStale("UpdateBindless", "bind group", mBindGroups, group);
			return;
		}
		mInner.UpdateBindless(group, entries);
	}

	public uint32 PipelineCacheDataSize(PipelineCacheHandle cache)
	{
		if (cache.IsValid && !mPipelineCaches.Contains(cache))
			ReportStale("PipelineCacheDataSize", "pipeline cache", mPipelineCaches, cache);
		return mInner.PipelineCacheDataSize(cache);
	}

	public Result<void> PipelineCacheData(PipelineCacheHandle cache, Span<uint8> outData)
	{
		if (cache.IsValid && !mPipelineCaches.Contains(cache))
			ReportStale("PipelineCacheData", "pipeline cache", mPipelineCaches, cache);
		return mInner.PipelineCacheData(cache, outData);
	}

	public QuerySetDesc* Describe(QuerySetHandle querySet)
	{
		let desc = mInner.Describe(querySet);
		if ((desc == null) && querySet.IsValid)
			ReportStale("Describe", "query set", mQuerySets, querySet);
		return desc;
	}

	public uint64 DeviceAddress(AccelStructHandle accelStruct)
	{
		if (accelStruct.IsValid && !mAccelStructs.Contains(accelStruct))
			ReportStale("DeviceAddress", "acceleration structure", mAccelStructs, accelStruct);
		return mInner.DeviceAddress(accelStruct);
	}

	/// A stale handle of any kind, named by the label its resource was created with.
	private void ReportStale<TTag>(StringView method, StringView kind, TrackedHandles<TTag> tracked, Handle<TTag> handle)
	{
		let label = tracked.LabelOf(handle, .. scope .());
		ValidationLog.Error(scope $"Device.{method}: stale {kind} handle (slot {handle.Index}, count {handle.Count}), last created as '{label}'");
	}

	public Result<ShaderModuleHandle> CreateShaderModule(ShaderModuleDesc desc)
	{
		if (Destroyed("CreateShaderModule"))
			return .Err;
		if (desc.Code.IsEmpty)
		{
			ValidationLog.Error("Device.CreateShaderModule: code is empty");
			return .Err;
		}
		return TrackHandle(mInner.CreateShaderModule(desc), mShaderModules, desc.Label);
	}

	public Result<BindGroupLayoutHandle> CreateBindGroupLayout(BindGroupLayoutDesc desc)
	{
		if (Destroyed("CreateBindGroupLayout"))
			return .Err;
		return TrackHandle(mInner.CreateBindGroupLayout(desc), mBindGroupLayouts, desc.Label);
	}

	/// The entries are POSITIONAL against the layout's non bindless slots, so a count
	/// mismatch silently binds every resource one slot out.
	public Result<BindGroupHandle> CreateBindGroup(BindGroupDesc desc)
	{
		if (Destroyed("CreateBindGroup"))
			return .Err;
		if (!desc.Layout.IsValid)
		{
			ValidationLog.Error("Device.CreateBindGroup: layout is null");
			return .Err;
		}

		let layoutEntries = mInner.LayoutEntries(desc.Layout);
		int regularCount = 0;
		for (let entry in layoutEntries)
		{
			if (!IsBindless(entry.Type))
				regularCount++;
		}

		if (desc.Entries.Length != regularCount)
		{
			ValidationLog.Error(scope $"Device.CreateBindGroup: entry count ({desc.Entries.Length}) does not match the layout's non bindless entry count ({regularCount})");
			return .Err;
		}

		int entryIndex = 0;
		for (int i = 0; (i < layoutEntries.Length) && (entryIndex < desc.Entries.Length); i++)
		{
			let layoutEntry = layoutEntries[i];
			if (IsBindless(layoutEntry.Type))
				continue;

			let entry = desc.Entries[entryIndex];
			switch (layoutEntry.Type)
			{
			case .UniformBuffer, .StorageBufferReadOnly, .StorageBufferReadWrite:
				if (!entry.Buffer.IsValid)
					ValidationLog.Error(scope $"Device.CreateBindGroup: entry [{entryIndex}] expects a buffer but it is null");
			case .SampledTexture, .StorageTextureReadOnly, .StorageTextureReadWrite:
				if (!entry.TextureView.IsValid)
					ValidationLog.Error(scope $"Device.CreateBindGroup('{desc.Label}'): entry [{entryIndex}] expects a texture view but it is null");
			case .Sampler, .ComparisonSampler:
				if (!entry.Sampler.IsValid)
					ValidationLog.Error(scope $"Device.CreateBindGroup: entry [{entryIndex}] expects a sampler but it is null");
			case .AccelerationStructure:
				if (!entry.AccelStruct.IsValid)
					ValidationLog.Error(scope $"Device.CreateBindGroup: entry [{entryIndex}] expects an acceleration structure but it is null");
			default:
			}
			entryIndex++;
		}

		return TrackHandle(mInner.CreateBindGroup(desc), mBindGroups, desc.Label);
	}

	public Result<PipelineLayoutHandle> CreatePipelineLayout(PipelineLayoutDesc desc)
	{
		if (Destroyed("CreatePipelineLayout"))
			return .Err;
		return TrackHandle(mInner.CreatePipelineLayout(desc), mPipelineLayouts, desc.Label);
	}

	public Result<PipelineCacheHandle> CreatePipelineCache(PipelineCacheDesc desc)
	{
		if (Destroyed("CreatePipelineCache"))
			return .Err;
		return TrackHandle(mInner.CreatePipelineCache(desc), mPipelineCaches, desc.Label);
	}

	public Result<RenderPipelineHandle> CreateRenderPipeline(RenderPipelineDesc desc)
	{
		if (Destroyed("CreateRenderPipeline"))
			return .Err;
		if (!desc.Layout.IsValid)
		{
			ValidationLog.Error("Device.CreateRenderPipeline: layout is null");
			return .Err;
		}
		if (!desc.Vertex.Shader.Module.IsValid)
		{
			ValidationLog.Error("Device.CreateRenderPipeline: the vertex shader module is null");
			return .Err;
		}
		if (desc.Vertex.Shader.ResolvedEntryPoint(mInner).IsEmpty || (desc.Fragment.HasValue
			&& desc.Fragment.Value.Shader.Module.IsValid && desc.Fragment.Value.Shader.ResolvedEntryPoint(mInner).IsEmpty))
		{
			ValidationLog.Error("Device.CreateRenderPipeline: a stage names no entry point and its module declares none");
			return .Err;
		}
		return TrackHandle(mInner.CreateRenderPipeline(desc), mRenderPipelines, desc.Label);
	}

	public Result<ComputePipelineHandle> CreateComputePipeline(ComputePipelineDesc desc)
	{
		if (Destroyed("CreateComputePipeline"))
			return .Err;
		if (!desc.Layout.IsValid)
		{
			ValidationLog.Error("Device.CreateComputePipeline: layout is null");
			return .Err;
		}
		if (!desc.Compute.Module.IsValid)
		{
			ValidationLog.Error("Device.CreateComputePipeline: the compute shader module is null");
			return .Err;
		}
		if (desc.Compute.ResolvedEntryPoint(mInner).IsEmpty)
		{
			ValidationLog.Error("Device.CreateComputePipeline: the stage names no entry point and its module declares none");
			return .Err;
		}
		return TrackHandle(mInner.CreateComputePipeline(desc), mComputePipelines, desc.Label);
	}

	public Result<QuerySetHandle> CreateQuerySet(QuerySetDesc desc)
	{
		if (Destroyed("CreateQuerySet"))
			return .Err;
		if (desc.Count == 0)
		{
			ValidationLog.Error("Device.CreateQuerySet: count is zero");
			return .Err;
		}
		return TrackHandle(mInner.CreateQuerySet(desc), mQuerySets, desc.Label);
	}

	public Result<ICommandPool> CreateCommandPool(QueueType queueType)
	{
		if (Destroyed("CreateCommandPool"))
			return .Err;
		if (mInner.CreateCommandPool(queueType) case .Ok(let inner))
		{
			let wrapper = new ValidatedCommandPool(inner, mInner);
			mPools.Add(wrapper);
			mCommandPools.Add(wrapper);
			return .Ok(wrapper);
		}
		return .Err;
	}

	public Result<IFence> CreateFence(uint64 initialValue)
	{
		if (Destroyed("CreateFence"))
			return .Err;
		if (mInner.CreateFence(initialValue) case .Ok(let inner))
		{
			let wrapper = new ValidatedFence(inner);
			mFences.Add(wrapper);
			mLiveFences.Add(wrapper);
			return .Ok(wrapper);
		}
		return .Err;
	}

	public Result<ISwapChain> CreateSwapChain(ISurface surface, SwapChainDesc desc)
	{
		if (Destroyed("CreateSwapChain"))
			return .Err;
		if (surface == null)
		{
			ValidationLog.Error("Device.CreateSwapChain: surface is null");
			return .Err;
		}
		if ((desc.Width == 0) || (desc.Height == 0))
		{
			ValidationLog.Error("Device.CreateSwapChain: width or height is zero");
			return .Err;
		}
		if (mInner.CreateSwapChain(surface, desc) case .Ok(let inner))
		{
			let wrapper = new ValidatedSwapChain(inner);
			mSwapChains.Add(wrapper);
			mLiveSwapChains.Add(wrapper);
			return .Ok(wrapper);
		}
		return .Err;
	}

	// ---- destruction ----

	public void DestroyBuffer(ref BufferHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mBuffers.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyBuffer: stale or foreign buffer handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyBuffer(ref x);
		x = .Invalid;
	}
	public void DestroyTexture(ref TextureHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mTextures.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyTexture: stale or foreign texture handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyTexture(ref x);
		x = .Invalid;
	}
	public void DestroyTextureView(ref TextureViewHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mTextureViews.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyTextureView: stale or foreign texture view handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyTextureView(ref x);
		x = .Invalid;
	}
	public void DestroySampler(ref SamplerHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mSamplers.Remove(x))
			ValidationLog.Error(scope $"Device.DestroySampler: stale or foreign sampler handle (slot {x.Index}, count {x.Count})");
		mInner.DestroySampler(ref x);
		x = .Invalid;
	}
	public void DestroyShaderModule(ref ShaderModuleHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mShaderModules.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyShaderModule: stale or foreign shader module handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyShaderModule(ref x);
		x = .Invalid;
	}
	public void DestroyBindGroupLayout(ref BindGroupLayoutHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mBindGroupLayouts.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyBindGroupLayout: stale or foreign bind group layout handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyBindGroupLayout(ref x);
		x = .Invalid;
	}
	public void DestroyBindGroup(ref BindGroupHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mBindGroups.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyBindGroup: stale or foreign bind group handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyBindGroup(ref x);
		x = .Invalid;
	}
	public void DestroyPipelineLayout(ref PipelineLayoutHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mPipelineLayouts.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyPipelineLayout: stale or foreign pipeline layout handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyPipelineLayout(ref x);
		x = .Invalid;
	}
	public void DestroyPipelineCache(ref PipelineCacheHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mPipelineCaches.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyPipelineCache: stale or foreign pipeline cache handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyPipelineCache(ref x);
		x = .Invalid;
	}
	public void DestroyRenderPipeline(ref RenderPipelineHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mRenderPipelines.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyRenderPipeline: stale or foreign render pipeline handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyRenderPipeline(ref x);
		x = .Invalid;
	}
	public void DestroyComputePipeline(ref ComputePipelineHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mComputePipelines.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyComputePipeline: stale or foreign compute pipeline handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyComputePipeline(ref x);
		x = .Invalid;
	}
	public void DestroyQuerySet(ref QuerySetHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mQuerySets.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyQuerySet: stale or foreign query set handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyQuerySet(ref x);
		x = .Invalid;
	}
	public void DestroySurface(ref ISurface x) => mInner.DestroySurface(ref x);

	public void DestroyCommandPool(ref ICommandPool pool)
	{
		if (pool == null)
			return;
		let tracked = Untrack(mCommandPools, pool, "DestroyCommandPool");
		if (let validated = pool as ValidatedCommandPool)
		{
			var inner = validated.Inner;
			if (tracked)
				mInner.DestroyCommandPool(ref inner);
			mPools.Remove(validated);
			delete validated;
			pool = null;
			return;
		}
		mInner.DestroyCommandPool(ref pool);
	}

	public void DestroyFence(ref IFence fence)
	{
		if (fence == null)
			return;
		let tracked = Untrack(mLiveFences, fence, "DestroyFence");
		if (let validated = fence as ValidatedFence)
		{
			var inner = validated.Inner;
			if (tracked)
				mInner.DestroyFence(ref inner);
			mFences.Remove(validated);
			delete validated;
			fence = null;
			return;
		}
		mInner.DestroyFence(ref fence);
	}

	public void DestroySwapChain(ref ISwapChain swapChain)
	{
		if (swapChain == null)
			return;
		let tracked = Untrack(mLiveSwapChains, swapChain, "DestroySwapChain");
		if (let validated = swapChain as ValidatedSwapChain)
		{
			var inner = validated.Inner;
			if (tracked)
				mInner.DestroySwapChain(ref inner);
			mSwapChains.Remove(validated);
			delete validated;
			swapChain = null;
			return;
		}
		mInner.DestroySwapChain(ref swapChain);
	}

	// ---- extensions ----

	public Result<MeshPipelineHandle> CreateMeshPipeline(MeshPipelineDesc desc)
	{
		if (Destroyed("CreateMeshPipeline"))
			return .Err;
		return TrackHandle(mInner.CreateMeshPipeline(desc), mMeshPipelines, desc.Label);
	}

	public void DestroyMeshPipeline(ref MeshPipelineHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mMeshPipelines.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyMeshPipeline: stale or foreign mesh pipeline handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyMeshPipeline(ref x);
		x = .Invalid;
	}

	public Result<AccelStructHandle> CreateAccelStruct(AccelStructDesc desc)
	{
		if (Destroyed("CreateAccelStruct"))
			return .Err;
		return TrackHandle(mInner.CreateAccelStruct(desc), mAccelStructs, desc.Label);
	}

	public void DestroyAccelStruct(ref AccelStructHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mAccelStructs.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyAccelStruct: stale or foreign acceleration structure handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyAccelStruct(ref x);
		x = .Invalid;
	}

	public Result<RayTracingPipelineHandle> CreateRayTracingPipeline(RayTracingPipelineDesc desc)
	{
		if (Destroyed("CreateRayTracingPipeline"))
			return .Err;
		return TrackHandle(mInner.CreateRayTracingPipeline(desc), mRayTracingPipelines, desc.Label);
	}

	public void DestroyRayTracingPipeline(ref RayTracingPipelineHandle x)
	{
		if (!x.IsValid)
			return;
		if (!mRayTracingPipelines.Remove(x))
			ValidationLog.Error(scope $"Device.DestroyRayTracingPipeline: stale or foreign ray tracing pipeline handle (slot {x.Index}, count {x.Count})");
		mInner.DestroyRayTracingPipeline(ref x);
		x = .Invalid;
	}

	public Result<void> GetShaderGroupHandles(RayTracingPipelineHandle pipeline, uint32 firstGroup,
		uint32 groupCount, Span<uint8> outData)
		=> mInner.GetShaderGroupHandles(pipeline, firstGroup, groupCount, outData);

	// ---- lifecycle ----

	public bool IsLost() => mInner.IsLost();

	public void WaitIdle() => mInner.WaitIdle();

	/// Reports whatever is still outstanding before going. A resource outliving its device
	/// is a leak on every backend and a crash on some.
	public void Destroy()
	{
		if (mDestroyed)
		{
			ValidationLog.Error("Device.Destroy: already destroyed");
			return;
		}
		for (let handles in mHandleKinds)
		{
			if (handles.Count == 0)
				continue;
			ValidationLog.Warn(scope $"Device destroyed with {handles.Count} live {handles.Name}(s)");
			for (int i < handles.Count)
				ValidationLog.Warn(scope $"  live {handles.Name}: {handles.LabelAt(i)}");
		}
		for (let tracker in mTracked)
		{
			if (tracker.Count == 0)
				continue;
			ValidationLog.Warn(scope $"Device destroyed with {tracker.Count} live {tracker.Name}(s)");
			// And WHICH ones: a count alone cannot be chased, a label can be grepped.
			for (int i < tracker.Count)
				ValidationLog.Warn(scope $"  live {tracker.Name}: {tracker.LabelAt(i)}");
		}
		mDestroyed = true;
		mInner.Destroy();
	}

	public int LiveCount(StringView kind)
	{
		for (let handles in mHandleKinds)
		{
			if (handles.Name == kind)
				return handles.Count;
		}
		for (let tracker in mTracked)
		{
			if (tracker.Name == kind)
				return tracker.Count;
		}
		return -1;
	}

	// ---- helpers ----

	private static bool IsBindless(BindingType type)
	{
		switch (type)
		{
		case .BindlessTextures, .BindlessSamplers, .BindlessStorageBuffers,
			.BindlessStorageTextures:
			return true;
		default:
			return false;
		}
	}

	private Result<Handle<TTag>> TrackHandle<TTag>(Result<Handle<TTag>> result, TrackedHandles<TTag> tracked, StringView label)
	{
		if (result case .Ok(let handle))
			tracked.Add(handle, label);
		return result;
	}

	private Result<T> TrackCreated<T>(Result<T> result, TrackedResources tracker,
		StringView label = TrackedResources.cUnlabelled) where T : class
	{
		if (result case .Ok(let value))
			tracker.Add(value, label);
		return result;
	}

	/// Takes a resource out of tracking, and says whether the destroy should go through.
	///
	/// An untracked object is a double destroy, or one from another device. The destroy is
	/// then NOT forwarded: freeing it again is a double free, and turning a mistake this
	/// layer just detected into a crash is the opposite of its job. Forwarding and relying
	/// on the allocator to survive it would be the other read of the rule; refusing is safer.
	private bool Untrack(TrackedResources tracker, Object resource, StringView operation)
	{
		if (resource == null)
			return false;
		if (tracker.Remove(resource))
			return true;
		ValidationLog.Warn(scope $"Device.{operation}: the resource was not tracked, so it is a double destroy or belongs to another device");
		return false;
	}

	private bool Destroyed(StringView operation)
	{
		if (!mDestroyed)
			return false;
		ValidationLog.Error(scope $"Device.{operation}: the device is destroyed");
		return true;
	}
}
