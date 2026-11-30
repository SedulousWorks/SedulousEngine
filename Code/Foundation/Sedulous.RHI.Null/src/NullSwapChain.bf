using System;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Null;

/// A swap chain that cycles an index over back buffers that do not exist.
///
/// Cycling matters: a caller that keys per frame resources on CurrentImageIndex is
/// exercised properly headlessly, and one that assumed the index never moved would be
/// caught here rather than on a real device.
class NullSwapChain : ISwapChain
{
	private NullTexture mTexture = new .() ~ delete _;
	private NullTextureView mView = new .() ~ delete _;
	private NullTextureView mAlternateView = new .() ~ delete _;
	/// Its images in its device's tables while it holds them, taken back out as it goes: they are
	/// its own, not the tables'.
	private NullDevice mDevice;
	private TextureHandle mTextureHandle;
	private TextureViewHandle mViewHandle;
	private TextureViewHandle mAlternateViewHandle;

	private TextureFormat mFormat = .BGRA8UnormSrgb;
	private TextureFormat mAlternate = .Undefined;
	private uint32 mWidth = 0;
	private uint32 mHeight = 0;
	private uint32 mBufferCount = 2;
	private uint32 mImageIndex = 0;
	/// As it was asked for, for a test to read.
	private PresentMode mPresentMode = .Fifo;
	/// The device's display turn, when asked to pre-rotate.
	private ContentRotation mRotation = .None;

	/// `rotation`, the turn its images are drawn with: the device's display turn when the
	/// descriptor asked to pre-rotate, else none.
	public ~this()
	{
		if (mDevice != null)
		{
			mDevice.Textures.Remove(ref mTextureHandle);
			mDevice.Views.Remove(ref mViewHandle);
			mDevice.Views.Remove(ref mAlternateViewHandle);
		}
	}

	public void Initialize(NullDevice device, SwapChainDesc desc, ContentRotation rotation = .None)
	{
		mDevice = device;
		mRotation = rotation;
		mPresentMode = desc.PresentMode;
		mFormat = desc.Format;
		// Nothing to refuse: a twin request is honoured, as a capable device would.
		mAlternate = (desc.AlternateViewFormat == TextureFormats.SrgbTwin(desc.Format))
			? desc.AlternateViewFormat : .Undefined;
		let swaps = ContentFit.TurnSwapsSides(mRotation);
		mWidth = swaps ? desc.Height : desc.Width;
		mHeight = swaps ? desc.Width : desc.Height;
		// At least one, so AcquireNextImage cannot divide by zero on a descriptor that
		// asked for none.
		mBufferCount = (desc.BufferCount > 0) ? desc.BufferCount : 1;

		var textureDesc = TextureDesc();
		textureDesc.Format = mFormat;
		textureDesc.Width = mWidth;
		textureDesc.Height = mHeight;
		textureDesc.Usage = .RenderTarget;
		textureDesc.AlternateViewFormat = mAlternate;
		mTexture.Initialize(textureDesc);
		mTextureHandle = device.Textures.Add(mTexture, "swap chain image");

		var viewDesc = TextureViewDesc();
		viewDesc.Format = mFormat;
		mView.Initialize(mTextureHandle, viewDesc);
		mViewHandle = device.Views.Add(mView, "swap chain image/view");
		var alternateDesc = viewDesc;
		alternateDesc.Format = mAlternate;
		mAlternateView.Initialize(mTextureHandle, alternateDesc);
		mAlternateViewHandle = device.Views.Add(mAlternateView, "swap chain image/alternate view");
	}

	public TextureFormat Format => mFormat;
	/// The present mode it was made in.
	public PresentMode PresentMode => mPresentMode;
	public uint32 Width => mWidth;
	public uint32 Height => mHeight;
	public uint32 BufferCount => mBufferCount;
	public uint32 CurrentImageIndex => mImageIndex;

	/// Faults for tests, each taken once: what the next acquire, present or resize answers.
	public Result<void, ErrorCode> NextAcquire = .Ok;
	public Result<void, ErrorCode> NextPresent = .Ok;
	public bool NextResizeFails = false;
	/// Resize calls, failed ones included.
	public uint32 Resizes = 0;

	public Result<void, ErrorCode> AcquireNextImage()
	{
		let fault = NextAcquire;
		NextAcquire = .Ok;
		if (fault case .Err)
			return fault;
		mImageIndex = (mImageIndex + 1) % mBufferCount;
		return .Ok;
	}

	public TextureHandle CurrentTexture => mTextureHandle;
	public TextureViewHandle CurrentTextureView => mViewHandle;
	public TextureFormat AlternateViewFormat => mAlternate;
	public ContentRotation PreRotation => mRotation;
	public TextureViewHandle CurrentAlternateTextureView => (mAlternate != .Undefined) ? mAlternateViewHandle : .Invalid;

	/// The queue the last Present was given.
	///
	/// Recorded because a real backend CASTS this to its own queue type, so a layer that
	/// forwards a wrapper instead of the queue it wraps silently fails to present. Nothing
	/// here casts, so without this the Null backend cannot show that difference and a
	/// validation layer that forgot to unwrap would pass its tests.
	public IQueue LastPresentQueue { get; private set; } = null;

	public Result<void, ErrorCode> Present(IQueue queue)
	{
		LastPresentQueue = queue;
		let fault = NextPresent;
		NextPresent = .Ok;
		return fault;
	}

	public Result<void> Resize(uint32 width, uint32 height)
	{
		Resizes++;
		if (NextResizeFails)
		{
			NextResizeFails = false;
			return .Err;
		}
		let swaps = ContentFit.TurnSwapsSides(mRotation);
		mWidth = swaps ? height : width;
		mHeight = swaps ? width : height;
		return .Ok;
	}
}
