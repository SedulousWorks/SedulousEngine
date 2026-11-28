using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// Looks a buffer handle up in its device's table as it is recorded.
static class VulkanBuffers
{
	/// The buffer `handle` names in `table`, or null for a stale handle or no table.
	public static VulkanBuffer LookUp(ResourceTable<BufferTag, VulkanBuffer> table, BufferHandle handle)
		=> (table != null) ? table.Get(handle) : null;
}
