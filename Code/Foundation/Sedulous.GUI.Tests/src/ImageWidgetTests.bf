using System;
using Sedulous.Core;
using Sedulous.Image;
using Sedulous.VG;
using Sedulous.GUI;
using Sedulous.VG.SVG;
using System.Collections;

namespace Sedulous.GUI.Tests;

/// Image widget tests: object-fit and object-position place the picture as CSS places a replaced
/// element's (fill, contain, cover, none, scale-down), sized by one axis it keeps its aspect ratio,
/// and image-color tints it.
class ImageWidgetTests
{
	private static bool Near(float a, float b) => NodeFixtures.Near(a, b);

	/// A new Image `w` by `h` (unsized for 0 by 0) showing `drawable` (when given), held by the
	/// caller.
	private static Sedulous.GUI.Image NewImage(Drawable drawable, float w, float h)
	{
		let image = new Sedulous.GUI.Image();
		if ((w > 0.0f) || (h > 0.0f))
			image.Size = .(w, h);
		if (drawable != null)
			image.SetDrawable(drawable);
		return image;
	}

	[Test]
	public static void StretchFillsTheContentBox()
	{
		let img = WidgetFixtures.MakeImage();
		defer delete img;
		let drawable = new ImageDrawable(img);
		defer drawable.ReleaseRef();
		let w = NewImage(drawable, 100.0f, 100.0f);
		defer w.ReleaseRef();
		w.Fit = .Fill;

		let r = w.DrawnBounds;
		Test.Assert(Near(r.X, 0.0f));
		Test.Assert(Near(r.Y, 0.0f));
		Test.Assert(Near(r.Width, 100.0f));
		Test.Assert(Near(r.Height, 100.0f));
	}

	[Test]
	public static void ContainPreservesAspectInsideTheBoxCentered()
	{
		let img = WidgetFixtures.MakeImage(); // 4x2 -> aspect 2:1
		defer delete img;
		let drawable = new ImageDrawable(img);
		defer drawable.ReleaseRef();
		let w = NewImage(drawable, 100.0f, 100.0f);
		defer w.ReleaseRef();
		w.Fit = .Contain; // scale = min(100/4, 100/2) = 25 -> 100x50

		let r = w.DrawnBounds;
		Test.Assert(Near(r.Width, 100.0f));
		Test.Assert(Near(r.Height, 50.0f));
		Test.Assert(Near(r.X, 0.0f));
		Test.Assert(Near(r.Y, 25.0f)); // centered vertically
	}

	[Test]
	public static void CoverCoversTheBoxCenteredOverflowNegative()
	{
		let img = WidgetFixtures.MakeImage(); // 4x2
		defer delete img;
		let drawable = new ImageDrawable(img);
		defer drawable.ReleaseRef();
		let w = NewImage(drawable, 100.0f, 100.0f);
		defer w.ReleaseRef();
		w.Fit = .Cover; // scale = max(25, 50) = 50 -> 200x100

		let r = w.DrawnBounds;
		Test.Assert(Near(r.Width, 200.0f));
		Test.Assert(Near(r.Height, 100.0f));
		Test.Assert(Near(r.X, -50.0f)); // centered -> overflows horizontally
		Test.Assert(Near(r.Y, 0.0f));
	}

	[Test]
	public static void NoneUsesItsNaturalSizeCentredOrWhereObjectPositionPutsIt()
	{
		let img = WidgetFixtures.MakeImage(); // 4x2
		defer delete img;
		let drawable = new ImageDrawable(img);
		defer drawable.ReleaseRef();
		let w = NewImage(drawable, 100.0f, 100.0f);
		defer w.ReleaseRef();

		w.Fit = .None; // natural, centred
		var r = w.DrawnBounds;
		Test.Assert(Near(r.Width, 4.0f));
		Test.Assert(Near(r.Height, 2.0f));
		Test.Assert(Near(r.X, 48.0f)); // (100-4)/2
		Test.Assert(Near(r.Y, 49.0f)); // (100-2)/2

		w.ObjectPositionName = "left top";
		r = w.DrawnBounds;
		Test.Assert(Near(r.X, 0.0f));
		Test.Assert(Near(r.Y, 0.0f));
		Test.Assert(Near(r.Width, 4.0f));
		Test.Assert(Near(r.Height, 2.0f));
	}

