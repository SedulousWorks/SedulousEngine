using System;
using System.Collections;
using Sedulous.RHI;

namespace Sedulous.RenderGraph.Tests;

/// A command encoder that RECORDS the barriers and stubs the rest.
///
/// The barrier solver's whole job is deciding what to emit, so what it emitted is the thing
/// to assert on. A real backend would swallow that decision into a command buffer.
class RecordingEncoder : ICommandEncoder
{
	public List<TextureBarrier> TextureBarriers = new .() ~ delete _;
	public List<BufferBarrier> BufferBarriers = new .() ~ delete _;
	/// How many separate groups were flushed, which is how many pipeline stalls there are.
	public int GroupCount = 0;
	/// When set, render passes begin on this encoder, so a whole graph can execute through.
	/// BORROWED.
	public ICommandEncoder Inner = null;
	/// When set, a render target moved to shader read is logged here as
	/// "target->shader-read", beside whatever the passes log. BORROWED.
	public List<String> Log = null;
	/// When set, the first colour attachment's view of each render pass begun is noted here
	/// (Invalid for a pass with none). BORROWED.
	public List<TextureViewHandle> PassViews = null;

	public void Clear()
	{
		TextureBarriers.Clear();
		BufferBarriers.Clear();
		GroupCount = 0;
	}

	public void Barrier(BarrierGroup group)
	{
		GroupCount++;
		for (let barrier in group.TextureBarriers)
		{
			TextureBarriers.Add(barrier);
			if ((Log != null) && (barrier.OldState == .RenderTarget) && (barrier.NewState == .ShaderRead))
				Log.Add(new .("target->shader-read"));
		}
		for (let barrier in group.BufferBarriers)
			BufferBarriers.Add(barrier);
	}

	// ---- everything else is a stub: none of it is what these tests are about ----

	public IRenderPassEncoder BeginRenderPass(RenderPassDesc desc)
	{
		if (PassViews != null)
			PassViews.Add((desc.ColorAttachments.Count > 0) ? desc.ColorAttachments[0].View : .Invalid);
		return (Inner != null) ? Inner.BeginRenderPass(desc) : null;
	}
	public IComputePassEncoder BeginComputePass(StringView label) => null;
	public IRenderBundleEncoder CreateRenderBundleEncoder(RenderBundleDesc desc) => null;

	public void CopyBufferToBuffer(BufferHandle src, uint64 srcOffset, BufferHandle dst, uint64 dstOffset,
		uint64 size) {}
	public void CopyBufferToTexture(BufferHandle src, TextureHandle dst, BufferTextureCopyRegion region) {}
	public void CopyTextureToBuffer(TextureHandle src, BufferHandle dst, BufferTextureCopyRegion region) {}
	public void CopyTextureToTexture(TextureHandle src, TextureHandle dst, TextureCopyRegion region) {}
	public void Blit(TextureHandle src, TextureHandle dst) {}
	public void GenerateMipmaps(TextureHandle texture) {}
	public void ResolveTexture(TextureHandle src, TextureHandle dst) {}

	public void ResetQuerySet(QuerySetHandle querySet, uint32 first, uint32 count) {}
	public void WriteTimestamp(QuerySetHandle querySet, uint32 index) {}
	public void BeginPipelineStatisticsQuery(QuerySetHandle querySet, uint32 index) {}
	public void EndPipelineStatisticsQuery(QuerySetHandle querySet, uint32 index) {}
	public void ResolveQuerySet(QuerySetHandle querySet, uint32 first, uint32 count, BufferHandle dst,
		uint64 dstOffset) {}

	public void BeginDebugLabel(StringView label, float r, float g, float b, float a) {}
	public void EndDebugLabel() {}
	public void InsertDebugLabel(StringView label, float r, float g, float b, float a) {}

	public ICommandBuffer Finish() => null;
}
