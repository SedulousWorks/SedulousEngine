using System;
using System.Collections;
using Bulkan;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// The surface's back buffers and the semaphores that order drawing against presenting.
///
/// The chain does not submit anything itself. The submit that renders the acquired image,
/// Queue.SubmitFrame, names the chain: it waits on the image's acquire semaphore and signals
/// its present semaphore, and presenting waits on that. No other submit touches them.
class VulkanSwapChain : ISwapChain
{
	private VkDevice mDevice;
	private VkPhysicalDevice mPhysicalDevice;
	private VkSurfaceKHR mSurface;
	private VkSwapchainKHR mSwapChain = .Null;
	private VulkanDevice mOwner;

	private TextureFormat mFormat = .Undefined;
	private PresentMode mPresentMode = .Fifo;
	private uint32 mWidth = 0;
	private uint32 mHeight = 0;
	private uint32 mBufferCount = 0;
	private uint32 mCurrentImageIndex = 0;
	/// Which acquire semaphore to use, which cycles independently of the image index
	/// because the image an acquire returns is the driver's choice, not a sequence.
	private uint32 mFrameIndex = 0;

	private List<VulkanTexture> mTextures = new List<VulkanTexture>() ~ delete _;
	private List<VulkanTextureView> mViews = new List<VulkanTextureView>() ~ delete _;
	/// The views in mAlternate, when it is honoured.
	private List<VulkanTextureView> mAlternateViews = new List<VulkanTextureView>() ~ delete _;
	/// The images' handles: they sit in the device's tables while the chain holds them, taken back
	/// out (not retired) as it lets them go, since they are the chain's own.
	private List<TextureHandle> mTextureHandles = new .() ~ delete _;
	private List<TextureViewHandle> mViewHandles = new .() ~ delete _;
	private List<TextureViewHandle> mAlternateViewHandles = new .() ~ delete _;
	/// The device's tables, BORROWED; set before Initialize.
	public VulkanTables Tables;
	/// VK_KHR_swapchain_mutable_format is enabled on the device.
	private bool mMutableFormat = false;
	private TextureFormat mRequestedAlternate = .Undefined;
	/// The format first asked for: a rebuild asks it again, so it negotiates as the first did and
	/// the alternate view asked as its twin follows (the format negotiated may be another).
	private TextureFormat mRequestedFormat = .Undefined;
	private TextureFormat mAlternate = .Undefined;
	private List<VkSemaphore> mAcquireSemaphores = new List<VkSemaphore>() ~ delete _;
	private List<VkSemaphore> mPresentSemaphores = new List<VkSemaphore>() ~ delete _;
	// Pre-rotation (SwapChainDesc.PreRotate): the turn the images are drawn with, the surface
	// transform the swap chain was made for, the window size it was asked for (to make it again
	// when only the transform changes), and whether a present said the surface may have turned.
	private bool mPreRotate = false;
	private ContentRotation mRotation = .None;
	private VkSurfaceTransformFlagsKHR mTransform = .VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
	private uint32 mAskedWidth = 0;
	private uint32 mAskedHeight = 0;
	private bool mCheckTransform = false;
	/// The last failure logged, so one that repeats every frame is said once and a new one is
	/// said when it comes.
	private VkResult mReportedFailure = .VK_SUCCESS;

	public TextureFormat Format => mFormat;
	public uint32 Width => mWidth;
	public uint32 Height => mHeight;
	public uint32 BufferCount => mBufferCount;
	public uint32 CurrentImageIndex => mCurrentImageIndex;

	public VkSwapchainKHR Handle => mSwapChain;

	/// What the acquired image's frame waits on before it writes the image; null with no chain.
	public VkSemaphore CurrentAcquireSemaphore =>
		(mFrameIndex < (uint32)mAcquireSemaphores.Count) ? mAcquireSemaphores[(int)mFrameIndex] : .Null;
	/// What that frame signals, and Present waits on; null with no chain.
	public VkSemaphore CurrentPresentSemaphore =>
		(mCurrentImageIndex < (uint32)mPresentSemaphores.Count) ? mPresentSemaphores[(int)mCurrentImageIndex] : .Null;

	public Result<void> Initialize(VkDevice device, VkPhysicalDevice physicalDevice,
		VkSurfaceKHR surface, SwapChainDesc desc, VulkanDevice owner, bool mutableFormat)
	{
		mDevice = device;
		mPhysicalDevice = physicalDevice;
		mSurface = surface;
		mOwner = owner;
		mPresentMode = desc.PresentMode;
		mMutableFormat = mutableFormat;
		mRequestedAlternate = desc.AlternateViewFormat;
		mRequestedFormat = desc.Format;
		mPreRotate = desc.PreRotate;
		return Create(desc.Width, desc.Height, desc.Format, desc.BufferCount, .Null);
	}

