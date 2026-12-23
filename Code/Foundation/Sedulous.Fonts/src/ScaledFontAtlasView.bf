using System;
using Sedulous.Core;

namespace Sedulous.Fonts;

/// A base atlas whose glyph geometry is scaled, while the texture it names is not.
///
/// The texel rectangle of a region indexes the real atlas and must not move; only the
/// offsets and the advance, which are screen space, scale. BORROWS the base.
class ScaledFontAtlasView : IFontAtlas
{
	private IFontAtlas mBase;
	private float mScale;

	public this(IFontAtlas baseAtlas, float scale)
	{
		mBase = baseAtlas;
		mScale = scale;
	}

	public override uint32 Width => mBase.Width;
	public override uint32 Height => mBase.Height;
	public override Span<uint8> PixelData => mBase.PixelData;
	public override Float2 WhitePixelUV => mBase.WhitePixelUV;
	public override AtlasMode Mode => mBase.Mode;
	public override float DistanceFieldRange => mBase.DistanceFieldRange;
	public override int32 GlyphFor(int32 codepoint) => mBase.GlyphFor(codepoint);
	public override bool Contains(int32 codepoint) => mBase.Contains(codepoint);

	public override bool TryGetRegion(int32 codepoint, out AtlasRegion region)
	{
		if (!mBase.TryGetRegion(codepoint, out region))
			return false;
		region.OffsetX *= mScale;
		region.OffsetY *= mScale;
		region.AdvanceX *= mScale;
		return true;
	}

	/// The base's own quad and advance at its origin, scaled: what the base does to place a glyph
	/// (a coverage bake's oversampling, a field's padding) is applied once, by the base.
	public override bool GetGlyphQuad(int32 codepoint, ref float cursorX, float cursorY, out GlyphQuad quad)
	{
		float baseCursor = 0.0f;
		let drawn = mBase.GetGlyphQuad(codepoint, ref baseCursor, 0.0f, let baseQuad);
		quad = drawn ? Scaled(baseQuad, cursorX, cursorY) : .();
		cursorX += baseCursor * mScale;
		return drawn;
	}

	public override bool GetGlyphQuadAt(int32 codepoint, float x, float y, out GlyphQuad quad)
	{
		if (!mBase.GetGlyphQuadAt(codepoint, 0.0f, 0.0f, let baseQuad))
		{
			quad = .();
			return false;
		}
		quad = Scaled(baseQuad, x, y);
		return true;
	}

	/// A quad the base placed at its origin, at this view's scale and placed at (x, y). The UVs are
	/// the base's: the texture is the base atlas.
	private GlyphQuad Scaled(GlyphQuad baseQuad, float x, float y)
	{
		return .(x + baseQuad.X0 * mScale, y + baseQuad.Y0 * mScale, x + baseQuad.X1 * mScale, y + baseQuad.Y1 * mScale,
			baseQuad.U0, baseQuad.V0, baseQuad.U1, baseQuad.V1);
	}
}
