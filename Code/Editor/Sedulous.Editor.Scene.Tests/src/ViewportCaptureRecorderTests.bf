using System;
using System.IO;
using System.Threading;
using Sedulous.RHI;
using Sedulous.RHI.Null;

namespace Sedulous.Editor.Scene.Tests;

/// A viewport capture holds no frame of the page's: it reads its copy back once the frame's
/// fence says the GPU has run it, and writes the PNG off the page's thread.
class ViewportCaptureRecorderTests
{
	/// A device, a render target and an open encoder on it, and the fence a frame signals.
	class CaptureBed
	{
		public NullDevice Device = new .() ~ delete _;
		public TextureHandle Target;
		public ICommandPool Pool;
		public ICommandEncoder Encoder;
		public IFence Fence;

		public this()
		{
			Target = Device.CreateTexture(TextureDesc.RenderTarget(.RGBA8Unorm, 8, 4)).Value;
			Pool = Device.CreateCommandPool(.Graphics).Value;
			Encoder = Pool.CreateEncoder().Value;
			Fence = Device.CreateFence(0).Value;
		}

		public ~this()
		{
			if (Encoder != null)
			{
				Encoder.Finish();
				Pool.DestroyEncoder(ref Encoder);
			}
			Device.DestroyCommandPool(ref Pool);
			Device.DestroyFence(ref Fence);
			Device.DestroyTexture(ref Target);
		}

		/// The frame submitted: the null queue runs it at once and signals `value`.
		public void Submit(uint64 value)
		{
			var buffers = ICommandBuffer[1](Encoder.Finish());
			Device.GetQueue(.Graphics, 0).Submit(buffers, Fence, value);
			Pool.DestroyEncoder(ref Encoder);
		}
	}

	[Test]
	public static void ACaptureWaitsForItsFramesFenceWithoutHoldingTheUpdate()
	{
		let bed = scope CaptureBed();
		let path = "scratch_viewport_capture_probe.png";
		File.Delete(path).IgnoreError();
		let recorder = scope ViewportCaptureRecorder();
		recorder.Request(path);
		recorder.Record(bed.Device, bed.Encoder, bed.Target, .RGBA8Unorm, 8, 4, .ShaderRead, bed.Fence, 1);
		Test.Assert(!recorder.Armed);
		Test.Assert(recorder.Recorded);

		// The GPU is still on the frame: the update goes on, and the request waits.
		recorder.Complete(bed.Device);
		recorder.Complete(bed.Device);
		Test.Assert(recorder.Recorded, "the copy is not read before its frame is done");
		Test.Assert(recorder.State.State == .Pending);

		// The frame done: the copy is read back and the file written by a worker, which the
		// updates after it see settle.
		bed.Submit(1);
		recorder.Complete(bed.Device);
		Test.Assert(!recorder.Recorded);
		for (int tries = 0; (tries < 10000) && (recorder.State.State == .Pending); tries++)
		{
			recorder.Complete(bed.Device);
			Thread.Sleep(1);
		}
		Test.Assert(recorder.State.State == .Written);
		Test.Assert(recorder.State.Width == 8);
		Test.Assert(recorder.State.Height == 4);
		Test.Assert(File.Exists(path));

		recorder.Finish(bed.Device);
		recorder.Release(bed.Device);
		File.Delete(path).IgnoreError();
	}

	[Test]
	public static void AnOlderWriteDoesNotSettleANewerRequest()
	{
		let bed = scope CaptureBed();
		let first = "scratch_viewport_capture_first.png";
		let second = "scratch_viewport_capture_second.png";
		let recorder = scope ViewportCaptureRecorder();
		recorder.Request(first);
		recorder.Record(bed.Device, bed.Encoder, bed.Target, .RGBA8Unorm, 8, 4, .ShaderRead, bed.Fence, 1);
		bed.Submit(1);
		recorder.Complete(bed.Device); // read back; the write is a worker's
		recorder.Request(second);
		recorder.Finish(bed.Device); // the first write done
		Test.Assert(recorder.State.State == .Pending);
		Test.Assert(recorder.State.Path == second);
		Test.Assert(File.Exists(first));

		recorder.Release(bed.Device);
		File.Delete(first).IgnoreError();
	}
}
