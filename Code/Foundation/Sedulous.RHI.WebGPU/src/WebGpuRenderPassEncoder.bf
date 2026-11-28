#if !BF_PLATFORM_ANDROID
using System;
using System.Collections;
using wgpu_Beef;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// A render pass.
sealed class WebGpuRenderPassEncoder : IRenderPassEncoder
{
	/// The device's tables, BORROWED: a handle is looked up as it is recorded.
	public WebGpuTables Tables;
	/// How many bundles go per execute call. Batched rather than one at a time, and
	/// flushed when full, so a long list costs a bounded number of calls.
	private const int cBundleBatch = 16;

	private WGPURenderPassEncoder mEncoder;
	/// The render area, which scissors are clipped to; zero when not known.
	private uint32 mWidth = 0;
	private uint32 mHeight = 0;
	private PushConstantEmulator mPushConstants = new .() ~ delete _;
	/// The aspects the pass's depth-stencil attachment holds read-only (false for one it has
	/// not), which a bundle it executes must leave unwritten too, and the pass's label.
	private bool mDepthReadOnly = false;
	private bool mStencilReadOnly = false;
	private String mLabel = new .() ~ delete _;
	/// A bundle that does not fit its pass is said once per command encoder.
	private bool mMismatchLogged = false;
	/// The device's counts, BORROWED, set by the command encoder; null counts nothing.
	public DeviceCounterBlock Counters;

	/// `width` by `height`: the pass's render area (its attachments' size), which scissors are
	/// clipped to. `depthReadOnly` and `stencilReadOnly`: the aspects its depth-stencil
	/// attachment holds read-only; `label` names the pass when a bundle does not fit it.
	public void Begin(WGPUDevice device, WGPURenderPassEncoder encoder, uint32 width, uint32 height,
		bool depthReadOnly = false, bool stencilReadOnly = false, StringView label = default)
	{
		mEncoder = encoder;
		mWidth = width;
		mHeight = height;
		mDepthReadOnly = depthReadOnly;
		mStencilReadOnly = stencilReadOnly;
		mLabel.Set(label);
		mPushConstants.Begin(device);
	}

	public void SetPipeline(RenderPipelineHandle pipeline)
	{
		let wgpuPipeline = WebGpuTables.LookUp(Tables, pipeline);
		if (wgpuPipeline == null)
			return;

		wgpuRenderPassEncoderSetPipeline(mEncoder, wgpuPipeline.Handle);
		mPushConstants.SetPipeline(wgpuPipeline.PushConstants);
		Counters?.PipelineBinds();
	}

	public void SetBindGroup(uint32 index, BindGroupHandle group, Span<uint32> dynamicOffsets = default)
	{
		let wgpuGroup = WebGpuTables.LookUp(Tables, group);
		if (wgpuGroup == null)
			return;

		wgpuRenderPassEncoderSetBindGroup(mEncoder, index, wgpuGroup.Handle,
			(uint)dynamicOffsets.Length, dynamicOffsets.Ptr);
		Counters?.BindGroupBinds();
	}

	public void SetPushConstants(ShaderStage stages, uint32 offset, uint32 size, void* data)
	{
		// An emulating pipeline folds this into the shadow, to be bound before the next
		// draw. Otherwise the pipeline declared native immediates, so issue them.
		if (!mPushConstants.Write(offset, size, data))
			WebGpuApi.NativeOnly.RenderSetImmediates(mEncoder, offset, data, size);
	}

	public void SetVertexBuffer(uint32 slot, BufferHandle buffer, uint64 offset = 0)
	{
		let wgpuBuffer = WebGpuTables.LookUp(Tables, buffer);
		if (wgpuBuffer == null)
			return;

		wgpuRenderPassEncoderSetVertexBuffer(mEncoder, slot, wgpuBuffer.Handle, offset,
			WGPU_WHOLE_SIZE);
	}

	public void SetIndexBuffer(BufferHandle buffer, IndexFormat format, uint64 offset = 0)
	{
		let wgpuBuffer = WebGpuTables.LookUp(Tables, buffer);
		if (wgpuBuffer == null)
			return;

		wgpuRenderPassEncoderSetIndexBuffer(mEncoder, wgpuBuffer.Handle,
			(format == .UInt16) ? .WGPUIndexFormat_Uint16 : .WGPUIndexFormat_Uint32,
			offset, WGPU_WHOLE_SIZE);
	}

	public void SetViewport(float x, float y, float width, float height,
		float minDepth = 0.0f, float maxDepth = 1.0f)
	{
		wgpuRenderPassEncoderSetViewport(mEncoder, x, y, width, height, minDepth, maxDepth);
	}

	/// Clipped to the render area: WebGPU refuses a rect reaching outside it, and the whole
	/// command encoder with it, so the frame goes black, where Vulkan and D3D12 clip. A rect
	/// wholly outside becomes an empty one, which draws nothing.
	public void SetScissor(int32 x, int32 y, uint32 width, uint32 height)
	{
		// The render area not known: as asked.
		if ((mWidth == 0) || (mHeight == 0))
		{
			wgpuRenderPassEncoderSetScissorRect(mEncoder, (uint32)x, (uint32)y, width, height);
			return;
		}

		let x0 = Math.Max((int64)x, 0);
		let y0 = Math.Max((int64)y, 0);
		let x1 = Math.Min((int64)x + width, (int64)mWidth);
		let y1 = Math.Min((int64)y + height, (int64)mHeight);
		if ((x1 <= x0) || (y1 <= y0))
		{
			wgpuRenderPassEncoderSetScissorRect(mEncoder, 0, 0, 0, 0);
			return;
		}
		wgpuRenderPassEncoderSetScissorRect(mEncoder, (uint32)x0, (uint32)y0, (uint32)(x1 - x0),
			(uint32)(y1 - y0));
	}

