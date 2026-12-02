using System;
using System.Collections;
using System.Diagnostics;
using System.Threading;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Cook;

namespace Sedulous.Editor.Project;

/// The in editor face of the cook driver. Owns the project's sources and .cache mounts and a
/// CookDriver over the project databases, and runs cooks on a BACKGROUND thread, one at a
/// time, Traktor's build lock: the UI stays live, progress lines queue under a lock and
/// drain on the main thread from Update.
///
/// Three phases, so the UI never stalls AND nothing races: the plan on the worker, which
/// only READS the databases while their structure is frozen (every main thread structural
/// mutation gates through RunWhenIdle); PrepareProducts on the MAIN thread, the only phase
/// that mutates the cooked database, which main thread resource loads read at any time;
/// then the builds on the worker over snapshotted pointers.
///
/// The service also watches Sources/ through the native mount's stat sweep, polled every
/// couple of seconds from Update: an external edit queues an incremental cook. And Content/,
/// through a ContentWatcher polled about once a second and when the window regains focus: a
/// record changed, added or deleted outside the editor is taken into the source database and
/// reported (OnContentChanged), an asset that cooks cooked again. After every cook
/// LastCookedProducts lists the rebuilt guids for the application to hot reload.
///
/// The v1 hazard Traktor shares: editing a source asset WHILE a cook runs races the
/// driver's reads; the UI disables the cook triggers during a cook but does not lock edits.
/// What the most recent cook did: the plan's split (Planned is the dirty items, UpToDate,
/// Unbuildable, Unreadable) and the build's counts. Valid when OnCookFinished fires, until the next cook
/// finishes: the app's result toast and the MCP asset_cook read it.
struct CookSummary
{
	public int Planned = 0;
	public int Cooked = 0;
	public int Failed = 0;
	/// Not built, no fault of their own: their plugin is not loaded.
	public int Skipped = 0;
	public int OrphansSwept = 0;
	public int UpToDate = 0;
	public int Unbuildable = 0;
	/// Sources with a builder that did not read: never cooked.
	public int Unreadable = 0;
}

class EditorCookService
{
	private const double cWatchPollSeconds = 2.0;
	/// Content/ is looked at more often than Sources/: what changes there is what open pages show.
	private const double cContentPollSeconds = 1.0;

	private EditorProject mProject = null;
	private BuilderRegistry mBuilders = null;
	private NativeFileSystem mSources = null;
	private NativeFileSystem mCache = null;
	private JobSystem mJobs = null;
	private CookDriver mDriver = null;
	private Thread mWorker = null;
	private int32 mCooking = 0;
	private int32 mFinishedPending = 0;
	private int32 mPlanReady = 0;
	private uint64 mRevision = 0;
	private Monitor mQueueLock = new .() ~ delete _;
	private List<String> mQueue = new .() ~ DeleteContainerAndItems!(_);
	/// Worker written under the queue lock; the main thread copies at the finish.
	private List<Guid> mLastCooked = new .() ~ delete _;
	private List<Guid> mLastCookedMain = new .() ~ delete _;
	/// The plan half main written at StartBuilds, the build half worker written, both under
	/// the queue lock.
	private CookSummary mLastSummary = .();
	/// The main thread copy (LastCookSummary).
	private CookSummary mLastSummaryMain = .();
	/// Main thread deferred mutations.
	private List<delegate void()> mIdleQueue = new .() ~ DeleteContainerAndItems!(_);
	/// A RequestCook that arrived while cooking.
	private bool mPendingCook = false;
	private bool mPendingForce = false;
	/// The merged scoped requests that arrived mid cook.
	private List<Guid> mPendingRoots = new .() ~ delete _;
	private bool mPendingRootsForce = false;
	/// Worker planned, main prepared, worker built.
	private CookPlan mPlan = new .() ~ delete _;
	private List<Guid> mPlanRoots = new .() ~ delete _;
	private bool mPlanForce = false;
	/// Borrowed; the sources mount owns it.
	private IChangeSource mWatcher = null;
	private List<String> mWatchChanged = new .() ~ DeleteContainerAndItems!(_);
	/// The importers new code found under Code/ is imported with (EditorProject.AdoptNewCode, at
	/// each watch poll); null (the default) adopts nothing. Borrowed.
	private ImporterRegistry mImporters = null;
	private int64 mLastWatchPoll = 0;
	private ContentWatcher mContentWatcher = null;
	private ContentChanges mContentChanges = new .() ~ delete _;
	private int64 mLastContentPoll = 0;
	/// The window came back: Content/ is looked at on the next Update, whatever the clock says.
	private bool mContentPollSoon = false;

