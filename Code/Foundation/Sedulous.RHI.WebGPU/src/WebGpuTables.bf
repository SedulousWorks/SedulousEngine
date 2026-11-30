#if !BF_PLATFORM_ANDROID
using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// A device's buffers, textures, views and samplers by handle, each table freeing its objects
/// through the device. Encoders, bind groups and transfer batches look a handle up here as they
/// record; a stale handle answers null.
class WebGpuTables
{
	public ResourceTable<BufferTag, WebGpuBuffer> Buffers ~ delete _;
	public ResourceTable<TextureTag, WebGpuTexture> Textures ~ delete _;
	public ResourceTable<TextureViewTag, WebGpuTextureView> Views ~ delete _;
	public ResourceTable<SamplerTag, WebGpuSampler> Samplers ~ delete _;
	public ResourceTable<ShaderModuleTag, WebGpuShaderModule> ShaderModules ~ delete _;
	public ResourceTable<BindGroupLayoutTag, WebGpuBindGroupLayout> BindGroupLayouts ~ delete _;
	public ResourceTable<BindGroupTag, WebGpuBindGroup> BindGroups ~ delete _;
	public ResourceTable<PipelineLayoutTag, WebGpuPipelineLayout> PipelineLayouts ~ delete _;
	public ResourceTable<PipelineCacheTag, WebGpuPipelineCache> PipelineCaches ~ delete _;
	public ResourceTable<RenderPipelineTag, WebGpuRenderPipeline> RenderPipelines ~ delete _;
	public ResourceTable<ComputePipelineTag, WebGpuComputePipeline> ComputePipelines ~ delete _;
	public ResourceTable<QuerySetTag, WebGpuQuerySet> QuerySets ~ delete _;

	public this(SubmissionTracker tracker, void* context, SubmissionTracker.FreeFn buffer, SubmissionTracker.FreeFn texture,
		SubmissionTracker.FreeFn other)
	{
		Buffers = new .(tracker, buffer, context, "Buffer");
		Textures = new .(tracker, texture, context, "Texture");
		Views = new .(tracker, other, context, "TextureView");
		Samplers = new .(tracker, other, context, "Sampler");
		ShaderModules = new .(tracker, other, context, "ShaderModule");
		BindGroupLayouts = new .(tracker, other, context, "BindGroupLayout");
		BindGroups = new .(tracker, other, context, "BindGroup");
		PipelineLayouts = new .(tracker, other, context, "PipelineLayout");
		PipelineCaches = new .(tracker, other, context, "PipelineCache");
		RenderPipelines = new .(tracker, other, context, "RenderPipeline");
		ComputePipelines = new .(tracker, other, context, "ComputePipeline");
		QuerySets = new .(tracker, other, context, "QuerySet");
	}

	/// Frees what is still in them; views before the textures they are of.
	public void FreeAll()
	{
		QuerySets.FreeAll();
		ComputePipelines.FreeAll();
		RenderPipelines.FreeAll();
		PipelineCaches.FreeAll();
		BindGroups.FreeAll();
		PipelineLayouts.FreeAll();
		BindGroupLayouts.FreeAll();
		ShaderModules.FreeAll();

		Samplers.FreeAll();
		Views.FreeAll();
		Textures.FreeAll();
		Buffers.FreeAll();
	}

	/// The object a handle names in `tables`, or null for a stale handle or no tables.
	public static WebGpuBuffer LookUp(WebGpuTables tables, BufferHandle handle) => (tables != null) ? tables.Buffers.Get(handle) : null;
	public static WebGpuTexture LookUp(WebGpuTables tables, TextureHandle handle) => (tables != null) ? tables.Textures.Get(handle) : null;
	public static WebGpuTextureView LookUp(WebGpuTables tables, TextureViewHandle handle) => (tables != null) ? tables.Views.Get(handle) : null;
	public static WebGpuSampler LookUp(WebGpuTables tables, SamplerHandle handle) => (tables != null) ? tables.Samplers.Get(handle) : null;
	public static WebGpuShaderModule LookUp(WebGpuTables tables, ShaderModuleHandle handle) => (tables != null) ? tables.ShaderModules.Get(handle) : null;
	public static WebGpuBindGroupLayout LookUp(WebGpuTables tables, BindGroupLayoutHandle handle) => (tables != null) ? tables.BindGroupLayouts.Get(handle) : null;
	public static WebGpuBindGroup LookUp(WebGpuTables tables, BindGroupHandle handle) => (tables != null) ? tables.BindGroups.Get(handle) : null;
	public static WebGpuPipelineLayout LookUp(WebGpuTables tables, PipelineLayoutHandle handle) => (tables != null) ? tables.PipelineLayouts.Get(handle) : null;
	public static WebGpuPipelineCache LookUp(WebGpuTables tables, PipelineCacheHandle handle) => (tables != null) ? tables.PipelineCaches.Get(handle) : null;
	public static WebGpuRenderPipeline LookUp(WebGpuTables tables, RenderPipelineHandle handle) => (tables != null) ? tables.RenderPipelines.Get(handle) : null;
	public static WebGpuComputePipeline LookUp(WebGpuTables tables, ComputePipelineHandle handle) => (tables != null) ? tables.ComputePipelines.Get(handle) : null;
	public static WebGpuQuerySet LookUp(WebGpuTables tables, QuerySetHandle handle) => (tables != null) ? tables.QuerySets.Get(handle) : null;
}

#endif // !BF_PLATFORM_ANDROID