	public TextureHandle CurrentTexture
	{
		get
		{
			if (mCurrentImageIndex >= (uint32)mTextureHandles.Count)
				return .Invalid;
			return mTextureHandles[(int)mCurrentImageIndex];
		}
	}

	public TextureViewHandle CurrentTextureView
	{
		get
		{
			if (mCurrentImageIndex >= (uint32)mViewHandles.Count)
				return .Invalid;
			return mViewHandles[(int)mCurrentImageIndex];
		}
	}

	public TextureFormat AlternateViewFormat => mAlternate;
	public ContentRotation PreRotation => mRotation;

	public TextureViewHandle CurrentAlternateTextureView
	{
		get
		{
			if (mCurrentImageIndex >= (uint32)mAlternateViewHandles.Count)
				return .Invalid;
			return mAlternateViewHandles[(int)mCurrentImageIndex];
		}
	}

	/// Takes the next back buffer; the frame's SubmitFrame waits on its acquire.
	public Result<void, ErrorCode> AcquireNextImage()
	{

		// Pre-rotated: when a present said the surface may have turned (a phone turned from one
		// landscape to the other keeps its size, so nothing else would say), make the swap chain
		// again for the new transform. Only a changed transform does: a surface that keeps
		// answering suboptimal must not be made again every frame.
		if (mPreRotate && mCheckTransform)
		{
			mCheckTransform = false;
			VkSurfaceCapabilitiesKHR capabilities = .();
			if ((VulkanNative.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(mPhysicalDevice, mSurface, &capabilities) == .VK_SUCCESS)
				&& (capabilities.currentTransform != mTransform) && (Resize(mAskedWidth, mAskedHeight) case .Err))
				return .Err(.OutOfDate);
		}
		// A chain whose rebuild failed after the old one went has no images to give.
		if ((mSwapChain == .Null) || (mFrameIndex >= (uint32)mAcquireSemaphores.Count) || mPresentSemaphores.IsEmpty)
			return .Err(.OutOfDate);

		var acquireSemaphore = mAcquireSemaphores[(int)mFrameIndex];
		uint32 imageIndex = 0;
		var result = VulkanNative.vkAcquireNextImageKHR(mDevice, mSwapChain, uint64.MaxValue,
			acquireSemaphore, .Null, &imageIndex);
		mCurrentImageIndex = imageIndex;
		if ((result == .VK_ERROR_OUT_OF_DATE_KHR) && mPreRotate)
		{
			// Turned past what the images can be presented as: made again for the surface as it
			// is now, then acquired once more.
			if ((Resize(mAskedWidth, mAskedHeight) case .Err) || mAcquireSemaphores.IsEmpty)
				return .Err(.OutOfDate);
			acquireSemaphore = mAcquireSemaphores[(int)mFrameIndex];
			result = VulkanNative.vkAcquireNextImageKHR(mDevice, mSwapChain, uint64.MaxValue,
				acquireSemaphore, .Null, &imageIndex);
			mCurrentImageIndex = imageIndex;
		}

		// OUT_OF_DATE means the surface changed under us and the caller makes the chain again,
		// at the same size if need be; SUBOPTIMAL still presents, so it is not worth failing an
		// otherwise usable frame.
		if (result == .VK_ERROR_OUT_OF_DATE_KHR)
			return .Err(.OutOfDate);
		if ((result != .VK_SUCCESS) && (result != .VK_SUBOPTIMAL_KHR))
		{
			ReportFailure("acquire", result);
			return .Err(.Unknown);
		}

		mReportedFailure = .VK_SUCCESS;
		return .Ok;
	}

