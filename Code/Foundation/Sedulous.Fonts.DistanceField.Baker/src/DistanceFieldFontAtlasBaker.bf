using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Fonts;
using Sedulous.Fonts.TrueType;
using stb_truetype;
using msdfgen_Beef;

namespace Sedulous.Fonts.DistanceField.Baker;

/// Bakes a multi-channel distance field atlas from a TrueType font, through msdfgen.
///
/// This is the tooling half: it links msdfgen and stb_truetype, and what it produces is a
/// DistanceFieldFontAtlas that a packaged game loads without either. The result is
/// resolution independent, which is the whole reason to pay for it: one bake renders
/// crisply at any size, where a coverage atlas is sharp only near the size it was baked at.
class DistanceFieldFontAtlasBaker : IFontAtlasBaker
{
	/// The spread, in pixels of the baked cell. Four is msdfgen's usual working value: wide
	/// enough for the shader to antialias and to carry a small outline or glow, narrow
	/// enough that neighbouring strokes do not overwrite each other's field.
	private const double cDefaultPixelRange = 4.0;

	/// The solid block for solid colour draws, packed as a cell like any glyph.
	private const uint32 cWhiteBlockSize = 2;

	private static StringView[3] sExtensions = .(".ttf", ".otf", ".ttc");

	public override Span<StringView> SupportedExtensions => .(&sExtensions[0], 3);

	public override bool SupportsExtension(StringView fileExtension)
		=> TrueTypeCommon.IsSupportedExtension(fileExtension);

	/// Always false in the one-argument form: without the options there is no atlas mode to
	/// check, and claiming a font here would take every coverage bake as well.
	public override bool CanBake(IFont font) => false;

	public override bool CanBake(IFont font, FontLoadOptions options)
	{
		return (font != null)
			&& (font.BackendTypeId == TrueTypeCommon.BackendTypeId)
			&& (options.AtlasMode == .DistanceField);
	}

	public override Result<IFontAtlas, FontLoadResult> Bake(IFont font, FontLoadOptions options)
	{
		if (!CanBake(font, options))
			return .Err(.UnsupportedFormat);

		let source = (TrueTypeFont)font;
		let rawData = source.RawData;
		if (rawData == null)
			return .Err(.InvalidFormat);

		// Its OWN stbtt_fontinfo rather than the font's: this reads metrics at the bake's
		// pixel height, which need not be the height the font was parsed at.
		stbtt_fontinfo info = default;
		if (stbtt_InitFont(&info, rawData, stbtt_GetFontOffsetForIndex(rawData, 0)) == 0)
			return .Err(.InvalidFormat);

		// The em scale, the same as the font's: the atlas's metrics are read back against it.
		let scale = stbtt_ScaleForMappingEmToPixels(&info, options.PixelHeight);

		let pixelRange = (options.DistanceFieldRange > 0.0f) ? (double)options.DistanceFieldRange : cDefaultPixelRange;
		let atlas = new DistanceFieldFontAtlas();
		atlas.SetPixelRange((float)pixelRange);

		// What the registered shaper's substitutions reach from the range, baked beside it.
		let reachable = scope List<int32>();
		TextShaperFactory.ReachableGlyphs(font, options, reachable);
		let work = scope List<GlyphWork>();
		MeasureGlyphs(&info, scale, options, pixelRange, reachable, atlas, work);

		// Pack the glyph cells and, last, the white block, at the width that needs the least
		// atlas; the asset's atlas size is the most it may take. A glyph that cannot fit fails
		// the bake: dropping it would draw that character as nothing, with no word why.
		let cells = scope List<(uint32 Width, uint32 Height)>();
		for (let item in work)
			cells.Add(((uint32)item.CellWidth, (uint32)item.CellHeight));
		cells.Add((cWhiteBlockSize, cWhiteBlockSize));
		if (!AtlasSizing.ChooseWidth(cells, options.AtlasWidth, options.AtlasHeight, let packWidth))
		{
			delete atlas;
			return .Err(.AtlasPackingFailed);
		}
		let positions = scope List<(uint32 X, uint32 Y)>();
		AtlasSizing.PackAll(cells, packWidth, options.AtlasHeight, positions, let atlasWidth, let atlasHeight);
		for (int i < work.Count)
		{
			var item = ref work[i];
			item.PackX = positions[i].X;
			item.PackY = positions[i].Y;
			item.Region.X = (uint16)positions[i].X;
			item.Region.Y = (uint16)positions[i].Y;
		}
		let whiteAt = positions.Back;

		// Zeroed: fully outside every glyph.
		let pixels = new List<uint8>();
		pixels.Resize((int)atlasWidth * (int)atlasHeight * 4);
		if (!pixels.IsEmpty)
			Internal.MemSet(pixels.Ptr, 0, pixels.Count);

		GenerateFields(rawData, source.RawDataSize, scale, pixelRange, atlasWidth, work, pixels);

		// Sequential again: only the cells that actually generated get a region, because a
		// region pointing at a cell whose field failed would draw blank texels rather than
		// fall back to nothing. No glyph in a well formed font reaches this, so it is
		// defensive: the tests cannot reach it either, and it is kept for malformed input.
		bool anyGlyphs = false;
		for (let item in work)
		{
			if (!item.Generated)
				continue;
			atlas.SetRegion(item.Glyph, item.Region);
			anyGlyphs = true;
		}

		if (!anyGlyphs)
		{
			delete atlas;
			delete pixels;
			return .Err(.NoGlyphsFound);
		}

		WriteWhiteBlock(whiteAt.X, whiteAt.Y, atlasWidth, atlasHeight, pixels, atlas);
		atlas.SetPixels(atlasWidth, atlasHeight, pixels);
		return .Ok(atlas);
	}

