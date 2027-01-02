using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Sprites;

namespace Sedulous.Sprites.Tests;

/// The clip clock and its events, the frames a prefix names, and the quad a frame draws as.
class SpritesTests
{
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