	public Result<void, ErrorCode> Present(IQueue queue)
	{
		let vulkanQueue = queue as VulkanQueue;
		if (vulkanQueue == null || mSwapChain == .Null)
			return .Err(.InvalidArgument);

		var waitSemaphore = mPresentSemaphores[(int)mCurrentImageIndex];
		var swapChain = mSwapChain;
		var imageIndex = mCurrentImageIndex;

		VkPresentInfoKHR presentInfo = .();
		presentInfo.waitSemaphoreCount = 1;
		presentInfo.pWaitSemaphores = &waitSemaphore;
		presentInfo.swapchainCount = 1;
		presentInfo.pSwapchains = &swapChain;
		presentInfo.pImageIndices = &imageIndex;

		let result = VulkanNative.vkQueuePresentKHR(vulkanQueue.Handle, &presentInfo);
		// Advanced whatever the result: the acquire semaphore for this frame has been used
		// and reusing it before the next cycle would wait on a signal that never comes.
		mFrameIndex = (mFrameIndex + 1) % mBufferCount;

		if (result == .VK_ERROR_DEVICE_LOST)
			mOwner.MarkLost();
		if ((result == .VK_ERROR_OUT_OF_DATE_KHR) || (result == .VK_SUBOPTIMAL_KHR))
		{
			mCheckTransform = mPreRotate; // the surface may have turned: the next acquire looks
			// Suboptimal still presented; only out of date needs the chain made again (a
			// surface that keeps answering suboptimal must not be rebuilt every frame).
			if (result == .VK_ERROR_OUT_OF_DATE_KHR)
				return .Err(.OutOfDate);
			return .Ok;
		}
		if (result == .VK_SUCCESS)
			return .Ok;
		ReportFailure("present", result);
		return .Err(.Unknown);
	}

	/// Logs a failure the first time it comes: the render window skips frames quietly while it
	/// lasts, so without this a swap chain that stopped working leaves no trace.
	private void ReportFailure(StringView what, VkResult result)
	{
		if (result == mReportedFailure)
			return;
		mReportedFailure = result;
		Console.Error.WriteLine("[RHI] swapchain {} failed: {}", what, result);
	}

	public Result<void> Resize(uint32 width, uint32 height)
	{
		VulkanNative.vkDeviceWaitIdle(mDevice);
		// The old chain is passed in rather than destroyed first, which lets the driver reuse
		// its images, and Create lets it go only once the new one exists: a rebuild that fails
		// leaves the old chain working, its settings put back. Destroying first left empty
		// semaphore lists that the next acquire indexed.
		let before = mSwapChain;
		let oldWidth = mWidth;
		let oldHeight = mHeight;
		let oldCount = mBufferCount;
		let oldAskedWidth = mAskedWidth;
		let oldAskedHeight = mAskedHeight;
		let oldFormat = mFormat;
		let oldAlternate = mAlternate;
		let oldRotation = mRotation;
		let oldTransform = mTransform;
		let oldCheckTransform = mCheckTransform;
		let made = Create(width, height, mRequestedFormat, mBufferCount, mSwapChain);
		if ((made case .Err) && (mSwapChain == before))
		{
			mWidth = oldWidth;
			mHeight = oldHeight;
			mBufferCount = oldCount;
			mAskedWidth = oldAskedWidth;
			mAskedHeight = oldAskedHeight;
			mFormat = oldFormat;
			mAlternate = oldAlternate;
			mRotation = oldRotation;
			mTransform = oldTransform;
			mCheckTransform = oldCheckTransform;
		}
		return made;
	}

	public void Cleanup()
	{
		VulkanNative.vkDeviceWaitIdle(mDevice);
		CleanupImages();
		DestroySyncObjects();
		if (mSwapChain != .Null)
		{
			VulkanNative.vkDestroySwapchainKHR(mDevice, mSwapChain, null);
			mSwapChain = .Null;
		}
	}