	/// Fired on the main thread, from Update, when a cook finishes.
	public delegate void() OnCookFinished ~ delete _;

	/// Records changed, added or removed under Content/ by something other than the editor, the
	/// source database brought in line already: fired on the main thread from Update (or
	/// PollContent), once a batch. `removed` says where each removed record lived. Both are valid
	/// for the call. Owned.
	public delegate void(ContentChanges changes, Span<ContentWatcher.RemovedRecord> removed) OnContentChanged ~ delete _;

	/// The external contributor to the mutation lock, wired by the app: a background EXPORT
	/// reads the source database's structure and packs cooked files from its worker, so
	/// mutations and new cooks hold off exactly as during a cook.
	public delegate bool() ExternalMutationLock ~ delete _;

	public ~this()
	{
		Shutdown();
	}

	/// Wires to the open project. `builders` outlives the service; the executable assembles
	/// the registry before the project opens.
	/// The importers new code under Code/ is imported with as it appears. Borrowed: it outlives this.
	public void SetImporters(ImporterRegistry importers) => mImporters = importers;

	public void Initialize(EditorProject project, BuilderRegistry builders)
	{
		Shutdown();
		mProject = project;
		mBuilders = builders;
		mSources = new NativeFileSystem(project.SourcesRoot(.. scope .()));
		project.AddCodeFolder(mSources);
		mCache = new NativeFileSystem(project.CacheRoot(.. scope .()));
		mJobs = new JobSystem();
		mDriver = new CookDriver(project.SourceDb, project.CookedDb, builders, mSources, mCache, mJobs);
		// Sources/ watched for external edits: a stat sweep, throttled from Update.
		mWatcher = mSources.ChangeSource;
		if (mWatcher != null)
			mWatcher.Track("");
		mLastWatchPoll = Stopwatch.GetTimestamp();
		// Content/ watched for outside edits: a stat sweep, throttled from Update, the editor's
		// own writes taken in silently.
		mContentWatcher = new ContentWatcher(project);
		mLastContentPoll = mLastWatchPoll;
		mContentPollSoon = false;
	}

	public void Shutdown()
	{
		JoinWorker();
		// Quiescent, whatever phase the join cut short: a worker joined mid plan never reaches
		// the build that clears mCooking, and a stuck flag would make the NEXT project's first
		// request remembered forever. The deferred mutations belonged to the closed project.
		Interlocked.Exchange(ref mCooking, 0);
		Interlocked.Exchange(ref mPlanReady, 0);
		Interlocked.Exchange(ref mFinishedPending, 0);
		mPendingCook = false;
		mPendingForce = false;
		mPendingRoots.Clear();
		mPendingRootsForce = false;
		ClearAndDeleteItems(mIdleQueue);
		mWatcher = null;
		DeleteAndNullify!(mContentWatcher); // before the project goes: it stops the project keeping writes
		mContentPollSoon = false;
		DeleteAndNullify!(mDriver);
		DeleteAndNullify!(mJobs);
		DeleteAndNullify!(mCache);
		DeleteAndNullify!(mSources);
		mProject = null;
	}

	public bool IsReady => mDriver != null;
	public bool IsCooking => Interlocked.Load(ref mCooking) != 0;

	/// True while ANY background reader of the databases is in flight, a cook or an external
	/// job. Every structural mutation gate and the watcher key on THIS, not IsCooking alone.
	public bool MutationLocked => IsCooking || ((ExternalMutationLock != null) && ExternalMutationLock());

