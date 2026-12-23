using System;
using System.Threading;
using Sedulous.Core;
using Sedulous.Image;
using Sedulous.RHI;
using Sedulous.Engine.DefaultApp;
using Sedulous.RHI.Capture;

namespace Sedulous.Editor.Scene;

/// A page's viewport capture, the steps every capturing page takes: Request arms it, Record
/// copies the composed colour target once the page's frame is fully drawn (from
/// OnAfterSceneRender), and Complete, called every update, reads the copy back once the GPU has
/// run that frame and writes the PNG off the page's thread. The scene page and the Game page both
/// capture through one of these; State says where the latest request stands.
///
/// NOTHING WAITS ON THE PAGE'S THREAD. A capture once waited for the whole GPU and wrote its PNG
/// inside the update, which held a running game for that long: a loop of screenshots showed a
/// fast emitter's particles bunched up per held frame. The frame's own fence says when its copy
/// is done, and the encoding and the file are a worker's.
class ViewportCaptureRecorder
{
	private ScreenshotCapture mScreenshot = new .() ~ delete _;
	private ViewportCapture mState = new .() ~ delete _;
	/// The recorded frame's fence and the value it signals once the GPU has run it; null without
	/// one, when the copy is waited for with the whole GPU. BORROWED from the frame's window.
	private IFence mFence = null;
	private uint64 mFenceValue = 0;
	/// The PNG being written, and the request it belongs to: a newer request's state is not the
	/// older write's to settle. The worker reads mWritten and mWrittenPath and sets mWriteOk,
	/// then mWriteDone; nothing else touches them until it is joined.
	private Thread mWriter = null;
	private int32 mWriteDone = 0;
	private bool mWriting = false;
	private bool mWriteOk = false;
	private Image mWritten = new .() ~ delete _;
	private String mWrittenPath = new .() ~ delete _;
	private uint64 mWritingRequest = 0;
	private uint64 mRequest = 0;

	public ~this()
	{
		JoinWriter();
	}

	/// The latest request. BORROWED by callers.
	public ViewportCapture State => mState;
	/// A request waits for the next rendered frame.
	public bool Armed => mScreenshot.Armed;
	/// A copy is recorded and waits for the GPU to run its frame before it is read.
	public bool Recorded => mScreenshot.Recorded;

	/// Arms the next Record to write `path`, replacing a pending request.
	public void Request(StringView path)
	{
		mRequest++;
		mState.State = .Pending;
		mState.Path.Set(path);
		mState.Width = 0;
		mState.Height = 0;
		mState.RenderWidth = 0;
		mState.RenderHeight = 0;
		mScreenshot.Request(path);
	}

	/// Records the copy of `target` (in `targetState`, where it is left) when a request is
	/// armed; a failure to record is the request's failure, logged by the capture. The PNG is
	/// what was drawn, never resampled; `renderWidth` x `renderHeight` names the resolution the
	/// content plays at when the view drew it scaled (reported beside the written size).
	/// `fence` and `fenceValue` are what the frame signals once the GPU has run it (the
	/// FrameContext's); without a fence the read waits for the whole GPU.
	public void Record(IDevice device, ICommandEncoder encoder, TextureHandle target, TextureFormat format,
		uint32 width, uint32 height, ResourceState targetState, IFence fence, uint64 fenceValue,
		uint32 originX = 0, uint32 originY = 0, uint32 renderWidth = 0, uint32 renderHeight = 0)
	{
		// A copy still in flight holds the readback: this request waits for a frame after it.
		if (!mScreenshot.Armed || mScreenshot.Recorded || (device == null) || (encoder == null))
			return;
		let scaled = (renderWidth > 0) && (renderHeight > 0) && ((renderWidth != width) || (renderHeight != height));
		mState.RenderWidth = scaled ? renderWidth : 0;
		mState.RenderHeight = scaled ? renderHeight : 0;
		mFence = fence;
		mFenceValue = fenceValue;
		if (!mScreenshot.Record(device, encoder, target, format, width, height, targetState, originX, originY))
			mState.State = .Failed;
	}

	/// Called every update: reads a recorded copy back once the GPU has run its frame, hands the
	/// PNG to a worker, and settles the request when the worker is done. Never waits.
	public void Complete(IDevice device)
	{
		Settle(false);
		if (!mScreenshot.Recorded || (device == null))
			return;
		if (mFence != null)
		{
			if (mFence.CompletedValue() < mFenceValue)
				return; // the GPU is still on that frame: next update
		}
		else
		{
			device.WaitIdle();
		}
		Read(device);
	}

	/// Completes whatever is in flight now, waiting for the GPU and the worker: a page closing,
	/// before its readback buffer goes.
	public void Finish(IDevice device)
	{
		if (mScreenshot.Recorded && (device != null))
		{
			device.WaitIdle();
			Read(device);
		}
		Settle(true);
	}

	/// Drops the readback buffer; the page calls it on close, after Finish, while the device
	/// lives.
	public void Release(IDevice device)
	{
		if (device != null)
			mScreenshot.Release(device);
	}

	private void Read(IDevice device)
	{
		Settle(true); // one write at a time: a later capture's waits for the earlier one's file
		if (mScreenshot.ReadPixels(device, mWritten) case .Err)
		{
			mState.State = .Failed;
			return;
		}
		mWrittenPath.Set(mScreenshot.Path);
		mWritingRequest = mRequest;
		mWriteOk = false;
		Interlocked.Exchange(ref mWriteDone, 0);
		mWriter = new Thread(new () =>
			{
				mWriteOk = (ScreenshotCapture.Save(mWritten, mWrittenPath) case .Ok);
				Interlocked.Exchange(ref mWriteDone, 1);
			});
		mWriter.Start(false);
		mWriting = true;
	}

	/// Settles the request a finished write belongs to; `wait` waits for one still writing.
	private void Settle(bool wait)
	{
		if (!mWriting || (!wait && (Interlocked.Load(ref mWriteDone) == 0)))
			return;
		JoinWriter();
		if (mWritingRequest == mRequest)
		{
			mState.State = mWriteOk ? .Written : .Failed;
			mState.Width = mWritten.Width;
			mState.Height = mWritten.Height;
		}
		mWriting = false;
	}

	private void JoinWriter()
	{
		if (mWriter == null)
			return;
		mWriter.Join();
		DeleteAndNullify!(mWriter);
	}
}
