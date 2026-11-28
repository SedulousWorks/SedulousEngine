using Bulkan;
using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// A finished recording, ready to submit.
///
/// The HANDLE belongs to the pool that allocated it; this only names it, and the pool
/// recycles it on reset.
class VulkanCommandBuffer : ICommandBuffer
{
	private VkCommandBuffer mCommandBuffer;

	/// The recording it came from (its encoder's), ended when a queue submits it.
	public SubmissionTracker.Recording Recording;

	public this(VkCommandBuffer commandBuffer) => mCommandBuffer = commandBuffer;

	public VkCommandBuffer Handle => mCommandBuffer;
}
