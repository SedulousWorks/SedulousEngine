using System;
using Sedulous.Core;

namespace Sedulous.RHI;

/// The central factory: every resource, pipeline and piece of command infrastructure comes
/// from here.
///
/// Creation returns a Result and destruction takes the handle BY REFERENCE and nulls it,
/// which is what stops a destroyed object being used again through a stale variable.
interface IDevice
{
	DeviceType Type { get; }
	DeviceFeatures Features { get; }

	/// What CreateShaderModule expects here: SPIR-V for Vulkan, Null and native wgpu,
	/// DXIL for DX12, WGSL text for a browser. The shader cook picks the blob from this
	/// rather than from the backend's name.
	ShaderFormat PreferredShaderFormat { get; }

	/// True when this backend does NOT flip clip space Y in its viewport.
	///
	/// Vulkan and DX12 use a negative height viewport, which also inverts the front face
	/// winding; WebGPU's viewport cannot take a negative height and so gets no flip. A
	/// screen space pass that unprojects NDC through an inverse view projection, sky,
	/// shadows, ambient occlusion, must negate NDC Y when this is true.
	bool NeedsClipSpaceYFlip { get; }

	// ---- queries ----

	IQueue GetQueue(QueueType type, uint32 index = 0);
	uint32 GetQueueCount(QueueType type);
	FormatSupport GetFormatSupport(TextureFormat format);

	/// The highest MSAA sample count usable for BOTH colour and depth attachments. One is no
	/// MSAA: views clamp to single sample rather than failing.
	uint32 MaxColorDepthSampleCount { get; }

	/// Whether this EXACT count works for both colour and depth.
	///
	/// Asked per count rather than derived from the maximum, because the valid set is not
	/// simply everything up to the ceiling: WebGPU guarantees only one and four, never two.
	/// A caller must snap an unsupported count rather than assume, since an unsupported one
	/// fails texture and pipeline creation. A device without MSAA accepts only one.
	bool SupportsSampleCount(uint32 count);

	/// What this device has recorded since it was made and the memory it holds now, for the
	/// profiler's counters (DeviceCounters).
	DeviceCounters Counters();

	/// The driver's own GPU memory figures, where it gives them (DeviceFeatures.MemoryBudget):
	/// what the device local heaps may hold and what this process uses of them. False, both
	/// nought, when it does not.
	bool MemoryBudget(out uint64 budgetBytes, out uint64 usedBytes);

	/// The bytes one query of `type` takes in the buffer ResolveQuerySet writes: eight for a
	/// timestamp or an occlusion count, a backend's own record for pipeline statistics (nought
	/// when the device has none, DeviceFeatures.PipelineStatisticsQueries).
	uint32 QueryResultSize(QueryType type);

	/// One resolved pipeline statistics query (QueryResultSize(.PipelineStatistics) bytes at
	/// `result`) in the RHI's terms; all nought without the feature.
	PipelineStatistics DecodePipelineStatistics(void* result);

	// ---- creation ----

	Result<BufferHandle> CreateBuffer(BufferDesc desc);
	Result<TextureHandle> CreateTexture(TextureDesc desc);
	Result<TextureViewHandle> CreateTextureView(TextureHandle texture, TextureViewDesc desc);
	Result<SamplerHandle> CreateSampler(SamplerDesc desc);
	Result<ShaderModuleHandle> CreateShaderModule(ShaderModuleDesc desc);
	Result<BindGroupLayoutHandle> CreateBindGroupLayout(BindGroupLayoutDesc desc);
	Result<BindGroupHandle> CreateBindGroup(BindGroupDesc desc);
	Result<PipelineLayoutHandle> CreatePipelineLayout(PipelineLayoutDesc desc);
	Result<PipelineCacheHandle> CreatePipelineCache(PipelineCacheDesc desc);
	Result<RenderPipelineHandle> CreateRenderPipeline(RenderPipelineDesc desc);
	Result<ComputePipelineHandle> CreateComputePipeline(ComputePipelineDesc desc);
	Result<ICommandPool> CreateCommandPool(QueueType queueType);
	Result<IFence> CreateFence(uint64 initialValue);
	Result<QuerySetHandle> CreateQuerySet(QuerySetDesc desc);
	Result<ISwapChain> CreateSwapChain(ISurface surface, SwapChainDesc desc);

	// ---- buffers ----

	/// What the buffer was created with; null for a stale handle.
	BufferDesc* Describe(BufferHandle buffer);

	/// Maps the buffer for CPU access; null when it is not mappable or the handle is stale.
	///
	/// Null rather than a failure result because mappability is a property of the memory
	/// location the caller already chose: asking a GpuOnly buffer to map is a question with a
	/// known answer, not an error to report.
	void* Map(BufferHandle buffer);

	void Unmap(BufferHandle buffer);

	/// Makes [offset, offset+size) of a mapped CpuToGpu buffer visible to the GPU. A real
	/// coherent mapping needs nothing; a backend that emulates mapping with a CPU shadow
	/// (WebGPU) uploads exactly that range. A caller that uses it flushes every range it wrote
	/// during the mapping, and Unmap then only closes the mapping.
	void FlushRange(BufferHandle buffer, uint64 offset, uint64 size);

	// ---- textures, views and samplers ----

	/// What the texture was created with; null for a stale handle.
	TextureDesc* Describe(TextureHandle texture);
	/// What the view was created with; null for a stale handle.
	TextureViewDesc* Describe(TextureViewHandle view);
	/// The texture a view is of; invalid for a stale handle.
	TextureHandle TextureOf(TextureViewHandle view);
	/// Whether `view` names a live view. Never reported as a stale use: a cache keyed on views
	/// asks it to drop the entries of views their owners have destroyed.
	bool IsLive(TextureViewHandle view);
	/// What the sampler was created with; null for a stale handle.
	SamplerDesc* Describe(SamplerHandle sampler);

