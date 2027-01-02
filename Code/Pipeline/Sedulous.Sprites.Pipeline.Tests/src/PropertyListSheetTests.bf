using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Sprites;
using Sedulous.Sprites.Pipeline;
using Sedulous.VFS;

namespace Sedulous.Sprites.Pipeline.Tests;

/// Reading a sprite sheet's property list: the frame layouts, the lists that are not sheets, the
/// names a stored line cannot hold, and real sheets (Data/Tests/SpriteSheets, CC0 from
/// OpenDuelyst) whose every frame survives the stored form.
class PropertyListSheetTests
{
	private const String cHead = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">";

	private static void Sheet(StringView body, String outText)
	{
		outText.Append(cHead);
		outText.Append(body);
		outText.Append("</plist>");
	}

	/// Format two, as a packer writes it: one plain frame, one trimmed, one turned.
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

	/// The fixture sheet `name`, read into `outSheet`.
	private static void Fixture(StringView name, PropertyListSpriteSheet outSheet)
	{
		let path = FindDataRoot(.. scope .());
		Test.Assert(!path.IsEmpty);
		path.AppendF("/Tests/SpriteSheets/{}.plist", name);
		let bytes = scope List<uint8>();
		Test.Assert(ReadFile(path, bytes) case .Ok, path);
		Test.Assert(outSheet.Read(StringView((char8*)bytes.Ptr, bytes.Count)) case .Ok, path);
	}

	private static SpriteFrame Named(PropertyListSpriteSheet sheet, StringView name)
	{
		for (let frame in sheet.Frames)
			if (frame.Name == name)
				return frame;
		return null;
	}

	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-5f;

	[Test]
	public static void AFormatTwoSheetReadsItsTextureSizeAndFramesByName()
	{
		let text = FormatTwo(.. scope .());
		Test.Assert(PropertyListSpriteSheet.IsSpriteSheet(text));
		let sheet = scope PropertyListSpriteSheet();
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
		let sheet = scope PropertyListSpriteSheet();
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
		Test.Assert(!PropertyListSpriteSheet.IsSpriteSheet(particles));
		Test.Assert(scope PropertyListSpriteSheet().Read(particles) case .Err(.InvalidArgument));
		Test.Assert(!PropertyListSpriteSheet.IsSpriteSheet("not xml"));

		let unknown = Sheet("<dict><key>frames</key><dict/><key>metadata</key><dict><key>format</key><integer>7</integer></dict></dict>", .. scope .());
		Test.Assert(scope PropertyListSpriteSheet().Read(unknown) case .Err(.NotSupported));

		let noRect = Sheet("<dict><key>frames</key><dict><key>a</key><dict/></dict><key>metadata</key><dict><key>format</key><integer>2</integer></dict></dict>", .. scope .());
		Test.Assert(scope PropertyListSpriteSheet().Read(noRect) case .Err(.InvalidArgument));
	}

	[Test]
	public static void AFrameNameAStoredLineCannotHoldIsRefused()
	{
		for (let name in scope StringView[]("", "two\nlines.png", "return\r.png"))
		{
			let body = scope String("<dict><key>frames</key><dict><key>");
			body.Append(name);
			body.Append("</key><dict><key>frame</key><string>{{0,0},{4,4}}</string></dict></dict>" +
				"<key>metadata</key><dict><key>format</key><integer>2</integer></dict></dict>");
			let sheet = scope PropertyListSpriteSheet();
			Test.Assert(sheet.Read(Sheet(body, .. scope .())) case .Err(.InvalidArgument), scope $"'{name}'");
			Test.Assert(sheet.Frames.IsEmpty);
		}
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
	public static void EveryFrameOfARealSheetSurvivesTheStoredForm()
	{
		(StringView name, int frames, int rotated)[?] sheets = .(("fx_distortion_hex_shield", 10, 7), ("tiles_board", 23, 2),
			("tiles_action", 9, 1), ("rays", 6, 2));
		for (let expected in sheets)
		{
			let sheet = scope PropertyListSpriteSheet();
			Fixture(expected.name, sheet);
			Test.Assert(sheet.Frames.Count == expected.frames, scope String(expected.name));
			int rotated = 0;
			for (let frame in sheet.Frames)
			{
				if (frame.Rotated)
					rotated++;
				let read = scope SpriteFrame();
				let line = SpriteFrameList.Format(frame, .. scope .());
				Test.Assert(SpriteFrameList.TryParse(line, read), line);
				Test.Assert(read.Name == frame.Name);
				Test.Assert((read.X == frame.X) && (read.Y == frame.Y) && (read.Width == frame.Width) && (read.Height == frame.Height));
				Test.Assert((read.Offset.X == frame.Offset.X) && (read.Offset.Y == frame.Offset.Y), line);
				Test.Assert((read.SourceWidth == frame.SourceWidth) && (read.SourceHeight == frame.SourceHeight) && (read.Rotated == frame.Rotated));
			}
			Test.Assert(rotated == expected.rotated, scope String(expected.name));
		}
	}

	[Test]
	public static void ARealSheetsTrimRotationAndFractionalOffsetReadAsItsListGivesThem()
	{
		let sheet = scope PropertyListSpriteSheet();
		Fixture("rays", sheet);
		Test.Assert((sheet.Width == 1024) && (sheet.Height == 1024));

		let far = Named(sheet, "ray_004.png");
		Test.Assert(far != null);
		Test.Assert((far.X == 2) && (far.Y == 1006) && (far.Width == 1) && (far.Height == 1));
		Test.Assert((far.Offset.X == -80.5f) && (far.Offset.Y == 499.5f));
		Test.Assert((far.SourceWidth == 162) && (far.SourceHeight == 1000));
		Test.Assert(!far.Rotated);
		let line = SpriteFrameList.Format(far, .. scope .());
		Test.Assert(line == "2 1006 1 1 t -80.5 499.5 162 1000 ray_004.png", line);

		let turned = Named(sheet, "ray_002.png");
		Test.Assert(turned != null);
		Test.Assert(turned.Rotated);
		Test.Assert((turned.Width == 192) && (turned.Height == 698) && (turned.SourceWidth == 192) && (turned.SourceHeight == 826));
		Test.Assert(turned.Offset.Y == -64.0f);
	}
}
