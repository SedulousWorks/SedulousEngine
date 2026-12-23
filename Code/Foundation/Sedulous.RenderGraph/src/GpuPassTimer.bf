using System;
using Sedulous.Profiler;
using Sedulous.RHI;

namespace Sedulous.RenderGraph;

/// Times GPU work recorded outside any render graph as one named pass of the profiler's frame: a
/// window's UI (`gui.window`), a game's screen overlays (`gui.screen`). The same queries and clock a
/// graph's passes use (GraphProfiler), so the pass sits among them in a capture, a --measure and the
/// profiler panel.
///
/// ONE Begin and End a frame: a timer's slot holds one frame's queries. Code that records the same
/// kind of work more than once a frame (two windows, two views of one game) keeps a timer for each,
/// and the profiler adds up the passes of one name. Nothing is made or written while the profiler
/// is not armed, and a device without timestamps (a browser) measures nothing. Deleted before its
/// device.
class GpuPassTimer
{
	private String mName = new .() ~ delete _;
	private GraphProfiler mProfiler = null ~ delete _;
	/// The name's id, interned in `mNameOwner`.
	private uint32 mNameId;
	private Profiler mNameOwner = null;
	private bool mUnavailable = false;
	private bool mActive = false;

	public this(StringView name)
	{
		mName.Set(name);
	}

	/// Before the work, outside any render pass. `frameIndex` is the device's ring index and `slots`
	/// its frames in flight: a slot's results are read when it comes round.
	public void Begin(IDevice device, ICommandEncoder encoder, uint32 frameIndex, uint32 slots)
	{
		mActive = false;
#if !SHIPPING
		let profiler = GlobalProfiler();
		if (mProfiler == null)
		{
			if (mUnavailable || (device == null) || (slots == 0) || (profiler == null) || !profiler.Armed)
				return;
			mProfiler = new GraphProfiler();
			if (mProfiler.Init(device, slots) case .Err)
			{
				DeleteAndNullify!(mProfiler);
				mUnavailable = true;
				return;
			}
		}
		if (!mProfiler.BeginFrame(encoder, frameIndex % slots, profiler))
			return;
		if (mNameOwner != profiler)
		{
			mNameId = profiler.InternName(mName);
			mNameOwner = profiler;
		}
		mProfiler.BeginPass(encoder, mNameId);
		mActive = true;
#endif
	}

	/// After the work, outside any render pass.
	public void End(ICommandEncoder encoder)
	{
		if (!mActive)
			return;
		mProfiler.EndPass(encoder);
		mProfiler.EndFrame(encoder);
		mActive = false;
	}
}
