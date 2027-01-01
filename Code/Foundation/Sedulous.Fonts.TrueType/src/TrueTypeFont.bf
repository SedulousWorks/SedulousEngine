using System;
using System.Collections;
using stb_truetype;
using Sedulous.Fonts;

namespace Sedulous.Fonts.TrueType;

/// An IFont over a parsed TrueType, OpenType or collection file.
///
/// OWNS the font bytes for its whole life: stb_truetype does not copy them, it points into
/// them, so every metric read afterwards reads that buffer. Freeing it early is a
/// use after free that only shows up on the next glyph asked for.
class TrueTypeFont : IFont
{
	private String mFamilyName = new .() ~ delete _;
	private FontMetrics mMetrics = .Default();
	private float mPixelHeight;
	private List<uint8> mFontData = new .() ~ delete _;
	private stbtt_fontinfo mFontInfo;
	/// Font units to pixels at this size.
	private float mScale;
	/// Glyph lookup walks the font's tables, so a measured string would pay for it once per
	/// character per frame.
	private Dictionary<int32, GlyphInfo> mGlyphCache = new .() ~ delete _;

	/// TAKES the bytes. The caller must not free or touch them afterwards.
	public FontLoadResult Initialize(List<uint8> fontData, float pixelHeight)
	{
		delete mFontData;
		mFontData = fontData;
		mPixelHeight = pixelHeight;

		if (mFontData.IsEmpty)
			return .InvalidFormat;

		// stb_truetype trusts every offset in the file: the header, the table directory and
		// each table's place must be inside the bytes before it reads any of them. A
		// collection holds several fonts; the first is the one meant.
		uint32 offset = 0;
		if (!SfntDirectoryFits(.(mFontData.Ptr, mFontData.Count), out offset))
			return .InvalidFormat;

		if (stb_truetype.stbtt_InitFont(&mFontInfo, mFontData.Ptr, (int32)offset) == 0)
			return .CorruptedData;

		// The size is the em square, as CSS's font-size is: ascent plus descent is the font's own
		// business and runs past the em in most fonts, so scaling that to the size drew text small.
		mScale = stb_truetype.stbtt_ScaleForMappingEmToPixels(&mFontInfo, pixelHeight);

		int32 ascent = 0, descent = 0, lineGap = 0;
		stb_truetype.stbtt_GetFontVMetrics(&mFontInfo, &ascent, &descent, &lineGap);
		mMetrics = .(ascent * mScale, descent * mScale, lineGap * mScale, pixelHeight, mScale);

		ExtractFamilyName();
		return .Success;
	}

	/// Whether `data` holds an sfnt font (TrueType or OpenType, or the first font of a
	/// collection) whose header and table directory fit, with every table inside the data;
	/// `fontOffset` is where that font starts. Offsets within the tables (glyph locations
	/// and the like) are stb_truetype's to read and are not checked here.
	public static bool SfntDirectoryFits(Span<uint8> data, out uint32 fontOffset)
	{
		fontOffset = 0;
		let size = (uint64)data.Length;
		if (size < 12)
			return false;

		uint32 ReadBE32(uint64 at)
		{
			let i = (int)at;
			return ((uint32)data[i] << 24) | ((uint32)data[i + 1] << 16)
				| ((uint32)data[i + 2] << 8) | (uint32)data[i + 3];
		}

		if ((data[0] == (uint8)'t') && (data[1] == (uint8)'t') && (data[2] == (uint8)'c') && (data[3] == (uint8)'f'))
		{
			// A collection's font count, then its first font's offset.
			if ((size < 16) || (ReadBE32(8) == 0))
				return false;
			fontOffset = ReadBE32(12);
		}
		if ((uint64)fontOffset + 12 > size)
			return false;

		let start = (int)fontOffset;
		let tables = ((uint32)data[start + 4] << 8) | (uint32)data[start + 5];
		let directoryEnd = (uint64)fontOffset + 12 + (uint64)tables * 16;
		if ((tables == 0) || (directoryEnd > size))
			return false;

		for (uint32 t = 0; t < tables; t++)
		{
			let record = (uint64)fontOffset + 12 + (uint64)t * 16;
			let tableOffset = (uint64)ReadBE32(record + 8);
			let tableLength = (uint64)ReadBE32(record + 12);
			if (tableOffset + tableLength > size)
				return false;
		}
		return true;
	}

	/// The raw bytes, for a baker that drives stb's packer or reads the outlines itself.
	/// BORROWED: this font still owns them.
	public uint8* RawData => mFontData.IsEmpty ? null : mFontData.Ptr;
	public int RawDataSize => mFontData.Count;