	[Test]
	public static void NoDrawableFallsBackToTheContentBoxAndDrawsNothing()
	{
		let w = NewImage(null, 60.0f, 40.0f);
		defer w.ReleaseRef();
		w.Fit = .Contain;

		let r = w.DrawnBounds; // no intrinsic -> the box
		Test.Assert(Near(r.Width, 60.0f));
		Test.Assert(Near(r.Height, 40.0f));
		Test.Assert(!w.IntrinsicSize.HasValue);

		Test.Assert(WidgetFixtures.DrawnVertices(w) == 0); // nothing drawn
	}

	[Test]
	public static void ObjectPositionPlacesItByKeywordPercentageOrPixelsScaleDownNeverEnlarges()
	{
		let img = WidgetFixtures.MakeImage(); // 4x2
		defer delete img;
		let drawable = new ImageDrawable(img);
		defer drawable.ReleaseRef();
		let w = NewImage(drawable, 100.0f, 100.0f);
		defer w.ReleaseRef();
		w.Fit = .Contain; // 100x50

		w.ObjectPositionName = "bottom";
		Test.Assert(Near(w.DrawnBounds.Y, 50.0f));
		Test.Assert(Near(w.DrawnBounds.X, 0.0f));
		w.ObjectPositionName = "0% 25%";
		Test.Assert(Near(w.DrawnBounds.Y, 12.5f));
		w.ObjectPositionName = "10px 4px";
		Test.Assert(Near(w.DrawnBounds.X, 10.0f));
		Test.Assert(Near(w.DrawnBounds.Y, 4.0f));

		w.ObjectPositionName = "center";
		w.FitName = "scale-down"; // 4x2 fits: its own size
		Test.Assert(w.Fit == .ScaleDown);
		Test.Assert(Near(w.DrawnBounds.Width, 4.0f));
		w.Size = .(2.0f, 2.0f); // too small: contained
		Test.Assert(Near(w.DrawnBounds.Width, 2.0f));
		Test.Assert(Near(w.DrawnBounds.Height, 1.0f));
	}

	[Test]
	public static void SizedByOneAxisItKeepsItsPicturesAspectRatioOnTheOther()
	{
		let img = WidgetFixtures.MakeImage(); // 2:1
		defer delete img;
		let drawable = new ImageDrawable(img);
		defer drawable.ReleaseRef();
		let root = SceneFixtures.NewScene(400.0f, 400.0f);
		defer root.ReleaseRef();
		root.EditLayoutStyle(scope (s) => { s.AlignItems = .Start; });
		let wide = NewImage(drawable, 0.0f, 0.0f);
		defer wide.ReleaseRef();
		wide.EditLayoutStyle(scope (s) => { s.Width = LayoutLength.Px(120.0f); });
		root.AddChild(wide);
		let tall = NewImage(drawable, 0.0f, 0.0f);
		defer tall.ReleaseRef();
		tall.EditLayoutStyle(scope (s) => { s.Height = LayoutLength.Px(30.0f); });
		root.AddChild(tall);
		let natural = NewImage(drawable, 0.0f, 0.0f);
		defer natural.ReleaseRef();
		root.AddChild(natural);
		root.UpdateLayout();
		Test.Assert(Near(wide.Size.Y, 60.0f));
		Test.Assert(Near(tall.Size.X, 60.0f));
		Test.Assert(Near(natural.Size.X, 4.0f));
	}

