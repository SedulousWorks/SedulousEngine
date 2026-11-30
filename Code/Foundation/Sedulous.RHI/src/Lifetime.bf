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

/// The objects a backend's handles of one type name, with the label each was made with. Add
/// stores an object and names it; Get answers it, or null for a stale handle, which it reports
/// once per handle with the label the object had (Find answers without reporting); Retire makes
/// the handle stale at once and gives the object to the tracker, which frees it with `free` when
/// the GPU is done with it. The table registers itself with Core's handle labels, so a debugger
/// shows a handle's label (HandleLabels.DebugHandleLabel).
class ResourceTable<TTag, TImpl> where TImpl : class
{
	private struct Entry
	{
		public TImpl Object;
		/// Null when made without one.
		public String Label;
	}

	private struct Destroyed
	{
		public uint64 Key;
		public String Label;
	}

	/// How many destroyed objects' labels a table remembers.
	public const int cDestroyedLabels = 64;
	/// How many stale handles a table remembers having reported.
	public const int cReportedKept = 256;

	private Monitor mLock = new .() ~ delete _; // Add, Retire, labels and reports; Get takes none (the pool's lookups are lock free)
	private HandlePool<TTag, Entry> mPool = new .() ~ delete _;
	private SubmissionTracker mTracker;
	private SubmissionTracker.FreeFn mFree;
	private void* mContext;
	private String mNoun ~ delete _;
	private Destroyed[cDestroyedLabels] mDestroyed;
	private int mDestroyedCursor;
	private List<uint64> mReported = new .() ~ delete _; // handles already reported stale
	private int mReportedCursor;

	/// `noun` names the handle type in reports and to debuggers ("Buffer").
	public this(SubmissionTracker tracker, SubmissionTracker.FreeFn free, void* context, StringView noun)
	{
		mTracker = tracker;
		mFree = free;
		mContext = context;
		mNoun = new String(noun);
		HandleLabels.Register(mNoun, mPool.PoolId, => DescribeForDebugger, Internal.UnsafeCastToPtr(this));
	}

	public ~this()
	{
		HandleLabels.Unregister(mNoun, mPool.PoolId);
		FreeAll();
		for (let destroyed in mDestroyed)
			delete destroyed.Label;
	}

	/// Frees every object still in the table and makes its handles stale: the device is idle and
	/// going. A backend whose objects need the native device to free them calls it before the
	/// native device goes.
	public void FreeAll()
	{
		let live = scope List<Handle<TTag>>();
		using (mLock.Enter())
			mPool.ForEach(scope [&] (handle, value) => { live.Add(handle); });
		for (var handle in live)
		{
			let held = Take(ref handle);
			if (held != null)
				mFree(mContext, held);
		}
	}

	/// Names `held`, keeping a copy of `label`.
	public Handle<TTag> Add(TImpl held, StringView label = default)
	{
		var entry = Entry();
		entry.Object = held;
		entry.Label = label.IsEmpty ? null : new String(label);
		using (mLock.Enter())
		{
			let handle = mPool.Allocate(entry);
			if (!handle.IsValid)
				delete entry.Label;
			return handle;
		}
	}

	/// Names `made`; when the table is full, frees it through the table's free function and fails.
	public Result<Handle<TTag>> AddOrFree(TImpl made, StringView label = default)
	{
		let handle = Add(made, label);
		if (!handle.IsValid)
		{
			mFree(mContext, made);
			return .Err;
		}
		return .Ok(handle);
	}

	/// The object `handle` names; null for a stale or invalid one. A stale handle (once
	/// assigned, since destroyed or another device's) is reported, once per handle.
	public TImpl Get(Handle<TTag> handle)
	{
		let entry = mPool.Get(handle);
		if (entry != null)
			return entry.Object;
		if (handle.IsValid)
			ReportStale(handle);
		return null;
	}

	/// As Get, without reporting a stale handle: for a question that expects one (is it live?).
	public TImpl Find(Handle<TTag> handle)
	{
		let entry = mPool.Get(handle);
		return (entry != null) ? entry.Object : null;
	}

