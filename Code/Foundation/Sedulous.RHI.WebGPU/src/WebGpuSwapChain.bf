#if !BF_PLATFORM_ANDROID
using System;
using wgpu_Beef;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// The swap chain, over a CONFIGURED WGPUSurface.
///
/// WebGPU has no swapchain object: the surface is configured with a format, a size and a
/// present mode, and each frame BORROWS the current texture. AcquireNextImage wraps the
/// borrowed WGPUTexture - the surface owns it - and creates its view; Present hands it to
/// the compositor and drops the borrow. There is no image index in the API, so a frame
/// counter modulo the buffer count satisfies the RHI's shape.
sealed class WebGpuSwapChain : ISwapChain
{
	private WGPUAdapter mAdapter;
	private WGPUDevice mDevice;
	/// Deferred surface texture release on web; see Present.
	private WebGpuQueue mQueue;
	private WebGpuSurface mSurface;

	private TextureFormat mFormat = .BGRA8UnormSrgb;
	/// SwapChainDesc's AlternateViewFormat.
	private TextureFormat mRequestedAlternate = .Undefined;
	private PresentMode mPresentMode = .Fifo;
	private uint32 mWidth = 0;
	private uint32 mHeight = 0;
	private uint32 mBufferCount = 2;
	private uint32 mFrameIndex = 0;
	private bool mConfigured = false;
	private bool mHaveImage = false;

	private WebGpuTexture mCurrentTexture;
	private WebGpuTextureView mCurrentView;
	/// In AlternateViewFormat, when it is honoured.
	private WebGpuTextureView mCurrentAlternateView;
	private WGPUTexture mOwnedHandle = null;
	/// The current image's handles: in the device's tables while the chain holds it, taken back
	/// out (not retired) as it lets it go, since it is the chain's own.
	private TextureHandle mCurrentTextureHandle;
	private TextureViewHandle mCurrentViewHandle;
	private TextureViewHandle mCurrentAlternateViewHandle;
	/// The device's tables, BORROWED; set before Initialize.
	public WebGpuTables Tables;

	public TextureFormat Format => mFormat;
	public uint32 Width => mWidth;
	public uint32 Height => mHeight;
	public uint32 BufferCount => mBufferCount;
	public uint32 CurrentImageIndex => mFrameIndex % mBufferCount;

	public TextureHandle CurrentTexture => mHaveImage ? mCurrentTextureHandle : .Invalid;
	public TextureViewHandle CurrentTextureView => mHaveImage ? mCurrentViewHandle : .Invalid;

	/// A canvas is presented as it stands; the browser turns the page, not its pixels.
	public ContentRotation PreRotation => .None;

	/// On the web the canvas is configured in its UNORM base format with the sRGB format as a
	/// view (Configure), so a UNORM view of it is always allowed: an asked-for twin is honoured.
	/// Desktop wgpu-native would need surface view formats, which webgpu.h gives no way to ask
	/// about ahead of configuring, so it says Undefined and the host draws through
	/// CurrentTextureView alone.
	public TextureFormat AlternateViewFormat
	{
		get
		{
#if BF_PLATFORM_WASM
			return ((mRequestedAlternate != .Undefined) && (mRequestedAlternate == TextureFormats.SrgbTwin(mFormat)))
				? mRequestedAlternate : .Undefined;
#else
			return .Undefined;
#endif
		}
	}

	public TextureViewHandle CurrentAlternateTextureView => mHaveImage ? mCurrentAlternateViewHandle : .Invalid;

	public ~this()
	{
		Cleanup();
	}

	public Result<void> Initialize(WGPUAdapter adapter, WGPUDevice device, WebGpuQueue queue,
		WebGpuSurface surface, SwapChainDesc desc)
	{
		mAdapter = adapter;
		mDevice = device;
		mQueue = queue;
		mSurface = surface;
		mFormat = desc.Format;
		mRequestedAlternate = desc.AlternateViewFormat;
		mPresentMode = desc.PresentMode;
		mBufferCount = desc.BufferCount;
		return Configure(desc.Width, desc.Height);
	}

