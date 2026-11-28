#if BF_PLATFORM_WINDOWS
using Sedulous.RHI;

namespace Sedulous.RHI.DX12;

/// Looks a buffer handle up in its device's table as it is recorded.
static class DxBuffers
{
	/// The buffer `handle` names in `table`, or null for a stale handle or no table.
	public static DxBuffer LookUp(ResourceTable<BufferTag, DxBuffer> table, BufferHandle handle)
		=> (table != null) ? table.Get(handle) : null;
}

#endif // BF_PLATFORM_WINDOWS