	/// The parsed font, for a baker that needs to walk glyph outlines.
	public stbtt_fontinfo* FontInfo => &mFontInfo;
	public float Scale => mScale;

	/// One glyph's coverage at the font's pixel height, for drawing text on the CPU (a splash
	/// shown before there is a GPU): `outCoverage` gets width x height bytes (0 to 255), and
	/// (x0, y0) is its top left relative to the pen on the baseline. False for a glyph with
	/// nothing to draw (a space).
	public bool RasterizeGlyph(int32 codepoint, List<uint8> outCoverage, out int32 width, out int32 height, out int32 x0, out int32 y0)
	{
		let glyph = stb_truetype.stbtt_FindGlyphIndex(&mFontInfo, codepoint);
		int32 ix0 = 0, iy0 = 0, ix1 = 0, iy1 = 0;
		stb_truetype.stbtt_GetGlyphBitmapBox(&mFontInfo, glyph, mScale, mScale, &ix0, &iy0, &ix1, &iy1);
		width = ix1 - ix0;
		height = iy1 - iy0;
		x0 = ix0;
		y0 = iy0;
		if ((glyph <= 0) || (width <= 0) || (height <= 0))
			return false;
		outCoverage.Count = width * height;
		stb_truetype.stbtt_MakeGlyphBitmap(&mFontInfo, outCoverage.Ptr, width, height, width, mScale, mScale, glyph);
		return true;
	}

	// ---- IFont ----

	public override uint32 BackendTypeId => TrueTypeCommon.BackendTypeId;
	public override void GetFamilyName(String outName) => outName.Append(mFamilyName);
	/// The bytes it parsed.
	public override Span<uint8> SourceData => mFontData.IsEmpty ? .() : .(mFontData.Ptr, mFontData.Count);
	public override FontMetrics Metrics => mMetrics;
	public override float PixelHeight => mPixelHeight;

	public override GlyphInfo GetGlyphInfo(int32 codepoint)
	{
		if (mGlyphCache.TryGetValue(codepoint, let cached))
			return cached;

		var info = GlyphInfo();
		info.Codepoint = codepoint;
		info.GlyphIndex = stb_truetype.stbtt_FindGlyphIndex(&mFontInfo, codepoint);

		// Index zero is the missing glyph, which has no metrics worth reading.
		if (info.GlyphIndex > 0)
		{
			int32 advanceWidth = 0, leftSideBearing = 0;
			stb_truetype.stbtt_GetGlyphHMetrics(&mFontInfo, info.GlyphIndex, &advanceWidth,
				&leftSideBearing);
			info.AdvanceWidth = advanceWidth * mScale;
			info.LeftSideBearing = leftSideBearing * mScale;

			int32 x0 = 0, y0 = 0, x1 = 0, y1 = 0;
			stb_truetype.stbtt_GetGlyphBitmapBox(&mFontInfo, info.GlyphIndex, mScale, mScale,
				&x0, &y0, &x1, &y1);
			info.BoundingBox = .((float)x0, (float)y0, (float)(x1 - x0), (float)(y1 - y0));
			// A space has an advance and an empty box, which is not the same as a glyph
			// that failed to load.
			info.HasBitmap = ((x1 - x0) > 0) && ((y1 - y0) > 0);
		}

		// Cached whether or not it resolved: a codepoint the font lacks is asked for just
		// as often, and re-walking the tables to fail again costs the same.
		mGlyphCache[codepoint] = info;
		return info;
	}

	public override float GetKerning(int32 firstCodepoint, int32 secondCodepoint)
	{
		let kern = stb_truetype.stbtt_GetCodepointKernAdvance(&mFontInfo, firstCodepoint,
			secondCodepoint);
		return kern * mScale;
	}

	public override bool HasGlyph(int32 codepoint)
		=> stb_truetype.stbtt_FindGlyphIndex(&mFontInfo, codepoint) > 0;

	public override float MeasureString(StringView text)
	{
		float width = 0;
		int32 previous = 0;
		int i = 0;
		while (i < text.Length)
		{
			let codepoint = (int32)DecodeCodepoint(text, ref i);
			if (previous != 0)
				width += GetKerning(previous, codepoint);
			width += GetGlyphInfo(codepoint).AdvanceWidth;
			previous = codepoint;
		}
		return width;
	}