	private Result<void> Create(uint32 width, uint32 height, TextureFormat requestedFormat,
		uint32 requestedCount, VkSwapchainKHR old)
	{
		VkSurfaceCapabilitiesKHR capabilities = .();
		VulkanNative.vkGetPhysicalDeviceSurfaceCapabilitiesKHR(mPhysicalDevice, mSurface,
			&capabilities);
		mAskedWidth = width;
		mAskedHeight = height;
		mCheckTransform = false;

		// The picture is drawn as the window stands and the display turns it, unless pre-rotation
		// was asked: then the images are made in the display's orientation, the surface's current
		// transform their pre-transform, and the caller draws the window's picture turned into them
		// (PreRotation), so the display has no turning to do.
		mTransform = capabilities.supportedTransforms.HasFlag(.VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR)
			? .VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR : capabilities.currentTransform;
		mRotation = .None;
		if (mPreRotate && (RotationOf(capabilities.currentTransform) != .None)
			&& capabilities.supportedTransforms.HasFlag(capabilities.currentTransform))
		{
			mTransform = capabilities.currentTransform;
			mRotation = RotationOf(capabilities.currentTransform);
		}

		// The size asked (the window's pixels), within what the surface allows. Most surfaces
		// allow only their current extent, so it decides; Android allows a range and scales the
		// images to the window, and its current extent lags a turn of the phone: taken as
		// reported, a window just turned upright gets landscape images, stretched. Both are the
		// window's way round (Android reports its extent turned with the phone), so a quarter of
		// pre-rotation swaps them for the images.
		let asked = (width != 0) && (height != 0);
		let fromSurface = !asked && (capabilities.currentExtent.width != uint32.MaxValue);
		var wantWidth = fromSurface ? capabilities.currentExtent.width : width;
		var wantHeight = fromSurface ? capabilities.currentExtent.height : height;
		if (ContentFit.TurnSwapsSides(mRotation))
			Swap!(wantWidth, wantHeight);
		if (fromSurface)
		{
			mWidth = wantWidth;
			mHeight = wantHeight;
		}
		else
		{
			mWidth = Math.Clamp(wantWidth, capabilities.minImageExtent.width,
				capabilities.maxImageExtent.width);
			mHeight = Math.Clamp(wantHeight, capabilities.minImageExtent.height,
				capabilities.maxImageExtent.height);
		}
		// A minimised window, which cannot have a swap chain at all.
		if ((mWidth == 0) || (mHeight == 0))
			return .Err;

		let presentMode = ChoosePresentMode(mPresentMode);

		// Mailbox needs a third image to race ahead of the display without stalling; two is
		// enough for FIFO and immediate.
		uint32 wantedCount = requestedCount;
		if ((presentMode == .VK_PRESENT_MODE_MAILBOX_KHR) && (wantedCount < 3))
			wantedCount = 3;
		mBufferCount = Math.Max(wantedCount, capabilities.minImageCount);
		if (capabilities.maxImageCount > 0)
			mBufferCount = Math.Min(mBufferCount, capabilities.maxImageCount);
		// How the display paces frames: under FIFO the CPU waits in the acquire for an image the
		// compositor gives back, and how many images there are bounds how far it can run ahead, so a
		// long acquire in a capture is read against these.
		if (mPreRotate)
			Console.WriteLine("[RHI] swapchain pre-rotation: surface transform 0x{0:X}, drawn turned {1} quarter(s), images {2}x{3}",
				(uint32)capabilities.currentTransform, (int)mRotation, mWidth, mHeight);
		Console.WriteLine("[RHI] swapchain present mode: requested {}, chosen {}; {} images (the surface allows {} to {})",
			PresentModeName(VulkanConversions.ToVkPresentMode(mPresentMode)), PresentModeName(presentMode), mBufferCount,
			capabilities.minImageCount, capabilities.maxImageCount);

		let surfaceFormat = ChooseSurfaceFormat(requestedFormat);
		mFormat = FromVkFormat(surfaceFormat.format);
		if (mFormat == .Undefined)
			mFormat = requestedFormat;

		ReportNegotiatedFormat(requestedFormat, surfaceFormat);

		VkImageUsageFlags usage = .VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
		// Transfer usage is what a screenshot or a blit to the back buffer needs, and it is
		// not universally offered, so it is taken only where the surface has it.
		if (capabilities.supportedUsageFlags.HasFlag(.VK_IMAGE_USAGE_TRANSFER_DST_BIT))
			usage |= .VK_IMAGE_USAGE_TRANSFER_DST_BIT;
		if (capabilities.supportedUsageFlags.HasFlag(.VK_IMAGE_USAGE_TRANSFER_SRC_BIT))
			usage |= .VK_IMAGE_USAGE_TRANSFER_SRC_BIT;

		VkCompositeAlphaFlagsKHR compositeAlpha =
			capabilities.supportedCompositeAlpha.HasFlag(.VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR)
			? .VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR
			: .VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR;

		VkSwapchainCreateInfoKHR createInfo = .();
		createInfo.surface = mSurface;
		createInfo.minImageCount = mBufferCount;
		createInfo.imageFormat = surfaceFormat.format;
		createInfo.imageColorSpace = surfaceFormat.colorSpace;
		createInfo.imageExtent = .() { width = mWidth, height = mHeight };
		createInfo.imageArrayLayers = 1;
		createInfo.imageUsage = usage;
		createInfo.imageSharingMode = .VK_SHARING_MODE_EXCLUSIVE;
		// Identity, or with pre-rotation the surface's turn: claiming a turn the picture was not
		// drawn with would show it turned twice.
		createInfo.preTransform = mTransform;
		createInfo.compositeAlpha = compositeAlpha;
		createInfo.presentMode = presentMode;
		createInfo.clipped = VulkanNative.VK_TRUE;
		createInfo.oldSwapchain = old;

		// The images viewable in their sRGB or UNORM twin too, when asked and the device can.
		mAlternate = mMutableFormat ? AlternateViewFor(requestedFormat, mRequestedAlternate, mFormat) : .Undefined;
		if (mRequestedAlternate != .Undefined)
		{
			Console.WriteLine("[RHI] swapchain alternate view format {}: {}{}",
				VkFormatName(VulkanConversions.ToVkFormat(mRequestedAlternate)),
				(mAlternate != .Undefined) ? "honoured as "
				: (mMutableFormat ? "not the swapchain format's sRGB or UNORM twin"
				: "unavailable (no VK_KHR_swapchain_mutable_format)"),
				(mAlternate != .Undefined) ? VkFormatName(VulkanConversions.ToVkFormat(mAlternate)) : "");
		}
		VkFormat[2] viewFormats = .(surfaceFormat.format, VulkanConversions.ToVkFormat(mAlternate));
		VkImageFormatListCreateInfo formatList = .();
		if (mAlternate != .Undefined)
		{
			formatList.viewFormatCount = 2;
			formatList.pViewFormats = &viewFormats[0];
			createInfo.pNext = &formatList;
			createInfo.flags |= .VK_SWAPCHAIN_CREATE_MUTABLE_FORMAT_BIT_KHR;
		}

		// The new chain first; only once it exists do the old one, its images and its
		// semaphores go. A failure before here leaves the old chain whole (Resize puts its
		// settings back).
		VkSwapchainKHR created = .Null;
		let createResult = VulkanNative.vkCreateSwapchainKHR(mDevice, &createInfo, null, &created);
		if (createResult != .VK_SUCCESS)
		{
			ReportFailure("create", createResult);
			return .Err;
		}
		CleanupImages();
		DestroySyncObjects();
		if (old != .Null)
			VulkanNative.vkDestroySwapchainKHR(mDevice, old, null);
		mSwapChain = created;

		if (RetrieveImages(surfaceFormat.format) case .Err)
			return .Err;
		if (CreateSyncObjects() case .Err)
			return .Err;
		mFrameIndex = 0;
		return .Ok;
	}