	[Test]
	public static void ImageColorDrawsItTintedWhiteDrawsItAsItIs()
	{
		let probe = new CountingDrawable();
		defer probe.ReleaseRef();
		let w = NewImage(probe, 20.0f, 20.0f);
		defer w.ReleaseRef();
		let canvas = scope VGContext();
		let dc = scope DrawContext(canvas);
		w.Draw(dc);
		Test.Assert(probe.Plain == 1);
		Test.Assert(probe.Tinted == 0);
		w.ImageColor = Color.Red;
		w.Draw(dc);
		Test.Assert(probe.Tinted == 1);
		Test.Assert(probe.Tint == Color.Red);
	}

	[Test]
	public static void SrcLoadsThroughTheGUIsResourcesWhenFirstNeededMarkupAndSheetsSetThemAll()
	{
		let resources = scope OnePicture();
		let root = SceneFixtures.NewScene(200.0f, 200.0f);
		defer root.ReleaseRef();
		root.EditLayoutStyle(scope (s) => { s.AlignItems = .Start; });
		root.Context.ResourceProvider = resources;
		let w = new Sedulous.GUI.Image();
		defer w.ReleaseRef();
		w.Source = "pic.png";
		Test.Assert(resources.Loads == 0); // not yet in a GUI
		root.AddChild(w);
		root.UpdateLayout();
		Test.Assert(resources.Loads == 1);
		Test.Assert(Near(w.Size.X, 4.0f));
		root.UpdateLayout();
		Test.Assert(resources.Loads == 1); // once

		let m = MarkupFixtures.Load("<Image src=\"pic.png\" object-fit=\"cover\" object-position=\"right top\" image-color=\"#ff000080\"/>");
		Test.Assert(m != null);
		defer m.ReleaseRef();
		let img = m as Sedulous.GUI.Image;
		Test.Assert(img != null);
		Test.Assert(img.Source == "pic.png");
		Test.Assert(img.Fit == .Cover);
		Test.Assert(img.ObjectPositionName == "100% 0%");
		Test.Assert(Near(img.ImageColor.A, 128.0f / 255.0f));
	}

	/// A host's pictures load in their own time (a texture a game names, still loading): an image
	/// that got nothing asks again as it is laid out next, and shows the picture once there is one.
	[Test]
	public static void APictureNotThereYetIsAskedForAgainUntilItComes()
	{
		let resources = scope OnePicture();
		let root = SceneFixtures.NewScene(200.0f, 200.0f);
		defer root.ReleaseRef();
		root.EditLayoutStyle(scope (s) => { s.AlignItems = .Start; });
		root.Context.ResourceProvider = resources;
		let w = new Sedulous.GUI.Image();
		defer w.ReleaseRef();
		w.Source = "later.png"; // the provider has none yet
		root.AddChild(w);
		root.UpdateLayout();
		let first = resources.Loads;
		Test.Assert(first >= 1);
		Test.Assert(Near(w.Size.X, 0.0f));
		w.RequestLayout(); // as the host does when a picture arrives
		root.UpdateLayout();
		Test.Assert(resources.Loads > first, "asked again");
		w.Source = "pic.png";
		root.UpdateLayout();
		Test.Assert(Near(w.Size.X, 4.0f));
		let loaded = resources.Loads;
		w.RequestLayout();
		root.UpdateLayout();
		Test.Assert(resources.Loads == loaded, "once it has it, never again");

		// A box its style sizes (a HUD's portrait) takes the picture as the host lays out again
		// when it arrives, though its size does not change.
		let boxed = new Sedulous.GUI.Image();
		defer boxed.ReleaseRef();
		boxed.EditLayoutStyle(scope (s) =>
			{
				s.Width = LayoutLength.Px(72.0f);
				s.Height = LayoutLength.Px(72.0f);
			});
		boxed.Source = "later.png";
		root.AddChild(boxed);
		root.UpdateLayout();
		Test.Assert(boxed.Drawable == null);
		resources.LateReady = true;
		root.RequestLayoutTree(); // the host, as a texture arrives
		root.UpdateLayout();
		Test.Assert(boxed.Drawable != null);
		Test.Assert(boxed.NeedsRedraw, "drawn again with it");
	}

