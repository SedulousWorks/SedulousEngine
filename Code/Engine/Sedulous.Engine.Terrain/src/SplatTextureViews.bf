using Sedulous.RHI;

namespace Sedulous.Engine.Terrain;

/// The derived GPU views for one splat raster. Both are null while it is unresolved.
struct SplatTextureViews
{
	/// The per texel blend weights.
	public TextureViewHandle WeightView = .Invalid;
	/// The per texel layer indices, read as data rather than filtered.
	public TextureViewHandle IndexView = .Invalid;

	public this() {}

	public this(TextureViewHandle weightView, TextureViewHandle indexView)
	{
		WeightView = weightView;
		IndexView = indexView;
	}
}
