#if BF_PLATFORM_WINDOWS
using System;
using Sedulous.RHI;
using Win32;
using Win32.Foundation;
using Win32.Graphics.Direct3D12;

namespace Sedulous.RHI.DX12;

/// A queue's own timeline: a fence every submission on the queue signals with the queue's next
/// submission value (the device's SubmissionTracker hands the values out), so the device knows
/// how far the queue has completed and when a retired resource may be freed. The queue's
/// submits and its transfer batches' submits both go through it.
class DxQueueTimeline
{
	private ID3D12Fence* mFence = null; // owned, released in Cleanup
	private SubmissionTracker mTracker;
	private int mSlot = 0;

	public Result<void> Initialize(ID3D12Device* device, SubmissionTracker tracker)
	{
		if (FAILED(device.CreateFence(0, .D3D12_FENCE_FLAG_NONE, ID3D12Fence.IID, (void**)&mFence)))
		{
			mFence = null;
			return .Err;
		}
		mTracker = tracker;
		mSlot = tracker.AddQueue();
		return .Ok;
	}

	public void Cleanup()
	{
		if (mFence != null)
		{
			mFence.Release();
			mFence = null;
		}
	}

	public bool IsValid => mFence != null;
	public int Slot => mSlot;
	public SubmissionTracker Tracker => mTracker;

	/// Takes the queue's next value and signals it on `queue` after the work just executed
	/// there; 0 when the timeline is not made.
	public uint64 Signal(ID3D12CommandQueue* queue)
	{
		if (mFence == null)
			return 0;
		let value = mTracker.NextSubmission(mSlot);
		if (FAILED(queue.Signal(mFence, value)))
			mFence.Signal(value); // from the CPU: nothing waits on it for ever
		return value;
	}

	/// How far the queue has completed.
	public uint64 Completed => (mFence != null) ? mFence.GetCompletedValue() : 0;
}

#endif // BF_PLATFORM_WINDOWS