	public Result<void, ErrorCode> AcquireNextImage()
	{
		DropCurrent();

		WGPUSurfaceTexture surfaceTexture = .();
		wgpuSurfaceGetCurrentTexture(mSurface.Handle, &surfaceTexture);
		if ((surfaceTexture.status != .WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal)
			&& (surfaceTexture.status != .WGPUSurfaceGetCurrentTextureStatus_SuccessSuboptimal))
		{
			if (surfaceTexture.texture != null)
				wgpuTextureRelease(surfaceTexture.texture);

			// Outdated or lost: configured again by the host, at the same size if that is
			// unchanged (only a size change reconfigured, so the window stayed blank).
			if ((surfaceTexture.status == .WGPUSurfaceGetCurrentTextureStatus_Outdated)
				|| (surfaceTexture.status == .WGPUSurfaceGetCurrentTextureStatus_Lost))
				return .Err(.OutOfDate);
			return .Err(.Unknown);
		}

		// Size the frame from the TEXTURE WE GOT, not the size we configured: on the browser
		// the canvas can resize between configure and acquire, and Chrome hands back the
		// canvas's CURRENT backing texture - rendering with the configured size then fails
		// validation ("Scissor rect ... not contained in the render area") and the whole frame
		// drops. Width and Height feed the frame context AFTER acquire, so every downstream
		// viewport and scissor agrees with the real attachment.
		let acquiredWidth = wgpuTextureGetWidth(surfaceTexture.texture);
		let acquiredHeight = wgpuTextureGetHeight(surfaceTexture.texture);
		if ((acquiredWidth != 0) && (acquiredHeight != 0)
			&& ((acquiredWidth != mWidth) || (acquiredHeight != mHeight)))
		{
			mWidth = acquiredWidth;
			mHeight = acquiredHeight;
		}

		TextureDesc textureDesc = .();
		textureDesc.Format = mFormat;
		textureDesc.Width = mWidth;
		textureDesc.Height = mHeight;
		textureDesc.Usage = .RenderTarget;
		textureDesc.AlternateViewFormat = AlternateViewFormat;

		mCurrentTexture = new WebGpuTexture();
		mCurrentTexture.WrapExternal(surfaceTexture.texture, textureDesc);
		mCurrentTextureHandle = Tables.Textures.Add(mCurrentTexture, "swap chain image");
		// Released at the next AcquireNextImage, or at Cleanup.
		mOwnedHandle = surfaceTexture.texture;

		TextureViewDesc viewDesc = .();
		viewDesc.Format = mFormat;

		mCurrentView = new WebGpuTextureView();
		if (mCurrentView.Initialize(surfaceTexture.texture, mCurrentTextureHandle, textureDesc, viewDesc) case .Err)
		{
			// DropCurrent releases whatever exists, so the borrow goes back even though the
			// image never became current.
			ForgetHandles();
			DeleteAndNullify!(mCurrentView);
			DeleteAndNullify!(mCurrentTexture);
			DropCurrent();
			return .Err(.Unknown);
		}
		if (AlternateViewFormat != .Undefined)
		{
			TextureViewDesc alternateDesc = .();
			alternateDesc.Format = AlternateViewFormat;
			mCurrentAlternateView = new WebGpuTextureView();
			if (mCurrentAlternateView.Initialize(surfaceTexture.texture, mCurrentTextureHandle, textureDesc, alternateDesc) case .Err)
			{
				ForgetHandles();
				DeleteAndNullify!(mCurrentAlternateView);
				DeleteAndNullify!(mCurrentView);
				DeleteAndNullify!(mCurrentTexture);
				DropCurrent();
				return .Err(.Unknown);
			}
		}

		mCurrentViewHandle = Tables.Views.Add(mCurrentView, "swap chain image/view");
		if (mCurrentAlternateView != null)
			mCurrentAlternateViewHandle = Tables.Views.Add(mCurrentAlternateView, "swap chain image/alternate view");
		mHaveImage = true;
		// From here until Present the canvas texture is LIVE, and a yield to the browser would
		// expire it under the frame. See WebGpuApi.YieldToEventLoop.
		WebGpuApi.NoteFrameOpen();
		mFrameIndex++;
		return .Ok;
	}

	public Result<void, ErrorCode> Present(IQueue queue)
	{
		if (!mHaveImage)
			return .Err(.Unknown);

		// The frame is closing, so a yield past this point is no longer mid frame.
		WebGpuApi.NoteFrameClosed();

#if BF_PLATFORM_WASM
		// The browser presents the canvas automatically once the requestAnimationFrame
		// callback - the web runner's frame - returns; emdawnwebgpu ABORTS on an explicit
		// wgpuSurfacePresent.
		//
		// Do NOT release the borrowed surface texture here, or on any fixed frame boundary.
		// On web wgpuQueueSubmit validates and executes ASYNCHRONOUSLY - the browser drains
		// the queue after the rAF returns - so releasing our only reference before this
		// frame's submit has been consumed destroys the texture out from under it:
		// "Destroyed texture used in a submit", and Dawn drops the whole command buffer. That
		// is the startup race that silently killed the one shot IBL env bake, and every
		// resize's reconfigure. Hand the borrow to the queue, which releases it from a work
		// done callback, provably after the submit has been consumed whatever the drain
		// latency.
		if ((mQueue != null) && (mOwnedHandle != null))
		{
			mQueue.ReleaseTextureWhenConsumed(mOwnedHandle);
			mOwnedHandle = null; // the callback owns it now
		}

		// The image STAYS current: the wrapper and its view are torn down by the next
		// acquire's DropCurrent, which by then has no handle left to release.
		return .Ok;
#else
		let status = wgpuSurfacePresent(mSurface.Handle);
		DropCurrent();
		return (status == .WGPUStatus_Success) ? .Ok : .Err(.Unknown);
#endif
	}