	/// Sequential: measures every glyph and the cell it needs. Where each cell goes is decided
	/// after, once every cell is known.
	private void MeasureGlyphs(stbtt_fontinfo* info, float scale, FontLoadOptions options,
		double pixelRange, List<int32> reachable, DistanceFieldFontAtlas atlas, List<GlyphWork> outWork)
	{
		// The cell holds the field's reach past the glyph's box (half the range), so an effect
		// drawn out to it is not cut at the cell's edge.
		let padding = Math.Max((int32)options.Padding, (int32)Math.Ceiling(pixelRange * 0.5));

		// The glyphs the range maps to, each once, keyed by glyph index; the range's codepoints
		// map to them for unshaped text.
		let glyphs = scope List<int32>();
		for (int32 codepoint = options.FirstCodepoint; codepoint <= options.LastCodepoint; codepoint++)
		{
			let glyphIndex = stbtt_FindGlyphIndex(info, codepoint);
			if (glyphIndex <= 0)
				continue;
			atlas.SetGlyphFor(codepoint, glyphIndex);
			if (!glyphs.Contains(glyphIndex))
				glyphs.Add(glyphIndex);
		}
		for (let glyphIndex in reachable)
		{
			if ((glyphIndex > 0) && (glyphIndex < info.numGlyphs) && !glyphs.Contains(glyphIndex))
				glyphs.Add(glyphIndex);
		}

		for (let glyphIndex in glyphs)
		{
			int32 boxX0 = 0, boxY0 = 0, boxX1 = 0, boxY1 = 0;
			if (stbtt_GetGlyphBox(info, glyphIndex, &boxX0, &boxY0, &boxX1, &boxY1) == 0)
			{
				AddAdvanceOnly(info, scale, glyphIndex, atlas);
				continue;
			}

			int32 pixelX0 = 0, pixelY0 = 0, pixelX1 = 0, pixelY1 = 0;
			stbtt_GetGlyphBitmapBox(info, glyphIndex, scale, scale,
				&pixelX0, &pixelY0, &pixelX1, &pixelY1);

			let glyphWidth = pixelX1 - pixelX0;
			let glyphHeight = pixelY1 - pixelY0;
			if ((glyphWidth <= 0) || (glyphHeight <= 0))
			{
				AddAdvanceOnly(info, scale, glyphIndex, atlas);
				continue;
			}

			// The cell is the glyph plus the padding on each side, plus one texel of safety
			// so the field has somewhere to fall off before the cell edge.
			let cellWidth = glyphWidth + padding * 2 + 2;
			let cellHeight = glyphHeight + padding * 2 + 2;

			int32 advanceWidth = 0, leftSideBearing = 0;
			stbtt_GetGlyphHMetrics(info, glyphIndex, &advanceWidth, &leftSideBearing);

			let scaleAsDouble = (double)scale;

			var item = GlyphWork();
			item.Glyph = glyphIndex;
			item.CellWidth = cellWidth;
			item.CellHeight = cellHeight;
			// Map the glyph's bounding box corner onto the cell's inner corner. msdfgen
			// projects as scale * (coord + translate), so the translate is in font units and
			// is applied BEFORE the scale, hence the division.
			item.TranslateX = (double)(padding + 1) / scaleAsDouble - (double)boxX0;
			item.TranslateY = (double)(padding + 1) / scaleAsDouble - (double)boxY0;
			// The offsets are the cell's top left relative to the cursor on the baseline, in
			// the Y-down space the draw path works in.
			// Placed (X, Y) once every cell has been measured.
			item.Region = .(0, 0, (uint16)cellWidth, (uint16)cellHeight,
				(float)(pixelX0 - padding - 1), (float)(pixelY0 - padding - 1),
				(float)advanceWidth * scale);
			outWork.Add(item);
		}
	}

