using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;

namespace Sedulous.RHI;

/// When a destroyed resource may really be freed.
///
/// A resource destroyed through its handle is stale at once, but the GPU may still use it: work
/// already submitted, and work recorded before the destroy and submitted after it (a frame's
/// commands recorded, an upload that destroys a buffer submitted, then the frame's commands). So a
/// retired object waits until every recording begun before its destroy has ended (submitted or
/// discarded), and then until each queue it was submitted on has completed that submission.
/// Backends report the events: a recording's begin, its end (the queue and submission value it
/// went out at, or none), and each queue's completed value when they collect.
class SubmissionTracker
{
	/// A recording's number, from Begin; 0 is none.
	public typealias Recording = uint64;
	public const int cMaxQueues = 8;
	public typealias FreeFn = function void(void* context, Object held);

	private struct Entry
	{
		public Object Target;
		public FreeFn Free;
		public void* Context;
		/// Recordings below this began before the retire.
		public Recording Before;
		/// Per queue, the submission to complete first.
		public uint64[cMaxQueues] Wait;
	}

	private Monitor mLock = new .() ~ delete _;
	private Recording mNext = 1;
	private int mQueueCount = 0;
	private uint64[cMaxQueues] mSubmitted = .();
	private List<Recording> mOpen = new .() ~ delete _;
	private List<Entry> mRetired = new .() ~ delete _;

	public ~this()
	{
		FreeAll();
	}

	/// A queue's slot, by which it reports its submissions and completions.
	public int AddQueue()
	{
		using (mLock.Enter())
		{
			Runtime.Assert(mQueueCount < cMaxQueues, "SubmissionTracker: too many queues");
			return (mQueueCount < cMaxQueues) ? mQueueCount++ : cMaxQueues - 1;
		}
	}

	/// A recording began (a command encoder, a render bundle, a transfer batch's staging).
	public Recording Begin()
	{
		using (mLock.Enter())
		{
			let recording = mNext++;
			mOpen.Add(recording);
			return recording;
		}
	}

	/// The value `queue`'s next submission signals. The queue takes it as it submits and ends the
	/// submission's recordings with it.
	public uint64 NextSubmission(int queue)
	{
		using (mLock.Enter())
			return ++mSubmitted[queue];
	}

	/// A recording ended: submitted on `queue` at `value`, or discarded (`value` 0). Ending one
	/// twice, or 0, does nothing.
	public void End(Recording recording, int queue = 0, uint64 value = 0)
	{
		if (recording == 0)
			return;
		using (mLock.Enter())
		{
			let at = mOpen.IndexOf(recording);
			if (at < 0)
				return;
			mOpen.RemoveAtFast(at);
			if (value == 0)
				return;
			// Every object retired after this recording began waits for its submission too.
			for (int i < mRetired.Count)
			{
				let entry = &mRetired[i];
				if ((recording < entry.Before) && (entry.Wait[queue] < value))
					entry.Wait[queue] = value;
			}
		}
	}

	/// Hands `held` over to be freed by `free(context, held)` once the GPU can no longer use
	/// it.
	public void Retire(Object held, FreeFn free, void* context)
	{
		using (mLock.Enter())
		{
			// Everything submitted so far may use it.
			mRetired.Add(.() { Target = held, Free = free, Context = context, Before = mNext, Wait = mSubmitted });
		}
	}

	/// Frees what is safe now; `completed[q]` is queue q's completed submission value, and a
	/// queue past the span's end counts as complete.
	public void Collect(Span<uint64> completed)
	{
		let ready = scope List<Entry>();
		using (mLock.Enter())
		{
			Recording oldestOpen = Recording.MaxValue;
			for (let open in mOpen)
				oldestOpen = Math.Min(oldestOpen, open);
			for (int i = mRetired.Count - 1; i >= 0; i--)
			{
				let entry = mRetired[i];
				bool done = oldestOpen >= entry.Before; // nothing begun before it still open
				for (int q = 0; done && (q < cMaxQueues); q++)
				{
					let have = (q < completed.Length) ? completed[q] : uint64.MaxValue;
					done = entry.Wait[q] <= have;
				}
				if (done)
				{
					ready.Add(entry);
					mRetired.RemoveAtFast(i);
				}
			}
		}
		// Freed outside the lock: a free may take the backend's own locks.
		for (let entry in ready)
			entry.Free(entry.Context, entry.Target);
	}

