using Sedulous.RHI;

namespace Sedulous.Engine.Terrain;

/// The palette array views and the per layer tile scale buffer for one terrain.
///
/// Every map beyond the albedo is OPTIONAL: a null one means no layer supplied that map, and
/// the renderer binds a one by one stand in rather than branching in the shader.
struct PaletteGpu
{
	/// The ALBEDO array, one slice per palette layer.
	public TextureViewHandle ArrayView = .Invalid;
	public TextureViewHandle NormalArrayView = .Invalid;
	public TextureViewHandle OrmArrayView = .Invalid;
	public TextureViewHandle HeightArrayView = .Invalid;
	/// A coverage mask. Null means every layer is opaque.
	public TextureViewHandle MaskArrayView = .Invalid;

	/// One tile scale per palette layer. The BASE tile rides the view's own constants, so
	/// editing it never rebuilds this buffer.
	public BufferHandle TileScaleBuffer = .Invalid;

	/// Part of the renderer's bind group cache key, so a rebuild is noticed.
	public uint64 Generation = 0;

	public this() {}
}
