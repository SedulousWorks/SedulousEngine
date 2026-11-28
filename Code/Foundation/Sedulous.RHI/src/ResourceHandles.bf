using Sedulous.Core;

namespace Sedulous.RHI;

// The handles that name a device's resources: a slot and a generation, stale once the resource is
// destroyed, and failing on another device. The tags make each kind a type of its own.

struct BufferTag
{
}

struct TextureTag
{
}

struct TextureViewTag
{
}

struct SamplerTag
{
}

struct ShaderModuleTag
{
}

struct BindGroupLayoutTag
{
}

struct BindGroupTag
{
}

struct PipelineLayoutTag
{
}

struct PipelineCacheTag
{
}

struct RenderPipelineTag
{
}

struct ComputePipelineTag
{
}

struct MeshPipelineTag
{
}

struct QuerySetTag
{
}

struct AccelStructTag
{
}

struct RayTracingPipelineTag
{
}

/// Names a device's buffer.
typealias BufferHandle = Handle<BufferTag>;
/// Names a device's texture.
typealias TextureHandle = Handle<TextureTag>;
/// Names a device's texture view.
typealias TextureViewHandle = Handle<TextureViewTag>;
/// Names a device's sampler.
typealias SamplerHandle = Handle<SamplerTag>;
/// Names a device's shader module.
typealias ShaderModuleHandle = Handle<ShaderModuleTag>;
/// Names a device's bind group layout.
typealias BindGroupLayoutHandle = Handle<BindGroupLayoutTag>;
/// Names a device's bind group.
typealias BindGroupHandle = Handle<BindGroupTag>;
/// Names a device's pipeline layout.
typealias PipelineLayoutHandle = Handle<PipelineLayoutTag>;
/// Names a device's pipeline cache.
typealias PipelineCacheHandle = Handle<PipelineCacheTag>;
/// Names a device's render pipeline.
typealias RenderPipelineHandle = Handle<RenderPipelineTag>;
/// Names a device's compute pipeline.
typealias ComputePipelineHandle = Handle<ComputePipelineTag>;
/// Names a device's mesh pipeline.
typealias MeshPipelineHandle = Handle<MeshPipelineTag>;
/// Names a device's query set.
typealias QuerySetHandle = Handle<QuerySetTag>;
/// Names a device's accel struct.
typealias AccelStructHandle = Handle<AccelStructTag>;
/// Names a device's ray tracing pipeline.
typealias RayTracingPipelineHandle = Handle<RayTracingPipelineTag>;
