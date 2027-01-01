using System;
using System.Collections;
using System.Threading;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.VFS;

namespace Sedulous.Pipeline.Cook;

/// Plans and runs a cook.
///
/// The split into a plan and an execution, and the further split of the execution into a
/// MAIN THREAD phase and a worker phase, is not decoration. The content databases' group trees
/// and identity indices are not safe to touch from two threads, so everything that mutates
/// them happens in one place, on the thread that owns them, before any worker starts.
///
/// The incident behind that: planning and sweeping on the worker while the main thread
/// imported and deleted produced garbage deserialisation, and it looked like a content
/// corruption bug rather than a race.
class CookDriver
{
	/// The depth past which a read dependency chain is treated as a cycle.
	private const int32 cMaxDepth = 64;

	private ContentDatabase mSourceDb;
	private ContentDatabase mCookedDb;
	private BuilderRegistry mBuilders;

	/// Nullable: a project whose data is all embedded has no source files.
	private IFileSystem mSources;
	/// Nullable: a one shot cook and a test both run without persistence.
	private IFileSystem mCache;
	/// BORROWED from the caller: the cook fans its own asset batch out over this, and now
	/// hands it to every build through the context so a builder whose work splits, a texture's
	/// block rows, uses it rather than standing up a pool per asset.
	private JobSystem mJobs;

	private CookDb mDb = new .() ~ delete _;
	private CookTarget mTarget = .Host;

	private ContentDatabase mHostCookedDb = null;
	private CookDb mHostRecords = null;

	private Dictionary<Guid, uint64> mRecipeMemo = new .() ~ delete _;
	private Dictionary<Guid, List<CookFileMemo>> mPendingMemos = new .()
		~ { for (let entry in _) DeleteContainerAndItems!(entry.value); delete _; };

	private Monitor mRecordLock = new .() ~ delete _;
	/// SetHeldBack; null: nothing held back. OWNED.
	private delegate bool(Instance instance) mHeldBack ~ delete _;
	/// SetHeldBackRoots.
	private List<Guid> mHeldBackRoots = new .() ~ delete _;
	/// SetRecipeSalt; null, or a salt of 0: nothing folded. OWNED.
	private delegate uint64(Instance instance) mRecipeSalt ~ delete _;
	/// SetCode, OWNED, and each record by its id.
	private List<CodeRecord> mCode = new .() ~ DeleteContainerAndItems!(_);
	private Dictionary<Guid, CodeRecord> mCodeIndex = new .() ~ delete _;

	/// A record the cook builds from: a content instance, or a code record (SetCode).
	private struct SourceRef
	{
		public Instance Instance;
		public CodeRecord Code;

		public this(Instance instance, CodeRecord code)
		{
			Instance = instance;
			Code = code;
		}

		public bool IsSet => (Instance != null) || (Code != null);
		public Guid Id => (Instance != null) ? Instance.Id : Code.Id;

		public void GetPath(String outPath)
		{
			if (Instance != null)
				Instance.GetPath(outPath);
			else
				outPath.Append(Code.Path);
		}

		public void TypeName(String outName)
		{
			if (Instance != null)
				Instance.TypeName.ToString(outName);
			else
				Code.Asset.GetType().GetFullName(outName);
		}
	}

	public this(ContentDatabase sourceDb, ContentDatabase cookedDb, BuilderRegistry builders,
		IFileSystem sourcesMount, IFileSystem cacheMount, JobSystem jobs = null)
	{
		mSourceDb = sourceDb;
		mCookedDb = cookedDb;
		mBuilders = builders;
		mSources = sourcesMount;
		mCache = cacheMount;
		mJobs = jobs;

		if (mCache != null)
			mDb.Load(mCache);
	}

	public CookDb Db => mDb;

	/// Records a whole-project Plan holds back (a plugin's content in the editor): one is planned
	/// only when the dependencies of what is planned reach it, or when it has a cook record (it
	/// cooked before, reached or shown), which keeps it fresh. PlanFor plans what it is asked for
	/// whatever this says. Null (the default), nothing is held back. CONSUMED.
	public void SetHeldBack(delegate bool(Instance instance) heldBack)
	{
		delete mHeldBack;
		mHeldBack = heldBack;
	}

	/// Records a held-back Plan treats as reached though nothing it plans refers to them (what the
	/// project's or a plugin's settings name), with what they reach in turn. Copied.
	public void SetHeldBackRoots(Span<Guid> roots)
	{
		mHeldBackRoots.Clear();
		mHeldBackRoots.AddRange(roots);
	}

	/// A value folded into each record's recipe (a plugin's version, for its content), so a change
	/// to it cooks the record again. Null (the default), or a salt of 0, folds nothing. CONSUMED.
	public void SetRecipeSalt(delegate uint64(Instance instance) salt)
	{
		delete mRecipeSalt;
		mRecipeSalt = salt;
	}

