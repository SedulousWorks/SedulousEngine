using System;
using Sedulous.RHI;

namespace Sedulous.RHI.Validation;

/// Watches a command encoder: its recording state, that passes are closed before it
/// finishes, that debug labels balance, and what the copy and query calls are handed.
class ValidatedCommandEncoder : ICommandEncoder, IRayTracingEncoderExt
{
	private ICommandEncoder mInner;
	private IRayTracingEncoderExt mInnerRayTracing;

	private EncoderState mState = .Recording;
	private ValidatedRenderPassEncoder mRenderPass ~ delete _;
	private ValidatedComputePassEncoder mComputePass ~ delete _;
	private ValidatedRenderBundleEncoder mBundleEncoder ~ delete _;

	private int mOpenDebugLabels = 0;
	private bool mRayTracingPipelineBound = false;
	/// The open pipeline statistics query, if any.
	private QuerySetHandle mStatisticsQuery = .Invalid;
	private uint32 mStatisticsIndex = 0;

	/// The device under the layer, BORROWED: what a handle names is asked of it.
	private IDevice mDevice;

	public this(ICommandEncoder inner, IDevice device)
	{
		mInner = inner;
		mDevice = device;
		mInnerRayTracing = inner as IRayTracingEncoderExt;
	}

	public ICommandEncoder Inner => mInner;

	public IRenderPassEncoder BeginRenderPass(RenderPassDesc desc)
	{
		if (NotRecording("BeginRenderPass"))
			return null;

		// A pass with nothing attached renders nowhere, which is almost always a descriptor
		// that was built but never filled in.
		if (desc.ColorAttachments.IsEmpty && (desc.DepthStencilAttachment == null))
			ValidationLog.Warn("CommandEncoder.BeginRenderPass: no colour or depth attachment");

		var attachments = desc.ColorAttachments;
		for (int i < attachments.Count)
		{
			if (!attachments[i].View.IsValid)
			{
				ValidationLog.Error(scope $"CommandEncoder.BeginRenderPass: colour attachment {i} view is null");
				return null;
			}
		}

		let inner = mInner.BeginRenderPass(desc);
		if (inner == null)
			return null;

		mState = .InRenderPass;
		delete mRenderPass;
		mRenderPass = new ValidatedRenderPassEncoder(inner, this);
		return mRenderPass;
	}

	public IComputePassEncoder BeginComputePass(StringView label)
	{
		if (NotRecording("BeginComputePass"))
			return null;

		let inner = mInner.BeginComputePass(label);
		if (inner == null)
			return null;

		mState = .InComputePass;
		delete mComputePass;
		mComputePass = new ValidatedComputePassEncoder(inner, this);
		return mComputePass;
	}

	public IRenderBundleEncoder CreateRenderBundleEncoder(RenderBundleDesc desc)
	{
		if (NotRecording("CreateRenderBundleEncoder"))
			return null;

		let inner = mInner.CreateRenderBundleEncoder(desc);
		if (inner == null)
			return null;

		delete mBundleEncoder;
		mBundleEncoder = new ValidatedRenderBundleEncoder(inner);
		return mBundleEncoder;
	}

	public void Barrier(BarrierGroup group)
	{
		if (NotRecording("Barrier"))
			return;
		mInner.Barrier(group);
	}

	public void CopyBufferToBuffer(BufferHandle src, uint64 srcOffset, BufferHandle dst, uint64 dstOffset,
		uint64 size)
	{
		if (NotRecording("CopyBufferToBuffer"))
			return;
		if (!src.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyBufferToBuffer: src is null");
			return;
		}
		if (!dst.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyBufferToBuffer: dst is null");
			return;
		}
		if (size == 0)
			ValidationLog.Warn("CommandEncoder.CopyBufferToBuffer: size is zero");
		mInner.CopyBufferToBuffer(src, srcOffset, dst, dstOffset, size);
	}

	public void CopyBufferToTexture(BufferHandle src, TextureHandle dst, BufferTextureCopyRegion region)
	{
		if (NotRecording("CopyBufferToTexture"))
			return;
		if (!src.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyBufferToTexture: src is null");
			return;
		}
		if (!dst.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyBufferToTexture: dst is null");
			return;
		}
		mInner.CopyBufferToTexture(src, dst, region);
	}

