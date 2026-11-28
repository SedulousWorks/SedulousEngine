using System;
using System.Collections;
using Bulkan;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// The command memory for one queue family.
///
/// ONE POOL PER THREAD per queue type: a Vulkan pool is not safe to record from
/// concurrently, which is why this is a separate object rather than living on the device.
///
/// It RECYCLES handles rather than freeing them. Resetting the pool invalidates every
/// buffer it produced, so the handles go back on a free list and the next encoder takes
/// one instead of allocating.
class VulkanCommandPool : ICommandPool
{
	private VkDevice mDevice;
	private VkCommandPool mPool;
	private VulkanDevice mOwner;
	private uint32 mFamilyIndex;
	private QueueType mQueueType;
	/// What a render bundle inherits: the statistics flags, where the device has them.
	private VkQueryPipelineStatisticFlags mInheritedStatistics;

	private List<VkCommandBuffer> mFreeHandles = new .() ~ delete _;
	private List<VulkanCommandBuffer> mTrackedBuffers = new .() ~ DeleteContainerAndItems!(_);
	private List<VulkanCommandEncoder> mEncoders = new .() ~ DeleteContainerAndItems!(_);

	private List<VkCommandBuffer> mFreeSecondaries = new .() ~ delete _;
	private List<VkCommandBuffer> mLiveSecondaries = new .() ~ delete _;
	private List<VulkanRenderBundleEncoder> mBundleEncoders = new .() ~ DeleteContainerAndItems!(_);
	/// A begin that failed is logged once for every pool (ReportVkFailure).
	private static bool sBeginFailureReported = false;
	/// The recordings this pool began (its encoders', its bundles'): each ends at its submit, or
	/// at the pool's next Reset or its end if it is never submitted. Until then a buffer destroyed
	/// after it began waits.
	private List<SubmissionTracker.Recording> mRecordings = new .() ~ delete _;
	/// The pool's bundles' recording, until Reset: a bundle may be executed by any later command
	/// buffer until then.
	private SubmissionTracker.Recording mBundleRecording = 0;

	public VkCommandPool Handle => mPool;
	public VkDevice Device => mDevice;
	public VulkanDevice Owner => mOwner;

	/// The queue family this pool records for. A barrier must not name a stage the
	/// family cannot execute, which is what VulkanBarrierHelper.MaskStagesForQueue uses
	/// it for.
	public QueueType QueueType => mQueueType;

	public Result<void> Initialize(VkDevice device, VulkanAdapter adapter, QueueType queueType,
		VulkanDevice owner)
	{
		mDevice = device;
		mOwner = owner;
		mQueueType = queueType;
		// A statistics query may be active around a bundle (the profiler's, per pass); Vulkan
		// then requires the bundle to inherit the query's flags, which the device can only when
		// it enabled pipelineStatisticsQuery (it enables every 1.0 feature the adapter has).
		mInheritedStatistics = adapter.Features10.pipelineStatisticsQuery
			? VulkanQuerySet.PipelineStatisticsFlags : default;

		let family = adapter.FindQueueFamily(queueType);
		if (family < 0)
			return .Err;
		mFamilyIndex = (uint32)family;

		VkCommandPoolCreateInfo createInfo = .();
		// Transient, because the buffers are recorded once and the pool is reset wholesale
		// rather than buffers being reset individually.
		createInfo.flags = .VK_COMMAND_POOL_CREATE_TRANSIENT_BIT;
		createInfo.queueFamilyIndex = mFamilyIndex;

		if (VulkanNative.vkCreateCommandPool(device, &createInfo, null, &mPool) != .VK_SUCCESS)
			return .Err;
		return .Ok;
	}

	/// A new encoder, already BEGUN so a caller can record straight into it.
	public Result<ICommandEncoder> CreateEncoder()
	{
		VkCommandBuffer commandBuffer = .Null;

		if (!mFreeHandles.IsEmpty)
		{
			commandBuffer = mFreeHandles.PopBack();
		}
		else
		{
			VkCommandBufferAllocateInfo allocateInfo = .();
			allocateInfo.commandPool = mPool;
			allocateInfo.level = .VK_COMMAND_BUFFER_LEVEL_PRIMARY;
			allocateInfo.commandBufferCount = 1;
			if (VulkanNative.vkAllocateCommandBuffers(mDevice, &allocateInfo, &commandBuffer)
				!= .VK_SUCCESS)
				return .Err;
		}

		VkCommandBufferBeginInfo beginInfo = .();
		// Recorded once and thrown away, which lets the driver skip preserving it for reuse.
		beginInfo.flags = .VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
		let begun = VulkanNative.vkBeginCommandBuffer(commandBuffer, &beginInfo);
		if (begun != .VK_SUCCESS)
		{
			// Not reused: a buffer whose begin failed may be invalid until its pool resets, so it
			// stays allocated in the pool and goes with it. Only a device out of memory gets here.
			VulkanConversions.ReportVkFailure(ref sBeginFailureReported, "vkBeginCommandBuffer", begun);
			return .Err;
		}

		let encoder = new VulkanCommandEncoder(commandBuffer, mDevice, this);
		encoder.Recording = BeginRecording();
		mEncoders.Add(encoder);
		return .Ok(encoder);
	}