	/// A glyph with no outline, a space above all, still carries an advance.
	///
	/// Recording an advance-only region is what keeps the cursor-walking draw paths from
	/// rendering "hello world" as "helloworld". The coverage baker records the same for a
	/// blank glyph its packer gave only an advance; here a shape with no contours simply
	/// produces no cell.
	private void AddAdvanceOnly(stbtt_fontinfo* info, float scale, int32 glyphIndex,
		DistanceFieldFontAtlas atlas)
	{
		int32 advanceWidth = 0, leftSideBearing = 0;
		stbtt_GetGlyphHMetrics(info, glyphIndex, &advanceWidth, &leftSideBearing);
		atlas.SetRegion(glyphIndex, .(0, 0, 0, 0, 0, 0, (float)advanceWidth * scale));
	}

	/// Parallel: every glyph's field, blitted into its own cell.
	///
	/// Safe to fan out because the packing already happened: the cells were placed with a
	/// gutter between them, so no two workers write the same byte, and each worker parses
	/// the font itself rather than sharing one stbtt_fontinfo.
	private void GenerateFields(uint8* rawData, int rawDataSize, float scale, double pixelRange, uint32 atlasWidth,
		List<GlyphWork> work, List<uint8> pixels)
	{
		if (work.IsEmpty)
			return;

		let jobs = scope JobSystem();
		jobs.ParallelFor((int32)work.Count, scope [&] (index) =>
		{
			var item = work[index];
			let cellPixels = scope List<uint8>();
			cellPixels.Resize(item.CellWidth * item.CellHeight * 4);
			Internal.MemSet(cellPixels.Ptr, 0, cellPixels.Count);

			if (GenerateGlyph(rawData, item.Glyph, item.CellWidth, item.CellHeight,
				(double)scale, pixelRange, item.TranslateX, item.TranslateY, cellPixels))
			{
				for (int row < item.CellHeight)
				{
					let sourceOffset = row * item.CellWidth * 4;
					let targetOffset = ((int)(item.PackY + (uint32)row) * (int)atlasWidth
						+ (int)item.PackX) * 4;
					Internal.MemCpy(pixels.Ptr + targetOffset, cellPixels.Ptr + sourceOffset,
						item.CellWidth * 4);
				}
				item.Generated = true;
				work[index] = item;
			}
		}, 1);
	}

	/// One glyph's field, written as RGBA8 into `outPixels`. `glyphIndex` is the font's glyph
	/// index, what atlases key by.
	private static bool GenerateGlyph(uint8* rawData, int32 glyphIndex, int32 width, int32 height,
		double scale, double pixelRange, double translateX, double translateY, List<uint8> outPixels)
	{
		// Its own parse per call, so this is stateless and safe to run on any worker.
		stbtt_fontinfo info = default;
		if (stbtt_InitFont(&info, rawData, stbtt_GetFontOffsetForIndex(rawData, 0)) == 0)
			return false;

		if ((glyphIndex <= 0) || (glyphIndex >= info.numGlyphs))
			return false;

		let shape = msdf_shape_create();
		defer msdf_shape_destroy(shape);

		if (!GlyphShape.Build(&info, glyphIndex, shape))
			return false;
		return GenerateShape(shape, width, height, scale, pixelRange, translateX, translateY, outPixels);
	}