	public void CopyTextureToBuffer(TextureHandle src, BufferHandle dst, BufferTextureCopyRegion region)
	{
		if (NotRecording("CopyTextureToBuffer"))
			return;
		if (!src.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyTextureToBuffer: src is null");
			return;
		}
		if (!dst.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyTextureToBuffer: dst is null");
			return;
		}
		mInner.CopyTextureToBuffer(src, dst, region);
	}

	public void CopyTextureToTexture(TextureHandle src, TextureHandle dst, TextureCopyRegion region)
	{
		if (NotRecording("CopyTextureToTexture"))
			return;
		if (!src.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyTextureToTexture: src is null");
			return;
		}
		if (!dst.IsValid)
		{
			ValidationLog.Error("CommandEncoder.CopyTextureToTexture: dst is null");
			return;
		}
		mInner.CopyTextureToTexture(src, dst, region);
	}

	public void Blit(TextureHandle src, TextureHandle dst)
	{
		if (NotRecording("Blit"))
			return;
		if ((!src.IsValid) || (!dst.IsValid))
		{
			ValidationLog.Error("CommandEncoder.Blit: src or dst is null");
			return;
		}
		mInner.Blit(src, dst);
	}

	public void GenerateMipmaps(TextureHandle texture)
	{
		if (NotRecording("GenerateMipmaps"))
			return;
		if (!texture.IsValid)
		{
			ValidationLog.Error("CommandEncoder.GenerateMipmaps: texture is null");
			return;
		}
		mInner.GenerateMipmaps(texture);
	}

	public void ResolveTexture(TextureHandle src, TextureHandle dst)
	{
		if (NotRecording("ResolveTexture"))
			return;
		if ((!src.IsValid) || (!dst.IsValid))
		{
			ValidationLog.Error("CommandEncoder.ResolveTexture: src or dst is null");
			return;
		}
		mInner.ResolveTexture(src, dst);
	}

	public void ResetQuerySet(QuerySetHandle querySet, uint32 first, uint32 count)
	{
		if (NotRecording("ResetQuerySet"))
			return;
		if (!querySet.IsValid)
		{
			ValidationLog.Error("CommandEncoder.ResetQuerySet: querySet is null");
			return;
		}
		mInner.ResetQuerySet(querySet, first, count);
	}

	public void WriteTimestamp(QuerySetHandle querySet, uint32 index)
	{
		if (NotRecording("WriteTimestamp"))
			return;
		if (!querySet.IsValid)
		{
			ValidationLog.Error("CommandEncoder.WriteTimestamp: querySet is null");
			return;
		}
		mInner.WriteTimestamp(querySet, index);
	}

	/// Statistics queries do not nest, and are counted outside any pass.
	public void BeginPipelineStatisticsQuery(QuerySetHandle querySet, uint32 index)
	{
		if (NotRecording("BeginPipelineStatisticsQuery"))
			return;
		if ((!querySet.IsValid) || (mDevice.Describe(querySet) == null) || (mDevice.Describe(querySet).Type != .PipelineStatistics))
		{
			ValidationLog.Error("CommandEncoder.BeginPipelineStatisticsQuery: needs a PipelineStatistics query set");
			return;
		}
		if (mStatisticsQuery.IsValid)
		{
			ValidationLog.Error("CommandEncoder.BeginPipelineStatisticsQuery: one is already open (they do not nest)");
			return;
		}
		mStatisticsQuery = querySet;
		mStatisticsIndex = index;
		mInner.BeginPipelineStatisticsQuery(querySet, index);
	}

	public void EndPipelineStatisticsQuery(QuerySetHandle querySet, uint32 index)
	{
		if (NotRecording("EndPipelineStatisticsQuery"))
			return;
		if ((!querySet.IsValid) || (querySet != mStatisticsQuery) || (index != mStatisticsIndex))
		{
			ValidationLog.Error("CommandEncoder.EndPipelineStatisticsQuery: does not match the open query");
			return;
		}
		mStatisticsQuery = .Invalid;
		mInner.EndPipelineStatisticsQuery(querySet, index);
	}

