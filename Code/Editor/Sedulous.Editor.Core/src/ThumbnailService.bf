using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.Image;
using Sedulous.Image.IO;
using Sedulous.VFS;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core;

/// Asset thumbnails: resolves a content instance's guid to a small preview drawable. Icon
/// first display is the CONSUMER's job; Get returns null until a thumbnail exists and
/// OnThumbnailReady fires the swap in. Nothing here blocks the UI.
///
/// Per asset type generators, registered by the app, unknown types keeping their icon, run
/// on the job service's LIGHT lane; results land in a content keyed disk cache,
/// <project>/.cache/thumbs/<guid>-<recipeHash>.png, a stale hash detected by the file name
/// and replaced, deleting the directory always safe, and in a map of OWNING drawables.
///
/// Threading: Get, Invalidate and OnThumbnailReady are MAIN thread; generation and PNG IO
/// run on the light worker; completion fires on the main thread from the job service's
/// Update. An in flight job owns a heap slot both closures see, so a Reset mid flight is
/// safe: the slot's alive flag is cleared and the completion still deletes it.
///
/// One per open project: the app Configures it on open and Resets it on close.
class ThumbnailService
{
	public typealias Resolve = delegate Instance(Guid id);
	public typealias ContentHash = delegate uint64(Guid id);
	public typealias CookBusy = delegate bool();

	/// The thumbnail edge, square; the generators letterbox to it.
	public const uint32 cThumbnailSize = 128;
	/// The scheduling budget: at most this many loads in flight, so a bind sweep over a big
	/// folder trickles instead of flooding the light lane; the NEXT Get for a skipped id
	/// schedules it once a slot frees, every bind re-querying.
	public const int cMaxInFlight = 8;

	/// An entry with a null drawable is the negative cache: no thumbnail, stop scheduling.
	private class Entry
	{
		public OwnedThumbnailDrawable Drawable = null ~ { if (_ != null) _.ReleaseRef(); };
	}

	/// The heap slot both closures own. The flags are main thread; the worker touches only
	/// Pixels, Ok, Negative and StaleDiskFile.
	private class JobSlot
	{
		public Guid Id = .Empty;
		/// Cleared by Reset; the completion then only frees the slot.
		public bool ServiceAlive = true;
		public bool Ok = false;
		/// Cache "no thumbnail".
		public bool Negative = false;
		/// The disk cache failed to load AND there is no payload to regenerate from, Prepare
		/// having been skipped because the file existed: delete it, retry fully next Get.
		public bool StaleDiskFile = false;
		/// The worker's output; handed to the drawable on success.
		public Image Pixels = new .() ~ delete _;
		public List<uint8> Payload = new .() ~ delete _;
		/// What Prepare handed over: the header, and a stream the WORKER drains into Payload.
		public ThumbnailPrepared Prepared = new .() ~ delete _;
		/// Empty is RAM only: an unknown content hash.
		public String DiskPath = new .() ~ delete _;
		/// Borrowed; the generators live on the service. Null on a load only slot.
		public IThumbnailGenerator Generator = null;
	}

	private String mCacheDirectory = new .() ~ delete _;
	private NativeFileSystem mSources = null ~ delete _;
	private Resolve mResolve = null ~ delete _;
	private ContentHash mContentHash = null ~ delete _;
	/// Whether a cook runs or waits to; null: never.
	private CookBusy mCookBusy = null ~ delete _;
	/// The pool and lane its loads and writes run on; borrowed; null: not configured.
	private TaskPool mTasks = null;
	private TaskLane mLane = .Shared;
	private List<IThumbnailGenerator> mGenerators = new .() ~ DeleteContainerAndItems!(_);
	private List<ISceneThumbnailGenerator> mSceneGenerators = new .() ~ DeleteContainerAndItems!(_);
	/// Removed generators a load or the stage may still use, freed by FreeRetiredGenerators.
	private List<IThumbnailGenerator> mRetiredGenerators = new .() ~ DeleteContainerAndItems!(_);
	private List<ISceneThumbnailGenerator> mRetiredSceneGenerators = new .() ~ DeleteContainerAndItems!(_);
	/// By generator, the loads using it not yet completed, a Reset's abandoned ones too: what a
	/// retired generator waits on. A load whose task was cancelled never completes; its
	/// generator then goes with the service.
	private List<(IThumbnailGenerator generator, int uses)> mLoadsUsing = new .() ~ delete _;
	/// The generator of the job the stage took; null while none is out.
	private ISceneThumbnailGenerator mActiveSceneGenerator = null;
	private Dictionary<Guid, Entry> mEntries = new .() ~ DeleteDictionaryAndValues!(_);
	private List<JobSlot> mInFlight = new .() ~ delete _;
	private List<SceneThumbnailJob> mSceneQueue = new .() ~ delete _;
	private bool mSceneJobActive = false;
	private Guid mActiveSceneJob = .Empty;