	// Sprites: a picture may be a region of its image, a sheet's @spritesheet sprite, or a frame or
	// a clip of a sprite atlas, which a provider that has atlases resolves.

	/// A root of its own over `resources`, its children placed at the start, held by the caller.
	private static SceneRoot SpriteScene(SpriteSheets resources)
	{
		let root = SceneFixtures.NewScene(200.0f, 200.0f);
		root.EditLayoutStyle(scope (s) => { s.AlignItems = .Start; });
		root.Context.ResourceProvider = resources;
		return root;
	}

	/// An Image of `source` added to `root` and laid out; the root holds it.
	private static Sedulous.GUI.Image AddSprite(SceneRoot root, StringView source)
	{
		let w = new Sedulous.GUI.Image();
		w.Source = source;
		root.AddChild(w);
		w.ReleaseRef();
		root.UpdateLayout();
		return w;
	}

	/// The x extent of what a canvas drew.
	private static Float2 DrawnSpan(VGBatch batch)
	{
		var span = Float2(1e9f, -1e9f);
		for (let v in batch.Vertices)
		{
			span.X = Math.Min(span.X, v.Position.X);
			span.Y = Math.Max(span.Y, v.Position.X);
		}
		return span;
	}

	[Test]
	public static void ASourcesFragmentNamesARegionAndAnInlineSvgHasNone()
	{
		SplitImageFragment("atlas.png#xywh=8,0,16,4", let path, let fragment);
		Test.Assert(path == "atlas.png");
		Test.Assert(ParseRegionFragment(fragment, let region));
		Test.Assert(Near(region.X, 8.0f) && Near(region.Height, 4.0f));
		Test.Assert(!ParseRegionFragment("xywh=1,2,3", ?));
		Test.Assert(!ParseRegionFragment("xywh=0,0,0,4", ?));
		Test.Assert(!ParseRegionFragment("walk_0", ?));
		SplitImageFragment("data:image/svg+xml,<svg fill='#fff'/>", ?, let svgFragment);
		Test.Assert(svgFragment.Length == 0);
	}

	[Test]
	public static void ARegionOfAnImageIsItsPictureSizedAsTheRegion()
	{
		let resources = scope SpriteSheets();
		let root = SpriteScene(resources);
		defer root.ReleaseRef();
		let w = AddSprite(root, "atlas.png#xywh=16,0,16,8");
		Test.Assert(resources.Asked.Back == "atlas.png");
		Test.Assert(Near(w.Size.X, 16.0f) && Near(w.Size.Y, 8.0f));
		let picture = w.Drawable as ImageDrawable;
		Test.Assert(picture != null);
		Test.Assert(Near(picture.Region.X, 16.0f));
	}

	[Test]
	public static void ASheetsSpriteWrittenAsTheSheetsSrcIsItsAtlassRegion()
	{
		let resources = scope SpriteSheets();
		let root = SpriteScene(resources);
		defer root.ReleaseRef();
		let w = new Sedulous.GUI.Image();
		w.AddClass("star");
		root.AddChild(w);
		w.ReleaseRef();
		let styles = scope StyleManager();
		styles.ResourceProvider = resources;
		WidgetFixtures.UseSheet(styles, "@spritesheet ui { src: url(theme/atlas.png); star: 32 16 16 16; } .star { src: url(star); }");
		styles.ApplyTree(root);
		root.UpdateLayout();
		let picture = w.Drawable as ImageDrawable;
		Test.Assert(picture != null);
		Test.Assert(Near(picture.Region.X, 32.0f) && Near(picture.Region.Y, 16.0f));
		Test.Assert(resources.Asked.Back == "theme/atlas.png");
	}

