using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Sprites;
using Sedulous.Xml;
using Sedulous.Xml.Serialization;

namespace Sedulous.Sprites.Tests;

/// A sheet's frames in their stored form: one line a frame in text, fields in binary.
class SpriteFrameListTests
{
	private static SpriteFrame Frame(StringView name, int32 x, int32 y, int32 width, int32 height)
	{
		return new SpriteFrame(name, x, y, width, height, .Zero, width, height, false);
	}

	/// Frames whose names and numbers would trip a looser form: names that read like flags, names
	/// with spaces at their ends, fractional and negative offsets, an offset on a frame of full
	/// size, and an empty name. Appended to `outFrames`, the caller's to delete.
	private static void Awkward(List<SpriteFrame> outFrames)
	{
		outFrames.Add(Frame("plain.png", 2, 2, 32, 48));
		outFrames.Add(Frame("r 1.png", 0, 0, 1, 1));
		outFrames.Add(Frame("trim 1 2 3 4 x", 0, 0, 1, 1));
		outFrames.Add(Frame("  spaced both ends  ", 4, 4, 8, 8));
		outFrames.Add(Frame("", 1, 1, 1, 1));
		let trimmed = Frame("ray_004.png", 10, 20, 30, 40);
		trimmed.Offset = .(-80.5f, 499.5f);
		trimmed.SourceWidth = 64;
		trimmed.SourceHeight = 48;
		outFrames.Add(trimmed);
		let turned = Frame("r 1.png", 1, 2, 3, 4);
		turned.Rotated = true;
		outFrames.Add(turned);
		let both = Frame("trim 1 2 3 4 x", 5, 6, 7, 8);
		both.Rotated = true;
		both.SourceWidth = 9;
		outFrames.Add(both);
		let offsetOnly = Frame("shifted.png", 0, 0, 16, 16);
		offsetOnly.Offset = .(0.1f, -3.0f);
		outFrames.Add(offsetOnly);
	}

	private static void CheckSame(SpriteFrame expected, SpriteFrame actual)
	{
		Test.Assert(actual.Name == expected.Name, scope $"'{actual.Name}' for '{expected.Name}'");
		Test.Assert((actual.X == expected.X) && (actual.Y == expected.Y));
		Test.Assert((actual.Width == expected.Width) && (actual.Height == expected.Height));
		Test.Assert((actual.Offset.X == expected.Offset.X) && (actual.Offset.Y == expected.Offset.Y), expected.Name);
		Test.Assert((actual.SourceWidth == expected.SourceWidth) && (actual.SourceHeight == expected.SourceHeight), expected.Name);
		Test.Assert(actual.Rotated == expected.Rotated);
	}

	[Test]
	public static void APlainFrameIsItsRectangleADashAndItsName()
	{
		let frame = scope SpriteFrame("plain.png", 2, 2, 32, 48, .Zero, 32, 48, false);
		Test.Assert(SpriteFrameList.Format(frame, .. scope .()) == "2 2 32 48 - plain.png");
	}

	[Test]
	public static void ATrimmedFrameCarriesItsOffsetAndSourceSizeAfterAT()
	{
		let frame = scope SpriteFrame("ray_004.png", 10, 20, 30, 40, .(-80.5f, 499.5f), 64, 48, true);
		let line = SpriteFrameList.Format(frame, .. scope .());
		Test.Assert(line == "10 20 30 40 rt -80.5 499.5 64 48 ray_004.png", line);
	}

	[Test]
	public static void AnOffsetOnAFrameOfFullSizeIsStoredAsATrim()
	{
		let frame = scope SpriteFrame("shifted.png", 0, 0, 16, 16, .(0.5f, 0.0f), 16, 16, false);
		Test.Assert(SpriteFrameList.IsTrimmed(frame));
		let line = SpriteFrameList.Format(frame, .. scope .());
		Test.Assert(line == "0 0 16 16 t 0.5 0 16 16 shifted.png", line);
	}

	[Test]
	public static void EveryAwkwardFrameReadsBackAsItWasWritten()
	{
		let frames = scope List<SpriteFrame>();
		defer { ClearAndDeleteItems!(frames); }
		Awkward(frames);
		for (let frame in frames)
		{
			let read = scope SpriteFrame();
			let line = SpriteFrameList.Format(frame, .. scope .());
			Test.Assert(SpriteFrameList.TryParse(line, read), line);
			CheckSame(frame, read);
		}
	}

	[Test]
	public static void ALineOutOfTheFormIsRefused()
	{
		String[?] lines = .("", "1 2 3 4", "1 2 3 4 -", "1 2 3 4 x name", "1 2 3 4 t 0 0 name",
			"1  2 3 4 - name", "a 2 3 4 - name");
		for (let line in lines)
			Test.Assert(!SpriteFrameList.TryParse(line, scope SpriteFrame()), line);
	}

	private static void WriteText(SpriteFrameList list, String outText)
	{
		let writer = scope XmlSerializer();
		writer.Key("frames");
		list.Serialize(writer);
		Test.Assert(writer.IsOk);
		writer.GetOutput(outText);
	}

	[Test]
	public static void TheListRoundTripsInTextOneStringAFrame()
	{
		let list = scope SpriteFrameList();
		Awkward(list.Items);
		let text = WriteText(list, .. scope .());
		Test.Assert(text.Contains("<string>2 2 32 48 - plain.png</string>"), text);

		let document = scope XmlDocument();
		Test.Assert(document.Parse(text) == .Ok);
		let reader = scope XmlSerializer(document);
		let read = scope SpriteFrameList();
		reader.Key("frames");
		read.Serialize(reader);
		Test.Assert(reader.IsOk);
		Test.Assert(read.Items.Count == list.Items.Count);
		for (int i < list.Items.Count)
			CheckSame(list.Items[i], read.Items[i]);
	}

	[Test]
	public static void TheListRoundTripsInBinary()
	{
		let list = scope SpriteFrameList();
		Awkward(list.Items);
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			list.Serialize(writer);
			Test.Assert(writer.IsOk);
		}
		Test.Assert(stream.Seek(0, .Begin) == 0);
		let read = scope SpriteFrameList();
		let reader = scope BinarySerializer(stream, .Read);
		read.Serialize(reader);
		Test.Assert(reader.IsPayloadOk);
		Test.Assert(read.Items.Count == list.Items.Count);
		for (int i < list.Items.Count)
			CheckSame(list.Items[i], read.Items[i]);
	}

	[Test]
	public static void AStoredLineOutOfTheFormFailsThePayload()
	{
		let list = scope SpriteFrameList();
		list.Items.Add(Frame("name", 1, 2, 3, 4));
		let text = WriteText(list, .. scope .());
		Test.Assert(text.Contains("1 2 3 4 - name"), text);
		text.Replace("1 2 3 4 - name", "1 2 3 4 ? name");

		let document = scope XmlDocument();
		Test.Assert(document.Parse(text) == .Ok);
		let reader = scope XmlSerializer(document);
		let read = scope SpriteFrameList();
		reader.Key("frames");
		read.Serialize(reader);
		Test.Assert(!reader.IsPayloadOk);
		Test.Assert(read.Items.IsEmpty);
	}
}
