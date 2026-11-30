using System;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Null;

/// Owns ONE encoder and hands it back to every caller.
///
/// Which mirrors the real contract in the way that matters: an encoder belongs to its pool,
/// not to whoever asked for it, so DestroyEncoder releases the caller's handle without
/// freeing anything.
///
/// What the encoder began is a recording the device's tracker counts until it is submitted, or
/// discarded by DestroyEncoder, Reset or the pool's end, so a buffer destroyed meanwhile waits.
class NullCommandPool : ICommandPool
{
	private NullCommandEncoder mEncoder ~ delete _;
	private SubmissionTracker mTracker;
	private SubmissionTracker.Recording mBundle = 0;

	/// `counters`, `tracker` and `pipelines` are the device's, BORROWED: the pool's encoder counts
	/// its work there and looks its bound pipelines up there, and its recordings are reported to
	/// the tracker.
	public this(DeviceCounterBlock counters, SubmissionTracker tracker,
		ResourceTable<RenderPipelineTag, NullRenderPipeline> pipelines = null)
	{
		mEncoder = new .(counters, pipelines);
		mTracker = tracker;
	}

	public ~this()
	{
		Discard();
	}

	public Result<ICommandEncoder> CreateEncoder()
	{
		mTracker.End(mEncoder.Recording); // one left open by an encoder never finished
		mEncoder.Recording = mTracker.Begin();
		return .Ok(mEncoder);
	}

	/// Drops the caller's handle, and discards what it recorded. The pool keeps the encoder
	/// alive until the pool itself goes, which is what the real backends do.
	public void DestroyEncoder(ref ICommandEncoder encoder)
	{
		mTracker.End(mEncoder.Recording);
		mEncoder.Recording = 0;
		encoder = null;
	}

	public void Reset() => Discard();

	public IRenderBundleEncoder CreateRenderBundleEncoder(RenderBundleDesc desc)
	{
		// A bundle may be executed by any later command buffer until the pool resets.
		if (mBundle == 0)
			mBundle = mTracker.Begin();
		return mEncoder.BundleEncoder;
	}

	private void Discard()
	{
		mTracker.End(mEncoder.Recording);
		mTracker.End(mEncoder.CommandBuffer.Recording);
		mTracker.End(mBundle);
		mEncoder.Recording = 0;
		mEncoder.CommandBuffer.Recording = 0;
		mBundle = 0;
	}
}
