using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Fonts;
using Sedulous.Fonts.TrueType;
using Sedulous.Image;

namespace Sedulous.Fonts.Resource;

/// Resolves (family, size) over bound Font PRODUCTS.
///
/// The host binds fonts through the resource manager and registers the products here; the
/// UI then asks for a family and a size and never learns where either came from.
///
/// OWNERSHIP is the awkward part. A CachedFont deletes its font, atlas and shaper, but for
/// a registered product the font and atlas belong to the PRODUCT, and only the shaper is
/// ours. So a base entry has those two nulled before its CachedFont is deleted, and a
/// synthesized entry, whose font and atlas really are wrappers this service made, does not.
class ResourceFontService : IFontService
{
	private List<ServiceEntry> mEntries = new .() ~ delete _;
	private String mDefaultFamily = new .() ~ delete _;
	/// What keeps the fonts' products loaded while this service points into them (Hold), a
	/// reference of ours each.
	private List<SharedObject> mHolds = new .() ~ delete _;

	public ~this()
	{
		Clear();
		for (let hold in mHolds)
			hold.Release();
	}

	/// Keeps `owner` (a font product's ResourceHold) for as long as this service lives: its entries
	/// point into the product's tables, and a service retired while labels still hold its fonts
	/// lives on. A reference of its own is taken.
	public void Hold(SharedObject owner)
	{
		if (owner == null)
			return;
		owner.AddRef();
		mHolds.Add(owner);
	}

	public void Clear()
	{
		for (let entry in mEntries)
		{
			if (entry.Cached != null)
			{
				if (!entry.OwnsViews)
				{
					// Product owned: let go before the CachedFont's destructor runs.
					entry.Cached.Font = null;
					entry.Cached.Atlas = null;
				}
				delete entry.Cached;
			}
			delete entry;
		}
		mEntries.Clear();
		mDefaultFamily.Clear();
	}

	/// Registers a bound product, one service entry per baked size.
	///
	/// The product is NOT owned here: the resource manager keeps it alive, and it has to
	/// outlive this service's entries because they point into its tables.
	public void AddFont(Font font)
	{
		if (font != null)
			AddFont(font, font.Family);
	}

	/// As AddFont, under `family` rather than the product's own: a face a sheet declares, which
	/// text chooses by the family, weight and style the sheet gave it ("Brand SemiBold").
	public void AddFont(Font font, StringView family)
	{
		if (font == null)
			return;

		for (int i < font.EntryCount)
		{
			let productEntry = font.EntryAt(i);

			let entry = new ServiceEntry();
			entry.Family.Set(family);
			entry.PixelHeight = productEntry.PixelHeight;
			// The basic shaper reads only metrics and glyph info, so it serves a baked font
			// perfectly well; a fuller one reads the file the font lends.
			entry.Cached = new CachedFont(productEntry.Font, productEntry.Atlas, MakeShaper());
			entry.Image = productEntry.AtlasImage;
			mEntries.Add(entry);
		}

		if (mDefaultFamily.IsEmpty && (font.EntryCount > 0))
			mDefaultFamily.Set(family);
	}

	public void SetDefaultFamily(StringView family) => mDefaultFamily.Set(family);

	public override CachedFont GetFont(float pixelHeight) => GetFont(mDefaultFamily, pixelHeight);

	public override CachedFont GetFont(StringView familyName, float pixelHeight)
	{
		// A family with no bake is drawn in the default, so it is looked up as the default: a view
		// made for it is cached under the default's name, and found there the next time.
		let family = HasBase(familyName) ? familyName : (StringView)mDefaultFamily;
		if (let exact = FindExact(family, pixelHeight))
			return exact.Cached;

		let entry = FindClosest(family, pixelHeight);
		if (entry == null)
			return null;

		if ((entry.Cached == null) || (entry.Cached.Atlas == null) || (entry.PixelHeight == pixelHeight))
			return entry.Cached;
		// A distance field serves every size from ONE bake, so rather than hand back the
		// bake-size tables, synthesize a scaled view for the size actually asked for.
		if (entry.Cached.Atlas.Mode == .DistanceField)
			return SynthesizeScaled(entry, pixelHeight);
		// A coverage atlas is sharp only near the sizes it was baked at, so a size within its ramp
		// takes the nearest bake as it is. A size past the largest is drawn scaled up from it:
		// softer, but the size asked for, where the largest bake drew a title far too small.
		if (!HasBakeAtLeast(entry.Family, pixelHeight))
		{
			GlobalLog(.Information, "Fonts: '{}' has no bake as large as {} px, so its text there is scaled up from {} px and drawn softer; a distance-field bake is sharp at every size",
				entry.Family, pixelHeight, entry.PixelHeight);
			return SynthesizeScaled(entry, pixelHeight);
		}
		return entry.Cached;
	}