	/// The field of an outline already built into `shape` (font units, Y up), written as RGBA8
	/// rows, top-down, into `outPixels`: what GenerateGlyph does once it has the glyph's shape.
	internal static bool GenerateShape(msdf_Shape shape, int32 width, int32 height, double scale,
		double pixelRange, double translateX, double translateY, List<uint8> outPixels)
	{
		// The outline is Y-up in its native winding, which is what msdfgen expects: setting
		// the inverse flag here would swap inside for outside and fill the whole cell.
		msdf_shape_set_inverse_y_axis(shape, 0);
		msdf_shape_normalize(shape);
		msdf_edge_coloring_by_distance(shape, 3.0, 0);

		// MTSDF: the multi-channel field in RGB, sharp corners for the glyph itself, and the true
		// signed distance in alpha, round off the edge: what outlines, glows and soft shadows
		// read, where the median of three channels would keep corners square.
		let bitmap = msdf_bitmap_create(width, height, 4);
		defer msdf_bitmap_destroy(bitmap);

		// The range is in SHAPE units, not pixels, so the pixel spread is divided by the
		// scale that takes shape units to pixels.
		let shapeRange = pixelRange / scale;
		var transform = msdf_Transform(scale, scale, translateX, translateY, shapeRange);
		// The generators' overlap handling covers separate contours only, so a contour that
		// crosses itself (a rounded font's r or n can) leaves specks of the wrong sign. The field
		// is generated with no error correction, a scanline pass then sets each pixel's sign from
		// the outline's nonzero fill, as the coverage bake fills it, and error correction runs
		// last, over the corrected field.
		var generate = msdf_Config.Default;
		generate.ErrorCorrectionMode = .Disabled;
		if (msdf_generate_mtsdf(bitmap, shape, &transform, &generate) == 0)
			return false;
		if (msdf_distance_sign_correction(bitmap, shape, &transform, .NonZero) == 0)
			return false;
		var correct = msdf_Config.Default;
		correct.DistanceCheckMode = .Never;
		if (msdf_error_correction(bitmap, shape, &transform, &correct) == 0)
			return false;

		let data = msdf_bitmap_data(bitmap);
		if (data == null)
			return false;

		// msdfgen's bitmap is Y-up, with row zero at the BOTTOM. The atlas and the draw path
		// are top-down, so the rows are flipped on the way out. This is also what lands a
		// descender near the bottom of its cell instead of clipping it off the top.
		for (int32 y < height)
		{
			let sourceRow = height - 1 - y;
			for (int32 x < width)
			{
				let source = (sourceRow * width + x) * 4;
				let target = (y * width + x) * 4;
				outPixels[target + 0] = ToByte(data[source + 0]);
				outPixels[target + 1] = ToByte(data[source + 1]);
				outPixels[target + 2] = ToByte(data[source + 2]);
				outPixels[target + 3] = ToByte(data[source + 3]); // the true distance
			}
		}
		return true;
	}

	/// msdfgen works in floats around 0.5 for the edge, and can run outside zero to one.
	private static uint8 ToByte(float value)
	{
		let scaled = value * 255.0f + 0.5f;
		if (scaled <= 0)
			return 0;
		if (scaled >= 255.0f)
			return 255;
		return (uint8)scaled;
	}

	/// A two by two solid block in the cell packed for it, for solid fills.
	///
	/// The vector renderer draws untextured geometry by sampling this rather than binding a
	/// second texture, so it has to survive into every atlas. Two by two, sampled at the
	/// centre, so bilinear filtering cannot pull in a neighbouring texel.
	private void WriteWhiteBlock(uint32 blockX, uint32 blockY, uint32 atlasWidth, uint32 atlasHeight,
		List<uint8> pixels, DistanceFieldFontAtlas atlas)
	{
		for (uint32 dy < cWhiteBlockSize)
		{
			for (uint32 dx < cWhiteBlockSize)
			{
				let index = ((int)(blockY + dy) * (int)atlasWidth + (int)(blockX + dx)) * 4;
				pixels[index + 0] = 255;
				pixels[index + 1] = 255;
				pixels[index + 2] = 255;
				pixels[index + 3] = 255;
			}
		}

		atlas.SetWhitePixelUV(((float)blockX + 0.5f) / (float)atlasWidth,
			((float)blockY + 0.5f) / (float)atlasHeight);
	}
}