	/// The swap in signal: a thumbnail for this guid became available. MAIN thread.
	public delegate void(Guid id) OnThumbnailReady ~ delete _;

	public ~this()
	{
		Reset();
	}

	/// TAKES OWNERSHIP.
	public void RegisterGenerator(IThumbnailGenerator generator) => mGenerators.Add(generator);
	public void RegisterSceneGenerator(ISceneThumbnailGenerator generator) => mSceneGenerators.Add(generator);
	public int GeneratorCount => mGenerators.Count;
	public int SceneGeneratorCount => mSceneGenerators.Count;

	/// Removes a generator registered above (a plugin's, as it unloads): its types fall back to
	/// their icons. A worker still generating with it finishes first, and what it drew is not
	/// published; the generator is freed once no load uses it. Main thread.
	public void RemoveGenerator(IThumbnailGenerator generator)
	{
		// Its loads still run on the worker; their results are dropped, as after a Reset.
		for (int i = mInFlight.Count - 1; i >= 0; i--)
		{
			if (mInFlight[i].Generator == generator)
			{
				mInFlight[i].ServiceAlive = false;
				mInFlight.RemoveAt(i);
			}
		}
		let index = mGenerators.IndexOf(generator);
		if (index >= 0)
		{
			mGenerators.RemoveAt(index);
			mRetiredGenerators.Add(generator);
		}
		ClearEntries(); // what it drew goes; the types it covered show their icons
		FreeRetiredGenerators();
	}

	/// Removes a GPU generator: its queued jobs go, and it is freed once no job is out; a job
	/// the stage took drops its result.
	public void RemoveSceneGenerator(ISceneThumbnailGenerator generator)
	{
		for (int i = mSceneQueue.Count - 1; i >= 0; i--)
		{
			if (mSceneQueue[i].Generator == generator)
				mSceneQueue.RemoveAt(i);
		}
		let index = mSceneGenerators.IndexOf(generator);
		if (index >= 0)
		{
			mSceneGenerators.RemoveAt(index);
			mRetiredSceneGenerators.Add(generator);
		}
		ClearEntries();
		FreeRetiredGenerators();
	}

	/// Project open wiring: where the cache lives, how to resolve instances, the job lane,
	/// the content hash source and the sources root. Previous state is dropped; the delegates
	/// are OWNED.
	public void Configure(StringView cacheDirectory, Resolve resolve, TaskPool tasks, TaskLane lane,
		ContentHash contentHash, StringView sourcesRoot)
	{
		Reset();
		mCacheDirectory.Set(cacheDirectory);
		mResolve = resolve;
		mTasks = tasks;
		mLane = lane;
		mContentHash = contentHash;
		mSources = new NativeFileSystem(sourcesRoot);
	}

	/// Project close: drops the cache and detaches. An in flight job completes harmlessly
	/// against its slot.
	public void Reset()
	{
		for (let slot in mInFlight)
			slot.ServiceAlive = false;
		mInFlight.Clear();
		mSceneQueue.Clear();
		mSceneJobActive = false;
		mActiveSceneJob = .Empty;
		mActiveSceneGenerator = null;
		FreeRetiredGenerators();
		ClearEntries();
		mCacheDirectory.Clear();
		DeleteAndNullify!(mResolve);
		DeleteAndNullify!(mContentHash);
		DeleteAndNullify!(mCookBusy);
		mTasks = null;
		DeleteAndNullify!(mSources);
	}

	/// The resolved thumbnail, BORROWED, or null when none exists yet and the caller keeps
	/// its type icon. A miss schedules a load or a generate on the light lane and
	/// OnThumbnailReady fires when the swap in is ready. Main thread only.
	public Sedulous.GUI.Drawable Get(Guid id)
	{
		if (!id.IsSet || (mTasks == null) || (mResolve == null))
			return null;
		if (mEntries.TryGetValue(id, let entry))
			return entry.Drawable;
		ScheduleLoad(id);
		return null;
	}

	/// Drops a cached thumbnail, on a cook or an import; the next Get regenerates. The hash
	/// named files make even a missed invalidation self healing.
	public void Invalidate(Guid id)
	{
		if (mEntries.GetAndRemove(id) case .Ok(let pair))
			delete pair.value;
	}