	/// Fully quiescent: nothing in flight AND no remembered request waiting to re-issue. A
	/// "start after the cook" gate keys on THIS: between a finishing cook and its remembered
	/// re-issue there is an idle gap MutationLocked would mistake for done.
	public bool IsIdle => !MutationLocked && !mPendingCook && mPendingRoots.IsEmpty;

	/// Bumped when a cook finishes; the badges refresh off it.
	public uint64 Revision => mRevision;

	/// The instance's cook recipe hash, the thumbnail content key, or 0 when unknown: mid
	/// cook, the database being the worker's, or never cooked.
	public uint64 RecipeHashFor(Guid id)
	{
		if (!IsReady || IsCooking)
			return 0;
		let record = mDriver.Db.Find(id);
		return ((record != null) && !record.Failed) ? record.RecipeHash : 0;
	}

	/// Kicks a background cook. A request while one is running is REMEMBERED and re-issued
	/// when it finishes; without that a save during a cook silently loses its recook.
	/// `force` rebuilds everything.
	public void RequestCook(bool force = false)
	{
		if (!IsReady)
			return;
		if (MutationLocked)
		{
			mPendingCook = true;
			mPendingForce = mPendingForce || force;
			return;
		}
		JoinWorker();
		mPlanRoots.Clear();
		mPlanForce = force;
		StartPlan();
	}

	/// A scoped cook: the given sources plus their dependency closure. The same three phases;
	/// merged into the pending roots when a cook is in flight, since concurrent requests for
	/// overlapping roots replay as ONE scoped cook, and a pending FULL cook supersedes.
	public void RequestCookFor(Span<Guid> roots, bool force = false)
	{
		if (!IsReady || roots.IsEmpty)
			return;
		if (MutationLocked)
		{
			if (!mPendingCook)
			{
				for (let id in roots)
					if (!mPendingRoots.Contains(id))
						mPendingRoots.Add(id);
				mPendingRootsForce = mPendingRootsForce || force;
			}
			return;
		}
		JoinWorker();
		mPlanRoots.Clear();
		mPlanRoots.AddRange(roots);
		mPlanForce = force;
		StartPlan();
	}

	/// Phase 1, the plan on the worker.
	private void StartPlan()
	{
		Interlocked.Exchange(ref mCooking, 1);
		Interlocked.Exchange(ref mPlanReady, 0);
		delete mPlan;
		mPlan = new CookPlan();
		mWorker = new Thread(new () =>
			{
				if (mPlanRoots.IsEmpty)
					mDriver.Plan(mPlan, mPlanForce);
				else
					mDriver.PlanFor(mPlanRoots, mPlan, mPlanForce);
				Interlocked.Exchange(ref mPlanReady, 1);
			});
		mWorker.Start(false);
	}

