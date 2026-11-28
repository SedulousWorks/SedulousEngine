using System;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Null;

/// A queue that completes work the instant it is submitted.
///
/// Signalling the fence in Submit is the important part: a caller that submits and then
/// waits is the normal shape, and a queue that never signalled would hang every headless
/// test rather than running them.
class NullQueue : IQueue
{
	private NullTransferBatch mTransferBatch = new .() ~ delete _;
	private QueueType mQueueType = .Graphics;
	/// The device's, BORROWED: a submission ends its command buffers' recordings there at this
	/// queue's next value, which is complete at once, then the device frees what is safe.
	private NullDevice mDevice;
	private SubmissionTracker mTracker;
	private int mSlot;

	public QueueType QueueType => mQueueType;

	/// `counters` is the device's, BORROWED: the transfer batch counts its bytes there.
	public void Initialize(QueueType queueType, DeviceCounterBlock counters)
	{
		mQueueType = queueType;
		mTransferBatch.Counters = counters;
	}

	public void Track(NullDevice device, SubmissionTracker tracker, int slot)
	{
		mDevice = device;
		mTracker = tracker;
		mSlot = slot;
	}

	public void Submit(Span<ICommandBuffer> commandBuffers) => Submitted(commandBuffers);

	public void Submit(Span<ICommandBuffer> commandBuffers, IFence signalFence,
		uint64 signalValue)
	{
		Submitted(commandBuffers);
		if (let fence = signalFence as NullFence)
			fence.Signal(signalValue);
	}

	/// The waits are ignored rather than honoured: nothing here runs asynchronously, so
	/// everything they could wait for has already happened.
	public void Submit(Span<ICommandBuffer> commandBuffers, Span<IFence> waitFences,
		Span<uint64> waitValues, IFence signalFence, uint64 signalValue)
	{
		Submitted(commandBuffers);
		if (let fence = signalFence as NullFence)
			fence.Signal(signalValue);
	}

	/// The submission completes as it is made (there is no GPU): its command buffers'
	/// recordings end at this queue's next value, and what nothing can use any more is freed.
	private void Submitted(Span<ICommandBuffer> commandBuffers)
	{
		if (mTracker == null)
			return;
		let value = mTracker.NextSubmission(mSlot);
		for (let commandBuffer in commandBuffers)
		{
			if (let recorded = commandBuffer as NullCommandBuffer)
			{
				mTracker.End(recorded.Recording, mSlot, value);
				recorded.Recording = 0;
			}
		}
		mDevice.CollectRetired();
	}

	/// Nothing to order against a surface that does not exist: a frame is a fenced submit.
	public void SubmitFrame(Span<ICommandBuffer> commandBuffers, ISwapChain swapChain, Span<IFence> waitFences,
		Span<uint64> waitValues, IFence signalFence, uint64 signalValue)
	{
		Submit(commandBuffers, waitFences, waitValues, signalFence, signalValue);
	}

	public void WaitIdle() {}

	public Result<ITransferBatch> CreateTransferBatch() => .Ok(mTransferBatch);

	/// The queue owns the batch, so this only releases the caller's handle.
	public void DestroyTransferBatch(ref ITransferBatch batch) => batch = null;

	/// One nanosecond per tick, so a timestamp difference reads directly as nanoseconds.
	public float TimestampPeriod() => 1.0f;

	/// No GPU, so no clock to read.
	public bool CalibrateTimestamps(out uint64 gpuTimestamp, out int64 cpuMicroseconds)
	{
		gpuTimestamp = 0;
		cpuMicroseconds = 0;
		return false;
	}
}