	public override float MeasureString(StringView text, List<GlyphPosition> outPositions)
	{
		outPositions.Clear();

		float x = 0;
		int32 previous = 0;
		int32 index = 0;
		int i = 0;
		while (i < text.Length)
		{
			let codepoint = (int32)DecodeCodepoint(text, ref i);
			let info = GetGlyphInfo(codepoint);
			if (previous != 0)
				x += GetKerning(previous, codepoint);

			var position = GlyphPosition();
			position.Cluster = index;
			position.GlyphId = info.GlyphIndex;
			position.X = x;
			position.Y = 0;
			position.Advance = info.AdvanceWidth;
			position.GlyphInfo = info;
			outPositions.Add(position);

			x += info.AdvanceWidth;
			previous = codepoint;
			index++;
		}
		return x;
	}

	/// Reads the family name from the font's name table.
	///
	/// Tried in order: Microsoft Unicode in English, then Microsoft Unicode in the other
	/// English locales, then Macintosh Roman. A font may carry any subset of those, and one
	/// that carries none still has to be nameable, so there is a placeholder at the end
	/// rather than an empty name.
	private void ExtractFamilyName()
	{
		mFamilyName.Clear();

		const int32 cNameIdFamily = 1;
		const int32 cPlatformMicrosoft = 3;
		const int32 cEncodingUnicodeBmp = 1;
		const int32 cPlatformMacintosh = 1;
		const int32 cEncodingMacRoman = 0;

		if (TryReadUtf16Name(cPlatformMicrosoft, cEncodingUnicodeBmp, 0x0409, cNameIdFamily))
			return;

		// The other English locales, in the order a font is likely to carry them.
		let languages = scope int32[](0x0809, 0x0c09, 0x1009, 0x1409, 0);
		for (let language in languages)
		{
			if (TryReadUtf16Name(cPlatformMicrosoft, cEncodingUnicodeBmp, language, cNameIdFamily))
				return;
		}

		if (TryReadLatin1Name(cPlatformMacintosh, cEncodingMacRoman, 0, cNameIdFamily))
			return;

		mFamilyName.Set("TrueType Font");
	}

	/// Microsoft name records are BIG ENDIAN UTF-16, whatever the host's byte order.
	private bool TryReadUtf16Name(int32 platformId, int32 encodingId, int32 languageId, int32 nameId)
	{
		int32 byteLength = 0;
		let bytes = stb_truetype.stbtt_GetFontNameString(&mFontInfo, &byteLength, platformId,
			encodingId, languageId, nameId);
		if ((bytes == null) || (byteLength <= 0))
			return false;

		mFamilyName.Clear();
		let raw = (uint8*)bytes;
		int i = 0;
		while ((i + 1) < byteLength)
		{
			let codepoint = (uint32)(((uint32)raw[i] << 8) | raw[i + 1]);
			i += 2;
			// Padding nulls appear inside these records; they are not terminators.
			if (codepoint == 0)
				continue;
			// The basic plane only. A lone surrogate passes through as its own unit value
			// rather than being dropped, which keeps a malformed name readable.
			AppendUtf8(mFamilyName, codepoint);
		}
		return !mFamilyName.IsEmpty;
	}

	/// A Macintosh Roman record. Latin-1 and Unicode agree on the first 256 codepoints, so
	/// each byte is its own character.
	private bool TryReadLatin1Name(int32 platformId, int32 encodingId, int32 languageId, int32 nameId)
	{
		int32 byteLength = 0;
		let bytes = stb_truetype.stbtt_GetFontNameString(&mFontInfo, &byteLength, platformId,
			encodingId, languageId, nameId);
		if ((bytes == null) || (byteLength <= 0))
			return false;

		mFamilyName.Clear();
		for (int i < byteLength)
		{
			let b = (uint8)bytes[i];
			if (b == 0)
				continue;
			AppendUtf8(mFamilyName, (uint32)b);
		}
		return !mFamilyName.IsEmpty;
	}

	/// Encodes one basic-plane codepoint as UTF-8.
	private static void AppendUtf8(String output, uint32 codepoint)
	{
		if (codepoint < 0x80)
		{
			output.Append((char8)codepoint);
		}
		else if (codepoint < 0x800)
		{
			output.Append((char8)(0xC0 | (codepoint >> 6)));
			output.Append((char8)(0x80 | (codepoint & 0x3F)));
		}
		else
		{
			output.Append((char8)(0xE0 | (codepoint >> 12)));
			output.Append((char8)(0x80 | ((codepoint >> 6) & 0x3F)));
			output.Append((char8)(0x80 | (codepoint & 0x3F)));
		}
	}
}
