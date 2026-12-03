using System;
using Sedulous.RHI;
using Sedulous.Core;
using Sedulous.Core.Logging;

namespace Sedulous.Render;

/// A per frame ring of uniform or storage slots.
///
/// The buffer is divided into one region per frame in flight, and a frame writes only into
/// its own: the GPU may still be reading the region two frames back, and a single region
/// would be rewritten under it.
class DynamicUniformRing
{
	private IDevice mDevice;
	private BufferUsage mUsage;
	private String mLabel = new .() ~ delete _;

	private BufferHandle mBuffer = .Invalid;
	private uint8* mMapped = null;

	private uint32 mFramesInFlight;
	private uint64 mSlotSize;
	private uint32 mSlotsPerFrame = 0;
	/// This frame's region: frameIndex % framesInFlight.
	private uint32 mFrameSlot = 0;
	private uint32 mFrameBase = 0;
	private uint32 mCursor = 0;
	private uint32 mGeneration = 0;
	private bool mInFrame = false;
	/// The first exhaustion is logged, once.
	private bool mExhaustionLogged = false;
	/// SetDynamicWindow.
	private bool mDynamicWindow = false;

	/// `slotSize` is the per allocation stride, which a dynamic offset uniform needs aligned
	/// to what the adapter demands and a storage ring can leave as the struct's own size.
	public this(IDevice device, uint32 framesInFlight, uint64 slotSize,
		BufferUsage usage = .Uniform | .CopyDst, StringView label = "ring")
	{
		mDevice = device;
		mUsage = usage;
		mLabel.Set(label);
		mFramesInFlight = Max(framesInFlight, (uint32)1);
		mSlotSize = slotSize;
	}

	public ~this()
	{
		Release();
	}

	/// Makes sure each frame's region holds at least this many slots. Grows by REALLOCATING (the
	/// device frees the old buffer once no frame in flight uses it), and never shrinks.
	public bool Reserve(uint32 slotsPerFrame)
	{
		if ((slotsPerFrame <= mSlotsPerFrame) && (mBuffer.IsValid))
			return true;

		let wanted = Max(slotsPerFrame, (uint32)1);

		Release();

		var desc = BufferDesc();
		// A ring bound as a dynamic window (SetDynamicWindow) has one more region at its end, so
		// a window of a whole region's bytes fits whatever offset in the last frame's region a
		// draw binds it at.
		let regions = (uint64)mFramesInFlight + (mDynamicWindow ? 1UL : 0UL);
		desc.Size = regions * (uint64)wanted * mSlotSize;

		desc.Usage = mUsage;
		desc.Memory = .CpuToGpu;
		desc.Label = mLabel;

		if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
		{
			mBuffer = .Invalid;
			return false;
		}

		mBuffer = buffer;
		mSlotsPerFrame = wanted;
		mGeneration++;
		return true;
	}

	/// Selects this frame's region.
	///
	/// The buffer is mapped LAZILY, by the first allocation, so a ring nothing writes this
	/// frame never maps, flushes or compares anything. On a backend that emulates mapping with
	/// a CPU shadow, WebGPU, an unconditional map and unmap was a full buffer compare per ring
	/// per frame: about 145 MB of it in a scene using none of the skinning, terrain, sprite or
	/// particle rings.
	public void BeginFrame(uint32 frameIndex)
	{
		mFrameSlot = frameIndex % mFramesInFlight;
		mFrameBase = mFrameSlot * mSlotsPerFrame;
		mCursor = 0;
		mMapped = null;
		mInFrame = true;
	}