	public override ImageData GetAtlasTexture(CachedFont font)
	{
		for (let entry in mEntries)
		{
			if (entry.Cached === font)
				return entry.Image;
		}
		return null;
	}

	public override ImageData GetAtlasTexture(StringView familyName, float pixelHeight)
	{
		var entry = FindClosest(familyName, pixelHeight);
		if (entry == null)
			entry = FindClosest(mDefaultFamily, pixelHeight);
		return (entry != null) ? entry.Image : null;
	}

	/// Nothing to do: the products own the payloads, and the service owns the wrappers for
	/// as long as it lives.
	public override void ReleaseFont(CachedFont font) {}

	public override void GetDefaultFontFamily(String outFamily) => outFamily.Append(mDefaultFamily);

	public override bool HasFamily(StringView familyName)
	{
		for (let entry in mEntries)
		{
			if (entry.Family == familyName)
				return true;
		}
		return false;
	}

	public int EntryCount => mEntries.Count;

	private ServiceEntry FindExact(StringView family, float pixelHeight)
	{
		for (let entry in mEntries)
		{
			if ((entry.Family == family) && (Math.Abs(entry.PixelHeight - pixelHeight) < 0.001f))
				return entry;
		}
		return null;
	}

	/// Whether `family` has a base bake.
	private bool HasBase(StringView family)
	{
		for (let entry in mEntries)
		{
			if (!entry.OwnsViews && (entry.Family == family))
				return true;
		}
		return false;
	}

	/// Whether `family` has a base bake at least `pixelHeight` tall: a size below one is within its
	/// ramp.
	private bool HasBakeAtLeast(StringView family, float pixelHeight)
	{
		for (let entry in mEntries)
		{
			if (!entry.OwnsViews && (entry.Family == family) && (entry.PixelHeight >= pixelHeight))
				return true;
		}
		return false;
	}

	/// The nearest BASE entry. Synthesized ones are skipped: they are results of an earlier
	/// request, and letting one be the base for the next would scale a scaled view.
	///
	/// The numbers would survive that, since scaling composes and a view of a view lands on
	/// the same advance. What it would build is a CHAIN: every new size wrapping whichever
	/// happened to be nearest, each holding the last. The skip keeps every view one hop from
	/// a real bake, so no test can see the difference and the structure stays flat.
	private ServiceEntry FindClosest(StringView family, float pixelHeight)
	{
		ServiceEntry best = null;
		float bestDistance = 0;
		for (let entry in mEntries)
		{
			if (entry.OwnsViews || (entry.Family != family))
				continue;
			let distance = Math.Abs(entry.PixelHeight - pixelHeight);
			if ((best == null) || (distance < bestDistance))
			{
				best = entry;
				bestDistance = distance;
			}
		}
		return best;
	}

	/// A per-size view over a base bake (a distance field's, or a coverage ramp's largest), CACHED so the next request for this size
	/// finds it exactly rather than building another.
	///
	/// The views borrow the base's product-owned font and atlas; the CachedFont owns the two
	/// wrappers and the shaper, which is what OwnsViews records.
	private CachedFont SynthesizeScaled(ServiceEntry baseEntry, float pixelHeight)
	{
		let fontView = new ScaledFontView(baseEntry.Cached.Font, pixelHeight);
		let atlasView = new ScaledFontAtlasView(baseEntry.Cached.Atlas, fontView.Scale);

		let entry = new ServiceEntry();
		entry.Family.Set(baseEntry.Family);
		entry.PixelHeight = pixelHeight;
		entry.Image = baseEntry.Image; // the same atlas texture, at a different scale
		entry.OwnsViews = true;
		entry.Cached = new CachedFont(fontView, atlasView, MakeShaper());

		mEntries.Add(entry);
		return entry.Cached;
	}

	/// The shaper a font gets: the registered backend's (HarfBuzz, when installed), else the
	/// basic one. Ours to make and ours to free.
	private static ITextShaper MakeShaper() => TextShaperFactory.Create() ?? new TrueTypeTextShaper();
}
