#if BF_PLATFORM_WINDOWS
using Sedulous.RHI;

namespace Sedulous.RHI.DX12;

/// A device's buffers, textures, views and samplers by handle, each table freeing its objects
/// through the device. Encoders, bind groups and transfer batches look a handle up here as they
/// record; a stale handle answers null.
class DxTables
{
	public ResourceTable<BufferTag, DxBuffer> Buffers ~ delete _;
	public ResourceTable<TextureTag, DxTexture> Textures ~ delete _;
	public ResourceTable<TextureViewTag, DxTextureView> Views ~ delete _;
	public ResourceTable<SamplerTag, DxSampler> Samplers ~ delete _;
	public ResourceTable<ShaderModuleTag, DxShaderModule> ShaderModules ~ delete _;
	public ResourceTable<BindGroupLayoutTag, DxBindGroupLayout> BindGroupLayouts ~ delete _;
	public ResourceTable<BindGroupTag, DxBindGroup> BindGroups ~ delete _;
	public ResourceTable<PipelineLayoutTag, DxPipelineLayout> PipelineLayouts ~ delete _;
	public ResourceTable<PipelineCacheTag, DxPipelineCache> PipelineCaches ~ delete _;
	public ResourceTable<RenderPipelineTag, DxRenderPipeline> RenderPipelines ~ delete _;
	public ResourceTable<ComputePipelineTag, DxComputePipeline> ComputePipelines ~ delete _;
	public ResourceTable<MeshPipelineTag, DxMeshPipeline> MeshPipelines ~ delete _;
	public ResourceTable<QuerySetTag, DxQuerySet> QuerySets ~ delete _;
	public ResourceTable<AccelStructTag, DxAccelStruct> AccelStructs ~ delete _;
	public ResourceTable<RayTracingPipelineTag, DxRayTracingPipeline> RayTracingPipelines ~ delete _;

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

	/// Frees what is still in them; views before the textures they are of.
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
	public static DxBuffer LookUp(DxTables tables, BufferHandle handle) => (tables != null) ? tables.Buffers.Get(handle) : null;
	public static DxTexture LookUp(DxTables tables, TextureHandle handle) => (tables != null) ? tables.Textures.Get(handle) : null;
	public static DxTextureView LookUp(DxTables tables, TextureViewHandle handle) => (tables != null) ? tables.Views.Get(handle) : null;
	public static DxSampler LookUp(DxTables tables, SamplerHandle handle) => (tables != null) ? tables.Samplers.Get(handle) : null;
	public static DxShaderModule LookUp(DxTables tables, ShaderModuleHandle handle) => (tables != null) ? tables.ShaderModules.Get(handle) : null;
	public static DxBindGroupLayout LookUp(DxTables tables, BindGroupLayoutHandle handle) => (tables != null) ? tables.BindGroupLayouts.Get(handle) : null;
	public static DxBindGroup LookUp(DxTables tables, BindGroupHandle handle) => (tables != null) ? tables.BindGroups.Get(handle) : null;
	public static DxPipelineLayout LookUp(DxTables tables, PipelineLayoutHandle handle) => (tables != null) ? tables.PipelineLayouts.Get(handle) : null;
	public static DxPipelineCache LookUp(DxTables tables, PipelineCacheHandle handle) => (tables != null) ? tables.PipelineCaches.Get(handle) : null;
	public static DxRenderPipeline LookUp(DxTables tables, RenderPipelineHandle handle) => (tables != null) ? tables.RenderPipelines.Get(handle) : null;
	public static DxComputePipeline LookUp(DxTables tables, ComputePipelineHandle handle) => (tables != null) ? tables.ComputePipelines.Get(handle) : null;
	public static DxMeshPipeline LookUp(DxTables tables, MeshPipelineHandle handle) => (tables != null) ? tables.MeshPipelines.Get(handle) : null;
	public static DxQuerySet LookUp(DxTables tables, QuerySetHandle handle) => (tables != null) ? tables.QuerySets.Get(handle) : null;
	public static DxAccelStruct LookUp(DxTables tables, AccelStructHandle handle) => (tables != null) ? tables.AccelStructs.Get(handle) : null;
	public static DxRayTracingPipeline LookUp(DxTables tables, RayTracingPipelineHandle handle) => (tables != null) ? tables.RayTracingPipelines.Get(handle) : null;
}

#endif // BF_PLATFORM_WINDOWS
