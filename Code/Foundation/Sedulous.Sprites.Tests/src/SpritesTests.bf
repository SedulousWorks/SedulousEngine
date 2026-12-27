using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Json;
using Sedulous.Sprites;

namespace Sedulous.Sprites.Tests;

/// Reading a cocos2d sheet's property list, the clip clock and its events, the frames a prefix
/// names, and the quad a frame draws as.
class SpritesTests
{
	private const String cHead = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">";

	private static void Sheet(StringView body, String outText)
	{
		outText.Append(cHead);
		outText.Append(body);
		outText.Append("</plist>");
	}

	/// Format two, as TexturePacker writes it for cocos2d: one plain frame, one trimmed, one turned.
	private static void FormatTwo(String outText)
	{
		Sheet("<dict><key>frames</key><dict>" +
			"<key>hero_idle_001.png</key><dict>" +
			"<key>frame</key><string>{{2,2},{32,48}}</string>" +
			"<key>offset</key><string>{0,0}</string>" +
			"<key>rotated</key><false/>" +
			"<key>sourceColorRect</key><string>{{0,0},{32,48}}</string>" +
			"<key>sourceSize</key><string>{32,48}</string></dict>" +
			"<key>hero_idle_000.png</key><dict>" +
			"<key>frame</key><string>{{36,2},{20,30}}</string>" +
			"<key>offset</key><string>{1,-4}</string>" +
			"<key>rotated</key><false/>" +
			"<key>sourceSize</key><string>{32,48}</string></dict>" +
			"<key>hero_idle_002.png</key><dict>" +
			"<key>frame</key><string>{{58,2},{32,48}}</string>" +
			"<key>offset</key><string>{0,0}</string>" +
			"<key>rotated</key><true/>" +
			"<key>sourceSize</key><string>{32,48}</string></dict>" +
			"</dict><key>metadata</key><dict>" +
			"<key>format</key><integer>2</integer>" +
			"<key>realTextureFileName</key><string>hero.png</string>" +
			"<key>size</key><string>{128,64}</string>" +
			"<key>textureFileName</key><string>hero.png</string>" +
			"</dict></dict>", outText);
	}

	/// Four frames a quarter second each, events at frames nought and two. Held by the caller.
	private static SpriteClip Walk(bool loop)
	{
		let clip = new SpriteClip();
		clip.Name.Set("walk");
		for (let frame in scope StringView[]("w0", "w1", "w2", "w3"))
			clip.Frames.Add(new .(frame));
		clip.SecondsPerFrame = 0.25f;
		clip.Loop = loop;
		clip.Events.Add(new .(0, "start"));
		clip.Events.Add(new .(2, "step"));
		return clip;
	}

	private static void Names(List<SpriteClipEvent> events, String outNames)
	{
		for (let clipEvent in events)
		{
			if (!outNames.IsEmpty)
				outNames.Append(",");
			outNames.Append(clipEvent.Name);
		}
	}

	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-5f;

	[Test]
	public static void AFormatTwoSheetReadsItsTextureSizeAndFramesByName()
	{
		let text = FormatTwo(.. scope .());
		Test.Assert(CocosSpriteSheet.IsSpriteSheet(text));
		let sheet = scope CocosSpriteSheet();
		Test.Assert(sheet.Read(text) case .Ok);
		Test.Assert(sheet.TextureFileName == "hero.png");
		Test.Assert((sheet.Width == 128) && (sheet.Height == 64));
		Test.Assert(sheet.Frames.Count == 3);
		Test.Assert(sheet.Frames[0].Name == "hero_idle_000.png");
		Test.Assert(sheet.Frames[1].Name == "hero_idle_001.png");
		Test.Assert(sheet.Frames[2].Name == "hero_idle_002.png");

		let trimmed = sheet.Frames[0];
		Test.Assert((trimmed.X == 36) && (trimmed.Y == 2) && (trimmed.Width == 20) && (trimmed.Height == 30));
		Test.Assert(Near(trimmed.Offset.X, 1.0f) && Near(trimmed.Offset.Y, -4.0f));
		Test.Assert((trimmed.SourceWidth == 32) && (trimmed.SourceHeight == 48));
		Test.Assert(!trimmed.Rotated);
		Test.Assert(sheet.Frames[2].Rotated);
	}