	public void ResolveQuerySet(QuerySetHandle querySet, uint32 first, uint32 count, BufferHandle dst,
		uint64 dstOffset)
	{
		if (NotRecording("ResolveQuerySet"))
			return;
		if (!querySet.IsValid)
		{
			ValidationLog.Error("CommandEncoder.ResolveQuerySet: querySet is null");
			return;
		}
		if (!dst.IsValid)
		{
			ValidationLog.Error("CommandEncoder.ResolveQuerySet: dst is null");
			return;
		}
		mInner.ResolveQuerySet(querySet, first, count, dst, dstOffset);
	}

	public void BeginDebugLabel(StringView label, float r, float g, float b, float a)
	{
		if (Finished("BeginDebugLabel"))
			return;
		mOpenDebugLabels++;
		mInner.BeginDebugLabel(label, r, g, b, a);
	}

	/// Labels NEST, so an unmatched end pops something the caller did not open, and every
	/// label after it is attributed to the wrong scope in a capture.
	public void EndDebugLabel()
	{
		if (Finished("EndDebugLabel"))
			return;
		if (mOpenDebugLabels == 0)
		{
			ValidationLog.Error("CommandEncoder.EndDebugLabel: no matching begin");
			return;
		}
		mOpenDebugLabels--;
		mInner.EndDebugLabel();
	}

	public void InsertDebugLabel(StringView label, float r, float g, float b, float a)
	{
		if (Finished("InsertDebugLabel"))
			return;
		mInner.InsertDebugLabel(label, r, g, b, a);
	}

	/// Finishing with a pass still open produces a command buffer a backend will reject, or
	/// worse accept: the checks here name which pass rather than leaving a driver error.
	public ICommandBuffer Finish()
	{
		if (mState == .Finished)
		{
			ValidationLog.Error("CommandEncoder.Finish: already finished");
			return null;
		}
		if (mState == .InRenderPass)
		{
			ValidationLog.Error("CommandEncoder.Finish: a render pass is still open");
			return null;
		}
		if (mState == .InComputePass)
		{
			ValidationLog.Error("CommandEncoder.Finish: a compute pass is still open");
			return null;
		}
		if (mOpenDebugLabels > 0)
			ValidationLog.Warn(scope $"CommandEncoder.Finish: {mOpenDebugLabels} debug label(s) were not closed");
		if (mStatisticsQuery.IsValid)
			ValidationLog.Error("CommandEncoder.Finish: a pipeline statistics query is still open");

		mState = .Finished;
		return mInner.Finish();
	}

	// ---- IRayTracingEncoderExt ----

	public void BuildBottomLevelAccelStruct(AccelStructHandle dst, BufferHandle scratchBuffer,
		uint64 scratchOffset, Span<AccelStructGeometryTriangles> triangles,
		Span<AccelStructGeometryAABBs> aabbs)
	{
		if (NotRecording("BuildBottomLevelAccelStruct"))
			return;
		if (!dst.IsValid)
		{
			ValidationLog.Error("CommandEncoder.BuildBottomLevelAccelStruct: dst is null");
			return;
		}
		if (!scratchBuffer.IsValid)
		{
			ValidationLog.Error("CommandEncoder.BuildBottomLevelAccelStruct: scratch buffer is null");
			return;
		}
		if (!RayTracingAvailable("BuildBottomLevelAccelStruct"))
			return;
		mInnerRayTracing.BuildBottomLevelAccelStruct(dst, scratchBuffer, scratchOffset,
			triangles, aabbs);
	}

	public void BuildTopLevelAccelStruct(AccelStructHandle dst, BufferHandle scratchBuffer,
		uint64 scratchOffset, BufferHandle instanceBuffer, uint64 instanceOffset,
		uint32 instanceCount)
	{
		if (NotRecording("BuildTopLevelAccelStruct"))
			return;
		if ((!dst.IsValid) || (!scratchBuffer.IsValid) || (!instanceBuffer.IsValid))
		{
			ValidationLog.Error("CommandEncoder.BuildTopLevelAccelStruct: a required argument is null");
			return;
		}
		if (!RayTracingAvailable("BuildTopLevelAccelStruct"))
			return;
		mInnerRayTracing.BuildTopLevelAccelStruct(dst, scratchBuffer, scratchOffset,
			instanceBuffer, instanceOffset, instanceCount);
	}

