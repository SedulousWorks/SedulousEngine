using System;
using Bulkan;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// A queue's own timeline: a timeline semaphore every submission on the queue signals with the
/// queue's next submission value (the device's SubmissionTracker hands the values out), so the
/// device knows how far the queue has completed and when a retired resource may be freed. The
/// queue's submits and its transfer batches' submits both go through it.
class VulkanQueueTimeline
{
	private VkSemaphore mSemaphore = .Null;
	private SubmissionTracker mTracker;
	private int mSlot = 0;

	public Result<void> Initialize(VkDevice device, SubmissionTracker tracker)
	{
		VkSemaphoreTypeCreateInfo typeInfo = .();
		typeInfo.semaphoreType = .VK_SEMAPHORE_TYPE_TIMELINE;
		typeInfo.initialValue = 0;
		VkSemaphoreCreateInfo createInfo = .();
		createInfo.pNext = &typeInfo;
		if (VulkanNative.vkCreateSemaphore(device, &createInfo, null, &mSemaphore) != .VK_SUCCESS)
		{
			mSemaphore = .Null;
			return .Err;
		}
		mTracker = tracker;
		mSlot = tracker.AddQueue();
		return .Ok;
	}

	public void Cleanup(VkDevice device)
	{
		if (mSemaphore != .Null)
		{
			VulkanNative.vkDestroySemaphore(device, mSemaphore, null);
			mSemaphore = .Null;
		}
	}

	public bool IsValid => mSemaphore != .Null;
	public VkSemaphore Semaphore => mSemaphore;
	public int Slot => mSlot;
	public SubmissionTracker Tracker => mTracker;

	/// The value the next submission signals; 0 without a timeline. The caller submits it at
	/// once, holding the queue as Vulkan requires, so values reach the GPU in order.
	public uint64 Next() => IsValid ? mTracker.NextSubmission(mSlot) : 0;

	/// How far the queue has completed.
	public uint64 Completed(VkDevice device)
	{
		uint64 value = 0;
		if ((mSemaphore == .Null) || (VulkanNative.vkGetSemaphoreCounterValue(device, mSemaphore, &value) != .VK_SUCCESS))
			return 0;
		return value;
	}

	/// A submission that failed signals its value from the host, so nothing waits on it for ever
	/// (its work is lost either way).
	public void SignalFromHost(VkDevice device, uint64 value)
	{
		VkSemaphoreSignalInfo signalInfo = .();
		signalInfo.semaphore = mSemaphore;
		signalInfo.value = value;
		VulkanNative.vkSignalSemaphore(device, &signalInfo);
	}
}