	/// What the surface offers, chosen from for `requested`.
	private VkSurfaceFormatKHR ChooseSurfaceFormat(TextureFormat requested)
	{
		uint32 count = 0;
		var result = VulkanNative.vkGetPhysicalDeviceSurfaceFormatsKHR(mPhysicalDevice, mSurface,
			&count, null);
		if ((result == .VK_SUCCESS) || (result == .VK_INCOMPLETE))
		{
			if (count == 0)
				return .();

			let formats = scope VkSurfaceFormatKHR[count];
			result = VulkanNative.vkGetPhysicalDeviceSurfaceFormatsKHR(mPhysicalDevice, mSurface,
				&count, &formats[0]);
			if ((result == .VK_SUCCESS) || (result == .VK_INCOMPLETE))
				return ChooseSurfaceFormat(.(&formats[0], (int)count), VulkanConversions.ToVkFormat(requested));
		}
		// A query that failed offers nothing: the chooser's default, the format asked for, stands.
		ReportFailure("surface format query", result);
		return ChooseSurfaceFormat(Span<VkSurfaceFormatKHR>(), VulkanConversions.ToVkFormat(requested));
	}

	/// The surface format a swapchain asked for `desired` takes from what the surface offers: the
	/// format itself; else an 8-bit sRGB format in the sRGB colour space, in either channel order
	/// (a desktop's surface offers BGRA, an Android phone's RGBA only); else an 8-bit UNORM one;
	/// else the first offered.
	public static VkSurfaceFormatKHR ChooseSurfaceFormat(Span<VkSurfaceFormatKHR> offered, VkFormat desired)
	{
		if (offered.IsEmpty)
		{
			VkSurfaceFormatKHR asked = .();
			asked.format = desired;
			asked.colorSpace = .VK_COLOR_SPACE_SRGB_NONLINEAR_KHR;
			return asked;
		}
		for (let format in offered)
			if (format.format == desired)
				return format;
		for (let wanted in VkFormat[2](.VK_FORMAT_B8G8R8A8_SRGB, .VK_FORMAT_R8G8B8A8_SRGB))
		{
			for (let format in offered)
				if ((format.format == wanted) && (format.colorSpace == .VK_COLOR_SPACE_SRGB_NONLINEAR_KHR))
					return format;
		}
		for (let wanted in VkFormat[2](.VK_FORMAT_B8G8R8A8_UNORM, .VK_FORMAT_R8G8B8A8_UNORM))
		{
			for (let format in offered)
				if (format.format == wanted)
					return format;
		}
		return offered[0];
	}