	// ---- shaders, bindings, pipelines and queries ----

	/// The entry point the module was compiled for (ShaderModuleDesc.EntryPoint); empty for a
	/// module whose stages name their entries, or a stale handle.
	StringView EntryPointOf(ShaderModuleHandle module);
	/// The entries the layout was created with; empty for a stale handle.
	Span<BindGroupLayoutEntry> LayoutEntries(BindGroupLayoutHandle layout);
	/// The layout a bind group was created against; invalid for a stale handle.
	BindGroupLayoutHandle LayoutOf(BindGroupHandle group);
	/// Updates individual entries of a bindless bind group. Does nothing for a stale handle.
	void UpdateBindless(BindGroupHandle group, Span<BindlessUpdateEntry> entries);
	/// The bytes the cache's data takes; 0 for a stale handle.
	uint32 PipelineCacheDataSize(PipelineCacheHandle cache);
	Result<void> PipelineCacheData(PipelineCacheHandle cache, Span<uint8> outData);
	/// What the query set was created with; null for a stale handle.
	QuerySetDesc* Describe(QuerySetHandle querySet);
	/// The acceleration structure's GPU address; 0 for a stale handle.
	uint64 DeviceAddress(AccelStructHandle accelStruct);

	// ---- debugging ----

	/// Appends the label a resource was created with to `outLabel`; for a stale handle, the one it
	/// had while the device still remembers it, else nothing.
	void GetLabel(BufferHandle buffer, String outLabel);
	void GetLabel(TextureHandle texture, String outLabel);
	void GetLabel(TextureViewHandle view, String outLabel);
	void GetLabel(SamplerHandle sampler, String outLabel);
	void GetLabel(ShaderModuleHandle module, String outLabel);
	void GetLabel(BindGroupLayoutHandle layout, String outLabel);
	void GetLabel(BindGroupHandle group, String outLabel);
	void GetLabel(PipelineLayoutHandle layout, String outLabel);
	void GetLabel(PipelineCacheHandle cache, String outLabel);
	void GetLabel(RenderPipelineHandle pipeline, String outLabel);
	void GetLabel(ComputePipelineHandle pipeline, String outLabel);
	void GetLabel(MeshPipelineHandle pipeline, String outLabel);
	void GetLabel(QuerySetHandle querySet, String outLabel);
	void GetLabel(AccelStructHandle accelStruct, String outLabel);
	void GetLabel(RayTracingPipelineHandle pipeline, String outLabel);

	// ---- destruction ----

	/// The handle (and every copy of it) is stale at once; the buffer is freed when the GPU can
	/// no longer use it: once every recording begun before the destroy has been submitted or
	/// discarded, and those submissions have completed.
	void DestroyBuffer(ref BufferHandle buffer);
	/// As DestroyBuffer. A view stays usable while its texture is retired; a texture destroyed
	/// before its views is freed once the GPU is done with it, and the views then name nothing.
	void DestroyTexture(ref TextureHandle texture);
	void DestroyTextureView(ref TextureViewHandle view);
	void DestroySampler(ref SamplerHandle sampler);
	void DestroyShaderModule(ref ShaderModuleHandle module);
	void DestroyBindGroupLayout(ref BindGroupLayoutHandle layout);
	void DestroyBindGroup(ref BindGroupHandle group);
	void DestroyPipelineLayout(ref PipelineLayoutHandle layout);
	void DestroyPipelineCache(ref PipelineCacheHandle cache);
	void DestroyRenderPipeline(ref RenderPipelineHandle pipeline);
	void DestroyComputePipeline(ref ComputePipelineHandle pipeline);
	void DestroyCommandPool(ref ICommandPool pool);
	void DestroyFence(ref IFence fence);
	void DestroyQuerySet(ref QuerySetHandle querySet);
	void DestroySwapChain(ref ISwapChain swapChain);
	void DestroySurface(ref ISurface surface);

	// ---- mesh shaders, folded in rather than a separate object ----
	//
	// Folded in because these CREATE things, and creation has always belonged to the
	// device; only the per encoder recording is reached through a cross query. Every backend
	// answers, a backend without mesh shaders by refusing.

	Result<MeshPipelineHandle> CreateMeshPipeline(MeshPipelineDesc desc);
	void DestroyMeshPipeline(ref MeshPipelineHandle pipeline);

	// ---- ray tracing ----

	/// Shader binding table handle properties, reported by the backend once the device is
	/// created and ray tracing is enabled. A caller sizes and aligns its tables from these,
	/// and they read zero on a device without ray tracing.
	uint32 ShaderGroupHandleSize { get; }
	uint32 ShaderGroupHandleAlignment { get; }
	uint32 ShaderGroupBaseAlignment { get; }

	Result<AccelStructHandle> CreateAccelStruct(AccelStructDesc desc);
	void DestroyAccelStruct(ref AccelStructHandle accelStruct);

	Result<RayTracingPipelineHandle> CreateRayTracingPipeline(RayTracingPipelineDesc desc);
	void DestroyRayTracingPipeline(ref RayTracingPipelineHandle pipeline);

	/// Copies out the group handles a shader binding table is built from.
	Result<void> GetShaderGroupHandles(RayTracingPipelineHandle pipeline,
		uint32 firstGroup, uint32 groupCount, Span<uint8> outData);

	// ---- lifecycle ----

	/// Whether the device has been LOST, through a GPU hang, a driver reset, or removal.
	///
	/// Sticky: once lost it cannot recover, and the caller must stop submitting and rebuild
	/// it. DX12 asks the device directly; Vulkan latches the error from submit, present and
	/// wait results.
	bool IsLost();

	void WaitIdle();
	void Destroy();
}