	/// Destroys one encoder.
	///
	/// The encoder is owned HERE rather than by the pool's reset, because a caller is
	/// allowed to reset the pool and then destroy an encoder it still holds, which is what
	/// the samples do. A reset that freed encoders would leave that call reading freed
	/// memory. The command BUFFER behind it stays the pool's and comes back on reset.
	public void DestroyEncoder(ref ICommandEncoder encoder)
	{
		if (let vulkanEncoder = encoder as VulkanCommandEncoder)
		{
			mEncoders.Remove(vulkanEncoder);
			delete vulkanEncoder;
		}
		encoder = null;
	}

	/// Recycles everything the pool produced.
	///
	/// Only safe once the GPU has finished the pool's last submission, which the caller
	/// establishes with a fence. Nothing here checks it: DX12 cannot reset an allocator
	/// whose list is still recording, and Vulkan cannot reset a pool whose buffers are
	/// still executing.
	public void Reset()
	{
		DiscardRecordings();
		for (let buffer in mTrackedBuffers)
			mFreeHandles.Add(buffer.Handle);
		ClearAndDeleteItems!(mTrackedBuffers);
		// Encoders are NOT freed here. A caller may reset and then destroy an encoder it
		// still holds, and freeing them here would make that a use after free.

		// Each bundle encoder frees the bundle it produced, so a bundle outlives its
		// encoder but not the pool's next reset.
		ClearAndDeleteItems!(mBundleEncoders);

		for (let secondary in mLiveSecondaries)
			mFreeSecondaries.Add(secondary);
		mLiveSecondaries.Clear();

		VulkanNative.vkResetCommandPool(mDevice, mPool, default);
	}

	/// Registers a finished buffer so its handle comes back on reset.
	public void TrackCommandBuffer(VulkanCommandBuffer buffer) => mTrackedBuffers.Add(buffer);

	/// A SECONDARY command buffer for a bundle, recycled the same way.
	public VkCommandBuffer AcquireSecondary()
	{
		VkCommandBuffer commandBuffer = .Null;

		if (!mFreeSecondaries.IsEmpty)
		{
			commandBuffer = mFreeSecondaries.PopBack();
		}
		else
		{
			VkCommandBufferAllocateInfo allocateInfo = .();
			allocateInfo.commandPool = mPool;
			allocateInfo.level = .VK_COMMAND_BUFFER_LEVEL_SECONDARY;
			allocateInfo.commandBufferCount = 1;
			if (VulkanNative.vkAllocateCommandBuffers(mDevice, &allocateInfo, &commandBuffer)
				!= .VK_SUCCESS)
				return .Null;
		}

		mLiveSecondaries.Add(commandBuffer);
		return commandBuffer;
	}

	/// Begins a bundle, declaring the attachment signature it may later be replayed into.
	public IRenderBundleEncoder CreateRenderBundleEncoder(RenderBundleDesc desc)
	{
		let secondary = AcquireSecondary();
		if (secondary == .Null)
			return null;

		if (mBundleRecording == 0)
			mBundleRecording = BeginRecording();
		let encoder = new VulkanRenderBundleEncoder();
		encoder.Buffers = mOwner?.Buffers;
		if (encoder.Initialize(mDevice, secondary, desc, mInheritedStatistics) case .Err)
		{
			delete encoder;
			return null;
		}

		mBundleEncoders.Add(encoder);
		return encoder;
	}

	/// A recording this pool began; 0 without a device to count it.
	private SubmissionTracker.Recording BeginRecording()
	{
		if (mOwner == null)
			return 0;
		let recording = mOwner.Tracker.Begin();
		mRecordings.Add(recording);
		return recording;
	}

	/// Ends every recording this pool began that nothing submitted (a submitted one is ended
	/// already, and ending it again does nothing).
	private void DiscardRecordings()
	{
		if (mOwner != null)
		{
			for (let recording in mRecordings)
				mOwner.Tracker.End(recording);
		}
		mRecordings.Clear();
		mBundleRecording = 0;
	}

	public void Cleanup()
	{
		DiscardRecordings();
		ClearAndDeleteItems!(mTrackedBuffers);
		ClearAndDeleteItems!(mEncoders);
		ClearAndDeleteItems!(mBundleEncoders);
		mFreeHandles.Clear();
		mFreeSecondaries.Clear();
		mLiveSecondaries.Clear();

		if (mPool != .Null)
		{
			VulkanNative.vkDestroyCommandPool(mDevice, mPool, null);
			mPool = .Null;
		}
	}
}
