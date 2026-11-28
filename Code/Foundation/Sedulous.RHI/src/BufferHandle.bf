using Sedulous.Core;

namespace Sedulous.RHI;

/// Tags the handles that name a device's buffers.
struct BufferTag
{
}

/// Names a device's buffer: a slot and a generation, stale once the buffer is destroyed, and
/// failing on another device.
typealias BufferHandle = Handle<BufferTag>;
