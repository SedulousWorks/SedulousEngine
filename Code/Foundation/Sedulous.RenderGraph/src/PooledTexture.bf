using Sedulous.RHI;

namespace Sedulous.RenderGraph;

/// One texture waiting in the transient pool.
struct PooledTexture
{
	public TextureDesc Desc = .();
	public TextureHandle Texture = .Invalid;
	public TextureViewHandle View = .Invalid;
	/// The stable identity of THIS physical texture, carried across pool reuse.
	public uint64 Generation = 0;
	public int32 UnusedFrames = 0;

	public this() {}

	public this(TextureDesc desc, TextureHandle texture, TextureViewHandle view, uint64 generation)
	{
		Desc = desc;
		Texture = texture;
		View = view;
		Generation = generation;
	}
}