	public Result<void> Resize(uint32 width, uint32 height)
	{
		DropCurrent();
		return Configure(width, height);
	}

	public void Cleanup()
	{
		DropCurrent();

		if (mConfigured)
		{
			wgpuSurfaceUnconfigure(mSurface.Handle);
			mConfigured = false;
		}
	}

	/// The non sRGB companion of an sRGB colour format, identity otherwise. A WebGPU canvas
	/// context only accepts a non sRGB config format, so an sRGB swap chain is configured
	/// with this base format plus the sRGB format as a view format.
	private static TextureFormat BaseColorFormat(TextureFormat format)
	{
		switch (format)
		{
		case .BGRA8UnormSrgb: return .BGRA8Unorm;
		case .RGBA8UnormSrgb: return .RGBA8Unorm;
		default: return format;
		}
	}

	/// The sRGB companion of a non sRGB 8 bit colour format, identity otherwise. The inverse
	/// of BaseColorFormat, for adopting the browser's preferred canvas format as an sRGB
	/// backbuffer.
	private static TextureFormat SrgbColorFormat(TextureFormat format)
	{
		switch (format)
		{
		case .BGRA8Unorm: return .BGRA8UnormSrgb;
		case .RGBA8Unorm: return .RGBA8UnormSrgb;
		default: return format;
		}
	}

#if BF_PLATFORM_WASM
	/// The browser's preferred canvas base format, which is formats[0] of the surface caps.
	/// Configuring the canvas with anything else forces an extra copy at present. Falls back
	/// to the engine default when the caps are unavailable, or are not an 8 bit unorm format
	/// this understands.
	private TextureFormat PreferredBaseFormat(TextureFormat fallback)
	{
		WGPUSurfaceCapabilities caps = .();
		if (wgpuSurfaceGetCapabilities(mSurface.Handle, mAdapter, &caps) != .WGPUStatus_Success)
			return fallback;

		if (caps.formatCount == 0)
		{
			// A successful query still allocated the caps members; free before bailing.
			wgpuSurfaceCapabilitiesFreeMembers(caps);
			return fallback;
		}

		let preferred = caps.formats[0];
		wgpuSurfaceCapabilitiesFreeMembers(caps);

		if (preferred == .WGPUTextureFormat_RGBA8Unorm)
			return .RGBA8Unorm;

		if (preferred == .WGPUTextureFormat_BGRA8Unorm)
			return .BGRA8Unorm;

		return fallback;
	}
#endif

#if !BF_PLATFORM_WASM
	/// The requested format when the surface offers it, else the closest thing it does.
	///
	/// Preference order is the requested format, then its sRGB sibling in the other channel
	/// order, then the surface's own first choice. The sibling is tried before falling back
	/// because sRGB-ness is what a renderer's output actually depends on; channel order is
	/// the pipeline's business and it reads that back off Format.
	private TextureFormat NegotiatedFormat(WGPUSurfaceCapabilities caps, TextureFormat requested)
	{
		let wanted = WebGpuConversions.ToWgpuTextureFormat(requested);
		for (uint i = 0; i < caps.formatCount; i++)
		{
			if (caps.formats[i] == wanted)
				return Report(requested, requested);
		}

		let sibling = SwappedChannelOrder(requested);
		if (sibling != requested)
		{
			let wantedSibling = WebGpuConversions.ToWgpuTextureFormat(sibling);
			for (uint i = 0; i < caps.formatCount; i++)
			{
				if (caps.formats[i] == wantedSibling)
					return Report(requested, sibling);
			}
		}

		let first = FromWgpuColorFormat(caps.formats[0]);
		return Report(requested, (first != .Undefined) ? first : requested);
	}

