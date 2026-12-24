using System;
using System.Collections;
using System.Diagnostics;
using System.Threading;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Cook;
using Sedulous.Script.Pipeline;
using Sedulous.Engine.Project;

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
/// couple of seconds from Update and when the window regains focus: an external edit queues an
/// incremental cook. And Content/, through a ContentWatcher polled about once a second and when
/// the window regains focus: a record changed, added or deleted outside the editor is taken into
/// the source database and reported (OnContentChanged), an asset that cooks cooked again. Both
/// sweeps walk every file, so with a task pool (SetTasks) they run on its lane and what they found
/// is acted on in the pool's completions, on the main thread; without one they run in Update.
/// After every cook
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
	/// Each linked plugin's recipe salt, by id (its version, and the engine's for an official
	/// one), read by the plan on the worker and changed only while no cook runs.
	private Dictionary<String, uint64> mPluginSalts = new .() ~ DeleteDictionaryAndKeys!(_);
	/// The project's PluginLinksRevision, as last followed.
	private uint64 mPluginLinksRevision = uint64.MaxValue;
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
	/// The folders the registered languages' tools write under Code/ (BuildOutputFolders), read on
	/// the main thread before each sweep, since a plugin may bring a language at any time. A sweep
	/// on the pool reads them; none is out while they are read again.
	private List<String> mCodeBuildOutput = new .() ~ DeleteContainerAndItems!(_);
	/// Seen changed, waiting for no reader to have the databases.
	private List<String> mWatchChanged = new .() ~ DeleteContainerAndItems!(_);
	/// The window came back: Sources/ is looked at on the next Update, whatever the clock says.
	private bool mSourcesPollSoon = false;
	/// The importers new code found under Code/ is imported with (EditorProject.AdoptNewCode, at
	/// each watch poll); null (the default) adopts nothing. Borrowed.
	private ImporterRegistry mImporters = null;
	private int64 mLastWatchPoll = 0;
	private ContentWatcher mContentWatcher = null;
	private ContentChanges mContentChanges = new .() ~ delete _;
	private int64 mLastContentPoll = 0;
	/// The window came back: Content/ is looked at on the next Update, whatever the clock says.
	private bool mContentPollSoon = false;
	/// Where the sweeps run (SetTasks); null sweeps in Update. Borrowed.
	private TaskPool mTasks = null;
	private TaskLane mWatchLane = .Shared;
	/// A sweep in flight, a reference held until its completion, and what it writes on the worker
	/// for the completion to read (the service's, freed once read or once the sweep is waited for).
	private TaskHandle mSourcesSweep = null;
	private List<String> mSourcesFound = null;
	private TaskHandle mContentSweep = null;
	private ContentWatcher.Found mContentFound = null;
	/// What was taken in, held read only while the content sweep compares with it, so the watcher
	/// copies it only if it changes it meanwhile; released on the main thread when the sweep ends.
	private ContentWatcher.Snapshot mContentBaseline = null;

	/// Fired on the main thread, from Update, when a cook finishes.
	public delegate void() OnCookFinished ~ delete _;

	/// Records changed, added or removed under Content/ by something other than the editor, the
	/// source database brought in line already: fired on the main thread from Update (or
	/// PollContent), once a batch. `removed` says where each removed record lived. Both are valid
	/// for the call. Owned.
	public delegate void(ContentChanges changes, Span<ContentWatcher.RemovedRecord> removed) OnContentChanged ~ delete _;

	/// The files a sweep of Sources/ found added, changed or removed (paths in the sources mount:
	/// Code/... for the code folder), on the main thread, as each sweep ends and before the cook
	/// acts on them; the view of the code folders follows it (CodeFolders). Valid for the call.
	/// Owned.
	public delegate void(Span<String> changed) OnSourcesSwept ~ delete _;

	/// The external contributor to the mutation lock, wired by the app: a background EXPORT
	/// reads the source database's structure and packs cooked files from its worker, so
	/// mutations and new cooks hold off exactly as during a cook.
	public delegate bool() ExternalMutationLock ~ delete _;
	/// Adds the assets the project's settings and its loaded plugins' settings name (set by the
	/// session): a plugin's content they name cooks though no record refers to it. Asked on the
	/// main thread before each whole cook. OWNED.
	public delegate void(List<Guid> outIds) SettingsAssets ~ delete _;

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
		project.LinkSourceFolders(mSources);
		mCache = new NativeFileSystem(project.CacheRoot(.. scope .()));
		mJobs = new JobSystem();
		mDriver = new CookDriver(project.SourceDb, project.CookedDb, builders, mSources, mCache, mJobs);
		// A plugin's content cooks when the project's reaches it, when it is shown (a page or a
		// thumbnail asks for it) or once it has cooked; and again when its plugin's version changes.
		mPluginLinksRevision = uint64.MaxValue;
		FollowPluginLinks();
		mDriver.SetHeldBack(new (instance) => PluginOfContent(instance.GetPath(.. scope .()), ?));
		mDriver.SetRecipeSalt(new (instance) =>
			{
				if (!PluginOfContent(instance.GetPath(.. scope .()), let plugin))
					return 0;
				for (let entry in mPluginSalts)
					if (entry.key == plugin)
						return entry.value;
				return 0;
			});
		// Sources/ watched for external edits: a stat sweep, throttled from Update.
		mWatcher = mSources.ChangeSource;
		if (mWatcher != null)
		{
			ReadNoCodeUnderCode();
			mSources.SetChangeSkip(new => IsNoCodeUnderCode);
			mWatcher.Track("");
		}
		mLastWatchPoll = Stopwatch.GetTimestamp();
		// Content/ watched for outside edits: a stat sweep, throttled from Update, the editor's
		// own writes taken in silently.
		mContentWatcher = new ContentWatcher(project);
		mLastContentPoll = mLastWatchPoll;
		mContentPollSoon = false;
	}

	public void Shutdown()
	{
		WaitForSweeps(); // they read the mounts that go below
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
		ClearAndDeleteItems(mWatchChanged);
		mSourcesPollSoon = false;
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
		FollowPluginLinks();
		// The code as it is now (its files, the plugins' native classes), listed here: the plan is
		// the worker's, the registries the main thread's.
		let code = scope List<CodeRecord>();
		mProject.ListCode(code);
		mDriver.SetCode(code);
		if (SettingsAssets != null)
		{
			let named = scope List<Guid>();
			SettingsAssets(named);
			mDriver.SetHeldBackRoots(named);
		}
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
		FollowPluginLinks();
		mPlanRoots.Clear();
		mPlanRoots.AddRange(roots);
		mPlanForce = force;
		StartPlan();
	}

	/// The plugin whose linked content holds the record at `path` (Plugins/<id>/...), into
	/// `outPlugin`; false for one of the project's own.
	private static bool PluginOfContent(StringView path, out StringView outPlugin)
	{
		outPlugin = default;
		if (!SourcePath.AfterFolder(path, ProjectLayout.PluginContentGroup, let rest))
			return false;
		let slash = rest.IndexOf('/');
		if (slash < 0)
			return false;
		outPlugin = StringView(rest, 0, slash);
		return true;
	}

	/// Takes the project's plugin content links again when they changed: the sources mount's links
	/// and the plugins' recipe salts. Main thread, while no cook runs.
	private void FollowPluginLinks()
	{
		if ((mProject == null) || (mProject.PluginLinksRevision == mPluginLinksRevision))
			return;
		mPluginLinksRevision = mProject.PluginLinksRevision;
		mSources.UnlinkAll();
		mProject.LinkSourceFolders(mSources);
		DeleteDictionaryAndKeys!(mPluginSalts);
		mPluginSalts = new .();
		for (let link in mProject.PluginLinks)
		{
			let key = scope String(link.Version);
			if (link.Official)
				key.AppendF("|{}", EngineVersion.String);
			mPluginSalts[new .(link.Id)] = HashBytes(key.Ptr, key.Length);
		}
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

		// A sweep the pool dropped without its completion (cancelled by another owner): not in
		// flight any more.
		ForgetCancelledSweeps();

		// Sources/: a throttled stat sweep, where any source change queues an incremental cook.
		// Held off while ANY background reader runs, since a mid export cook would rewrite the
		// very files the export is packing.
		if ((mWatcher != null) && !MutationLocked && (mSourcesSweep == null))
		{
			let now = Stopwatch.GetTimestamp();
			if (mSourcesPollSoon || ((now - mLastWatchPoll) >= (int64)(cWatchPollSeconds * 1000000)))
			{
				mSourcesPollSoon = false;
				mLastWatchPoll = now;
				ReadNoCodeUnderCode();
				if (mTasks != null)
					StartSourcesSweep();
				else
				{
					let before = mWatchChanged.Count;
					mWatcher.Poll(mWatchChanged);
					if ((OnSourcesSwept != null) && (mWatchChanged.Count > before))
						OnSourcesSwept(.(mWatchChanged.Ptr + before, mWatchChanged.Count - before));
				}
			}
		}
		ActOnSourceChanges();

		// Content/, about once a second and at once when the window comes back (a pull is made
		// with the editor behind another window); never while a background reader has the
		// databases, since taking a change in changes the source database's index.
		if ((mContentWatcher != null) && !MutationLocked && (mContentSweep == null))
		{
			let now = Stopwatch.GetTimestamp();
			if (mContentPollSoon || ((now - mLastContentPoll) >= (int64)(cContentPollSeconds * 1000000)))
			{
				if (mTasks != null)
					StartContentSweep();
				else
					PollContent();
			}
		}
	}

	/// The editor's window regained focus: Sources/ and Content/ are looked at on the next Update,
	/// since what changed on disk changed while the user was elsewhere.
	public void PollSoon()
	{
		mSourcesPollSoon = true;
		mContentPollSoon = true;
	}

	/// Where the watchers' sweeps run: on `lane` of `tasks`, one at a time, what they found acted
	/// on in the completions `tasks` runs (Pump) on the main thread. Null (the default) sweeps in
	/// Update. `tasks` is BORROWED and outlives the service's project (Shutdown waits for a sweep
	/// in flight).
	public void SetTasks(TaskPool tasks, TaskLane lane)
	{
		mTasks = tasks;
		mWatchLane = lane;
	}

	/// Whether a sweep runs on the pool now.
	public bool IsSweeping => (mSourcesSweep != null) || (mContentSweep != null);

	private void StartSourcesSweep()
	{
		let found = new List<String>();
		mSourcesFound = found;
		let watcher = mWatcher; // only this sweep touches it while it runs
		mSourcesSweep = mTasks.Submit("Sources sweep",
			new [=watcher, =found] (context) =>
			{
				watcher.Poll(found);
				return .Ok;
			},
			new (result) =>
			{
				mSourcesSweep.ReleaseRef();
				mSourcesSweep = null;
				if ((OnSourcesSwept != null) && !mSourcesFound.IsEmpty)
					OnSourcesSwept(mSourcesFound);
				mWatchChanged.AddRange(mSourcesFound); // the strings move
				DeleteAndNullify!(mSourcesFound);
				ActOnSourceChanges();
			},
			mWatchLane);
		mSourcesSweep.AddRef();
	}

	/// The sources sweep passes by what under Code/ is no code (a language's build output, a hidden
	/// folder), so a build from an outside editor neither cooks again nor is adopted. The
	/// languages are read here, on the main thread, before each sweep.
	private void ReadNoCodeUnderCode()
	{
		ClearAndDeleteItems!(mCodeBuildOutput);
		ScriptLanguageCooks.BuildOutputFolders(mCodeBuildOutput);
	}

	/// Whether the sweep passes `folder`, a folder's path on the sources mount, by: one under Code/
	/// CodeTooling.IsSkippedFolder names.
	private bool IsNoCodeUnderCode(StringView folder)
	{
		if (!SourcePath.AfterFolder(folder, SourceGroups.Code, let rest) || rest.IsEmpty)
			return false;
		return CodeTooling.IsSkippedFolder(PathFilename(rest, .. scope .()), mCodeBuildOutput);
	}

	/// The Sources/ paths seen changed, acted on once no reader has the databases.
	private void ActOnSourceChanges()
	{
		if (mWatchChanged.IsEmpty || MutationLocked)
			return;
		// New code an outside editor made becomes an asset before the cook takes it.
		if ((mImporters != null) && (mProject != null))
			mProject.AdoptNewCode(mWatchChanged, mImporters);
		GlobalLog(.Information, "Cook: {} source file(s) changed - recooking", mWatchChanged.Count);
		ClearAndDeleteItems(mWatchChanged);
		RequestCook(false);
	}

	private void StartContentSweep()
	{
		mContentPollSoon = false;
		mLastContentPoll = Stopwatch.GetTimestamp();
		let found = new ContentWatcher.Found();
		mContentFound = found;
		let baseline = mContentWatcher.Baseline;
		baseline.AddRef();
		mContentBaseline = baseline;
		let mount = mContentWatcher.Mount;
		mContentSweep = mTasks.Submit("Content sweep",
			new [=mount, =found, =baseline] (context) =>
			{
				ContentWatcher.Sweep(mount, "", found.Files);
				ContentWatcher.Compare(baseline.Files, found);
				return .Ok;
			},
			new (result) =>
			{
				mContentSweep.ReleaseRef();
				mContentSweep = null;
				mContentBaseline.ReleaseRef(); // the work has ended
				mContentBaseline = null;
				// A reader that took the databases meanwhile: this look goes, and the next one
				// after it is done sees the same.
				if ((mContentWatcher != null) && !MutationLocked)
					TakeInContent(mContentFound);
				DeleteAndNullify!(mContentFound);
			},
			mWatchLane);
		mContentSweep.AddRef();
	}

	/// Cancels a sweep in flight and waits for it, its completion never running, and frees what it
	/// wrote.
	private void WaitForSweeps()
	{
		if (mSourcesSweep != null)
		{
			mSourcesSweep.Cancel();
			mTasks.Wait(mSourcesSweep);
		}
		if (mContentSweep != null)
		{
			mContentSweep.Cancel();
			mTasks.Wait(mContentSweep);
		}
		ForgetCancelledSweeps();
	}

	/// A sweep ended cancelled: its completion will not run, so what it held goes here.
	private void ForgetCancelledSweeps()
	{
		if ((mSourcesSweep != null) && mSourcesSweep.IsCancelled && mSourcesSweep.IsEnded)
		{
			mSourcesSweep.ReleaseRef();
			mSourcesSweep = null;
			DeleteContainerAndItems!(mSourcesFound);
			mSourcesFound = null;
		}
		if ((mContentSweep != null) && mContentSweep.IsCancelled && mContentSweep.IsEnded)
		{
			mContentSweep.ReleaseRef();
			mContentSweep = null;
			mContentBaseline.ReleaseRef();
			mContentBaseline = null;
			DeleteAndNullify!(mContentFound);
		}
	}

	/// One look at Content/ now, on this thread (a test drives it; Update without tasks): what has settled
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
		let found = scope ContentWatcher.Found();
		ContentWatcher.Sweep(mContentWatcher.Mount, "", found.Files);
		ContentWatcher.Compare(mContentWatcher.Baseline.Files, found);
		return TakeInContent(found);
	}

	/// What a Content/ sweep found, taken in: the source database refreshed, OnContentChanged
	/// told, a cook asked for when what changed cooks.
	private bool TakeInContent(ContentWatcher.Found found)
	{
		if (!mContentWatcher.Apply(found, mContentChanges))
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
