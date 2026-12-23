using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Image;
using Sedulous.Image.IO;
using Sedulous.RHI;

namespace Sedulous.RHI.Capture;

/// The backbuffer to PNG capture behind DefaultApplication.CaptureScreenshot, the F11 hotkey
/// and the --screenshot flags.
///
/// The whole path: arm, copy the presented backbuffer inside the frame (RenderTarget to
/// CopySrc and back, so the host's own Present transition still holds), then once the GPU is
/// done map the 256 byte aligned rows into a tight RGBA8 image, swizzle a BGRA surface, and
/// write the PNG through the image loader.
///
/// Two halves so each is testable on its own: Record needs a live encoder and a copy capable
/// backbuffer (the Vulkan surface carries TRANSFER_SRC where the driver allows; the WebGPU
/// swapchain asks for CopySrc when the surface offers it); Complete needs only the mapped
/// bytes.
class ScreenshotCapture
{
	/// Vulkan and WebGPU buffer copy row pitch.
	public const uint32 cRowAlignment = 256;

	private String mPath = new .() ~ delete _;
	private bool mArmed = false;
	private bool mRecorded = false;
	private BufferHandle mReadback = .Invalid;
	private uint64 mReadbackSize = 0;
	private uint32 mWidth = 0;
	private uint32 mHeight = 0;
	private uint32 mBytesPerRow = 0;
	private TextureFormat mFormat = .RGBA8Unorm;
	/// The recorded frame's turn, undone on Complete.
	private ContentRotation mPreRotation = .None;

	/// A capture left recorded at destruction was never completed; the owning application
	/// releases the buffer through Release(device) in its shutdown, since there is no device
	/// here.
	public ~this()
	{
		mRecorded = false;
	}

	/// Arms: the next Record copies the frame to `path`.
	public void Request(StringView path)
	{
		mPath.Set(path);
		mArmed = true;
	}

	public bool Armed => mArmed;
	/// A copy was recorded and awaits Complete once the GPU has run it.
	public bool Recorded => mRecorded;
	public StringView Path => mPath;

	/// Whether a surface format can be written as an 8 bit PNG: the 8 bit RGBA and BGRA
	/// surfaces straight through, and RGBA16Float, the viewports' LINEAR target (the tonemap
	/// and the UI both write linear there), encoded to sRGB bytes.
	public static bool CanCapture(TextureFormat format)
	{
		switch (format)
		{
		case .RGBA8Unorm, .RGBA8UnormSrgb, .BGRA8Unorm, .BGRA8UnormSrgb, .RGBA16Float:
			return true;
		default:
			return false;
		}
	}

	public static uint32 BytesPerPixel(TextureFormat format) => (format == .RGBA16Float) ? 8 : 4;

	public static bool IsBgra(TextureFormat format)
	{
		return (format == .BGRA8Unorm) || (format == .BGRA8UnormSrgb);
	}

	/// Records the copy into `encoder` while `backbuffer` sits in `state`, and leaves it there:
	/// RenderTarget for a presented backbuffer (the state the host hands the frame over in and
	/// expects back), ShaderRead for an editor viewport's finished colour target. Disarms; false
	/// when nothing was armed, the format cannot be captured, or the readback buffer could not
	/// be made, each logged, so a silent no-op never passes for a screenshot.
	/// `originX` / `originY` capture a sub rectangle of that size from there: a letterboxed
	/// game's image without its bars. The PNG is the captured pixels: a view drawn smaller than
	/// its content's resolution is written at the size it was drawn (scaling it back up only
	/// blurred it into something that looked like a font problem). `preRotation` is how the
	/// backbuffer's content is turned from the window's picture (a pre-rotated swap chain's): the
	/// PNG is turned back, the window as it shows.
	public bool Record(IDevice device, ICommandEncoder encoder, TextureHandle backbuffer,
		TextureFormat format, uint32 width, uint32 height, ResourceState state = .RenderTarget,
		uint32 originX = 0, uint32 originY = 0, ContentRotation preRotation = .None)
	{
		if (!mArmed)
			return false;
		mArmed = false;

		if ((!backbuffer.IsValid) || (width == 0) || (height == 0))
		{
			GlobalLog(.Error, "Screenshot: no backbuffer to capture");
			return false;
		}
		if (!CanCapture(format))
		{
			GlobalLog(.Error, scope $"Screenshot: backbuffer format {format} is not an 8 bit RGBA/BGRA or an RGBA16Float surface");
			return false;
		}

		let bytesPerRow = (width * BytesPerPixel(format) + (cRowAlignment - 1)) & ~(cRowAlignment - 1);
		let needed = (uint64)bytesPerRow * height;
		if ((!mReadback.IsValid) || (mReadbackSize < needed))
		{
			Release(device);
			var desc = BufferDesc();
			desc.Size = needed;
			desc.Usage = .CopyDst;
			desc.Memory = .GpuToCpu;
			desc.Label = "screenshot.readback";
			if (!(device.CreateBuffer(desc) case .Ok(let readback)))
			{
				GlobalLog(.Error, scope $"Screenshot: could not create the {needed} byte readback buffer");
				mReadback = .Invalid;
				return false;
			}
			mReadback = readback;
			mReadbackSize = needed;
		}

		encoder.TransitionTexture(backbuffer, state, .CopySrc);
		var region = BufferTextureCopyRegion();
		region.BytesPerRow = bytesPerRow;
		region.RowsPerImage = height;
		region.TextureOrigin = .(originX, originY, 0);
		region.TextureExtent = .(width, height, 1);
		encoder.CopyTextureToBuffer(backbuffer, mReadback, region);
		encoder.TransitionTexture(backbuffer, .CopySrc, state);

		mWidth = width;
		mHeight = height;
		mBytesPerRow = bytesPerRow;
		mFormat = format;
		mPreRotation = preRotation;
		mRecorded = true;
		return true;
	}

