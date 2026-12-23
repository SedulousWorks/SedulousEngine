using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Fonts;
using Sedulous.Fonts.DistanceField;
using Sedulous.Fonts.DistanceField.Baker;
using Sedulous.Fonts.TrueType;
using msdfgen_Beef;

using internal Sedulous.Fonts.DistanceField.Baker;

namespace Sedulous.Fonts.DistanceField.Baker.Tests;

/// Baking a real typeface through msdfgen.
///
/// These are ORIENTATION and WINDING tests above all. Both mistakes produce an atlas that
/// is full of plausible looking data and renders as garbage, and neither shows up in a
/// dimension or region check.
class DistanceFieldBakerTests
{
	private static int32 Cp(char8 c) => (int32)c;

	private static FontLoadOptions BakeOptions()
	{
		var options = FontLoadOptions.DistanceField();
		options.PixelHeight = 48.0f;
		options.AtlasWidth = 1024;
		options.AtlasHeight = 1024;
		return options;
	}

	[Test]
	public static void TheBakerClaimsTrueTypeAndOnlyInDistanceFieldMode()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.SupportsExtension(".ttf"));
		Test.Assert(baker.SupportsExtension(".OTF"));
		Test.Assert(!baker.SupportsExtension(".png"));

		Test.Assert(baker.CanBake(font, BakeOptions()));

		// A coverage request belongs to the raster baker, not this one.
		var coverage = FontLoadOptions.Default();
		coverage.AtlasMode = .Coverage;
		Test.Assert(!baker.CanBake(font, coverage));

		// And without the options there is no mode to check, so it claims nothing: saying
		// yes here would take every coverage bake as well.
		Test.Assert(!baker.CanBake(font));
		Test.Assert(!baker.CanBake(null, BakeOptions()));
	}

	/// The orientation test. 'F' is strongly TOP heavy, so a vertical flip inverts which
	/// half its ink sits in; and a reversed winding makes msdfgen fill the exterior, which
	/// floods nearly the whole cell.
	[Test]
	public static void GlyphsAreUprightAndNotInsideOut()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, BakeOptions()) case .Ok(let atlas));
		defer delete atlas;

		let f = InkStats.Analyze(atlas, Cp('F'));
		Test.Assert(f.Total > 0, "'F' baked something");

		// 'F' is thin strokes: it fills a fraction of its cell. A reversed winding fills
		// nearly all of it, which this catches without needing to know the exact fraction.
		Test.Assert(f.Total < (f.CellWidth * f.CellHeight) / 2,
			scope $"'F' filled {f.Total} of {f.CellWidth * f.CellHeight} texels, so it is inside out");

		// Top bar plus middle bar plus the stem: the top half carries more ink than the
		// bottom. Flipped, this reverses.
		Test.Assert(f.TopHalf > f.BottomHalf,
			scope $"'F' has {f.TopHalf} above and {f.BottomHalf} below, so it is upside down");
	}

	/// A descender must keep its tail. If the projection mis-registers the glyph in its
	/// cell, the bottom comes out empty and 'g' renders like 'a'.
	[Test]
	public static void DescendersKeepTheirTail()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, BakeOptions()) case .Ok(let atlas));
		defer delete atlas;

		let g = InkStats.Analyze(atlas, Cp('g'));
		let o = InkStats.Analyze(atlas, Cp('o'));
		Test.Assert(g.Total > 0);
		Test.Assert(o.Total > 0);

		Test.Assert(g.CellHeight > o.CellHeight, "'g' hangs below the baseline and 'o' does not");
		Test.Assert(g.MaxRow > (g.CellHeight * 2) / 3,
			scope $"'g' has no ink below row {g.MaxRow} of {g.CellHeight}, so the tail was lost");
	}

	/// A space has no outline, so no cell is generated for it, but it MUST still carry its
	/// advance. The raster baker gets this free from stb's packer; here it is done by hand,
	/// which is exactly why it needs a test.
	[Test]
	public static void BlankGlyphsGetAnAdvanceOnlyRegion()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		var options = BakeOptions();
		options.FirstCodepoint = 32;
		options.LastCodepoint = 126;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, options) case .Ok(let atlas));
		defer delete atlas;

		Test.Assert(atlas.TryGetRegion(atlas.GlyphFor(Cp(' ')), let space));
		Test.Assert(space.IsEmpty, "nothing to draw");
		Test.Assert(space.AdvanceX > 0, "but the cursor steps");

		float cursorX = 10.0f;
		Test.Assert(!atlas.GetGlyphQuad(atlas.GlyphFor(Cp(' ')), ref cursorX, 20.0f, let quad));
		Test.Assert(Abs(cursorX - (10.0f + space.AdvanceX)) < 0.001f);

		// The advance is the font's own, rescaled from the size it was parsed at to the size
		// it was baked at.
		let toBakeScale = options.PixelHeight / font.PixelHeight;
		let expected = font.GetGlyphInfo(Cp(' ')).AdvanceWidth * toBakeScale;
		Test.Assert(Abs(space.AdvanceX - expected) < (expected * 0.02f),
			scope $"space advance {space.AdvanceX}, expected about {expected}");
	}

	/// Alpha holds the true distance, round where the multi-channel field is square: an outline
	/// or a glow past the edge reads it, where the median of the three channels keeps a corner
	/// square.
	[Test]
	public static void AlphaHoldsTheTrueDistance()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		var options = FontLoadOptions.DistanceField();
		options.PixelHeight = 48.0f;
		options.AtlasWidth = 1024;
		options.AtlasHeight = 1024;
		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, options) case .Ok(let atlas));
		defer delete atlas;

		// 'I' is one rectangle: four outer corners and nothing else.
		Test.Assert(atlas.TryGetRegion(atlas.GlyphFor(Cp('I')), let region));
		let pixels = atlas.PixelData;
		let width = (int)atlas.Width;
		int medianInside = 0, alphaInside = 0, agree = 0, medianGrown = 0, alphaGrown = 0;
		// 0.5 is the edge; 0.15 is 1.4 texels out with the baker's four texel range.
		let grownAt = (uint8)(0.15f * 255.0f);
		for (int row < region.Height)
		{
			for (int column < region.Width)
			{
				let at = (((int)region.Y + row) * width + ((int)region.X + column)) * 4;
				let r = pixels[at];
				let g = pixels[at + 1];
				let b = pixels[at + 2];
				let a = pixels[at + 3];
				let median = Math.Max(Math.Min(r, g), Math.Min(Math.Max(r, g), b));
				let inMedian = median > 127;
				let inAlpha = a > 127;
				medianInside += inMedian ? 1 : 0;
				alphaInside += inAlpha ? 1 : 0;
				agree += (inMedian == inAlpha) ? 1 : 0;
				medianGrown += (median > grownAt) ? 1 : 0;
				alphaGrown += (a > grownAt) ? 1 : 0;
			}
		}
		let cells = (int)region.Width * (int)region.Height;
		Test.Assert(medianInside > 0);
		// The same glyph: the two edges agree but for antialiasing along the outline.
		Test.Assert(agree >= cells * 98 / 100, scope $"agree {agree} of {cells}");
		// Alpha is a field, not the old constant 255: the cell's margin reads outside.
		Test.Assert(alphaInside < cells / 2, scope $"alpha inside {alphaInside} of {cells}");
		// Grown past the edge, both cover more than the glyph; the round corners cover less.
		Test.Assert(alphaGrown > alphaInside);
		Test.Assert(alphaGrown < medianGrown, scope $"grown: alpha {alphaGrown}, median {medianGrown}");
	}

	/// An effects font bakes a wider field, so an outline or a glow reaches further past the
	/// edge; the cells are padded to half the range so the field is not cut at their edge.
	[Test]
	public static void AWiderDistanceRangeSpreadsTheFieldFurtherAndPadsTheCellsForIt()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;
		let baker = scope DistanceFieldFontAtlasBaker();

		var options = BakeOptions();
		options.DistanceFieldRange = 4.0f;
		Test.Assert(baker.Bake(font, options) case .Ok(let narrow));
		defer delete narrow;
		options.DistanceFieldRange = 12.0f;
		Test.Assert(baker.Bake(font, options) case .Ok(let wide));
		defer delete wide;
		Test.Assert(Abs(narrow.DistanceFieldRange - 4.0f) < 0.001f);
		Test.Assert(Abs(wide.DistanceFieldRange - 12.0f) < 0.001f);

		Test.Assert(narrow.TryGetRegion(narrow.GlyphFor(Cp('I')), let narrowI));
		Test.Assert(wide.TryGetRegion(wide.GlyphFor(Cp('I')), let wideI));
		// Half the range is 6 texels, past the default padding of 4: two more each side.
		Test.Assert(wideI.Width == narrowI.Width + 4, scope $"widths {narrowI.Width} and {wideI.Width}");
		Test.Assert(Abs(wideI.OffsetX - (narrowI.OffsetX - 2.0f)) < 0.001f);

		// Along the middle row, from the stem out, alpha falls a third as fast: the texels still
		// reading above zero past the edge are about three times as many.
		int Reach(IFontAtlas atlas, AtlasRegion region)
		{
			let pixels = atlas.PixelData;
			let row = (int)region.Y + (int)region.Height / 2;
			int count = 0;
			for (int column < region.Width)
			{
				let a = pixels[(row * (int)atlas.Width + ((int)region.X + column)) * 4 + 3];
				if ((a > 0) && (a < 128))
					count++;
			}
			return count;
		}
		let narrowReach = Reach(narrow, narrowI);
		let wideReach = Reach(wide, wideI);
		Test.Assert(wideReach >= narrowReach * 5 / 2, scope $"outside texels reading the field: {narrowReach} and {wideReach}");
	}

	/// The generation fans out across workers, so the pack order and every baked byte have
	/// to be scheduling independent. Two bakes of the same font must agree exactly.
	[Test]
	public static void BakingIsDeterministic()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, BakeOptions()) case .Ok(let first));
		defer delete first;
		Test.Assert(baker.Bake(font, BakeOptions()) case .Ok(let second));
		defer delete second;

		Test.Assert(first.Width == second.Width);
		Test.Assert(first.Height == second.Height);

		// Every region in the same place.
		for (int32 codepoint = 32; codepoint <= 126; codepoint++)
		{
			Test.Assert(first.GlyphFor(codepoint) == second.GlyphFor(codepoint));
			let hasFirst = first.TryGetRegion(first.GlyphFor(codepoint), let a);
			let hasSecond = second.TryGetRegion(second.GlyphFor(codepoint), let b);
			Test.Assert(hasFirst == hasSecond, scope $"codepoint {codepoint} baked in only one run");
			if (!hasFirst)
				continue;
			Test.Assert((a.X == b.X) && (a.Y == b.Y), scope $"codepoint {codepoint} packed elsewhere");
			Test.Assert((a.Width == b.Width) && (a.Height == b.Height));
			Test.Assert(a.AdvanceX == b.AdvanceX);
		}

		// And every byte the same.
		let firstPixels = first.PixelData;
		let secondPixels = second.PixelData;
		Test.Assert(firstPixels.Length == secondPixels.Length);
		Test.Assert(Internal.MemCmp(firstPixels.Ptr, secondPixels.Ptr, firstPixels.Length) == 0,
			"the two bakes differ byte for byte");
	}

	[Test]
	public static void TheAtlasCarriesItsRangeAndAWhiteTexel()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, BakeOptions()) case .Ok(let atlas));
		defer delete atlas;

		// The shader divides by the range to recover a screen-space edge, so it has to
		// travel with the pixels rather than being assumed.
		Test.Assert(atlas.DistanceFieldRange > 0);
		Test.Assert(atlas.Mode == .DistanceField);
		Test.Assert(atlas.PixelData.Length == (int)atlas.Width * (int)atlas.Height * 4,
			"RGBA8, four bytes per texel");

		let uv = atlas.WhitePixelUV;
		Test.Assert((uv.X > 0) && (uv.X < 1));
		Test.Assert((uv.Y > 0) && (uv.Y < 1));

		let x = (int)(uv.X * atlas.Width);
		let y = (int)(uv.Y * atlas.Height);
		let index = (y * (int)atlas.Width + x) * 4;
		let pixels = atlas.PixelData;
		Test.Assert(pixels[index + 0] == 255, "and it is solid on every channel");
		Test.Assert(pixels[index + 1] == 255);
		Test.Assert(pixels[index + 2] == 255);
		Test.Assert(pixels[index + 3] == 255);
	}

	/// An atlas too small for a single cell has nowhere to pack, and must say so rather than
	/// returning an empty atlas that every later lookup misses on. It is a packing failure: the
	/// font has glyphs, the atlas has no room for them.
	[Test]
	public static void AnAtlasWithNoRoomIsRefused()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		var options = BakeOptions();
		options.AtlasWidth = 8;
		options.AtlasHeight = 8;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, options) case .Err(let error));
		Test.Assert(error == .AtlasPackingFailed);
	}

	/// The range is in SHAPE units, not pixels. It is the pixel spread divided by the scale
	/// that takes font units to pixels, and getting that wrong leaves the interior correct
	/// while collapsing the soft edge the shader antialiases with, so only the width of the
	/// transition band shows it.
	[Test]
	public static void TheFieldHasASoftEdgeOfAboutTheRequestedRange()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, BakeOptions()) case .Ok(let atlas));
		defer delete atlas;

		let ink = InkStats.Analyze(atlas, Cp('F'));
		let band = InkStats.CountTransitionTexels(atlas, Cp('F'));
		Test.Assert(ink.Total > 0);

		// The band traces the glyph's outline a few texels thick, so it is a substantial
		// share of the ink. A range in the wrong units makes the field step from outside to
		// inside almost at once and the band all but disappears.
		Test.Assert(band > (ink.Total / 4),
			scope $"only {band} transition texels against {ink.Total} inside, so the edge is too hard");

		// And it does not swallow the cell either, which is what too WIDE a range would do.
		Test.Assert(band < (ink.CellWidth * ink.CellHeight),
			scope $"{band} transition texels fills the whole {ink.CellWidth}x{ink.CellHeight} cell");
	}

	/// Every glyph sits CENTRED in its cell, inset by the padding plus the one texel of
	/// safety. The projection is what puts it there, and a projection that is off by even a
	/// few texels leaves the glyph legible but mis-registered against its own region.
	[Test]
	public static void EachGlyphIsRegisteredInsideItsCell()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		var options = BakeOptions();
		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, options) case .Ok(let atlas));
		defer delete atlas;

		// The cell is the glyph plus `padding` on each side plus one texel of safety, so the
		// ink starts about that far in and ends about that far from the far edge.
		let margin = (int32)options.Padding + 1;

		for (let codepoint in int32[](Cp('F'), Cp('o'), Cp('g'), Cp('M'), Cp('1')))
		{
			let ink = InkStats.Analyze(atlas, codepoint);
			Test.Assert(ink.Total > 0, scope $"'{(char8)codepoint}' baked nothing");

			// One texel of slack each way: the field's own falloff can light a texel just
			// outside the outline.
			Test.Assert(ink.MinRow >= (margin - 1),
				scope $"'{(char8)codepoint}' ink starts at row {ink.MinRow}, expected about {margin}");
			Test.Assert(ink.MaxRow <= (ink.CellHeight - margin),
				scope $"'{(char8)codepoint}' ink ends at row {ink.MaxRow} of {ink.CellHeight}");

			// Horizontally too. The two translates are computed separately, so a mistake in
			// one of them is invisible to a check on the other axis alone.
			Test.Assert(ink.MinColumn >= (margin - 1),
				scope $"'{(char8)codepoint}' ink starts at column {ink.MinColumn}, expected about {margin}");
			Test.Assert(ink.MaxColumn <= (ink.CellWidth - margin),
				scope $"'{(char8)codepoint}' ink ends at column {ink.MaxColumn} of {ink.CellWidth}");
		}
	}

	/// The region's offsets place the cell against the baseline, and they have to account for
	/// the margin the cell added around the glyph. Dropping it draws every glyph a few pixels
	/// off, consistently, which looks like a font that simply sits wrong.
	[Test]
	public static void TheRegionOffsetsAccountForTheCellMargin()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		var options = BakeOptions();
		options.PixelHeight = font.PixelHeight; // so the font's own metrics are comparable
		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, options) case .Ok(let atlas));
		defer delete atlas;

		let margin = (float)options.Padding + 1.0f;

		for (let codepoint in int32[](Cp('F'), Cp('o'), Cp('g')))
		{
			Test.Assert(atlas.TryGetRegion(atlas.GlyphFor(codepoint), let region));
			let bounds = font.GetGlyphInfo(codepoint).BoundingBox;

			// The cell's top left is the glyph's own bounding box pushed out by the margin.
			Test.Assert(Abs(region.OffsetX - (bounds.X - margin)) < 1.0f,
				scope $"'{(char8)codepoint}' offsetX {region.OffsetX}, expected about {bounds.X - margin}");
			Test.Assert(Abs(region.OffsetY - (bounds.Y - margin)) < 1.0f,
				scope $"'{(char8)codepoint}' offsetY {region.OffsetY}, expected about {bounds.Y - margin}");

			// And the cell is the glyph plus a margin on each side.
			Test.Assert(Abs((float)region.Width - (bounds.Width + margin * 2)) < 1.5f);
			Test.Assert(Abs((float)region.Height - (bounds.Height + margin * 2)) < 1.5f);
		}
	}

	/// Cells are packed with a gutter between them. The atlas starts zeroed, which reads as
	/// outside, so the gutter is what stops bilinear sampling at a cell's edge from pulling
	/// in the neighbour and showing as flickering seams under magnification.
	[Test]
	public static void PackedCellsNeverTouch()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		var options = BakeOptions();
		options.FirstCodepoint = 32;
		options.LastCodepoint = 126;

		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, options) case .Ok(let atlas));
		defer delete atlas;

		// The separation is stated HERE rather than read from RowPacker.CellGutter: a test
		// that took its expectation from the constant it is checking would follow that
		// constant to zero and still pass.
		const int32 cRequiredGap = 2;

		let regions = scope List<AtlasRegion>();
		for (int32 codepoint = options.FirstCodepoint; codepoint <= options.LastCodepoint; codepoint++)
		{
			if (atlas.TryGetRegion(atlas.GlyphFor(codepoint), let region) && !region.IsEmpty)
				regions.Add(region);
		}
		Test.Assert(regions.Count > 50, scope $"only {regions.Count} cells to compare");

		for (int i < regions.Count)
		{
			for (int j = i + 1; j < regions.Count; j++)
			{
				let a = regions[i];
				let b = regions[j];

				// Grown by the gutter, the two must still not overlap. That is the same as
				// saying there is at least a gutter's worth of space between them.
				let separated =
					((int32)a.X + (int32)a.Width + cRequiredGap <= (int32)b.X)
					|| ((int32)b.X + (int32)b.Width + cRequiredGap <= (int32)a.X)
					|| ((int32)a.Y + (int32)a.Height + cRequiredGap <= (int32)b.Y)
					|| ((int32)b.Y + (int32)b.Height + cRequiredGap <= (int32)a.Y);

				Test.Assert(separated,
					scope $"cells ({a.X},{a.Y},{a.Width}x{a.Height}) and ({b.X},{b.Y},{b.Width}x{b.Height}) crowd each other");
			}
		}
	}

	/// The asset's atlas size is a maximum. A Latin set at 48 px fills a fraction of 1024 x
	/// 1024, and every texel of the atlas ships in the cooked font, so the baker crops to what
	/// it packs.
	[Test]
	public static void TheAtlasIsSizedToItsGlyphsEveryGlyphInsideItAndNoneOverlapping()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;

		var options = BakeOptions();
		options.FirstCodepoint = 32;
		options.LastCodepoint = 255;
		let baker = scope DistanceFieldFontAtlasBaker();
		Test.Assert(baker.Bake(font, options) case .Ok(let atlas));
		defer delete atlas;

		let w = atlas.Width;
		let h = atlas.Height;
		Test.Assert((w <= options.AtlasWidth) && (h <= options.AtlasHeight));
		Test.Assert((uint64)w * h * 2 <= (uint64)options.AtlasWidth * options.AtlasHeight, scope $"{w} x {h}");
		Test.Assert((w % 4 == 0) && (h % 4 == 0), "block compressible later");
		Test.Assert(atlas.PixelData.Length == (int)w * (int)h * 4);

		// Every printable ASCII glyph with an outline is in the atlas (none dropped), and no
		// two glyphs share a texel.
		let drawn = scope List<AtlasRegion>();
		for (int32 cp = options.FirstCodepoint; cp <= options.LastCodepoint; cp++)
		{
			let has = atlas.TryGetRegion(atlas.GlyphFor(cp), let r);
			if ((cp >= 33) && (cp <= 126))
				Test.Assert(has, scope $"codepoint {cp}");
			if (!has || r.IsEmpty)
				continue;
			Test.Assert(((uint32)r.X + r.Width <= w) && ((uint32)r.Y + r.Height <= h));
			drawn.Add(r);
		}
		Test.Assert(drawn.Count > 90);
		int overlaps = 0;
		for (int i < drawn.Count)
		{
			for (int j = i + 1; j < drawn.Count; j++)
			{
				let a = drawn[i];
				let b = drawn[j];
				if ((a.X < b.X + b.Width) && (b.X < a.X + a.Width) && (a.Y < b.Y + b.Height) && (b.Y < a.Y + a.Height))
					overlaps++;
			}
		}
		Test.Assert(overlaps == 0);

		// The white texel solid colour draws sample is white, in its own cell clear of every
		// glyph.
		let uv = atlas.WhitePixelUV;
		let wx = (uint32)(uv.X * (float)w);
		let wy = (uint32)(uv.Y * (float)h);
		Test.Assert((wx < w) && (wy < h));
		let at = ((int)wy * (int)w + (int)wx) * 4;
		let pixels = atlas.PixelData;
		Test.Assert((pixels[at] == 255) && (pixels[at + 1] == 255) && (pixels[at + 2] == 255) && (pixels[at + 3] == 255));
		for (let r in drawn)
			Test.Assert(!((wx >= r.X) && (wx < (uint32)r.X + r.Width) && (wy >= r.Y) && (wy < (uint32)r.Y + r.Height)));
	}

	/// Dropping a glyph draws that character as nothing, with no word why; the cook must say so.
	[Test]
	public static void GlyphsThatCannotFitTheMaximumFailTheBakeInsteadOfVanishing()
	{
		let font = TestFont.Load();
		Test.Assert(font != null);
		defer delete font;
		let baker = scope DistanceFieldFontAtlasBaker();

		var tooSmall = BakeOptions();
		tooSmall.FirstCodepoint = 32;
		tooSmall.LastCodepoint = 126;
		tooSmall.AtlasWidth = 128; // room for a handful of 48 px cells
		tooSmall.AtlasHeight = 128;
		Test.Assert(baker.Bake(font, tooSmall) case .Err(.AtlasPackingFailed));

		var tooNarrow = tooSmall;
		tooNarrow.AtlasWidth = 16; // narrower than one cell
		tooNarrow.AtlasHeight = 4096;
		Test.Assert(baker.Bake(font, tooNarrow) case .Err(.AtlasPackingFailed));
	}

	/// A stem and an arch drawn as one contour that doubles back on itself where they meet, as a
	/// font's r or n can be. Its little loop is filled by the nonzero rule, as the coverage bake
	/// fills it, but the generators' overlap handling covers separate contours only: without the
	/// scanline sign pass the field decodes specks of outside inside the glyph.
	[Test]
	public static void AContourThatCrossesItselfDecodesInsideWhereItsOutlineFills()
	{
		double[11][2] points = .(.(0, 0), .(0, 500), .(200, 500), .(200, 440), .(180, 446), .(190, 455),
			.(250, 500), .(420, 500), .(420, 320), .(220, 320), .(220, 0));
		let count = points.Count;

		let shape = msdf_shape_create();
		defer msdf_shape_destroy(shape);
		let contour = msdf_shape_add_contour(shape);
		for (int i < count)
		{
			let a = points[i];
			let b = points[(i + 1) % count];
			msdf_contour_add_linear_edge(contour, a[0], a[1], b[0], b[1], .White);
		}

		// 52 pixels to a 1000 unit em, a 4 pixel range, and the range's margin round the outline.
		let scale = 52.0 / 1000.0;
		let range = 4.0;
		let margin = (range + 1.0) / scale;
		let width = (int32)(420.0 * scale + 2.0 * (range + 1.0)) + 1;
		let height = (int32)(500.0 * scale + 2.0 * (range + 1.0)) + 1;
		let rgba = scope List<uint8>();
		rgba.Resize(width * height * 4);
		Test.Assert(DistanceFieldFontAtlasBaker.GenerateShape(shape, width, height, scale, range, margin, margin, rgba));

		// The outline's own nonzero fill at a pixel's centre: its winding number, from the edges a
		// ray to the right crosses. Rows are top-down, the outline Y up.
		bool Filled(int x, int row)
		{
			let px = ((double)x + 0.5) / scale - margin;
			let py = ((double)(height - 1 - row) + 0.5) / scale - margin;
			int winding = 0;
			for (int i < count)
			{
				let a = points[i];
				let b = points[(i + 1) % count];
				if ((a[1] <= py) != (b[1] <= py))
				{
					let crossX = a[0] + (py - a[1]) * (b[0] - a[0]) / (b[1] - a[1]);
					if (crossX > px)
						winding += (b[1] > a[1]) ? 1 : -1;
				}
			}
			return winding != 0;
		}

		// Every pixel whose neighbours all agree with it (so not on an edge, where the field and
		// the fill may round either way) decodes as the outline fills it.
		int specks = 0;
		int insidePixels = 0;
		for (int row = 1; row < height - 1; row++)
		{
			for (int x = 1; x < width - 1; x++)
			{
				let inside = Filled(x, row);
				bool edge = false;
				for (int dy = -1; dy <= 1; dy++)
				{
					for (int dx = -1; dx <= 1; dx++)
						edge = edge || (Filled(x + dx, row + dy) != inside);
				}
				if (edge)
					continue;
				let index = (row * width + x) * 4;
				let r = rgba[index];
				let g = rgba[index + 1];
				let b = rgba[index + 2];
				let median = Math.Max(Math.Min(r, g), Math.Min(Math.Max(r, g), b));
				insidePixels += inside ? 1 : 0;
				specks += ((median > 127) != inside) ? 1 : 0;
			}
		}
		Test.Assert(insidePixels > 100, scope $"{insidePixels} inside");
		Test.Assert(specks == 0, scope $"{specks} specks");
	}
}