	/// Says what the surface settled on, the way the Vulkan swap chain does, so a colour
	/// that comes out wrong can be traced to the format rather than to the shader.
	///
	/// ALWAYS, including when the request was met: the same binary on this machine gets
	/// RGBA from a Wayland surface and only BGRA from an X11 one, and a line that appears
	/// solely on the fallback path makes that difference invisible in the logs of the run
	/// that is behaving.
	private static TextureFormat Report(TextureFormat requested, TextureFormat negotiated)
	{
		Console.WriteLine("[RHI] swapchain surface format: requested {}, negotiated {}",
			requested, negotiated);

		if (!TextureFormats.IsSrgb(negotiated))
		{
			Console.WriteLine("[RHI] swapchain negotiated a NON-sRGB format ({}); the surface offered no sRGB target, and output may look washed out where the final pass assumes encode-on-write",
				negotiated);
		}

		return negotiated;
	}

	/// The same format in the other channel order, identity where there is no pair.
	private static TextureFormat SwappedChannelOrder(TextureFormat format)
	{
		switch (format)
		{
		case .RGBA8Unorm: return .BGRA8Unorm;
		case .RGBA8UnormSrgb: return .BGRA8UnormSrgb;
		case .BGRA8Unorm: return .RGBA8Unorm;
		case .BGRA8UnormSrgb: return .RGBA8UnormSrgb;
		default: return format;
		}
	}

	/// The RHI name for a wgpu colour format, for reading a surface's own choice back.
	/// Undefined for anything outside the four a surface actually presents.
	private static TextureFormat FromWgpuColorFormat(WGPUTextureFormat format)
	{
		switch (format)
		{
		case .WGPUTextureFormat_RGBA8Unorm: return .RGBA8Unorm;
		case .WGPUTextureFormat_RGBA8UnormSrgb: return .RGBA8UnormSrgb;
		case .WGPUTextureFormat_BGRA8Unorm: return .BGRA8Unorm;
		case .WGPUTextureFormat_BGRA8UnormSrgb: return .BGRA8UnormSrgb;
		default: return .Undefined;
		}
	}
#endif

	private Result<void> Configure(uint32 width, uint32 height)
	{
		mWidth = width;
		mHeight = height;

		if ((width == 0) || (height == 0))
		{
			// A zero size surface is illegal - WebGPU errors "size is zero" - and a canvas
			// hits this transiently across a fullscreen or minimize transition. Skip
			// configuring: the last valid configuration stays, AcquireNextImage fails, the
			// host skips the frame, and the resize pump reconfigures once a real size arrives.
			return .Ok;
		}

		WGPUSurfaceConfiguration config = .();
		config.device = mDevice;
		// The pipeline's final hop COPIES the tonemapped output into the backbuffer, so the
		// surface needs CopyDst alongside RenderAttachment, which wgpu surfaces universally
		// support.
		config.usage = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopyDst;
		// CopySrc when the surface offers it: what a screenshot reads the presented backbuffer
		// through. The spec does not guarantee it, so it is asked for, not assumed.
		if (SupportsUsage(WGPUTextureUsage_CopySrc))
			config.usage |= WGPUTextureUsage_CopySrc;
		config.width = width;
		config.height = height;
		config.presentMode =
			SupportedPresentMode(WebGpuConversions.ToWgpuPresentMode(mPresentMode));

#if BF_PLATFORM_WASM
		// A WebGPU canvas context does not accept an sRGB config format, so configure with the
		// base format and expose the sRGB format as a view format. AcquireNextImage then
		// creates the per frame view in mFormat, the sRGB format, so the engine's default sRGB
		// swap chain renders correctly with no app side change. Desktop wgpu-native accepts
		// sRGB config formats directly and is left exactly as it was.
		//
		// ADOPT THE BROWSER'S PREFERRED base format - rgba8unorm against bgra8unorm varies by
		// device. Configuring the canvas with a non preferred format forces the browser to
		// copy the whole frame at every present ("configured with a different format than
		// preferred"). Take the preferred base and retarget the engine to its sRGB companion,
		// so the renderer still produces an sRGB backbuffer, just in the format the compositor
		// wants.
		let baseFormat = PreferredBaseFormat(BaseColorFormat(mFormat));
		mFormat = SrgbColorFormat(baseFormat);
		config.format = WebGpuConversions.ToWgpuTextureFormat(baseFormat);
		var viewFormat = WebGpuConversions.ToWgpuTextureFormat(mFormat);
		if (baseFormat != mFormat)
		{
			config.viewFormatCount = 1;
			config.viewFormats = &viewFormat;
		}
#else
		// Refuse CLEANLY when this adapter cannot present to the surface: wgpu-native PANICS
		// inside configure otherwise ("Surface does not support the adapter's queue family",
		// seen on Windows hybrid and multi adapter machines). Zero supported formats means no
		// present support for this surface and adapter pair; the backend logs the adapter list
		// at startup and ENV_WEBGPU_ADAPTER overrides the pick.
		//
		// The same query answers the FORMAT question, so both come off one call.
		{
			WGPUSurfaceCapabilities caps = .();
			if (wgpuSurfaceGetCapabilities(mSurface.Handle, mAdapter, &caps)
				== .WGPUStatus_Success)
			{
				if (caps.formatCount == 0)
				{
					wgpuSurfaceCapabilitiesFreeMembers(caps);
					GlobalLog(.Error, "[webgpu] this adapter cannot present to the window surface - set ENV_WEBGPU_ADAPTER=<index> (adapter list logged at startup)");
					return .Err;
				}

				// A requested format the surface does not offer is a PANIC inside configure,
				// not an error return, so it has to be caught here. Passing the requested
				// format straight through holds on Windows, where a surface offers both
				// channel orders; an X11 surface through wgpu's Vulkan backend offers only the
				// BGRA pair, and the engine's RGBA8UnormSrgb default kills it.
				//
				// So negotiate, the way the web branch above already does for the canvas:
				// take what the surface offers and retarget the engine to it. Callers read
				// Format off the swap chain for their colour targets, so a sample follows.
				mFormat = NegotiatedFormat(caps, mFormat);
				wgpuSurfaceCapabilitiesFreeMembers(caps);
			}
		}

		config.format = WebGpuConversions.ToWgpuTextureFormat(mFormat);
#endif

		wgpuSurfaceConfigure(mSurface.Handle, &config);
		mConfigured = true;
		mWidth = width;
		mHeight = height;
		return .Ok;
	}

