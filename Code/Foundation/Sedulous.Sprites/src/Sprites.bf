using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;

namespace Sedulous.Sprites;

// A sprite sheet's frames and clips.
//
// A frame is a named rectangle of a sheet, trimmed and turned as a packer stores it; a clip is a
// named run of frames played at a steady rate, once or looping, with events at some of its frames.
// SpriteClipClock says which frame a clip shows at a time and which events a stretch of play
// passes, pure, so an animator, an editor's preview and a test agree. SpriteFrameQuad is the quad a
// frame draws as. CocosSpriteSheet reads a cocos2d sheet's property list (formats 0 to 3), through
// PropertyList, which reads any XML property list into JSON values.

/// One named picture on a sheet. Its rectangle is where it lies on the sheet in pixels, top left
/// origin, and its width and height are the picture's own; a rotated frame is stored turned a
/// quarter clockwise, so it covers height by width on the sheet. A trimmed frame lost its
/// transparent border: its source size is the picture before trimming, and its offset is how far the
/// kept rectangle's centre lies from the source's centre, in pixels with y up.
[Serializable]
[Reflect(.All)]
class SpriteFrame
{
	[DisplayName("Name")]
	public String Name = new .() ~ delete _;
	[DisplayName("X")]
	public int32 X;
	[DisplayName("Y")]
	public int32 Y;
	[DisplayName("Width")]
	public int32 Width;
	[DisplayName("Height")]
	public int32 Height;
	/// The kept rectangle's centre from the untrimmed picture's, y up.
	[DisplayName("Trim Offset")]
	public Float2 Offset;
	[DisplayName("Source Width")]
	public int32 SourceWidth;
	[DisplayName("Source Height")]
	public int32 SourceHeight;
	/// Stored turned a quarter clockwise on the sheet.
	[DisplayName("Rotated")]
	public bool Rotated;

	public this() {}

	public this(StringView name, int32 x, int32 y, int32 width, int32 height, Float2 offset, int32 sourceWidth, int32 sourceHeight, bool rotated)
	{
		Name.Set(name);
		X = x;
		Y = y;
		Width = width;
		Height = height;
		Offset = offset;
		SourceWidth = sourceWidth;
		SourceHeight = sourceHeight;
		Rotated = rotated;
	}

	public void CopyFrom(SpriteFrame other)
	{
		Name.Set(other.Name);
		X = other.X;
		Y = other.Y;
		Width = other.Width;
		Height = other.Height;
		Offset = other.Offset;
		SourceWidth = other.SourceWidth;
		SourceHeight = other.SourceHeight;
		Rotated = other.Rotated;
	}
}

/// A name a clip raises as it shows one of its frames.
[Serializable]
[Reflect(.All)]
class SpriteClipEvent
{
	/// The clip's frame, from nought, as it comes on screen.
	[DisplayName("Frame")]
	public int32 Frame;
	[DisplayName("Name")]
	public String Name = new .() ~ delete _;

	public this() {}

	public this(int32 frame, StringView name)
	{
		Frame = frame;
		Name.Set(name);
	}
}

/// A named run of a sheet's frames, each held for the same time, played once or round and round,
/// with events at some of its frames.
[Serializable]
[Reflect(.All)]
class SpriteClip
{
	[DisplayName("Name")]
	public String Name = new .() ~ delete _;
	/// The sheet's frame names, in the order they play.
	[DisplayName("Frames")]
	public List<String> Frames = new .() ~ DeleteContainerAndItems!(_);
	[DisplayName("Seconds per Frame")]
	public float SecondsPerFrame = 0.1f;
	[DisplayName("Loop")]
	public bool Loop = true;
	[DisplayName("Events")]
	public List<SpriteClipEvent> Events = new .() ~ DeleteContainerAndItems!(_);

	/// One pass through every frame.
	public float Duration => (float)Frames.Count * Math.Max(SecondsPerFrame, 0.0f);

	public void CopyFrom(SpriteClip other)
	{
		Name.Set(other.Name);
		ClearAndDeleteItems!(Frames);
		for (let frame in other.Frames)
			Frames.Add(new .(frame));
		SecondsPerFrame = other.SecondsPerFrame;
		Loop = other.Loop;
		ClearAndDeleteItems!(Events);
		for (let clipEvent in other.Events)
			Events.Add(new .(clipEvent.Frame, clipEvent.Name));
	}

	/// The names in `frameNames` that start with `prefix` and end, before any extension, in a
	/// number, ordered by that number: walk_0, walk_1 ... walk_10 rather than as text sorts them. A
	/// name with no number after the prefix sorts first, by its text. Appends new strings the
	/// caller owns.
	public static void FramesWithPrefix(Span<String> frameNames, StringView prefix, List<String> outFrames)
	{
		let found = scope List<(int64 number, String name)>();
		for (let name in frameNames)
		{
			if (name.StartsWith(prefix))
				found.Add((TrailingNumber(StringView(name, prefix.Length)), name));
		}
		found.Sort(scope (a, b) => (a.number != b.number) ? a.number <=> b.number : String.Compare(a.name, b.name, false));
		for (let entry in found)
			outFrames.Add(new .(entry.name));
	}