	/// Drops the whole cache, a cook having finished and the hashes moved. An unchanged asset
	/// reloads from its unchanged file, cheap; a changed one regenerates.
	public void InvalidateAll()
	{
		DeleteDictionaryAndValues!(mEntries);
		mEntries = new .();
	}

	public int CachedCount => mEntries.Count;

	/// Whether a cook is running or waiting to: a document named by its generator's hash waits
	/// then, as an asset with no recipe hash does, since its dependencies' recipe hashes read
	/// nought until the cook finishes. TAKES OWNERSHIP; Configure and Reset drop it, so it is
	/// set after Configure. Null (the default): never.
	public void SetCookBusy(CookBusy busy)
	{
		delete mCookBusy;
		mCookBusy = busy;
	}

	// ---- the GPU lane, driven by the stage one job at a time ----

	/// The next queued GPU job, or an empty one. The job stays taken until AcceptSceneResult
	/// for its id; a second call while one is out returns empty, the one in flight rule.
	public SceneThumbnailJob TakeSceneJob()
	{
		if (mSceneJobActive || mSceneQueue.IsEmpty)
			return .();
		let job = mSceneQueue.PopFront();
		mSceneJobActive = true;
		mActiveSceneJob = job.Id;
		mActiveSceneGenerator = job.Generator;
		return job;
	}

	/// The stage finished, or failed, the active job: published exactly like a CPU generate,
	/// the PNG on the light lane, the entry, OnThumbnailReady. TAKES OWNERSHIP of `pixels`.
	/// A failure caches a negative so Get stops rescheduling until Invalidate.
	public void AcceptSceneResult(Guid id, Image pixels, bool ok)
	{
		// Only the ACTIVE job may complete; a Reset between Take and Accept cleared the
		// flag and the result is dropped.
		if (!mSceneJobActive || (mActiveSceneJob != id))
		{
			delete pixels;
			return;
		}
		let retired = mRetiredSceneGenerators.Contains(mActiveSceneGenerator);
		mSceneJobActive = false;
		mActiveSceneJob = .Empty;
		mActiveSceneGenerator = null;
		FreeRetiredGenerators();
		if (retired)
		{
			delete pixels; // its generator was removed while the stage drew: nothing to publish
			return;
		}
		if (!ok)
		{
			GlobalLog(.Warning, "Thumbnails: stage render failed for {} (cached negative)", id);
			delete pixels;
			Store(id, null);
			return;
		}
		// Persisted on the light lane, the PNG encode off the main thread, and published
		// now: the drawable owns its pixels, so the UI swaps in before the file lands.
		let hash = HashFor(id);
		if ((hash != 0) && (mTasks != null))
		{
			let file = new Image(pixels.Width, pixels.Height, pixels.Format, pixels.PixelData);
			file.SetColorSpace(pixels.ColorSpace);
			let path = new String();
			CachePathFor(id, hash, path);
			mTasks.Submit("Writing a thumbnail", new [=file, =path] (task) =>
				{
					ImageIO.SaveImage(file, path, .PNG).IgnoreError();
					return Result<void, ErrorCode>.Ok;
				},
				new (status) => { } ~ { delete file; delete path; }, mLane); // gone, run or not
		}
		let drawable = new OwnedThumbnailDrawable(pixels);
		Store(id, drawable);
		if (OnThumbnailReady != null)
			OnThumbnailReady(id);
	}

	/// The active job waits for a cook (its generator returned WaitingForCook): nothing is
	/// drawn or cached, and the entry left is a quiet wait the cook's InvalidateAll drops, so
	/// the next Get after the cook queues it again.
	public void DeferSceneJob(Guid id)
	{
		if (!mSceneJobActive || (mActiveSceneJob != id))
			return;
		let retired = mRetiredSceneGenerators.Contains(mActiveSceneGenerator);
		mSceneJobActive = false;
		mActiveSceneJob = .Empty;
		mActiveSceneGenerator = null;
		if (!retired)
			Store(id, null);
		FreeRetiredGenerators();
	}

	public int QueuedSceneJobs => mSceneQueue.Count + (mSceneJobActive ? 1 : 0);

	// ---- the light lane ----