	/// Phases 2 and 3: PrepareProducts on the main thread, then the build worker.
	public void StartBuilds()
	{
		JoinWorker();
		mDriver.PrepareProducts(mPlan);
		let total = mPlan.Dirty.Count;
		using (mQueueLock.Enter())
		{
			mLastSummary = .();
			mLastSummary.Planned = total;
			mLastSummary.UpToDate = mPlan.UpToDate;
			mLastSummary.Unbuildable = mPlan.Unbuildable;
			mLastSummary.Unreadable = mPlan.Unreadable;
		}
		// A zero work plan runs SILENTLY: a page open or an import is cheap to request and
		// often finds everything cooked already.
		if ((total > 0) || !mPlan.Orphans.IsEmpty)
		{
			let planned = scope String();
			planned.AppendF("cooking {} asset(s)", total);
			if (!mPlan.Orphans.IsEmpty)
				planned.AppendF(", sweeping {} orphan(s)", mPlan.Orphans.Count);
			Post(planned);
		}
		mWorker = new Thread(new () =>
			{
				let progress = scope CookProgress();
				progress.OnItem = new (done, itemTotal, path, outcome) =>
					{
						StringView said = (outcome == .Built) ? "cooked " : ((outcome == .Skipped) ? "skipped " : "FAILED ");
						Post(scope $"{said}{path} ({done}/{total})");
					};
				defer delete progress.OnItem;
				let stats = scope CookStats();
				mDriver.ExecuteBuilds(mPlan, stats, progress);
				if (stats.Cooked + stats.Failed + stats.Skipped + stats.OrphansSwept > 0)
				{
					let done = scope $"cook finished: {stats.Cooked} cooked, {stats.Failed} failed";
					if (stats.Skipped > 0)
						done.AppendF(", {} skipped", stats.Skipped);
					Post(done);
				}
				using (mQueueLock.Enter())
				{
					mLastCooked.Clear();
					mLastCooked.AddRange(stats.CookedProducts);
					mLastSummary.Cooked = stats.Cooked;
					mLastSummary.Failed = stats.Failed;
					mLastSummary.Skipped = stats.Skipped;
					mLastSummary.OrphansSwept = stats.OrphansSwept;
				}
				Interlocked.Exchange(ref mCooking, 0);
				Interlocked.Exchange(ref mFinishedPending, 1);
			});
		mWorker.Start(false);
	}

	/// The main thread pump: drains the progress lines into `status`, the status bar and
	/// the console, and fires OnCookFinished after a cook completes.
	public void Update(delegate void(StringView line) status = null)
	{
		// The phase hand off: the plan worker finished.
		if (Interlocked.Exchange(ref mPlanReady, 0) != 0)
			StartBuilds();

		let drained = scope List<String>();
		defer { ClearAndDeleteItems(drained); }
		using (mQueueLock.Enter())
		{
			drained.AddRange(mQueue);
			mQueue.Clear();
		}
		for (let line in drained)
		{
			GlobalLog(.Information, "Cook: {}", line);
			if (status != null)
				status(line);
		}

		if (Interlocked.Exchange(ref mFinishedPending, 0) != 0)
		{
			mRevision++;
			using (mQueueLock.Enter())
			{
				mLastCookedMain.Clear();
				mLastCookedMain.AddRange(mLastCooked);
				mLastSummaryMain = mLastSummary;
			}
			if (OnCookFinished != null)
				OnCookFinished();
		}

		// The deferred mutations queued while the worker read snapshotted instances, and a
		// request that arrived mid cook.
		if (!MutationLocked)
		{
			if (!mIdleQueue.IsEmpty)
			{
				let pending = scope List<delegate void()>();
				pending.AddRange(mIdleQueue);
				mIdleQueue.Clear();
				for (let action in pending)
				{
					action();
					delete action;
				}
			}
			if (mPendingCook)
			{
				mPendingCook = false;
				let force = mPendingForce;
				mPendingForce = false;
				mPendingRoots.Clear();
				mPendingRootsForce = false;
				RequestCook(force);
			}
			else if (!mPendingRoots.IsEmpty)
			{
				let roots = scope List<Guid>();
				roots.AddRange(mPendingRoots);
				mPendingRoots.Clear();
				let force = mPendingRootsForce;
				mPendingRootsForce = false;
				RequestCookFor(roots, force);
			}
		}

		// The watcher, throttled; held off while ANY background reader runs, since a mid
		// export cook would rewrite the very files the export is packing.
		if ((mWatcher != null) && !MutationLocked)
		{
			let now = Stopwatch.GetTimestamp();
			if ((now - mLastWatchPoll) >= (int64)(cWatchPollSeconds * 1000000))
			{
				mLastWatchPoll = now;
				ClearAndDeleteItems(mWatchChanged);
				if (mWatcher.Poll(mWatchChanged))
				{
					// New code an outside editor made becomes an asset before the cook takes it.
					if ((mImporters != null) && (mProject != null))
						mProject.AdoptNewCode(mWatchChanged, mImporters);
					GlobalLog(.Information, "Cook: {} source file(s) changed - recooking", mWatchChanged.Count);
					RequestCook(false);
				}
			}
		}

		// Content/, about once a second and at once when the window comes back (a pull is made
		// with the editor behind another window); never while a background reader has the
		// databases, since taking a change in changes the source database's index.
		if ((mContentWatcher != null) && !MutationLocked)
		{
			let now = Stopwatch.GetTimestamp();
			if (mContentPollSoon || ((now - mLastContentPoll) >= (int64)(cContentPollSeconds * 1000000)))
				PollContent();
		}
	}

