using System;
using Sedulous.RHI;

namespace Sedulous.RHI.Null;

/// Records nothing, and implements the mesh shader seam so a caller casting to
/// IMeshShaderPassExt succeeds. That is what lets a mesh shader path be exercised
/// headlessly rather than skipped.
class NullRenderPassEncoder : IRenderPassEncoder, IMeshShaderPassExt
{
	/// The device's counts, BORROWED, set by the command encoder; null counts nothing.
	public DeviceCounterBlock Counters;
	/// The device's pipelines, BORROWED, when a pool of a device made it: a bound pipeline is
	/// looked up as a GPU backend looks it up, so a stale one is reported here too.
	public ResourceTable<RenderPipelineTag, NullRenderPipeline> Pipelines;

	public void SetPipeline(RenderPipelineHandle pipeline)
	{
		Counters?.PipelineBinds();
		if (Pipelines != null)
			Pipelines.Get(pipeline);
	}
	public void SetBindGroup(uint32 index, BindGroupHandle group, Span<uint32> dynamicOffsets) => Counters?.BindGroupBinds();
	public void SetPushConstants(ShaderStage stages, uint32 offset, uint32 size, void* data) {}
	public void SetVertexBuffer(uint32 slot, BufferHandle buffer, uint64 offset) {}
	public void SetIndexBuffer(BufferHandle buffer, IndexFormat format, uint64 offset) {}
	public void Draw(uint32 vertexCount, uint32 instanceCount, uint32 firstVertex,
		uint32 firstInstance) => Counters?.Draws();
	public void DrawIndexed(uint32 indexCount, uint32 instanceCount, uint32 firstIndex,
		int32 baseVertex, uint32 firstInstance) => Counters?.Draws();
	public void DrawIndirect(BufferHandle buffer, uint64 offset, uint32 drawCount, uint32 stride) => Counters?.Draws(drawCount);
	public void DrawIndexedIndirect(BufferHandle buffer, uint64 offset, uint32 drawCount,
		uint32 stride) => Counters?.Draws(drawCount);

	public void SetViewport(float x, float y, float width, float height, float minDepth,
		float maxDepth) {}
	public void SetScissor(int32 x, int32 y, uint32 width, uint32 height) {}
	public void SetBlendConstant(float r, float g, float b, float a) {}
	public void SetStencilReference(uint32 reference) {}
	/// A bundle's recorded work counts each time it runs.
	public void ExecuteBundles(Span<IRenderBundle> bundles)
	{
		if (Counters == null)
			return;
		for (let bundle in bundles)
		{
			if (let recorded = bundle as NullRenderBundle)
				recorded.Counts.AddTo(Counters);
		}
	}
	public void WriteTimestamp(QuerySetHandle querySet, uint32 index) {}
	public void BeginOcclusionQuery(QuerySetHandle querySet, uint32 index) {}
	public void EndOcclusionQuery(QuerySetHandle querySet, uint32 index) {}
	public void End() {}

	// IMeshShaderPassExt
	public void SetMeshPipeline(MeshPipelineHandle pipeline) => Counters?.PipelineBinds();
	public void DrawMeshTasks(uint32 groupCountX, uint32 groupCountY, uint32 groupCountZ) => Counters?.Draws();
	public void DrawMeshTasksIndirect(BufferHandle buffer, uint64 offset, uint32 drawCount,
		uint32 stride) => Counters?.Draws(drawCount);
	public void DrawMeshTasksIndirectCount(BufferHandle buffer, uint64 offset, BufferHandle countBuffer,
		uint64 countOffset, uint32 maxDrawCount, uint32 stride) => Counters?.Draws(maxDrawCount); // the count is on the GPU: at most this many
}