	private void ScheduleLoad(Guid id)
	{
		if (mInFlight.Count >= cMaxInFlight)
			return;
		for (let flight in mInFlight)
			if (flight.Id == id)
				return;
		let instance = mResolve(id);
		if (instance == null)
		{
			Store(id, null);
			return;
		}
		let generator = GeneratorFor(instance.TypeName);
		let sceneGenerator = (generator == null) ? SceneGeneratorFor(instance.TypeName) : null;
		if ((generator == null) && (sceneGenerator == null))
		{
			Store(id, null);
			return;
		}

		let slot = new JobSlot();
		slot.Id = id;
		slot.Generator = generator;
		// An unknown content hash, mid cook or no record yet, is RAM only: never a cache
		// file that can never match again. The cook finished invalidation regenerates with
		// the real hash and THEN persists.
		let hash = HashFor(id);
		if (hash != 0)
			CachePathFor(id, hash, slot.DiskPath);
		let diskHit = !slot.DiskPath.IsEmpty && FileExists(slot.DiskPath);

		if (generator == null)
		{
			// A GPU generated type with no cached file goes to the scene queue; a cached file
			// loads on the light lane like any other, a stale one self healing through the
			// StaleDiskFile path which then queues the GPU job.
			if (!diskHit)
			{
				delete slot;
				if (hash == 0)
				{
					// Not cooked yet (a new project's first cook still running): the stage would
					// bind a product that is not there and fail. Wait quietly; the cook finished
					// InvalidateAll drops this entry and the next Get queues the job.
					Store(id, null);
					return;
				}
				if (mActiveSceneJob == id)
					return;
				for (let queued in mSceneQueue)
					if (queued.Id == id)
						return;
				mSceneQueue.Add(.() { Id = id, Generator = sceneGenerator });
				return;
			}
		}
		else if (!diskHit)
		{
			// MAIN thread Prepare: the worker never touches the content database. A failure
			// is a negative entry, logged once here rather than every frame.
			if (generator.Prepare(instance, mSources, slot.Prepared) case .Err(let error))
			{
				GlobalLog(.Warning, "Thumbnails: prepare failed for '{}' ({}): {}", instance.Name, instance.TypeName, error);
				Store(id, null);
				delete slot;
				return;
			}
		}

		mInFlight.Add(slot);
		if (generator != null)
			CountLoad(generator, 1);
		mTasks.Submit("Loading a thumbnail", new [=slot] (task) =>
			{
				Produce(slot);
				return Result<void, ErrorCode>.Ok;
			},
			new [=slot, =this] (status) => { CompleteLoad(slot); } ~ { delete slot; }, mLane); // the slot goes with it, run or not
	}

	/// LIGHT worker: the disk cache first, else generate and persist.
	private static void Produce(JobSlot slot)
	{
		if (!slot.DiskPath.IsEmpty && (ImageIO.LoadImage(slot.DiskPath, slot.Pixels) case .Ok))
		{
			slot.Ok = true;
			return;
		}

		// The READ happens here, on the worker: the header Prepare composed, then whatever the
		// stream it opened holds. This is the whole point of the split.
		if (slot.Generator != null)
		{
			slot.Payload.Clear();
			slot.Payload.AddRange(slot.Prepared.Header);
			if (slot.Prepared.Stream != null)
			{
				let stream = slot.Prepared.Stream;
				let size = (int)stream.Size();
				if (size > 0)
				{
					let at = slot.Payload.Count;
					slot.Payload.Count = at + size;
					if (stream.Read(.(slot.Payload.Ptr + at, size)) != size)
					{
						slot.Negative = true;
						return;
					}
				}
			}
		}

		if ((slot.Generator == null) || (slot.Payload.IsEmpty && !slot.DiskPath.IsEmpty))
		{
			// A load only slot whose file would not load, or a file that existed at
			// schedule time and is stale or corrupt: delete it and retry fully next Get.
			slot.StaleDiskFile = true;
			return;
		}
		if (slot.Generator.Generate(slot.Payload, slot.Pixels) case .Err)
		{
			slot.Negative = true;
			return;
		}
		slot.Ok = true;
		if (!slot.DiskPath.IsEmpty)
			ImageIO.SaveImage(slot.Pixels, slot.DiskPath, .PNG).IgnoreError();
	}

	/// Main thread. The service may have been Reset mid flight; the slot's flag is the guard. The
	/// slot goes with the completion, run or not (a cancelled task's never runs).
	private void CompleteLoad(JobSlot slot)
	{
		if (slot.Generator != null)
			CountLoad(slot.Generator, -1);
		FreeRetiredGenerators();
		if (slot.ServiceAlive)
		{
			mInFlight.Remove(slot);
			if (slot.Ok)
			{
				let pixels = slot.Pixels;
				slot.Pixels = null;
				Store(slot.Id, new OwnedThumbnailDrawable(pixels));
				if (OnThumbnailReady != null)
					OnThumbnailReady(slot.Id);
			}
			else if (slot.StaleDiskFile)
			{
				// The unloadable file goes and NOTHING is cached: the next Get takes the
				// full path and overwrites it.
				GlobalLog(.Warning, "Thumbnails: stale cache file replaced for {}", slot.Id);
				DeleteFile(slot.DiskPath);
			}
			else
			{
				GlobalLog(.Warning, "Thumbnails: generate failed for {} (cached negative)", slot.Id);
				Store(slot.Id, null);
			}
		}
	}