	/// The editor's window regained focus: Content/ is looked at on the next Update, since what
	/// changed on disk changed while the user was elsewhere.
	public void PollContentSoon()
	{
		mContentPollSoon = true;
	}

	/// One look at Content/ now (Update calls it on its clock; a test drives it): what has settled
	/// since is taken into the source database and goes to OnContentChanged, and an asset that
	/// cooks, changed, added or removed, has a cook asked for, as a Sources/ change does. False,
	/// with nothing looked at, while a background reader has the databases; else whether any
	/// record changed.
	public bool PollContent()
	{
		if ((mContentWatcher == null) || MutationLocked)
			return false;
		mContentPollSoon = false;
		mLastContentPoll = Stopwatch.GetTimestamp();
		if (!mContentWatcher.Poll(mContentChanges))
			return false;
		GlobalLog(.Information, "Content: {} added, {} changed, {} removed outside the editor",
			mContentChanges.Added.Count, mContentChanges.Changed.Count, mContentChanges.Removed.Count);
		if (OnContentChanged != null)
			OnContentChanged(mContentChanges, mContentWatcher.RemovedRecords);

		// A scene or a prefab has no builder: it stages at export and loads from its source. A
		// removed record's product is swept as an orphan by the whole plan.
		bool Cooks(StringView typeName) => (mBuilders != null) && (mBuilders.FindByTypeName(typeName) != null);
		bool cooks = false;
		let db = mProject.SourceDb;
		for (let id in mContentChanges.Added)
		{
			if (let instance = db.GetInstance(id))
				cooks |= Cooks(instance.TypeName);
		}
		for (let id in mContentChanges.Changed)
		{
			if (let instance = db.GetInstance(id))
				cooks |= Cooks(instance.TypeName);
		}
		for (let removed in mContentWatcher.RemovedRecords)
			cooks |= Cooks(removed.TypeName);
		if (cooks)
			RequestCook(false);
		return true;
	}

	/// Defers a MAIN THREAD source database mutation, an import or a delete, until no cook is
	/// in flight; immediately when idle. TAKES OWNERSHIP of `action`.
	public void RunWhenIdle(delegate void() action)
	{
		if (action == null)
			return;
		if (!MutationLocked)
		{
			action();
			delete action;
			return;
		}
		mIdleQueue.Add(action);
	}

	/// The products the most recent cook rebuilt, valid once OnCookFinished fired until the
	/// next finish. The app hot reloads these through the ResourceManager.
	public Span<Guid> LastCookedProducts => mLastCookedMain;
	/// The most recent cook's counts, valid when OnCookFinished fires, like
	/// LastCookedProducts.
	public CookSummary LastCookSummary => mLastSummaryMain;

	public CookBadge BadgeFor(Instance instance)
	{
		if (!IsReady || (mBuilders == null))
			return .NoBuilder;
		if (mBuilders.FindByTypeName(instance.TypeName) == null)
			return .NoBuilder;
		if (IsCooking)
			return .Missing;
		let record = mDriver.Db.Find(instance.Id);
		if ((record != null) && record.Failed)
			return .Failed;
		if ((record != null) && record.Skipped)
			return .Skipped;
		let productExists = mProject.CookedDb.GetInstance(instance.Id) != null;
		return ((record != null) && productExists) ? .Cooked : .Missing;
	}

	private void Post(StringView message)
	{
		using (mQueueLock.Enter())
			mQueue.Add(new String(message));
	}

	private void JoinWorker()
	{
		if (mWorker != null)
		{
			mWorker.Join();
			delete mWorker;
			mWorker = null;
		}
	}
}