	/// A run of contiguous slots in this frame's region.
	///
	/// A refusal when the region is exhausted: the ring NEVER grows mid frame, since that
	/// would move the buffer out from under the draws already recorded against it.
	///
	/// `alignBytes` (nought: none) starts the run at a byte offset that is a multiple of it, the
	/// slots skipped to get there unused: a run a draw binds as a dynamic storage offset must
	/// start on the device's storage offset alignment.
	public DynamicUniformRange AllocateRange(uint32 count, uint32 alignBytes = 0)
	{
		if (!mInFrame || (!mBuffer.IsValid) || (count == 0))
			return .();
		if (alignBytes > mSlotSize)
		{
			let at = (uint64)(mFrameBase + mCursor) * mSlotSize;
			let aligned = (at + alignBytes - 1) / alignBytes * alignBytes;
			mCursor += (uint32)((aligned - at + mSlotSize - 1) / mSlotSize);
		}
		if ((mCursor + count) > mSlotsPerFrame)
		{
			// What the caller meant to draw with these slots is not drawn this frame. A ring its
			// owner grows says so too; a fixed one says it here, once.
			if (!mExhaustionLogged)
			{
				GlobalLog(.Warning, "{}: the ring is full ({} slots a frame); a request for {} was dropped", mLabel, mSlotsPerFrame, count);
				mExhaustionLogged = true;
			}
			return .();
		}

		if (mMapped == null)
		{
			mMapped = (uint8*)mDevice.Map(mBuffer); // the first write this frame
			if (mMapped == null)
				return .();
		}

		let slot = mFrameBase + mCursor;
		mCursor += count;

		let byteOffset = (uint64)slot * mSlotSize;
		return .(slot, (uint32)byteOffset, mMapped + byteOffset);
	}

	public DynamicUniformRange Allocate() => AllocateRange(1);

	/// Room for `count` more slots this frame: true when this frame's region has them, after
	/// growing every region to `count` (Reserve) when nothing has been written this frame yet.
	/// An owner that knows a frame's need before its first write asks here, so the frame that
	/// first needs more is drawn whole rather than dropped while the ring catches up.
	public bool MakeRoom(uint32 count)
	{
		if ((mBuffer.IsValid) && ((mCursor + count) <= mSlotsPerFrame))
			return true;
		if (!mInFrame || (mCursor != 0) || (mMapped != null) || !Reserve(count))
			return false;
		mFrameBase = mFrameSlot * mSlotsPerFrame;
		return true;
	}

	/// Flushes exactly the slots this frame wrote, a no-op on a coherent mapping and a window
	/// upload on the emulated one, then unmaps.
	public void EndFrame()
	{
		if ((mMapped != null) && (mBuffer.IsValid))
		{
			if (mCursor > 0)
				mDevice.FlushRange(mBuffer, (uint64)mFrameBase * mSlotSize, (uint64)mCursor * mSlotSize);

			mDevice.Unmap(mBuffer);
		}
		mMapped = null;
		mInFrame = false;
	}

	/// Slots allocated so far this frame: nought outside a frame, and nought when untouched.
	public uint32 FrameAllocatedSlots => mCursor;
	/// Whether this frame's first allocation has mapped the buffer yet.
	public bool IsMappedThisFrame => mMapped != null;

	public BufferHandle Buffer => mBuffer;
	public uint64 SlotSize => mSlotSize;
	public uint64 ByteCapacity => (uint64)mFramesInFlight * (uint64)mSlotsPerFrame * mSlotSize;
	/// Bumped on every reallocation, which is what a cache over this buffer keys on.
	public uint32 Generation => mGeneration;
	public uint32 SlotsPerFrame => mSlotsPerFrame;
	/// The bytes of one frame's region: the size of the window a draw binds at a dynamic offset.
	public uint64 RegionBytes => (uint64)mSlotsPerFrame * mSlotSize;

	/// The ring is bound as a dynamic window of RegionBytes at each run's offset (a storage
	/// buffer read per draw at its own range): its buffer gets one more region at the end so
	/// that window always fits. Set before the first Reserve.
	public void SetDynamicWindow(bool on)
	{
		mDynamicWindow = on;
	}

	private void Release()
	{
		if (mBuffer.IsValid)
			mDevice.DestroyBuffer(ref mBuffer);
		mMapped = null;
	}
}