	/// The alternate view a swapchain of `negotiated` images honours, asked for
	/// `requestedAlternate` with `requested` images: the one asked when it is the negotiated
	/// format's sRGB or UNORM twin; asked as the twin of the format requested, the twin of the one
	/// negotiated (the surface had RGBA where BGRA was asked); else none.
	public static TextureFormat AlternateViewFor(TextureFormat requested, TextureFormat requestedAlternate,
		TextureFormat negotiated)
	{
		if (requestedAlternate == .Undefined)
			return .Undefined;
		if (requestedAlternate == TextureFormats.SrgbTwin(negotiated))
			return requestedAlternate;
		if (requestedAlternate == TextureFormats.SrgbTwin(requested))
			return TextureFormats.SrgbTwin(negotiated);
		return .Undefined;
	}

	/// The requested mode where the surface has it, otherwise the closest mode with the same
	/// INTENT.
	///
	/// Immediate and Mailbox both mean "do not block on the refresh", so an unavailable one
	/// falls to the other before settling for FIFO, which Wayland needs since it commonly
	/// offers Mailbox but not Immediate. FIFO is the only mode the spec guarantees.
	/// The clockwise turn a surface transform asks of the picture drawn for it; a mirrored one is
	/// not drawn turned (the display turns it).
	private static ContentRotation RotationOf(VkSurfaceTransformFlagsKHR transform)
	{
		switch (transform)
		{
		case .VK_SURFACE_TRANSFORM_ROTATE_90_BIT_KHR: return .Quarter;
		case .VK_SURFACE_TRANSFORM_ROTATE_180_BIT_KHR: return .Half;
		case .VK_SURFACE_TRANSFORM_ROTATE_270_BIT_KHR: return .ThreeQuarter;
		default: return .None;
		}
	}

	private static StringView PresentModeName(VkPresentModeKHR mode)
	{
		switch (mode)
		{
		case .VK_PRESENT_MODE_FIFO_KHR: return "FIFO";
		case .VK_PRESENT_MODE_FIFO_RELAXED_KHR: return "FIFO_RELAXED";
		case .VK_PRESENT_MODE_MAILBOX_KHR: return "MAILBOX";
		case .VK_PRESENT_MODE_IMMEDIATE_KHR: return "IMMEDIATE";
		default: return "(other)";
		}
	}

	private VkPresentModeKHR ChoosePresentMode(PresentMode requested)
	{
		uint32 count = 0;
		var result = VulkanNative.vkGetPhysicalDeviceSurfacePresentModesKHR(mPhysicalDevice,
			mSurface, &count, null);
		Span<VkPresentModeKHR> modes = .();
		if ((result == .VK_SUCCESS) || (result == .VK_INCOMPLETE))
		{
			if (count == 0)
				return .VK_PRESENT_MODE_FIFO_KHR;

			let storage = scope:: VkPresentModeKHR[count];
			result = VulkanNative.vkGetPhysicalDeviceSurfacePresentModesKHR(mPhysicalDevice,
				mSurface, &count, &storage[0]);
			if ((result == .VK_SUCCESS) || (result == .VK_INCOMPLETE))
				modes = .(&storage[0], (int)count);
		}
		// A query that failed offers nothing: FIFO, which every surface has, is what remains.
		if ((result != .VK_SUCCESS) && (result != .VK_INCOMPLETE))
			ReportFailure("present mode query", result);

		bool Has(Span<VkPresentModeKHR> available, VkPresentModeKHR mode)
		{
			for (let candidate in available)
				if (candidate == mode)
					return true;
			return false;
		}

		let desired = VulkanConversions.ToVkPresentMode(requested);
		if (Has(modes, desired))
			return desired;

		VkPresentModeKHR chosen = .VK_PRESENT_MODE_FIFO_KHR;
		if ((requested == .Immediate) || (requested == .Mailbox))
		{
			if (Has(modes, .VK_PRESENT_MODE_MAILBOX_KHR))
				chosen = .VK_PRESENT_MODE_MAILBOX_KHR;
			else if (Has(modes, .VK_PRESENT_MODE_IMMEDIATE_KHR))
				chosen = .VK_PRESENT_MODE_IMMEDIATE_KHR;
		}
		else if ((requested == .FifoRelaxed) && Has(modes, .VK_PRESENT_MODE_FIFO_RELAXED_KHR))
		{
			chosen = .VK_PRESENT_MODE_FIFO_RELAXED_KHR;
		}

		Console.WriteLine("[swapchain] requested present mode (vk {}) unavailable; using vk {}",
			(uint32)desired, (uint32)chosen);
		return chosen;
	}

