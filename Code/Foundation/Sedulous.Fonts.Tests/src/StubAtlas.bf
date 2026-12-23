using System;
using Sedulous.Core;
using Sedulous.Fonts;

namespace Sedulous.Fonts.Tests;

/// A 128 by 128 distance field atlas with one region, plus an advance only region for the
/// space, so the whitespace path can be told apart from a failure.
class StubAtlas : IFontAtlas
{
	public override uint32 Width => 128;
	public override uint32 Height => 128;
	public override Span<uint8> PixelData => .();
	/// Keyed by codepoint for now: a codepoint is its own glyph id.
	public override int32 GlyphFor(int32 codepoint) => codepoint;
	public override bool Contains(int32 codepoint) => true;
	public override Float2 WhitePixelUV => .(0.5f, 0.5f);
	public override AtlasMode Mode => .DistanceField;
	public override float DistanceFieldRange => 4.0f;

	public override bool TryGetRegion(int32 codepoint, out AtlasRegion region)
	{
		if (codepoint == (int32)' ')
		{
			// Advance only: something to step past, nothing to draw.
			region = .(0, 0, 0, 0, 0.0f, 0.0f, 12.0f);
			return true;
		}
		region = .(10, 20, 30, 40, 3.0f, -24.0f, 20.0f);
		return true;
	}

	/// A coverage bake packs its glyphs at this many times their size and divides the span back
	/// down when it places one.
	public float Oversample = 1.0f;

	/// Placed as a real atlas places a glyph: its offset from the pen, its region's span over the
	/// oversampling, its region's UVs, and nothing drawn for an advance only region.
	public override bool GetGlyphQuad(int32 codepoint, ref float cursorX, float cursorY, out GlyphQuad quad)
	{
		TryGetRegion(codepoint, let region);
		let drawn = GetGlyphQuadAt(codepoint, cursorX, cursorY, out quad);
		cursorX += region.AdvanceX;
		return drawn;
	}

	public override bool GetGlyphQuadAt(int32 codepoint, float x, float y, out GlyphQuad quad)
	{
		TryGetRegion(codepoint, let region);
		if (region.IsEmpty)
		{
			quad = .();
			return false;
		}
		let x0 = x + region.OffsetX;
		let y0 = y + region.OffsetY;
		region.GetUVs(Width, Height, let u0, let v0, let u1, let v1);
		quad = .(x0, y0, x0 + (float)region.Width / Oversample, y0 + (float)region.Height / Oversample, u0, v0, u1, v1);
		return true;
	}
}