	/// The digits that end `rest` before its extension, minus one when there are none.
	private static int64 TrailingNumber(StringView rest)
	{
		let dot = rest.LastIndexOf('.');
		let stem = (dot >= 0) ? StringView(rest, 0, dot) : rest;
		var start = stem.Length;
		while ((start > 0) && stem[start - 1].IsDigit)
			start--;
		if (start == stem.Length)
			return -1;
		if (int64.Parse(StringView(stem, start)) case .Ok(let number))
			return number;
		return -1;
	}
}

/// Which frame a clip shows at a time from its start, and which of its events a stretch of play
/// passes.
static class SpriteClipClock
{
	/// The frame, from nought, the clip shows `time` seconds in: round and round for a looping
	/// clip, and held on its last for one played once, which has `outEnded` from its duration on.
	/// Minus one for a clip with no frames.
	public static int32 FrameAt(SpriteClip clip, float time, out bool outEnded)
	{
		outEnded = false;
		let count = (int32)clip.Frames.Count;
		if (count == 0)
		{
			outEnded = !clip.Loop;
			return -1;
		}
		if (clip.SecondsPerFrame <= 0.0f)
		{
			outEnded = !clip.Loop;
			return clip.Loop ? 0 : count - 1;
		}
		let step = (int64)Math.Floor(Math.Max(time, 0.0f) / clip.SecondsPerFrame);
		if (clip.Loop)
			return (int32)(step % count);
		if (step >= count)
		{
			outEnded = true;
			return count - 1;
		}
		return (int32)step;
	}

	/// Adds to `outEvents` (borrowed from the clip) the clip's events whose frames come on screen in
	/// [from, to): a frame's event at its start, so the first stretch from nought raises the first
	/// frame's, and each pass of a looping clip raises its events again.
	public static void EventsBetween(SpriteClip clip, float from, float to, List<SpriteClipEvent> outEvents)
	{
		let frameTime = clip.SecondsPerFrame;
		let count = (int32)clip.Frames.Count;
		if (clip.Events.IsEmpty || (count == 0) || (frameTime <= 0.0f) || (to <= from))
			return;
		let start = Math.Max(from, 0.0f);
		let duration = (float)count * frameTime;
		let firstPass = (int64)Math.Floor(start / duration);
		let lastPass = clip.Loop ? (int64)Math.Floor(to / duration) : 0;
		for (var pass = firstPass; pass <= lastPass; pass++)
		{
			for (let clipEvent in clip.Events)
			{
				if ((clipEvent.Frame < 0) || (clipEvent.Frame >= count))
					continue;
				let at = (float)pass * duration + (float)clipEvent.Frame * frameTime;
				if ((at >= start) && (at < to))
					outEvents.Add(clipEvent);
			}
		}
	}
}

/// What a frame draws as: a quad of `Size` world units whose centre lies `Offset` from the entity
/// along the quad's right and up, and the part of the sheet it samples, as an origin and an extent
/// in nought to one with v down. `Rotated` says the sheet holds the picture turned a quarter
/// clockwise, which the sampling turns back.
struct SpriteFrameQuad
{
	public Float2 Size;
	public Float2 Offset;
	public Float4 UvRect;
	public bool Rotated;

	/// A frame of a `sheetWidth` by `sheetHeight` sheet at `pixelsPerUnit`, scaled by `scale`,
	/// with the entity at `pivot` of the untrimmed picture: (0, 0) its bottom left, (0.5, 0) its
	/// bottom centre. A trimmed frame's quad covers only what was kept, placed where it lay in the
	/// picture, so the entity stays at the same point of every frame of a clip.
	public static SpriteFrameQuad Of(SpriteFrame frame, int32 sheetWidth, int32 sheetHeight, float pixelsPerUnit, Float2 pivot, Float2 scale)
	{
		let unit = (pixelsPerUnit > 0.0f) ? (1.0f / pixelsPerUnit) : 1.0f;
		let sourceWidth = (float)((frame.SourceWidth > 0) ? frame.SourceWidth : frame.Width);
		let sourceHeight = (float)((frame.SourceHeight > 0) ? frame.SourceHeight : frame.Height);

		// The kept rectangle's centre from the pivot, in pixels: from the picture's bottom left it
		// is half the picture and the trim offset.
		let centreX = 0.5f * sourceWidth + frame.Offset.X - pivot.X * sourceWidth;
		let centreY = 0.5f * sourceHeight + frame.Offset.Y - pivot.Y * sourceHeight;

		let sheetSpanX = (float)(frame.Rotated ? frame.Height : frame.Width);
		let sheetSpanY = (float)(frame.Rotated ? frame.Width : frame.Height);
		let inverseWidth = (sheetWidth > 0) ? (1.0f / (float)sheetWidth) : 0.0f;
		let inverseHeight = (sheetHeight > 0) ? (1.0f / (float)sheetHeight) : 0.0f;
		var quad = SpriteFrameQuad();
		quad.Size = .((float)frame.Width * unit * scale.X, (float)frame.Height * unit * scale.Y);
		quad.Offset = .(centreX * unit * scale.X, centreY * unit * scale.Y);
		quad.UvRect = .((float)frame.X * inverseWidth, (float)frame.Y * inverseHeight, sheetSpanX * inverseWidth, sheetSpanY * inverseHeight);
		quad.Rotated = frame.Rotated;
		return quad;
	}

	/// A whole picture of `size` world units, with the entity at `pivot` of it.
	public static Float2 PivotOffset(Float2 size, Float2 pivot) => .((0.5f - pivot.X) * size.X, (0.5f - pivot.Y) * size.Y);
}