	public void SetRayTracingPipeline(RayTracingPipelineHandle pipeline)
	{
		if (NotRecording("SetRayTracingPipeline"))
			return;
		if (!pipeline.IsValid)
		{
			ValidationLog.Error("CommandEncoder.SetRayTracingPipeline: pipeline is null");
			return;
		}
		if (!RayTracingAvailable("SetRayTracingPipeline"))
			return;
		mRayTracingPipelineBound = true;
		mInnerRayTracing.SetRayTracingPipeline(pipeline);
	}

	public void SetBindGroup(uint32 index, BindGroupHandle group, Span<uint32> dynamicOffsets)
	{
		if (Finished("SetBindGroup"))
			return;
		if (!group.IsValid)
		{
			ValidationLog.Error("CommandEncoder.SetBindGroup: group is null");
			return;
		}
		if (!mRayTracingPipelineBound)
			ValidationLog.Warn("CommandEncoder.SetBindGroup: no ray tracing pipeline is bound");
		if (!RayTracingAvailable("SetBindGroup"))
			return;
		mInnerRayTracing.SetBindGroup(index, group, dynamicOffsets);
	}

	public void SetPushConstants(ShaderStage stages, uint32 offset, uint32 size, void* data)
	{
		if (Finished("SetPushConstants"))
			return;
		if (!mRayTracingPipelineBound)
			ValidationLog.Warn("CommandEncoder.SetPushConstants: no ray tracing pipeline is bound");
		if (data == null)
		{
			ValidationLog.Error("CommandEncoder.SetPushConstants: data is null");
			return;
		}
		if (!RayTracingAvailable("SetPushConstants"))
			return;
		mInnerRayTracing.SetPushConstants(stages, offset, size, data);
	}

	public void TraceRays(BufferHandle raygenSBT, uint64 raygenOffset, uint64 raygenStride,
		BufferHandle missSBT, uint64 missOffset, uint64 missStride,
		BufferHandle hitSBT, uint64 hitOffset, uint64 hitStride,
		uint32 width, uint32 height, uint32 depth)
	{
		if (NotRecording("TraceRays"))
			return;
		if (!mRayTracingPipelineBound)
		{
			ValidationLog.Error("CommandEncoder.TraceRays: no ray tracing pipeline is bound");
			return;
		}
		if (!raygenSBT.IsValid)
		{
			ValidationLog.Error("CommandEncoder.TraceRays: the ray generation table is null");
			return;
		}
		if (!RayTracingAvailable("TraceRays"))
			return;
		mInnerRayTracing.TraceRays(raygenSBT, raygenOffset, raygenStride, missSBT, missOffset,
			missStride, hitSBT, hitOffset, hitStride, width, height, depth);
	}

	// ---- guards ----

	private bool Finished(StringView operation)
	{
		if (mState != .Finished)
			return false;
		ValidationLog.Error(scope $"CommandEncoder.{operation}: the encoder is already finished");
		return true;
	}

	/// True when the operation must NOT go ahead.
	///
	/// Most of the encoder's surface is legal only while plainly recording: a copy, a
	/// barrier or a second pass begun while a pass is open is invalid, and naming which
	/// state it is actually in is what makes the mistake findable.
	private bool NotRecording(StringView operation)
	{
		if (mState == .Finished)
		{
			ValidationLog.Error(scope $"CommandEncoder.{operation}: the encoder is already finished");
			return true;
		}
		if (mState != .Recording)
		{
			let openPass = (mState == .InRenderPass) ? "a render pass is open"
				: "a compute pass is open";
			ValidationLog.Error(scope $"CommandEncoder.{operation}: expected to be recording, but {openPass}");
			return true;
		}
		return false;
	}

	/// Called by a pass encoder when it ends, which returns the encoder to recording.
	public void OnPassEnded()
	{
		if (mState != .Finished)
			mState = .Recording;
	}

	private bool RayTracingAvailable(StringView operation)
	{
		if (mInnerRayTracing != null)
			return true;
		ValidationLog.Error(scope $"CommandEncoder.{operation}: the inner encoder does not support ray tracing");
		return false;
	}
}