	[Test]
	public static void ASpriteAtlassTrimmedFrameKeepsItsFramesSizeAndPlacesItsRegionInIt()
	{
		let resources = scope SpriteSheets();
		let root = SpriteScene(resources);
		defer root.ReleaseRef();
		let w = AddSprite(root, "{atlas}#hero");
		Test.Assert(Near(w.Size.X, 32.0f), "the untrimmed frame");
		w.Size = .(64.0f, 64.0f); // twice the frame
		let canvas = scope VGContext();
		let dc = scope DrawContext(canvas);
		w.Draw(dc);
		let span = DrawnSpan(canvas.GetBatch());
		Test.Assert(Near(span.X, 22.0f), "11 in, doubled");
		Test.Assert(Near(span.Y, 42.0f), "and 10 wide, doubled");
		Test.Assert(AddSprite(root, "{atlas}#nobody").Drawable == null);
	}

	[Test]
	public static void ASpriteAtlassClipPlaysOnTheGuisClockRoundAndRoundOrOnce()
	{
		let resources = scope SpriteSheets();
		let root = SpriteScene(resources);
		defer root.ReleaseRef();
		let walk = AddSprite(root, "{atlas}#walk");
		let clip = walk.Drawable as SpriteClipDrawable;
		Test.Assert(clip != null);
		Test.Assert(Near(walk.Size.X, 16.0f));
		Test.Assert(clip.CurrentFrame == 0);
		root.Context.Update(SceneFixtures.Seconds(0.15));
		Test.Assert(clip.CurrentFrame == 1);
		Test.Assert(walk.NeedsRedraw);
		root.Context.Update(SceneFixtures.Seconds(0.2)); // 0.35: past the end, round to 0.05
		Test.Assert(clip.CurrentFrame == 0);

		let wave = AddSprite(root, "{atlas}#wave");
		let once = wave.Drawable as SpriteClipDrawable;
		Test.Assert(once != null);
		root.Context.Update(SceneFixtures.Seconds(0.25));
		Test.Assert(once.CurrentFrame == 1, "holds the last frame");
		Test.Assert(!once.IsAnimated);
		root.Context.Update(SceneFixtures.Seconds(0.25));
		Test.Assert(once.CurrentFrame == 1);
		Test.Assert(clip.IsAnimated, "the loop plays on");
	}
}

/// A 64 by 32 sheet for any path; an atlas named "{atlas}" with a trimmed frame "hero" (a 10 by 20
/// region cut from a 32 by 32 frame, 11 in and 6 down) and clips "walk" (three frames, round and
/// round) and "wave" (two frames, once).
class SpriteSheets : IResourceProvider
{
	public OwnedImageData Sheet ~ delete _;
	public List<String> Asked = new .() ~ DeleteContainerAndItems!(_);

	public this()
	{
		let pixels = new uint8[64 * 32 * 4];
		defer delete pixels;
		Sheet = new OwnedImageData(64, 32, .RGBA8, Span<uint8>(pixels));
	}

	public override ImageData LoadImage(StringView path)
	{
		Asked.Add(new String(path));
		return Sheet;
	}

	public override bool LoadText(StringView path, String outText) => false;

	public override SVGDocument LoadSvg(StringView path) => null;

	public override bool LoadSprite(StringView atlas, StringView name, out SpriteImage outSprite)
	{
		outSprite = .();
		if ((atlas != "{atlas}") || (name != "hero"))
			return false;
		outSprite.Sheet = Sheet;
		outSprite.Region = .(40.0f, 0.0f, 10.0f, 20.0f);
		outSprite.FrameSize = .(32.0f, 32.0f);
		outSprite.FrameOffset = .(11.0f, 6.0f);
		return true;
	}

	public override bool LoadSpriteClip(StringView atlas, StringView name, SpriteClipImage outClip)
	{
		if (atlas != "{atlas}")
			return false;
		let count = (name == "walk") ? 3 : ((name == "wave") ? 2 : 0);
		for (int i < count)
		{
			var frame = SpriteImage();
			frame.Sheet = Sheet;
			frame.Region = .((float)i * 16.0f, 0.0f, 16.0f, 16.0f);
			outClip.Frames.Add(frame);
		}
		outClip.SecondsPerFrame = 0.1f;
		outClip.Loop = name == "walk";
		return count != 0;
	}
}
