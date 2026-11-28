using Sedulous.RHI;

namespace Sedulous.Render;

/// A sub allocation out of a pooled buffer: which buffer, and where in it.
struct GpuBufferAlloc
{
	public BufferHandle Buffer = .Invalid;
	public uint64 Offset = 0;
	public bool Ok = false;

	public this() {}

	public this(BufferHandle buffer, uint64 offset)
	{
		Buffer = buffer;
		Offset = offset;
		Ok = true;
	}
}