	/// How much is retired and not freed yet.
	public int RetiredCount
	{
		get
		{
			using (mLock.Enter())
				return mRetired.Count;
		}
	}

	/// The last value `queue` handed out.
	public uint64 LastSubmission(int queue)
	{
		using (mLock.Enter())
			return mSubmitted[queue];
	}

	/// Frees everything retired: the device is idle and going (teardown), or its owner knows
	/// nothing recorded is left.
	public void FreeAll()
	{
		let all = scope List<Entry>();
		using (mLock.Enter())
		{
			all.AddRange(mRetired);
			mRetired.Clear();
		}
		for (let entry in all)
			entry.Free(entry.Context, entry.Target);
	}
}

/// The objects a backend's handles of one type name. Add stores an object and names it; Get
/// answers it, or null for a stale handle; Retire makes the handle stale at once and gives the
/// object to the tracker, which frees it with `free` when the GPU is done with it.
class ResourceTable<TTag, TImpl> where TImpl : class
{
	private Monitor mLock = new .() ~ delete _; // Add and Retire; Get takes none (the pool's lookups are lock free)
	private HandlePool<TTag, TImpl> mPool = new .() ~ delete _;
	private SubmissionTracker mTracker;
	private SubmissionTracker.FreeFn mFree;
	private void* mContext;

	public this(SubmissionTracker tracker, SubmissionTracker.FreeFn free, void* context)
	{
		mTracker = tracker;
		mFree = free;
		mContext = context;
	}

	public ~this()
	{
		FreeAll();
	}

	/// Frees every object still in the table and makes its handles stale: the device is idle and
	/// going. A backend whose objects need the native device to free them calls it before the
	/// native device goes.
	public void FreeAll()
	{
		let live = scope List<Handle<TTag>>();
		using (mLock.Enter())
			mPool.ForEach(scope [&] (handle, value) => { live.Add(handle); });
		for (let handle in live)
		{
			TImpl held = null;
			using (mLock.Enter())
				mPool.Free(handle, out held);
			if (held != null)
				mFree(mContext, held);
		}
	}

	public Handle<TTag> Add(TImpl held)
	{
		using (mLock.Enter())
			return mPool.Allocate(held);
	}

	/// Names `made`; when the table is full, frees it through the table's free function and fails.
	public Result<Handle<TTag>> AddOrFree(TImpl made)
	{
		let handle = Add(made);
		if (!handle.IsValid)
		{
			mFree(mContext, made);
			return .Err;
		}
		return .Ok(handle);
	}

	/// The object `handle` names; null for a stale or invalid one.
	public TImpl Get(Handle<TTag> handle)
	{
		let held = mPool.Get(handle);
		return (held != null) ? *held : null;
	}

	/// Stale at once; freed when the GPU is done. False for a handle that is not live, and the
	/// caller's copy is made invalid either way.
	public bool Retire(ref Handle<TTag> handle)
	{
		TImpl held = null;
		using (mLock.Enter())
			mPool.Free(handle, out held);
		handle = .Invalid;
		if (held == null)
			return false;
		mTracker.Retire(held, mFree, mContext);
		return true;
	}

	/// Takes an object the table does not own back out of it at once, without retiring it (a
	/// swap chain's own textures, which go with the swap chain): the handle is stale, and the
	/// object is the caller's again. Null for a handle that is not live.
	public TImpl Remove(ref Handle<TTag> handle)
	{
		TImpl held = null;
		using (mLock.Enter())
			mPool.Free(handle, out held);
		handle = .Invalid;
		return held;
	}

	public uint32 Count => mPool.Count;
}
