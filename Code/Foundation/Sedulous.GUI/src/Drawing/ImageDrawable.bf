using System;
using Sedulous.Core;
using Sedulous.Image;

namespace Sedulous.GUI;

// ImageDrawable: draws an image, or a region of one (a sprite), stretched to fill the destination
// rect, with a tint. SpriteClipDrawable plays a sprite atlas's clip. Derived from eepp's
// Texture/TextureRegion drawing (batched textured quad); maps to VG's DrawImage. The image is
// owned elsewhere (theme/atlas/resource provider) and borrowed here.

class ImageDrawable : Drawable
{
	/// Borrowed; it must outlive the drawable.
	public ImageData Image = null;
	public Color Tint = .White;
	/// The part of Image to draw, and the frame it sits in (a sprite); empty: all of Image.
	public Rectangle Region = .();
	public Float2 FrameSize = .Zero;
	public Float2 FrameOffset = .Zero;

	public this() { }

	public this(ImageData image, Color tint = .White)
	{
		Image = image;
		Tint = tint;
	}

	public this(SpriteImage sprite)
	{
		Image = sprite.Sheet;
		Region = sprite.Region;
		FrameSize = sprite.FrameSize;
		FrameOffset = sprite.FrameOffset;
	}

	private SpriteImage Sprite
	{
		get
		{
			var sprite = SpriteImage();
			sprite.Sheet = Image;
			sprite.Region = Region;
			sprite.FrameSize = FrameSize;
			sprite.FrameOffset = FrameOffset;
			return sprite;
		}
	}

	public override void Draw(DrawContext ctx, Rect dest)
	{
		DrawSprite(ctx, Sprite, dest, Tint);
	}

	public override void DrawTinted(DrawContext ctx, Rect dest, Color tint)
	{
		DrawSprite(ctx, Sprite, dest, .(Tint.R * tint.R, Tint.G * tint.G, Tint.B * tint.B, Tint.A * tint.A));
	}

	public override Float2? IntrinsicSize
	{
		get
		{
			if (Image == null)
				return null;
			return Sprite.Size;
		}
	}

	/// Draws `sprite` into `dest`, the whole frame stretched to it (a trimmed frame's region placed
	/// in it as it was cut), multiplied by `tint`.
	public static void DrawSprite(DrawContext ctx, SpriteImage sprite, Rect dest, Color tint)
	{
		if (sprite.Sheet == null)
			return;
		let region = ((sprite.Region.Width > 0.0f) && (sprite.Region.Height > 0.0f))
			? sprite.Region
			: Rectangle(0.0f, 0.0f, (float)sprite.Sheet.Width, (float)sprite.Sheet.Height);
		let frame = sprite.Size;
		if ((frame.X <= 0.0f) || (frame.Y <= 0.0f))
			return;
		let sx = dest.Width / frame.X;
		let sy = dest.Height / frame.Y;
		let trimmed = (sprite.FrameSize.X > 0.0f) && (sprite.FrameSize.Y > 0.0f);
		let at = trimmed
			? Rectangle(dest.X + sprite.FrameOffset.X * sx, dest.Y + sprite.FrameOffset.Y * sy, region.Width * sx, region.Height * sy)
			: dest.ToRectangle();
		ctx.VG.DrawImage(sprite.Sheet, at, region, tint);
	}
}

/// A sprite atlas's clip, played on the GUI's clock: its frames in turn, each held its time, round
/// and round or once, ending on the last. Advance moves it on; the widget that shows it calls that
/// each frame while IsAnimated.
class SpriteClipDrawable : Drawable
{
	private SpriteClipImage mClip ~ delete _;
	private float mTime = 0.0f;
	private int mFrame = 0;
	private bool mFinished = false;

	/// OWNERSHIP of `clip` transfers.
	public this(SpriteClipImage clip)
	{
		mClip = clip;
	}

	public int CurrentFrame => mFrame;

	public override void Draw(DrawContext ctx, Rect dest)
	{
		DrawTinted(ctx, dest, .White);
	}

	public override void DrawTinted(DrawContext ctx, Rect dest, Color tint)
	{
		if (!mClip.Frames.IsEmpty)
			ImageDrawable.DrawSprite(ctx, mClip.Frames[mFrame], dest, tint);
	}

	/// The first frame's size: a clip whose frames differ in size keeps one box.
	public override Float2? IntrinsicSize
	{
		get
		{
			if (mClip.Frames.IsEmpty)
				return null;
			return mClip.Frames[0].Size;
		}
	}

	public override bool IsAnimated => (mClip.Frames.Count > 1) && !mFinished;

	public override bool Advance(TimeSpan elapsed)
	{
		if (!IsAnimated)
			return false;
		let hold = Max(mClip.SecondsPerFrame, 0.001f);
		mTime += (float)elapsed.TotalSeconds;
		let count = mClip.Frames.Count;
		var frame = (int)(mTime / hold);
		if (frame >= count)
		{
			if (mClip.Loop)
			{
				let length = hold * (float)count;
				mTime -= length * Floor(mTime / length);
				frame = Math.Min((int)(mTime / hold), count - 1);
			}
			else
			{
				frame = count - 1;
				mFinished = true;
			}
		}
		let changed = frame != mFrame;
		mFrame = frame;
		return changed;
	}
}
