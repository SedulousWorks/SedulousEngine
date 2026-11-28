using System;
using Sedulous.RHI;
using Sedulous.RHI.WebGPU;

namespace Sedulous.RHI.WebGPU.Tests;

/// The backend frees a destroyed resource at once, releasing its reference: what recorded and
/// submitted work uses holds one of its own.
class WebGpuLifetimeTests
{
	/// A texture destroyed after a copy out of it was recorded, and before that copy is submitted,
	/// is still copied whole, with no WebGPU error.
	[Test]
	public static void ATextureDestroyedAfterACopyOutOfItWasRecordedIsStillCopied()
	{
		let backend = scope WebGpuBackend();
		let device = WebGpuTestDevice.TryCreate(backend);
		if (device == null)
			return;
		defer backend.Destroy();

		let errorsBefore = WebGpuDiagnostics.UncapturedErrorCount;
		let queue = device.GetQueue(.Graphics, 0);
		var batch = queue.CreateTransferBatch().GetValueOrDefault();
		Test.Assert(batch != null);

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8Unorm;
		textureDesc.Width = 4;
		textureDesc.Height = 4;
		textureDesc.Usage = .CopyDst | .CopySrc;
		textureDesc.Label = "webgpu.lifetime.texture";
		var texture = device.CreateTexture(textureDesc).GetValueOrDefault();
		Test.Assert(texture.IsValid);
		uint8[4 * 4 * 4] texels = .();
		for (int i < texels.Count)
			texels[i] = (uint8)(i * 5);
		TextureDataLayout layout = .();
		layout.BytesPerRow = 16;
		layout.RowsPerImage = 4;
		batch.WriteTexture(texture, .(&texels[0], texels.Count), layout, .(4, 4, 1));
		Test.Assert(batch.Submit() case .Ok);

		var readbackDesc = BufferDesc();
		readbackDesc.Size = 4 * 256;
		readbackDesc.Usage = .CopyDst;
		readbackDesc.Memory = .GpuToCpu;
		var readback = device.CreateBuffer(readbackDesc).GetValueOrDefault();
		Test.Assert(readback.IsValid);

		var pool = device.CreateCommandPool(.Graphics).GetValueOrDefault();
		var encoder = pool.CreateEncoder().GetValueOrDefault();
		BufferTextureCopyRegion region = .();
		region.BytesPerRow = 256;
		region.RowsPerImage = 4;
		region.TextureExtent = .(4, 4, 1);
		encoder.CopyTextureToBuffer(texture, readback, region);
		let kept = texture;
		device.DestroyTexture(ref texture); // before the copy is even finished recording
		Test.Assert(device.Describe(kept) == null);
		ICommandBuffer[1] commandBuffers = .(encoder.Finish());
		var fence = device.CreateFence(0).GetValueOrDefault();
		queue.Submit(.(&commandBuffers[0], 1), fence, 1);
		Test.Assert(fence.Wait(1, uint64.MaxValue));

		let bytes = (uint8*)device.Map(readback);
		Test.Assert(bytes != null);
		Test.Assert(bytes[0] == 0);
		Test.Assert(bytes[15] == (uint8)(15 * 5));
		Test.Assert(bytes[256] == (uint8)(16 * 5)); // row 1 starts at BytesPerRow
		device.Unmap(readback);
		device.WaitIdle(); // the error callbacks arrive through the event pump
		Test.Assert(WebGpuDiagnostics.UncapturedErrorCount == errorsBefore,
			scope $"{WebGpuDiagnostics.UncapturedErrorCount - errorsBefore} WebGPU errors");
		Test.Assert(!device.IsLost());

		queue.DestroyTransferBatch(ref batch);
		device.DestroyFence(ref fence);
		pool.DestroyEncoder(ref encoder);
		device.DestroyCommandPool(ref pool);
		device.DestroyBuffer(ref readback);
		device.Destroy();
	}
}