	/// Frees the removed generators nothing uses any more: no load holds a CPU one, and the
	/// stage's job is not a GPU one's.
	private void FreeRetiredGenerators()
	{
		for (int i = mRetiredGenerators.Count - 1; i >= 0; i--)
		{
			if (LoadsUsing(mRetiredGenerators[i]) == 0)
			{
				delete mRetiredGenerators[i];
				mRetiredGenerators.RemoveAt(i);
			}
		}
		for (int i = mRetiredSceneGenerators.Count - 1; i >= 0; i--)
		{
			if (!mSceneJobActive || (mActiveSceneGenerator != mRetiredSceneGenerators[i]))
			{
				delete mRetiredSceneGenerators[i];
				mRetiredSceneGenerators.RemoveAt(i);
			}
		}
	}

	private void CountLoad(IThumbnailGenerator generator, int change)
	{
		for (int i < mLoadsUsing.Count)
		{
			if (mLoadsUsing[i].generator != generator)
				continue;
			let uses = mLoadsUsing[i].uses + change;
			if (uses <= 0)
				mLoadsUsing.RemoveAt(i);
			else
				mLoadsUsing[i].uses = uses;
			return;
		}
		if (change > 0)
			mLoadsUsing.Add((generator, change));
	}

	private int LoadsUsing(IThumbnailGenerator generator)
	{
		for (let entry in mLoadsUsing)
		{
			if (entry.generator == generator)
				return entry.uses;
		}
		return 0;
	}

	private void ClearEntries()
	{
		DeleteDictionaryAndValues!(mEntries);
		mEntries = new .();
	}

	/// Inserts or replaces the entry; a null drawable is the negative cache.
	private void Store(Guid id, OwnedThumbnailDrawable drawable)
	{
		if (mEntries.GetAndRemove(id) case .Ok(let pair))
			delete pair.value;
		let entry = new Entry();
		entry.Drawable = drawable;
		mEntries[id] = entry;
	}

	private IThumbnailGenerator GeneratorFor(StringView typeName)
	{
		let names = scope List<StringView>();
		for (let generator in mGenerators)
		{
			names.Clear();
			generator.AssetTypeNames(names);
			for (let covered in names)
				if (AssetTypeNames.Matches(typeName, covered))
					return generator;
		}
		return null;
	}

	/// What names an asset's cache file: the cook's recipe hash, else (a document no builder cooks:
	/// a scene, a prefab) its GPU generator's ContentHash with the recipe hashes of the assets it
	/// shows; nought when neither knows it yet, or while a cook runs for such a document.
	private uint64 HashFor(Guid id)
	{
		let recipe = (mContentHash != null) ? mContentHash(id) : 0;
		if (recipe != 0)
			return recipe;
		let instance = (mResolve != null) ? mResolve(id) : null;
		if ((instance == null) || (GeneratorFor(instance.TypeName) != null))
			return 0;
		let generator = SceneGeneratorFor(instance.TypeName);
		if (generator == null)
			return 0;
		var hash = generator.ContentHash(instance);
		if (hash == 0)
			return 0;
		// What it shows goes into the name, so a cook that makes or remakes one names a new file:
		// an image drawn before they were cooked is never served again. Those hashes read nought
		// while a cook runs, so the document waits for it, as an asset with no recipe hash does.
		if ((mCookBusy != null) && mCookBusy())
			return 0;
		let shown = scope List<Guid>();
		generator.Dependencies(instance, shown);
		for (let dependency in shown)
		{
			var key = dependency;
			uint64 shownRecipe = (mContentHash != null) ? mContentHash(dependency) : 0;
			hash = HashBytes(&key, sizeof(Guid), hash);
			hash = HashBytes(&shownRecipe, sizeof(uint64), hash);
		}
		return (hash != 0) ? hash : 1; // nought means unknown
	}

	private ISceneThumbnailGenerator SceneGeneratorFor(StringView typeName)
	{
		let names = scope List<StringView>();
		for (let generator in mSceneGenerators)
		{
			names.Clear();
			generator.AssetTypeNames(names);
			for (let covered in names)
				if (AssetTypeNames.Matches(typeName, covered))
					return generator;
		}
		return null;
	}

	private void CachePathFor(Guid id, uint64 hash, String outPath)
	{
		outPath.Clear();
		outPath.AppendF("{}/{}-{}.png", mCacheDirectory, id, hash);
	}
}