	public void SetBlendConstant(float r, float g, float b, float a)
	{
		WGPUColor color = .() { r = r, g = g, b = b, a = a };
		wgpuRenderPassEncoderSetBlendConstant(mEncoder, &color);
	}

	public void SetStencilReference(uint32 reference)
	{
		wgpuRenderPassEncoderSetStencilReference(mEncoder, reference);
	}

	public void Draw(uint32 vertexCount, uint32 instanceCount = 1, uint32 firstVertex = 0,
		uint32 firstInstance = 0)
	{
		FlushPushConstants();
		wgpuRenderPassEncoderDraw(mEncoder, vertexCount, instanceCount, firstVertex,
			firstInstance);
		Counters?.Draws();
	}

	public void DrawIndexed(uint32 indexCount, uint32 instanceCount = 1, uint32 firstIndex = 0,
		int32 baseVertex = 0, uint32 firstInstance = 0)
	{
		FlushPushConstants();
		wgpuRenderPassEncoderDrawIndexed(mEncoder, indexCount, instanceCount, firstIndex,
			baseVertex, firstInstance);
		Counters?.Draws();
	}

	public void DrawIndirect(BufferHandle buffer, uint64 offset, uint32 drawCount = 1,
		uint32 stride = 0)
	{
		let wgpuBuffer = WebGpuTables.LookUp(Tables, buffer);
		if (wgpuBuffer == null)
			return;

		FlushPushConstants();
		// Core WebGPU issues ONE draw per indirect call, having no multi draw, so a
		// requested count becomes that many calls walking the stride.
		for (uint32 i = 0; i < drawCount; i++)
			wgpuRenderPassEncoderDrawIndirect(mEncoder, wgpuBuffer.Handle,
				offset + (uint64)i * stride);
		Counters?.Draws(drawCount);
	}

	public void DrawIndexedIndirect(BufferHandle buffer, uint64 offset, uint32 drawCount = 1,
		uint32 stride = 0)
	{
		let wgpuBuffer = WebGpuTables.LookUp(Tables, buffer);
		if (wgpuBuffer == null)
			return;

		FlushPushConstants();
		for (uint32 i = 0; i < drawCount; i++)
			wgpuRenderPassEncoderDrawIndexedIndirect(mEncoder, wgpuBuffer.Handle,
				offset + (uint64)i * stride);
		Counters?.Draws(drawCount);
	}

	public void ExecuteBundles(Span<IRenderBundle> bundles)
	{
		WGPURenderBundle[cBundleBatch] handles = .();
		var count = 0;

		for (let bundle in bundles)
		{
			if (count == cBundleBatch)
			{
				wgpuRenderPassEncoderExecuteBundles(mEncoder, (uint)count, &handles[0]);
				count = 0;
			}

			if (let wgpuBundle = bundle as WebGpuRenderBundle)
			{
				// A browser's WebGPU refuses a bundle that may write an aspect this pass holds
				// read-only, failing the whole submit; native wgpu lets it through, so it is said
				// here, naming both, once.
				let writesDepth = mDepthReadOnly && !wgpuBundle.DepthReadOnly;
				let writesStencil = mStencilReadOnly && !wgpuBundle.StencilReadOnly;
				if (!mMismatchLogged && (writesDepth || writesStencil))
				{
					GlobalLog(.Error, "[webgpu] render bundle '{}' may write {} that pass '{}' holds read-only",
						wgpuBundle.Label, writesDepth ? "depth" : "stencil", mLabel);
					mMismatchLogged = true;
				}
				handles[count] = wgpuBundle.Handle;
				count++;
				// A bundle's recorded work counts each time it runs.
				if (Counters != null)
					wgpuBundle.Counts.AddTo(Counters);
			}
		}

		if (count > 0)
			wgpuRenderPassEncoderExecuteBundles(mEncoder, (uint)count, &handles[0]);
	}

	/// Nothing to do: a timestamp INSIDE a pass has no WebGPU shape. Begin and end of
	/// pass writes ride the pass descriptor instead.
	public void WriteTimestamp(QuerySetHandle querySet, uint32 index)
	{
	}

	/// The SET was declared when the pass began, so WebGPU only takes the index here.
	public void BeginOcclusionQuery(QuerySetHandle querySet, uint32 index)
	{
		wgpuRenderPassEncoderBeginOcclusionQuery(mEncoder, index);
	}

	public void EndOcclusionQuery(QuerySetHandle querySet, uint32 index)
	{
		wgpuRenderPassEncoderEndOcclusionQuery(mEncoder);
	}

	public void End()
	{
		wgpuRenderPassEncoderEnd(mEncoder);
		// AFTER End: the pass commands hold their own references now, so the emulated
		// uniform buffers and bind groups can go.
		mPushConstants.Release();
		wgpuRenderPassEncoderRelease(mEncoder);
		mEncoder = null;
	}

	/// Uploads and binds any pending emulated block before a draw. A no-op for a
	/// pipeline using native immediates.
	private void FlushPushConstants()
	{
		if (mPushConstants.FlushBeforeDraw(let group, let bindGroup))
			wgpuRenderPassEncoderSetBindGroup(mEncoder, (uint32)group, bindGroup, 0, null);
	}
}

#endif // !BF_PLATFORM_ANDROID