	/// Wraps the images the chain owns in textures and views, which is what a render pass
	/// binds. The count comes back from the driver and can exceed what was asked for.
	private Result<void> RetrieveImages(VkFormat format)
	{
		uint32 imageCount = 0;
		var result = VulkanNative.vkGetSwapchainImagesKHR(mDevice, mSwapChain, &imageCount, null);
		if ((result != .VK_SUCCESS) && (result != .VK_INCOMPLETE))
		{
			ReportFailure("image query", result);
			return .Err;
		}
		if (imageCount == 0)
			return .Err;

		let images = scope VkImage[imageCount];
		result = VulkanNative.vkGetSwapchainImagesKHR(mDevice, mSwapChain, &imageCount, &images[0]);
		// Incomplete here means the count changed between the two calls: not every image is known.
		if (result != .VK_SUCCESS)
		{
			ReportFailure("image query", result);
			return .Err;
		}
		if (imageCount == 0)
			return .Err;
		mBufferCount = imageCount;

		var textureFormat = FromVkFormat(format);
		if (textureFormat == .Undefined)
			textureFormat = mFormat;

		for (uint32 i < imageCount)
		{
			var textureDesc = TextureDesc();
			textureDesc.Dimension = .Texture2D;
			textureDesc.Format = textureFormat;
			textureDesc.Width = mWidth;
			textureDesc.Height = mHeight;
			textureDesc.ArrayLayerCount = 1;
			textureDesc.MipLevelCount = 1;
			textureDesc.SampleCount = 1;
			textureDesc.Usage = .RenderTarget;
			textureDesc.AlternateViewFormat = mAlternate;

			let texture = new VulkanTexture();
			texture.InitializeFromExisting(images[(int)i], textureDesc);
			mTextures.Add(texture);
			let textureHandle = Tables.Textures.Add(texture, "swap chain image");
			mTextureHandles.Add(textureHandle);

			var viewDesc = TextureViewDesc();
			viewDesc.Format = textureFormat;
			viewDesc.Dimension = .Texture2D;
			viewDesc.MipLevelCount = 1;
			viewDesc.ArrayLayerCount = 1;

			let view = new VulkanTextureView();
			if (view.Initialize(mDevice, texture, textureHandle, viewDesc) case .Err)
			{
				delete view;
				return .Err;
			}
			mViews.Add(view);
			mViewHandles.Add(Tables.Views.Add(view, "swap chain image/view"));

			if (mAlternate != .Undefined)
			{
				var alternateDesc = viewDesc;
				alternateDesc.Format = mAlternate;
				let alternate = new VulkanTextureView();
				if (alternate.Initialize(mDevice, texture, textureHandle, alternateDesc) case .Err)
				{
					delete alternate;
					return .Err;
				}
				mAlternateViews.Add(alternate);
				mAlternateViewHandles.Add(Tables.Views.Add(alternate, "swap chain image/alternate view"));
			}
		}
		return .Ok;
	}

	/// One acquire and one present semaphore per image.
	///
	/// Binary, not timeline: presentation engines take only binary semaphores, which is
	/// also why these do not go through IFence.
	///
	/// A semaphore that could not be made fails the swap chain: a null one handed to acquire or
	/// present is undefined. The lists are left empty then, which the next acquire reads as a
	/// chain with no images to give.
	private Result<void> CreateSyncObjects()
	{
		VkSemaphoreCreateInfo createInfo = .();
		for (uint32 i < mBufferCount)
		{
			VkSemaphore acquire = .Null;
			VkSemaphore present = .Null;
			var result = VulkanNative.vkCreateSemaphore(mDevice, &createInfo, null, &acquire);
			if (result == .VK_SUCCESS)
				result = VulkanNative.vkCreateSemaphore(mDevice, &createInfo, null, &present);
			if (result != .VK_SUCCESS)
			{
				if (acquire != .Null)
					VulkanNative.vkDestroySemaphore(mDevice, acquire, null);
				DestroySyncObjects();
				ReportFailure("semaphore creation", result);
				return .Err;
			}
			mAcquireSemaphores.Add(acquire);
			mPresentSemaphores.Add(present);
		}
		return .Ok;
	}