	/// The project's code, as records to build beside the content's (CodeRecord): each plans, cooks
	/// and is swept as a content record is, under the id what names it makes, with the record's own
	/// bytes where a content record's envelope is hashed. A snapshot the caller takes (on the thread
	/// that owns the registries) before planning. TAKES OWNERSHIP of the records, leaving `code`
	/// empty; none (the default) cooks no code.
	public void SetCode(List<CodeRecord> code)
	{
		ClearAndDeleteItems!(mCode);
		mCodeIndex.Clear();
		mCode.AddRange(code);
		code.Clear();
		for (let record in mCode)
			mCodeIndex[record.Id] = record;
	}

	/// The record `id`: the content database's, else the code's.
	private SourceRef FindSource(Guid id)
	{
		if (let found = mSourceDb.GetInstance(id))
			return .(found, null);
		if (mCodeIndex.TryGetValue(id, let code))
			return .(null, code);
		return .(null, null);
	}

	/// The export target this driver cooks for.
	///
	/// It SALTS the recipe of a variant builder, so a texture re-cooks per target, and reaches
	/// every build through the context. Set it before planning.
	public CookTarget Target
	{
		get => mTarget;
		set => mTarget = value;
	}

	/// Turns on platform invariant copy forward: cooking a per target database, an INVARIANT
	/// product whose recipe matches the host's is copied rather than cooked again.
	///
	/// The host's already loaded records are what gate the copy: matching recipes on an
	/// unsalted builder mean identical inputs, so the host's bytes are exactly what this cook
	/// would produce.
	public void SetCopyForwardSource(ContentDatabase hostCookedDb, CookDb hostRecords)
	{
		mHostCookedDb = hostCookedDb;
		mHostRecords = hostRecords;
	}

	/// The reusable per target cook step: cooks `sourceDb` for `target` into `targetCookedDb`,
	/// carrying platform invariant products forward from the already cooked host database,
	/// gated by the host's records, instead of cooking them again. `targetCache` is the
	/// target's own cook records mount. The cooker's --target and the web export both drive
	/// this; `force` re-cooks everything. `code` is the project's code records (SetCode, which
	/// takes them); `recipeSalt` is the project's recipe salt (SetRecipeSalt, which takes it).
	public static void CookForTarget(ContentDatabase sourceDb, ContentDatabase targetCookedDb,
		ContentDatabase hostCookedDb, CookDb hostRecords, BuilderRegistry builders, IFileSystem sources,
		IFileSystem targetCache, CookTarget target, CookStats outStats, JobSystem jobs = null,
		bool force = false, CookProgress progress = null, List<CodeRecord> code = null,
		delegate uint64(Instance instance) recipeSalt = null)
	{
		let driver = scope CookDriver(sourceDb, targetCookedDb, builders, sources, targetCache, jobs);
		if (code != null)
			driver.SetCode(code);
		driver.SetRecipeSalt(recipeSalt);
		driver.Target = target;
		driver.SetCopyForwardSource(hostCookedDb, hostRecords);
		let plan = scope CookPlan();
		driver.Plan(plan, force);
		driver.Execute(plan, outStats, progress);
	}

	// ==================== planning ====================

	/// The dirty set for the whole project, plus the orphans.
	public void Plan(CookPlan outPlan, bool force = false)
	{
		mRecipeMemo.Clear();
		ClearScans();

		let instances = scope List<Instance>();
		CollectInstances(mSourceDb.RootGroup, instances);

		let levels = scope Dictionary<Guid, int32>();
		if (mHeldBack == null)
		{
			for (let instance in instances)
				PlanSource(.(instance, null), force, outPlan, levels, null);
		}
		else
		{
			// What is not held back plans, and so does a held-back record that cooked before; the
			// rest waits until the dependencies of what planned reach it.
			let waiting = scope Dictionary<Guid, Instance>();
			let queue = scope List<Guid>();
			queue.AddRange(mHeldBackRoots);
			for (let instance in instances)
			{
				if (mHeldBack(instance) && (mDb.Find(instance.Id) == null))
				{
					waiting[instance.Id] = instance;
					continue;
				}
				let deps = scope AssetDependencies();
				PlanSource(.(instance, null), force, outPlan, levels, deps);
				queue.AddRange(deps.Reads);
				queue.AddRange(deps.References);
			}
			for (int head = 0; (head < queue.Count) && !waiting.IsEmpty; head++)
			{
				if (!(waiting.GetAndRemove(queue[head]) case .Ok(let reached)))
					continue;
				let deps = scope AssetDependencies();
				PlanSource(.(reached.value, null), force, outPlan, levels, deps);
				queue.AddRange(deps.Reads);
				queue.AddRange(deps.References);
			}
			outPlan.HeldBack = waiting.Count;
		}

		// The project's code: never held back, its records are what the code is now.
		for (let record in mCode)
			PlanSource(.(null, record), force, outPlan, levels, null);

		SortByLevel(outPlan.Dirty);

		// The orphan sweep: records whose source (an instance, or a code record) is gone.
		mDb.ForEach(scope [&] (record) =>
			{
				if (!FindSource(record.Source).IsSet)
					outPlan.Orphans.Add(record.Source);
			});
	}

