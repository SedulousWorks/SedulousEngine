using System;

namespace Sedulous.RHI;

/// Records GPU work: passes, barriers, copies, queries and debug labels.
///
/// Ray tracing support is asked for by CASTING to IRayTracingEncoderExt, which an encoder
/// implements only if it has it.
interface ICommandEncoder
{
	IRenderPassEncoder BeginRenderPass(RenderPassDesc desc);
	IComputePassEncoder BeginComputePass(StringView label = default);

	/// Begins a bundle on THIS encoder's pool. A convenience for the pool's own call: the
	/// bundle is owned by the pool and lives until its next reset. Null when the backend
	/// has no bundles.
	IRenderBundleEncoder CreateRenderBundleEncoder(RenderBundleDesc desc);

	void Barrier(BarrierGroup group);

	/// One texture between two states. Provided here rather than left to callers because a
	/// single transition is the overwhelmingly common case and building a group by hand for
	/// it is noise.
	void TransitionTexture(TextureHandle texture, ResourceState oldState, ResourceState newState)
	{
		TextureBarrier barrier = .();
		barrier.Texture = texture;
		barrier.OldState = oldState;
		barrier.NewState = newState;

		BarrierGroup group = .();
		group.TextureBarriers = .(&barrier, 1);
		Barrier(group);
	}

	void TransitionBuffer(BufferHandle buffer, ResourceState oldState, ResourceState newState)
	{
		BufferBarrier barrier = .();
		barrier.Buffer = buffer;
		barrier.OldState = oldState;
		barrier.NewState = newState;

		BarrierGroup group = .();
		group.BufferBarriers = .(&barrier, 1);
		Barrier(group);
	}

	void CopyBufferToBuffer(BufferHandle src, uint64 srcOffset, BufferHandle dst, uint64 dstOffset,
		uint64 size);
	void CopyBufferToTexture(BufferHandle src, TextureHandle dst, BufferTextureCopyRegion region);
	void CopyTextureToBuffer(TextureHandle src, BufferHandle dst, BufferTextureCopyRegion region);
	void CopyTextureToTexture(TextureHandle src, TextureHandle dst, TextureCopyRegion region);

	/// A SCALED copy, unlike CopyTextureToTexture, so source and destination need not match
	/// in size.
	void Blit(TextureHandle src, TextureHandle dst);

	void GenerateMipmaps(TextureHandle texture);

	/// Resolves a multisampled texture into a single sampled one.
	void ResolveTexture(TextureHandle src, TextureHandle dst);

	void ResetQuerySet(QuerySetHandle querySet, uint32 first, uint32 count);
	void WriteTimestamp(QuerySetHandle querySet, uint32 index);

	/// Counts pipeline statistics (DeviceFeatures.PipelineStatisticsQueries) into query `index`
	/// of a PipelineStatistics set, from Begin to End, both outside any pass (one may span whole
	/// passes). One statistics query at a time: they do not nest.
	void BeginPipelineStatisticsQuery(QuerySetHandle querySet, uint32 index);
	void EndPipelineStatisticsQuery(QuerySetHandle querySet, uint32 index);

	/// Copies query results into a buffer, which is how they are read back: `count` results
	/// from `dstOffset`, each IDevice.QueryResultSize(type) bytes apart.
	void ResolveQuerySet(QuerySetHandle querySet, uint32 first, uint32 count, BufferHandle dst,
		uint64 dstOffset);

	void BeginDebugLabel(StringView label, float r = 0, float g = 0, float b = 0,
		float a = 1);
	void EndDebugLabel();
	void InsertDebugLabel(StringView label, float r = 0, float g = 0, float b = 0,
		float a = 1);

	/// Ends recording and returns the immutable buffer to submit.
	ICommandBuffer Finish();
}