	/// Copies the aligned rows the GPU wrote into a tight RGBA8 image: BGRA swizzled, a 16 bit
	/// float texel clamped to [0, 1] and sRGB encoded, as the editor encodes it for the screen
	/// (the float target holds linear values; alpha is coverage and stays linear).
	public static void UnpackRows(uint8* mapped, uint32 bytesPerRow, uint32 width, uint32 height,
		TextureFormat format, Span<uint8> outRgba)
	{
		let bgra = IsBgra(format);
		let half = format == .RGBA16Float;
		let bytesPerPixel = BytesPerPixel(format);
		for (uint32 y = 0; y < height; y++)
		{
			let src = mapped + (int)y * (int)bytesPerRow;
			let dst = outRgba.Ptr + (int)y * (int)width * 4;
			for (uint32 x = 0; x < width; x++)
			{
				let s = src + (int)x * (int)bytesPerPixel;
				let d = dst + (int)x * 4;
				if (half)
				{
					let texel = (uint16*)s;
					for (int c < 3)
					{
						let linear = Math.Clamp(PixelFormats.HalfToFloat(texel[c]), 0.0f, 1.0f);
						float encoded = LinearToSrgb(linear) * 255.0f + 0.5f;
						d[c] = (uint8)encoded;
					}
					d[3] = PixelFormats.HalfToUnorm8(texel[3]);
					continue;
				}
				d[0] = bgra ? s[2] : s[0];
				d[1] = s[1];
				d[2] = bgra ? s[0] : s[2];
				d[3] = s[3];
			}
		}
	}

	/// After the GPU has finished the recorded copy, which the caller waits for with a fence
	/// or WaitIdle: maps the readback, unpacks it into `outImage` as RGBA8 and writes the PNG
	/// at Path. Consumes the recording. The image is filled as well so a test can look at it.
	public Result<void, ErrorCode> Complete(IDevice device, Image outImage)
	{
		if (ReadPixels(device, outImage) case .Err(let error))
			return .Err(error);
		return Save(outImage, mPath);
	}

	/// The first half of Complete, the part that needs the device: maps the readback once the
	/// GPU has finished the copy and unpacks it into `outImage` (RGBA8), turned back to the
	/// window as it shows. Consumes the recording. Save writes the image, and need not run on the
	/// thread that owns the device.
	public Result<void, ErrorCode> ReadPixels(IDevice device, Image outImage)
	{
		if (!mRecorded)
			return .Err(.Internal); // nothing recorded
		mRecorded = false;

		let mapped = (uint8*)device.Map(mReadback);
		if (mapped == null)
		{
			GlobalLog(.Error, "Screenshot: could not map the readback buffer");
			Release(device);
			return .Err(.Unknown);
		}

		let rgba = scope List<uint8>();
		rgba.Resize((int)mWidth * (int)mHeight * 4);
		UnpackRows(mapped, mBytesPerRow, mWidth, mHeight, mFormat, .(rgba.Ptr, rgba.Count));
		device.Unmap(mReadback);

		var width = mWidth;
		var height = mHeight;
		var pixels = rgba;
		if (mPreRotation != .None)
		{
			pixels = TurnBack(.(rgba.Ptr, rgba.Count), width, height, mPreRotation, .. scope:: List<uint8>());
			if (ContentFit.TurnSwapsSides(mPreRotation))
				Swap!(width, height);
		}
		outImage.ReplaceData(width, height, .RGBA8, .(pixels.Ptr, pixels.Count));
		return .Ok;
	}

	/// The second half of Complete: writes `image` as the PNG at `path`, and logs the outcome.
	public static Result<void, ErrorCode> Save(Image image, StringView path)
	{
		let saved = ImageIO.SaveImage(image, path, .PNG);
		if (saved case .Err)
			GlobalLog(.Error, scope $"Screenshot: could not write '{path}'");
		else
			GlobalLog(.Information, scope $"Screenshot: wrote '{path}' ({image.Width}x{image.Height})");
		return saved;
	}

	/// RGBA8 pixels of a `width` x `height` image whose content is a picture turned by `turn`
	/// (ContentFit.TurnPoint), turned back into `outPixels`: the picture as it was, its sides
	/// swapped back on a quarter.
	public static void TurnBack(Span<uint8> rgba, uint32 width, uint32 height, ContentRotation turn, List<uint8> outPixels)
	{
		let swaps = ContentFit.TurnSwapsSides(turn);
		let outWidth = swaps ? height : width;
		let outHeight = swaps ? width : height;
		outPixels.Resize((int)outWidth * (int)outHeight * 4);
		let picture = Float2((float)outWidth, (float)outHeight);
		for (uint32 y < outHeight)
		{
			for (uint32 x < outWidth)
			{
				// The picture's pixel centre, where it was drawn in the turned image.
				let at = ContentFit.TurnPoint(.((float)x + 0.5f, (float)y + 0.5f), turn, picture);
				let sx = Math.Min((uint32)at.X, width - 1);
				let sy = Math.Min((uint32)at.Y, height - 1);
				Internal.MemCpy(&outPixels[((int)y * (int)outWidth + (int)x) * 4], &rgba[((int)sy * (int)width + (int)sx) * 4], 4);
			}
		}
	}

	/// Drops the readback buffer, for device teardown.
	public void Release(IDevice device)
	{
		if (mReadback.IsValid)
			device.DestroyBuffer(ref mReadback);
		mReadback = .Invalid;
		mReadbackSize = 0;
		mRecorded = false;
	}
}