	/// A SCOPED plan: the requested roots plus their dependency closure, transitively, so a
	/// material's textures cook with it.
	///
	/// `force` re-cooks the ROOTS whatever their state; a dependency reached through the
	/// closure keeps its normal clean check. No orphan sweep, which is a whole project concern.
	/// This is what lets a large project cook one group at a time rather than all of it.
	public void PlanFor(Span<Guid> roots, CookPlan outPlan, bool force = false)
	{
		mRecipeMemo.Clear();
		ClearScans();

		let queue = scope List<Guid>();
		for (let id in roots)
			queue.Add(id);

		let levels = scope Dictionary<Guid, int32>();
		var head = 0;
		while (head < queue.Count)
		{
			let id = queue[head++];
			if (outPlan.Reachable.Contains(id))
				continue;
			outPlan.Reachable.Add(id);

			let source = FindSource(id);
			if (!source.IsSet)
				continue;

			var isRoot = false;
			for (let root in roots)
			{
				if (root == id)
				{
					isRoot = true;
					break;
				}
			}

			let deps = scope AssetDependencies();
			PlanSource(source, force && isRoot, outPlan, levels, deps);
			for (let dep in deps.Reads)
				queue.Add(dep);
			for (let dep in deps.References)
				queue.Add(dep);
		}

		SortByLevel(outPlan.Dirty);
	}

	/// Scans one source (an instance, or a code record) and appends it when dirty.
	///
	/// `outDeps`, when given, receives its dependencies even if it was CLEAN: a scoped plan
	/// walks the closure through clean items too, since something dirty may sit beneath one.
	private void PlanSource(SourceRef source, bool force, CookPlan plan,
		Dictionary<Guid, int32> levels, AssetDependencies outDeps)
	{
		let typeName = scope String();
		source.TypeName(typeName);
		let builder = mBuilders.FindByTypeName(typeName);
		if (builder == null)
		{
			if (mBuilders.IsStaged(typeName))
				plan.Staged++;
			else
				plan.Unbuildable++;
			return;
		}
		let item = new CookItem();
		var keep = false;
		defer { if (!keep) delete item; }

		item.Source = source.Id;
		source.GetPath(item.Path);
		item.Builder = builder;
		item.Code = source.Code != null;

		let scan = ScanOf(source, builder);
		if (!scan.Readable)
		{
			if (scan.NotAsset)
			{
				GlobalLog(.Warning, "Cook: '{}' has a builder but is not an asset", item.Path);
			}
			else
			{
				// An unknown type identity, or a source written under a data version this build
				// does not support. The STORED identity goes into the message so the failure is
				// debuggable from the log alone.
				GlobalLog(.Warning,
					"Cook: '{}' failed to deserialize. Its stored type is '{}' and its identity {}, which usually means an unknown type name or a stale record. Delete and re-import if re-cooking does not recover it",
					item.Path, typeName, item.Source);
			}
			plan.Unreadable++;
			return;
		}
		CopyDeps(scan.Deps, item.Deps);
		item.Scan.CopyFrom(scan.Memo);
		if (outDeps != null)
			CopyDeps(item.Deps, outDeps);

		item.RecipeHash = ComputeRecipe(source, builder, scan, 0);
		item.Level = ReadDepth(item.Source, item.Deps, levels, 0);

		let record = mDb.Find(item.Source);
		let productExists = mCookedDb.GetInstance(item.Source) != null;
		// A skipped record is clean while its recipe holds: what its builder waits for is in the
		// recipe (IAssetBuilder.Build), so it cooks once that arrives, not at every cook.
		let clean = !force && (record != null) && !record.Failed
			&& (record.RecipeHash == item.RecipeHash) && (productExists || record.Skipped);
		if (clean)
		{
			// Nothing cooks, so the record keeps what this plan learnt here.
			record.Scan.CopyFrom(item.Scan);
			plan.UpToDate++;
			return;
		}

		// The build needs the object, which the plan does not keep.
		item.AssetObject = (source.Instance != null) ? source.Instance.ReadObject() : (source.Code.Asset as ISerializable);
		if ((item.AssetObject == null)
			|| ((Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(item.AssetObject)) as Asset) == null))
		{
			GlobalLog(.Warning, "Cook: '{}' did not read for its build", item.Path);
			plan.Unreadable++;
			return;
		}
		plan.Dirty.Add(item);
		keep = true;
	}

	private static void CollectInstances(Group group, List<Instance> outInstances)
	{
		if (group == null)
			return;
		for (let instance in group.Instances)
			outInstances.Add(instance);
		for (let child in group.Groups)
			CollectInstances(child, outInstances);
	}
}
