using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// A device's buffers, textures, views and samplers by handle, each table freeing its objects
/// through the device. Encoders, bind groups and transfer batches look a handle up here as they
/// record; a stale handle answers null.
class VulkanTables
{
	public ResourceTable<BufferTag, VulkanBuffer> Buffers ~ delete _;
	public ResourceTable<TextureTag, VulkanTexture> Textures ~ delete _;
	public ResourceTable<TextureViewTag, VulkanTextureView> Views ~ delete _;
	public ResourceTable<SamplerTag, VulkanSampler> Samplers ~ delete _;
	public ResourceTable<ShaderModuleTag, VulkanShaderModule> ShaderModules ~ delete _;
	public ResourceTable<BindGroupLayoutTag, VulkanBindGroupLayout> BindGroupLayouts ~ delete _;
	public ResourceTable<BindGroupTag, VulkanBindGroup> BindGroups ~ delete _;
	public ResourceTable<PipelineLayoutTag, VulkanPipelineLayout> PipelineLayouts ~ delete _;
	public ResourceTable<PipelineCacheTag, VulkanPipelineCache> PipelineCaches ~ delete _;
	public ResourceTable<RenderPipelineTag, VulkanRenderPipeline> RenderPipelines ~ delete _;
	public ResourceTable<ComputePipelineTag, VulkanComputePipeline> ComputePipelines ~ delete _;
	public ResourceTable<MeshPipelineTag, VulkanMeshPipeline> MeshPipelines ~ delete _;
	public ResourceTable<QuerySetTag, VulkanQuerySet> QuerySets ~ delete _;
	public ResourceTable<AccelStructTag, VulkanAccelStruct> AccelStructs ~ delete _;
	public ResourceTable<RayTracingPipelineTag, VulkanRayTracingPipeline> RayTracingPipelines ~ delete _;

	/// `other` frees every kind past the first four (it knows each by its type).
	public this(SubmissionTracker tracker, void* context, SubmissionTracker.FreeFn buffer, SubmissionTracker.FreeFn texture,
		SubmissionTracker.FreeFn view, SubmissionTracker.FreeFn sampler, SubmissionTracker.FreeFn other)
	{
		Buffers = new .(tracker, buffer, context, "Buffer");
		Textures = new .(tracker, texture, context, "Texture");
		Views = new .(tracker, view, context, "TextureView");
		Samplers = new .(tracker, sampler, context, "Sampler");
		ShaderModules = new .(tracker, other, context, "ShaderModule");
		BindGroupLayouts = new .(tracker, other, context, "BindGroupLayout");
		BindGroups = new .(tracker, other, context, "BindGroup");
		PipelineLayouts = new .(tracker, other, context, "PipelineLayout");
		PipelineCaches = new .(tracker, other, context, "PipelineCache");
		RenderPipelines = new .(tracker, other, context, "RenderPipeline");
		ComputePipelines = new .(tracker, other, context, "ComputePipeline");
		MeshPipelines = new .(tracker, other, context, "MeshPipeline");
		QuerySets = new .(tracker, other, context, "QuerySet");
		AccelStructs = new .(tracker, other, context, "AccelStruct");
		RayTracingPipelines = new .(tracker, other, context, "RayTracingPipeline");
	}

	/// Frees what is still in them: pipelines and groups before the layouts and modules they
	/// were made from, views before the textures they are of.
	public void FreeAll()
	{
		RayTracingPipelines.FreeAll();
		AccelStructs.FreeAll();
		QuerySets.FreeAll();
		MeshPipelines.FreeAll();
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
	public static VulkanBuffer LookUp(VulkanTables tables, BufferHandle handle) => (tables != null) ? tables.Buffers.Get(handle) : null;
	public static VulkanTexture LookUp(VulkanTables tables, TextureHandle handle) => (tables != null) ? tables.Textures.Get(handle) : null;
	public static VulkanTextureView LookUp(VulkanTables tables, TextureViewHandle handle) => (tables != null) ? tables.Views.Get(handle) : null;
	public static VulkanSampler LookUp(VulkanTables tables, SamplerHandle handle) => (tables != null) ? tables.Samplers.Get(handle) : null;
	public static VulkanShaderModule LookUp(VulkanTables tables, ShaderModuleHandle handle) => (tables != null) ? tables.ShaderModules.Get(handle) : null;
	public static VulkanBindGroupLayout LookUp(VulkanTables tables, BindGroupLayoutHandle handle) => (tables != null) ? tables.BindGroupLayouts.Get(handle) : null;
	public static VulkanBindGroup LookUp(VulkanTables tables, BindGroupHandle handle) => (tables != null) ? tables.BindGroups.Get(handle) : null;
	public static VulkanPipelineLayout LookUp(VulkanTables tables, PipelineLayoutHandle handle) => (tables != null) ? tables.PipelineLayouts.Get(handle) : null;
	public static VulkanPipelineCache LookUp(VulkanTables tables, PipelineCacheHandle handle) => (tables != null) ? tables.PipelineCaches.Get(handle) : null;
	public static VulkanRenderPipeline LookUp(VulkanTables tables, RenderPipelineHandle handle) => (tables != null) ? tables.RenderPipelines.Get(handle) : null;
	public static VulkanComputePipeline LookUp(VulkanTables tables, ComputePipelineHandle handle) => (tables != null) ? tables.ComputePipelines.Get(handle) : null;
	public static VulkanMeshPipeline LookUp(VulkanTables tables, MeshPipelineHandle handle) => (tables != null) ? tables.MeshPipelines.Get(handle) : null;
	public static VulkanQuerySet LookUp(VulkanTables tables, QuerySetHandle handle) => (tables != null) ? tables.QuerySets.Get(handle) : null;
	public static VulkanAccelStruct LookUp(VulkanTables tables, AccelStructHandle handle) => (tables != null) ? tables.AccelStructs.Get(handle) : null;
	public static VulkanRayTracingPipeline LookUp(VulkanTables tables, RayTracingPipelineHandle handle) => (tables != null) ? tables.RayTracingPipelines.Get(handle) : null;
}
