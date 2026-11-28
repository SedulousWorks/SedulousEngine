using Sedulous.RHI;

namespace Imgui;

/// One frame in flight's own geometry, projection and bindings.
///
/// PER FRAME because the GPU may still be reading last frame's vertices while this one is
/// being written: one shared buffer would have the interface tearing under its own overlay.
class ImguiFrameSlot
{
	public BufferHandle Vertices = .Invalid;
	public uint64 VertexCapacity = 0;
	public BufferHandle Indices = .Invalid;
	public uint64 IndexCapacity = 0;
	public BufferHandle Projection = .Invalid;
	public BindGroupHandle Bindings = .Invalid;
}
