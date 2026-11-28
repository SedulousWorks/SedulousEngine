using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// Looks a buffer handle up in its device's table as it is recorded.
static class WebGpuBuffers
{
	/// The buffer `handle` names in `table`, or null for a stale handle or no table.
	public static WebGpuBuffer LookUp(ResourceTable<BufferTag, WebGpuBuffer> table, BufferHandle handle)
		=> (table != null) ? table.Get(handle) : null;
}
