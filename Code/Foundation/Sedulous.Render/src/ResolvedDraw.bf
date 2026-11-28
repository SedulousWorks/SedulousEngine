using Sedulous.RHI;

namespace Sedulous.Render;

/// A FULLY RESOLVED draw: every piece of GPU state settled, ready to emit as pure commands.
///
/// This is the split that makes parallel command recording possible. Resolving allocates,
/// uploads and caches, and happens on one thread; emitting touches NO shared state, so it can
/// run across threads or into off thread bundles.
///
/// The bind groups follow the engine's set frequency convention, which every renderer keeps
/// to: the view per frame, the object per draw, then the material, then the light lists.
struct ResolvedDraw
{
	public RenderPipelineHandle Pso = .Invalid;

	public BindGroupHandle ViewSet = .Invalid;
	public uint32 ViewOffset = 0;
	public bool ViewDynamic = false;

	public BindGroupHandle DrawSet = .Invalid;
	public uint32 DrawOffset = 0;
	public bool DrawDynamic = false;

	public BindGroupHandle MaterialSet = .Invalid;
	public BindGroupHandle ClusterSet = .Invalid;
	/// A built in depth like program's cut-out (GpuCutoutPush), pushed when nought or above.
	public float AlphaThreshold = -1.0f;

	public BufferHandle VertexBuffer0 = .Invalid;
	public uint64 VertexOffset0 = 0;
	/// The skinning stream, or the instance offsets.
	public BufferHandle VertexBuffer1 = .Invalid;
	public uint64 VertexOffset1 = 0;
	/// The instance offsets, where the skinning stream took the slot above.
	public BufferHandle VertexBuffer2 = .Invalid;
	public uint64 VertexOffset2 = 0;

	public BufferHandle IndexBuffer = .Invalid;
	public uint64 IndexOffset = 0;
	public IndexFormat IndexFormat = .UInt32;
	public uint32 IndexCount = 0;
	public uint32 InstanceCount = 1;

	public this() {}
}