	private void CleanupImages()
	{
		// Out of the device's tables first: the handles go stale, the objects are freed here.
		if (Tables != null)
		{
			for (int i < mViewHandles.Count)
				Tables.Views.Remove(ref mViewHandles[i]);
			for (int i < mAlternateViewHandles.Count)
				Tables.Views.Remove(ref mAlternateViewHandles[i]);
			for (int i < mTextureHandles.Count)
				Tables.Textures.Remove(ref mTextureHandles[i]);
		}
		mViewHandles.Clear();
		mAlternateViewHandles.Clear();
		mTextureHandles.Clear();
		for (let view in mViews)
		{
			view.Cleanup(mDevice);
			delete view;
		}
		mViews.Clear();
		for (let view in mAlternateViews)
		{
			view.Cleanup(mDevice);
			delete view;
		}
		mAlternateViews.Clear();
		// The images belong to the chain, so the textures only drop their description.
		for (let texture in mTextures)
		{
			texture.Cleanup(mDevice);
			delete texture;
		}
		mTextures.Clear();
	}

	private void DestroySyncObjects()
	{
		for (let semaphore in mAcquireSemaphores)
			VulkanNative.vkDestroySemaphore(mDevice, semaphore, null);
		mAcquireSemaphores.Clear();
		for (let semaphore in mPresentSemaphores)
			VulkanNative.vkDestroySemaphore(mDevice, semaphore, null);
		mPresentSemaphores.Clear();
	}

	/// Says what was asked for and what the surface gave, and warns when the result is not
	/// sRGB.
	///
	/// A silent fall to a UNORM target is the known cause of a washed out build: the final
	/// pass still assumes the encode happens on write. Naming the format makes that a
	/// one line diagnosis instead of a hunt.
	private void ReportNegotiatedFormat(TextureFormat requested, VkSurfaceFormatKHR negotiated)
	{
		Console.WriteLine("[RHI] swapchain surface format: requested {}, negotiated {} [{}]",
			VkFormatName(VulkanConversions.ToVkFormat(requested)),
			VkFormatName(negotiated.format), VkColorSpaceName(negotiated.colorSpace));

		if (!TextureFormats.IsSrgb(mFormat))
		{
			Console.WriteLine("[RHI] swapchain negotiated a NON-sRGB format ({}); the surface offered no sRGB target, and output may look washed out where the final pass assumes encode-on-write",
				VkFormatName(negotiated.format));
		}
	}

	/// The formats a surface can plausibly report, back to the RHI's own.
	///
	/// Deliberately PARTIAL: anything else means the surface offered nothing the RHI can
	/// describe, and the caller keeps the format it asked for.
	private static TextureFormat FromVkFormat(VkFormat format)
	{
		switch (format)
		{
		case .VK_FORMAT_R8G8B8A8_UNORM: return .RGBA8Unorm;
		case .VK_FORMAT_R8G8B8A8_SRGB: return .RGBA8UnormSrgb;
		case .VK_FORMAT_B8G8R8A8_UNORM: return .BGRA8Unorm;
		case .VK_FORMAT_B8G8R8A8_SRGB: return .BGRA8UnormSrgb;
		case .VK_FORMAT_R16G16B16A16_SFLOAT: return .RGBA16Float;
		case .VK_FORMAT_A2B10G10R10_UNORM_PACK32: return .RGB10A2Unorm;
		default: return .Undefined;
		}
	}

	private static StringView VkFormatName(VkFormat format)
	{
		switch (format)
		{
		case .VK_FORMAT_R8G8B8A8_UNORM: return "R8G8B8A8_UNORM";
		case .VK_FORMAT_R8G8B8A8_SRGB: return "R8G8B8A8_SRGB";
		case .VK_FORMAT_B8G8R8A8_UNORM: return "B8G8R8A8_UNORM";
		case .VK_FORMAT_B8G8R8A8_SRGB: return "B8G8R8A8_SRGB";
		case .VK_FORMAT_R16G16B16A16_SFLOAT: return "R16G16B16A16_SFLOAT";
		case .VK_FORMAT_A2B10G10R10_UNORM_PACK32: return "A2B10G10R10_UNORM_PACK32";
		default: return "(other)";
		}
	}

	private static StringView VkColorSpaceName(VkColorSpaceKHR colorSpace)
	{
		switch (colorSpace)
		{
		case .VK_COLOR_SPACE_SRGB_NONLINEAR_KHR: return "SRGB_NONLINEAR";
		default: return "(other)";
		}
	}
}