	/// Appends the label the object was made with to `outLabel`; for a stale handle, the label it
	/// had when it was destroyed (the last cDestroyedLabels are kept), else nothing.
	public void GetLabel(Handle<TTag> handle, String outLabel)
	{
		using (mLock.Enter())
		{
			let entry = mPool.Get(handle);
			if (entry != null)
			{
				if (entry.Label != null)
					outLabel.Append(entry.Label);
				return;
			}
			let destroyed = DestroyedLabel(handle);
			if (destroyed != null)
				outLabel.Append(destroyed);
		}
	}

	/// Stale at once; freed when the GPU is done. False for a handle that is not live (reported
	/// as a stale use), and the caller's copy is made invalid either way.
	public bool Retire(ref Handle<TTag> handle)
	{
		let named = handle;
		let held = Take(ref handle);
		if (held == null)
		{
			if (named.IsValid)
				ReportStale(named);
			return false;
		}
		mTracker.Retire(held, mFree, mContext);
		return true;
	}

	/// Takes an object the table does not own back out of it at once, without retiring it (a
	/// swap chain's own textures, which go with the swap chain): the handle is stale, and the
	/// object is the caller's again. Null for a handle that is not live.
	public TImpl Remove(ref Handle<TTag> handle) => Take(ref handle);

	public uint32 Count => mPool.Count;

	/// Out of the pool: the handle goes stale, its label is kept a while.
	private TImpl Take(ref Handle<TTag> handle)
	{
		Entry entry = default;
		using (mLock.Enter())
		{
			if (mPool.Free(handle, out entry))
			{
				ref Destroyed slot = ref mDestroyed[mDestroyedCursor];
				mDestroyedCursor = (mDestroyedCursor + 1) % cDestroyedLabels;
				delete slot.Label;
				slot.Key = handle.Key;
				slot.Label = entry.Label;
			}
		}
		handle = .Invalid;
		return entry.Object;
	}

	/// Under the lock.
	private String DestroyedLabel(Handle<TTag> handle)
	{
		FindDestroyed(handle, let label);
		return label;
	}

	/// Whether `handle` is among the last cDestroyedLabels destroyed, and the label it had then:
	/// null when it was made without one.
	private bool FindDestroyed(Handle<TTag> handle, out String label)
	{
		label = null;
		for (let destroyed in mDestroyed)
		{
			if ((destroyed.Key == handle.Key) && (destroyed.Key != 0))
			{
				label = destroyed.Label;
				return true;
			}
		}
		return false;
	}

	private void ReportStale(Handle<TTag> handle)
	{
		let line = scope String();
		using (mLock.Enter())
		{
			if (mReported.Contains(handle.Key))
				return; // once per handle
			if (mReported.Count < cReportedKept)
				mReported.Add(handle.Key);
			else
			{
				mReported[mReportedCursor] = handle.Key;
				mReportedCursor = (mReportedCursor + 1) % cReportedKept;
			}
			line.AppendF($"[RHI] stale {mNoun} handle used (slot {handle.Index}, count {handle.Count}, pool {handle.PoolId})");
			if (FindDestroyed(handle, let destroyed))
			{
				// Destroyed a moment ago: by the label it had, or as having none.
				line.Append(", last created as '");
				line.Append((destroyed != null) ? (StringView)destroyed : "(no label)");
				line.Append('\'');
			}
			else
				line.Append(": destroyed long ago, or another device's");
		}
		RhiLog.Error(line);
	}

	private static void DescribeForDebugger(void* context, uint32 index, uint32 generation, String outText)
	{
		let self = (Self)Internal.UnsafeCastToObject(context);
		let handle = Handle<TTag>(index, generation);
		using (self.mLock.Enter())
		{
			let entry = self.mPool.Get(handle);
			let label = (entry != null) ? entry.Label : self.DestroyedLabel(handle);
			if (entry != null)
			{
				outText.Append('\'');
				if (label != null)
					outText.Append(label);
				outText.Append('\'');
			}
			else if (label != null)
				outText.AppendF($"stale (was '{label}')");
			else
				outText.Append("stale");
		}
	}
}
