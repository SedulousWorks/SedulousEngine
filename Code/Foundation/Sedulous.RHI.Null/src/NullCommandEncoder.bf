using System;
using Sedulous.RHI;

namespace Sedulous.RHI.Null;

/// Records nothing, and implements the ray tracing seam so a caller casting to
/// IRayTracingEncoderExt succeeds.
///
/// It OWNS one of each sub encoder and hands the same one back every time. A stub has no
/// per pass state to keep apart, and reusing them keeps the null backend allocation free
/// once a pool exists, which is what a headless test loop wants.
class NullCommandEncoder : ICommandEncoder, IRayTracingEncoderExt
{
	private NullRenderPassEncoder mRenderPass = new .() ~ delete _;
	private NullComputePassEncoder mComputePass = new .() ~ delete _;
	private NullRenderBundleEncoder mBundleEncoder = new .() ~ delete _;
	/// The device's counts, BORROWED; null counts nothing.
	private DeviceCounterBlock mCounters;

	/// `pipelines` is the device's table, BORROWED, which the render pass looks bound pipelines
	/// up in; null looks nothing up.
	public this(DeviceCounterBlock counters = null,
		ResourceTable<RenderPipelineTag, NullRenderPipeline> pipelines = null)
	{
		mCounters = counters;
		mRenderPass.Counters = counters;
		mRenderPass.Pipelines = pipelines;
		mComputePass.Counters = counters;
	}
	private NullCommandBuffer mCommandBuffer = new .() ~ delete _;
	/// Open from the pool's CreateEncoder to Finish.
	public SubmissionTracker.Recording Recording;

	/// The pool reaches this to end what it recorded when the pool is reset.
	public NullCommandBuffer CommandBuffer => mCommandBuffer;

	/// The pool reaches this to answer its own CreateRenderBundleEncoder.
	public NullRenderBundleEncoder BundleEncoder => mBundleEncoder;

	/// The depth stencil view the last pass begun on it attached (Invalid for none), so a test
	/// can see what a pass was given.
	public TextureViewHandle LastDepthStencilView = .Invalid;

	public IRenderPassEncoder BeginRenderPass(RenderPassDesc desc)
	{
		mCounters?.RenderPass();
		LastDepthStencilView = desc.DepthStencilAttachment.HasValue ? desc.DepthStencilAttachment.Value.View : .Invalid;
		return mRenderPass;
	}
	public IComputePassEncoder BeginComputePass(StringView label)
	{
		mCounters?.ComputePass();
		return mComputePass;
	}
	public IRenderBundleEncoder CreateRenderBundleEncoder(RenderBundleDesc desc)
		=> mBundleEncoder;

	public void Barrier(BarrierGroup group) {}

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

	public ICommandBuffer Finish()
	{
		mCommandBuffer.Recording = Recording;
		Recording = 0;
		return mCommandBuffer;
	}

	// IRayTracingEncoderExt
	public void BuildBottomLevelAccelStruct(AccelStructHandle dst, BufferHandle scratchBuffer,
		uint64 scratchOffset, Span<AccelStructGeometryTriangles> triangles,
		Span<AccelStructGeometryAABBs> aabbs) {}
	public void BuildTopLevelAccelStruct(AccelStructHandle dst, BufferHandle scratchBuffer,
		uint64 scratchOffset, BufferHandle instanceBuffer, uint64 instanceOffset,
		uint32 instanceCount) {}
	public void SetRayTracingPipeline(RayTracingPipelineHandle pipeline) => mCounters?.PipelineBinds();
	public void SetBindGroup(uint32 index, BindGroupHandle group, Span<uint32> dynamicOffsets) => mCounters?.BindGroupBinds();
	public void SetPushConstants(ShaderStage stages, uint32 offset, uint32 size, void* data) {}
	public void TraceRays(BufferHandle raygenSBT, uint64 raygenOffset, uint64 raygenStride,
		BufferHandle missSBT, uint64 missOffset, uint64 missStride,
		BufferHandle hitSBT, uint64 hitOffset, uint64 hitStride,
		uint32 width, uint32 height, uint32 depth) => mCounters?.Dispatches(); // a trace counts as a dispatch
}