	[Test]
	public static void AFormatThreeSheetReadsItsOwnKeys()
	{
		let text = Sheet("<dict><key>frames</key><dict><key>a.png</key><dict>" +
			"<key>textureRect</key><string>{{4,6},{10,12}}</string>" +
			"<key>spriteOffset</key><string>{2,3}</string>" +
			"<key>spriteSourceSize</key><string>{16,20}</string>" +
			"<key>textureRotated</key><true/></dict></dict>" +
			"<key>metadata</key><dict><key>format</key><integer>3</integer>" +
			"<key>textureFileName</key><string>a_sheet.png</string></dict></dict>", .. scope .());
		let sheet = scope CocosSpriteSheet();
		Test.Assert(sheet.Read(text) case .Ok);
		Test.Assert(sheet.Frames.Count == 1);
		let frame = sheet.Frames[0];
		Test.Assert((frame.X == 4) && (frame.Y == 6) && (frame.Width == 10) && (frame.Height == 12));
		Test.Assert(Near(frame.Offset.X, 2.0f) && Near(frame.Offset.Y, 3.0f));
		Test.Assert((frame.SourceWidth == 16) && (frame.SourceHeight == 20));
		Test.Assert(frame.Rotated);
		Test.Assert(sheet.TextureFileName == "a_sheet.png");
		Test.Assert(sheet.Width == 0, "the list did not say");
	}

	[Test]
	public static void AParticleSystemsListIsNotASpriteSheet()
	{
		let particles = Sheet("<dict><key>maxParticles</key><integer>50</integer><key>textureFileName</key><string>spark.png</string></dict>", .. scope .());
		Test.Assert(!CocosSpriteSheet.IsSpriteSheet(particles));
		Test.Assert(scope CocosSpriteSheet().Read(particles) case .Err(.InvalidArgument));
		Test.Assert(!CocosSpriteSheet.IsSpriteSheet("not xml"));

		let unknown = Sheet("<dict><key>frames</key><dict/><key>metadata</key><dict><key>format</key><integer>7</integer></dict></dict>", .. scope .());
		Test.Assert(scope CocosSpriteSheet().Read(unknown) case .Err(.NotSupported));

		let noRect = Sheet("<dict><key>frames</key><dict><key>a</key><dict/></dict><key>metadata</key><dict><key>format</key><integer>2</integer></dict></dict>", .. scope .());
		Test.Assert(scope CocosSpriteSheet().Read(noRect) case .Err(.InvalidArgument));
	}

	[Test]
	public static void APropertyListReadsIntoJsonValues()
	{
		let root = PropertyList.Read(Sheet("<dict><key>n</key><integer>3</integer><key>r</key><real>0.5</real><key>list</key><array><string>a</string><true/></array></dict>", .. scope .()));
		defer delete root;
		Test.Assert(root != null);
		Test.Assert(root.Get("n").AsNumber() == 3.0);
		Test.Assert(root.Get("r").AsNumber() == 0.5);
		Test.Assert(root.Get("list").At(0).AsString() == "a");
		Test.Assert(root.Get("list").At(1).AsBool());
		// A key with no value is malformed.
		Test.Assert(PropertyList.Read(Sheet("<dict><key>n</key></dict>", .. scope .())) == null);
	}

	[Test]
	public static void ALoopingClipGoesRoundAndAClipPlayedOnceHoldsItsLastFrameAndEnds()
	{
		bool ended = false;
		let loop = Walk(true);
		defer delete loop;
		Test.Assert((SpriteClipClock.FrameAt(loop, 0.0f, out ended) == 0) && !ended);
		Test.Assert(SpriteClipClock.FrameAt(loop, 0.6f, out ended) == 2);
		Test.Assert((SpriteClipClock.FrameAt(loop, 1.3f, out ended) == 1) && !ended);

		let once = Walk(false);
		defer delete once;
		Test.Assert((SpriteClipClock.FrameAt(once, 0.9f, out ended) == 3) && !ended);
		Test.Assert((SpriteClipClock.FrameAt(once, 1.0f, out ended) == 3) && ended);
		Test.Assert((SpriteClipClock.FrameAt(once, 5.0f, out ended) == 3) && ended);

		Test.Assert(SpriteClipClock.FrameAt(scope SpriteClip(), 1.0f, out ended) == -1);
	}