	/// Whether the surface's capabilities include `usage`, false when the query fails.
	private bool SupportsUsage(WGPUTextureUsage usage)
	{
		WGPUSurfaceCapabilities capabilities = .();
		if (wgpuSurfaceGetCapabilities(mSurface.Handle, mAdapter, &capabilities)
			!= .WGPUStatus_Success)
			return false;

		let supported = (capabilities.usages & usage) != 0;
		wgpuSurfaceCapabilitiesFreeMembers(capabilities);
		return supported;
	}

	/// The requested mode when the surface offers it, else the closest match: Immediate and
	/// Mailbox degrade toward each other, everything else to Fifo, the only mode WebGPU
	/// guarantees.
	private WGPUPresentMode SupportedPresentMode(WGPUPresentMode requested)
	{
		WGPUSurfaceCapabilities capabilities = .();
		if (wgpuSurfaceGetCapabilities(mSurface.Handle, mAdapter, &capabilities)
			!= .WGPUStatus_Success)
			return .WGPUPresentMode_Fifo;

		WGPUPresentMode chosen = .WGPUPresentMode_Fifo;
		if (Offers(capabilities, requested))
			chosen = requested;
		else if (((requested == .WGPUPresentMode_Immediate)
			|| (requested == .WGPUPresentMode_Mailbox))
			&& Offers(capabilities, .WGPUPresentMode_Mailbox))
			chosen = .WGPUPresentMode_Mailbox;

		wgpuSurfaceCapabilitiesFreeMembers(capabilities);
		return chosen;
	}

	private static bool Offers(WGPUSurfaceCapabilities capabilities, WGPUPresentMode mode)
	{
		for (uint i = 0; i < capabilities.presentModeCount; i++)
		{
			if (capabilities.presentModes[i] == mode)
				return true;
		}

		return false;
	}

	/// Releases WHATEVER exists, rather than returning early when no image is current.
	///
	/// The flag is only set once the per frame view has built, so an early exit keyed on it
	/// strands the borrowed surface texture down any path that fails before then.
	/// Takes the current image's handles back out of the device's tables: stale at once, the
	/// objects the chain's to free.
	private void ForgetHandles()
	{
		if (Tables == null)
			return;
		Tables.Views.Remove(ref mCurrentAlternateViewHandle);
		Tables.Views.Remove(ref mCurrentViewHandle);
		Tables.Textures.Remove(ref mCurrentTextureHandle);
	}

	private void DropCurrent()
	{
		ForgetHandles();
		if (mHaveImage)
		{
			DeleteAndNullify!(mCurrentView);
			if (mCurrentAlternateView != null)
				DeleteAndNullify!(mCurrentAlternateView);
			DeleteAndNullify!(mCurrentTexture);
		}

		if (mOwnedHandle != null)
		{
			wgpuTextureRelease(mOwnedHandle);
			mOwnedHandle = null;
		}

		mHaveImage = false;
	}
}

#endif // !BF_PLATFORM_ANDROID