	[Test]
	public static void AStretchOfPlayRaisesTheEventsOfTheFramesItBringsOnEachPass()
	{
		let events = scope List<SpriteClipEvent>();
		let loop = Walk(true);
		defer delete loop;
		SpriteClipClock.EventsBetween(loop, 0.0f, 0.1f, events);
		Test.Assert(Names(events, .. scope .()) == "start");

		events.Clear();
		SpriteClipClock.EventsBetween(loop, 0.1f, 0.5f, events);
		Test.Assert(events.IsEmpty, "frame two comes on at 0.5, which the next stretch has");

		SpriteClipClock.EventsBetween(loop, 0.5f, 2.2f, events);
		Test.Assert(Names(events, .. scope .()) == "step,start,step,start");

		events.Clear();
		let once = Walk(false);
		defer delete once;
		SpriteClipClock.EventsBetween(once, 0.4f, 9.0f, events);
		Test.Assert(Names(events, .. scope .()) == "step");
	}

	[Test]
	public static void APrefixNamesItsFramesInTheOrderOfTheirNumbers()
	{
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		for (let name in scope StringView[]("run_10.png", "run_2.png", "idle_0.png", "run_1.png", "run_extra.png"))
			names.Add(new .(name));
		let frames = scope List<String>();
		defer { ClearAndDeleteItems!(frames); }
		SpriteClip.FramesWithPrefix(names, "run_", frames);
		Test.Assert(frames.Count == 4);
		Test.Assert(frames[0] == "run_extra.png");
		Test.Assert(frames[1] == "run_1.png");
		Test.Assert(frames[2] == "run_2.png");
		Test.Assert(frames[3] == "run_10.png");
	}

	[Test]
	public static void ATrimmedFrameDrawsWhereItLayInItsPictureFromThePivot()
	{
		// A 32 by 48 picture trimmed to 20 by 30, its kept part 1 right and 4 down of centre.
		let frame = scope SpriteFrame("a", 36, 2, 20, 30, .(1.0f, -4.0f), 32, 48, false);
		var quad = SpriteFrameQuad.Of(frame, 128, 64, 16.0f, .(0.5f, 0.0f), .(1.0f, 1.0f));
		Test.Assert(Near(quad.Size.X, 20.0f / 16.0f) && Near(quad.Size.Y, 30.0f / 16.0f));

		// From the bottom centre: across by the offset, up by half the picture less four.
		Test.Assert(Near(quad.Offset.X, 1.0f / 16.0f) && Near(quad.Offset.Y, 20.0f / 16.0f));
		Test.Assert(Near(quad.UvRect.X, 36.0f / 128.0f) && Near(quad.UvRect.Y, 2.0f / 64.0f));
		Test.Assert(Near(quad.UvRect.Z, 20.0f / 128.0f) && Near(quad.UvRect.W, 30.0f / 64.0f));

		// A turned frame covers height by width on the sheet.
		frame.Rotated = true;
		quad = SpriteFrameQuad.Of(frame, 128, 64, 16.0f, .(0.5f, 0.5f), .(2.0f, 2.0f));
		Test.Assert(quad.Rotated);
		Test.Assert(Near(quad.UvRect.Z, 30.0f / 128.0f) && Near(quad.UvRect.W, 20.0f / 64.0f));
		Test.Assert(Near(quad.Size.X, 40.0f / 16.0f) && Near(quad.Size.Y, 60.0f / 16.0f));
		Test.Assert(Near(quad.Offset.X, 2.0f / 16.0f) && Near(quad.Offset.Y, -8.0f / 16.0f));

		let pivot = SpriteFrameQuad.PivotOffset(.(2.0f, 3.0f), .(0.5f, 0.0f));
		Test.Assert(Near(pivot.X, 0.0f) && Near(pivot.Y, 1.5f));
	}
}
