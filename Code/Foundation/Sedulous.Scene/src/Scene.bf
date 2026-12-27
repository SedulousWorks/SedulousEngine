using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using Sedulous.Profiler; // the update's scopes
using Sedulous.Core.Serialization;
using Sedulous.Messaging;
using Sedulous.Resource;
using Sedulous.Run;

namespace Sedulous.Scene;

/// An isolated world of entities with a transform hierarchy and its own systems.
///
/// Two parallel pools indexed by the same entity slot:
///
///   the entity table       generation guarded, reusing slots through a free list, with a
///                          persistent id to handle map and the active and name state.
///   the transform tree     a local TRS and cached world matrix per entity, in a doubly
///                          linked parent, child and sibling tree spliced in O(1), with a
///                          dirty cascade and a two pass update that snapshots the previous
///                          world matrix and recomputes only dirty subtrees.
///
/// Destruction is recursive, children first. A destroy asked for while the scene steps, or
/// while its run defers, waits for the end of that step or the run's flush, so iteration stays
/// stable.
///
/// Scripts hold a scene weakly: its handle, and every entity a script keeps, name it by its
/// place in the process's weak table, freed as the scene goes. A handle kept past it (a Game
/// member across a level load) reads as gone, and its calls do nothing.
[Scriptable]
class Scene : IScriptWeaklyHeld
{
	private String mName = new .() ~ delete _;

	/// Where scripts' handles to this scene resolve: taken the first time one names it.
	private ScriptWeakSlot mScriptSlot;

	private static int64 sNextSerial;

	/// This scene instance, unique for the process and never reused, unlike its address: what
	/// tells the renderer a view now shows another scene, so a pass that eases from last frame
	/// (auto exposure) starts over instead of carrying the old scene's state in.
	public readonly uint64 Serial = (uint64)Interlocked.Increment(ref sNextSerial);

	/// The serial as a SceneKey, for what tells scenes apart without holding one.
	public SceneKey Key => .(Serial);

	/// The entity pool, indexed by slot, and the transform pool parallel to it.
	private List<EntitySlot> mEntities = new .() ~ DeleteContainerAndItems!(_);
	private List<TransformData> mTransforms = new .() ~ delete _;
	/// Slots free for reuse.
	private List<uint32> mFreeList = new .() ~ delete _;
	private Dictionary<Guid, EntityHandle> mIdMap = new .() ~ delete _;
	private List<uint32> mTransformsUpdatedThisFrame = new .() ~ delete _;
	/// The consumers' moved lists and activity lists.
	private EntityChangeLists mMovedLists = new .() ~ delete _;
	private EntityChangeLists mActivityLists = new .() ~ delete _;

	private EntityHandle mFirstRoot = .Invalid;
	private EntityHandle mLastRoot = .Invalid;

	/// Per scene and DETERMINISTIC, so the same seed reproduces the same ids.
	/// Where new entity ids come from: a generator no other scene shares, so two people adding
	/// entities to one scene on two branches do not mint the same id. SeedIds makes it repeat.
	private Sedulous.Core.Random mRng = .FromSystemEntropy();

	/// In the order instances were added, which is the order a scene saves them in.
	private List<PrefabInstanceState> mPrefabInstances = new .() ~ DeleteContainerAndItems!(_);
	/// Root guid -> its state, so a lookup per instance while a scene loads is not a scan per
	/// instance. When two states share a root, it names the first, as a scan would. Borrowed.
	private Dictionary<Guid, PrefabInstanceState> mPrefabInstanceByRoot = new .() ~ delete _;
	private List<PendingPrefabInstance> mPendingPrefabs = new .() ~ DeleteContainerAndItems!(_);
	/// Child guid to the parent guid a load could not link yet.
	private Dictionary<Guid, Guid> mPendingParents = new .() ~ delete _;

	private uint32 mAliveCount = 0;
	private uint64 mRevision = 0;

	/// BORROWED: the owning run, whose bus is the scene's; null is outside every run.
	private IRun mRun = null;

	/// The entity event sinks, BORROWED, in the order added. Declared before mSystems: fields go in
	/// the reverse of their order, so it outlives the systems that take themselves off it as they go.
	private List<IEntityEventSink> mEntityEventSinks = new .() ~ delete _;
	/// A post is calling the sinks.
	private bool mPostingEntityEvent = false;
	private List<SceneSystem> mSystems = new .() ~ DeleteContainerAndItems!(_);
	private Dictionary<uint64, SceneSystem> mSystemsByType = new .() ~ delete _;
	/// Non owning, sorted by UpdateOrder.
	private List<SceneSystem> mSortedSystems = new .() ~ delete _;

	private List<UnresolvedComponent> mUnresolvedComponents = new .() ~ DeleteContainerAndItems!(_);
	private List<UnresolvedSettings> mUnresolvedSettings = new .() ~ DeleteContainerAndItems!(_);
	private List<EntityHandle> mPendingDestroys = new .() ~ delete _;
	/// Managers with components marked leaving (RemoveComponent during a step). BORROWED.
	private List<ComponentManagerBase> mLeavingManagers = new .() ~ delete _;

	/// Stepping: Update, the fixed steps, a destroy's hooks.
	private bool mIsUpdating = false;
	/// ProcessPendingDestroys waits in the run's mutations.
	private bool mRunFlushQueued = false;
	private bool mStarted = false;
	private bool mSimulationEnabled = true;
	private float mTimeScale = 1.0f;
	private FixedStepper mStepper = .();
	/// AdvanceTime calls since the last that stepped.
	private uint64 mFramesSinceFixedStep = 0;
	private float mFixedAlpha = 0.0f;

	/// Every scene alive in the process, whichever manager owns it: what the resource holder asks
	/// before a resource manager releases anything. Under sLiveLock: nothing stops a scene being
	/// made or destroyed off the main thread, though the engine's are not.
	private static List<Scene> sLive = new .() ~ delete _;
	private static Monitor sLiveLock = new .() ~ delete _;

	public this(StringView name = default)
	{
		mName.Set(name);
		using (sLiveLock.Enter())
			sLive.Add(this);
	}

	public ~this()
	{
		using (sLiveLock.Enter())
			sLive.Remove(this);
		// What scripts hold reads as gone from here, before any of the scene is torn down.
		mScriptSlot.Free();
		// Its queued destroys go with it. Only then is the run asked: a scene may outlive the run
		// it was given (a test's, a tool's), and has nothing queued on it by then.
		if (mRunFlushQueued && (mRun != null))
			mRun.Mutations.Cancel(this);
	}

	public ScriptWeakRef TakeScriptWeak() => mScriptSlot.Take(this);

	/// Adds the resource ids this scene's systems reference (their components, their settings) to
	/// `outIds`.
	public void CollectResourceIds(HashSet<Guid> outIds)
	{
		for (let system in mSortedSystems)
			system.CollectResourceIds(outIds);
	}

	/// Adds the resource ids every live scene references to `outIds`: a resource manager's holder,
	/// so what a loaded scene uses is not released. Main thread: a scene's systems are walked.
	public static void CollectLiveResourceIds(HashSet<Guid> outIds)
	{
		let scenes = scope List<Scene>();
		using (sLiveLock.Enter())
			scenes.AddRange(sLive);
		for (let scene in scenes)
			scene.CollectResourceIds(outIds);
	}

	/// Makes the live scenes a holder of `manager`'s resources (CollectLiveResourceIds), so what a
	/// loaded scene references is never released from under it. The id removes it.
	public static uint64 HoldResources(ResourceManager manager)
	{
		return manager.AddHolder(new (outHeld) => CollectLiveResourceIds(outHeld));
	}

	[Scriptable]
	public StringView Name => mName;
	public void SetName(StringView name) => mName.Set(name);

	/// How many entities are alive.
	[Scriptable]
	public uint32 EntityCount => mAliveCount;

	/// Bumped by every structural change, so a consumer can tell "nothing moved" from
	/// "something did" without diffing anything.
	public uint64 Revision => mRevision;

	// ---- entity lifecycle ----

	/// A new entity with a fresh id: a root, active, at the identity transform.
	[Scriptable]
	public EntityHandle CreateEntity(StringView name = default)
	{
		return CreateEntityInternal(NewEntityId(), name);
	}

	/// A fresh entity id no entity of the scene has, from the scene's generator: for what will be
	/// an entity when the scene next loads (a prefab instance's root a writer gave no id).
	public Guid NewEntityId()
	{
		// LOADING does not advance the generator past the entities it loaded, so a fresh id
		// can land on one already in the scene (a generator seeded alike, by SeedIds). Re-roll
		// until it is free: two entities sharing an id corrupts a save.
		var id = Guid.Generate(ref mRng);
		while (FindEntity(id).IsAssigned)
			id = Guid.Generate(ref mRng);
		return id;
	}

	/// Makes the ids CreateEntity mints from here on repeat for a given seed: for a test that
	/// pins ids, or a replay or a seeded procedural level. A scene not seeded draws its own.
	public void SeedIds(uint64 seed)
	{
		mRng = .(seed);
	}

	/// A new entity with a SPECIFIC id, which is what loading a scene from disk needs.
	public EntityHandle CreateEntity(Guid id, StringView name = default)
		=> CreateEntityInternal(id, name);

	/// Destroys an entity and its whole subtree. A no op for a stale handle.
	///
	/// Asked for while the scene steps (Update, the fixed step, a destroy hook) or while its run
	/// defers (RunMutations: a script runs somewhere), it waits for the end of that step or the
	/// run's flush, so whatever is walking the scene stays on solid ground; IsValid stays true
	/// until then.
	[Scriptable]
	public void DestroyEntity(EntityHandle entity)
	{
		if (!IsValid(entity))
			return;

		if (mIsUpdating)
		{
			mPendingDestroys.Add(entity);
			return;
		}
		if ((mRun != null) && mRun.Mutations.IsDeferring)
		{
			mPendingDestroys.Add(entity);
			QueueRunFlush();
			return;
		}
		// Now, through the queue, so the hooks of what goes destroy after it, not inside it.
		mPendingDestroys.Add(entity);
		ProcessPendingDestroys();
	}

	/// Takes `entity`'s component out of `manager`; whether it had one. Asked while the scene
	/// steps, or while its run defers (a physics contact handler, the network pump), the
	/// component is gone at once to every lookup (Has, Get, ForEach, a script's `of`), and
	/// leaves the pool, its hook told, at the end of that step or at the run's flush, so nothing
	/// walking the pool sees it move; otherwise it leaves now.
	public bool RemoveComponent(ComponentManagerBase manager, EntityHandle entity)
	{
		if ((manager == null) || !manager.HasComponent(entity))
			return false;
		let runDefers = (mRun != null) && mRun.Mutations.IsDeferring;
		if (!mIsUpdating && !runDefers)
		{
			manager.RemoveComponent(entity);
			return true;
		}
		manager.MarkLeaving(entity);
		if (!mLeavingManagers.Contains(manager))
			mLeavingManagers.Add(manager);
		if (!mIsUpdating)
			QueueRunFlush();
		return true;
	}

	/// The pending destroys and leaving components go at the run's flush, queued once.
	private void QueueRunFlush()
	{
		if (mRunFlushQueued)
			return;
		mRunFlushQueued = true;
		mRun.Mutations.Enqueue(this, new () =>
			{
				mRunFlushQueued = false;
				ProcessPendingDestroys();
			});
	}

	[Scriptable]
	public bool IsValid(EntityHandle entity)
	{
		if (!entity.IsAssigned || (entity.Index >= (uint32)mEntities.Count))
			return false;
		let slot = mEntities[(int)entity.Index];
		return slot.Alive && (slot.Generation == entity.Generation);
	}

	[Scriptable]
	public Guid GetEntityId(EntityHandle entity)
		=> IsValid(entity) ? mEntities[(int)entity.Index].PersistentId : Guid();

	[Scriptable]
	public EntityHandle FindEntity(Guid id)
	{
		if (!mIdMap.TryGetValue(id, let found))
			return .Invalid;
		if (IsValid(found))
			return found;

		// The map outlived the entity: drop the entry rather than answer with it.
		mIdMap.Remove(id);
		return .Invalid;
	}

	[Scriptable]
	public StringView GetEntityName(EntityHandle entity)
		=> IsValid(entity) ? mEntities[(int)entity.Index].Name : default;

	[Scriptable]
	public void SetEntityName(EntityHandle entity, StringView name)
	{
		if (!IsValid(entity))
			return;
		mEntities[(int)entity.Index].Name.Set(name);
		mRevision++;
	}

	[Scriptable]
	public bool IsActive(EntityHandle entity) => IsValid(entity) && mEntities[(int)entity.Index].Active;

	/// The EFFECTIVE state: this entity's own flag AND every ancestor's.
	///
	/// O(1), because the bit is cached and recomputed only where it can change. ALL runtime
	/// gating reads this and never IsActive: deactivating a parent must dark the whole
	/// subtree without touching any child's own flag.
	[Scriptable]
	public bool IsEffectivelyActive(EntityHandle entity)
		=> IsValid(entity) && mEntities[(int)entity.Index].EffectiveActive;

	[Scriptable]
	public void SetActive(EntityHandle entity, bool active)
	{
		if (!IsValid(entity))
			return;
		if (mEntities[(int)entity.Index].Active == active)
			return;

		mEntities[(int)entity.Index].Active = active;
		// Settle the cache BEFORE notifying, so a listener asking IsEffectivelyActive from
		// the hook sees the new truth. The hook itself only reports an own flag change: it
		// is not the gating mechanism, which is the poll above.
		RefreshEffectiveActive(entity);
		mRevision++;

		for (let system in mSortedSystems)
			system.OnEntityActiveChanged(entity, active);
	}

	/// Visits every live entity, in slot order.
	public void ForEachEntity(delegate void(EntityHandle) fn)
	{
		for (uint32 i < (uint32)mEntities.Count)
		{
			if (mEntities[(int)i].Alive)
				fn(.(i, mEntities[(int)i].Generation));
		}
	}

	// ---- naming and lookup ----

	/// The first live entity with this exact name, in slot order. Names are NOT unique, so
	/// this is a convenience: prefer FindEntity by id for identity.
	[Scriptable]
	public EntityHandle FindEntityByName(StringView name)
	{
		for (uint32 i < (uint32)mEntities.Count)
		{
			if (mEntities[(int)i].Alive && (mEntities[(int)i].Name == name))
				return .(i, mEntities[(int)i].Generation);
		}
		return .Invalid;
	}

	/// The direct child of `parent` with this name, in sibling order. An invalid parent
	/// means the scene's roots.
	[Scriptable]
	public EntityHandle FindChildByName(EntityHandle parent, StringView name)
	{
		var child = parent.IsAssigned ? GetFirstChild(parent) : mFirstRoot;
		while (child.IsAssigned && IsValid(child))
		{
			if (GetEntityName(child) == name)
				return child;
			child = GetNextSibling(child);
		}
		return .Invalid;
	}

	/// Resolves a slash separated path from the roots, such as "Player/Weapon/Muzzle".
	///
	/// Empty, leading, trailing and doubled separators are tolerated, because a path
	/// assembled by concatenation grows them and refusing would be pedantry. Each segment
	/// matches a child at that depth; a miss anywhere gives an invalid handle.
	[Scriptable]
	public EntityHandle FindEntityByPath(StringView path)
	{
		var current = EntityHandle.Invalid;
		var matchedAny = false;
		int begin = 0;

		for (int i = 0; i <= path.Length; i++)
		{
			if ((i != path.Length) && (path[i] != '/'))
				continue;

			let segment = path.Substring(begin, i - begin);
			begin = i + 1;
			if (segment.IsEmpty)
				continue;

			current = FindChildByName(current, segment);
			if (!current.IsAssigned)
				return .Invalid;
			matchedAny = true;
		}
		return matchedAny ? current : .Invalid;
	}

	// ---- prefab instances ----
	//
	// Runtime bookkeeping only. Scene.Resource drives it; the scene just holds it, because
	// the scene is what owns the entities the records point at.

	/// Takes ownership of one instance's state.
	public void AddPrefabInstance(PrefabInstanceState state)
	{
		if (state != null)
		{
			mPrefabInstanceByRoot.TryAdd(state.RootEntityId, state);
			mPrefabInstances.Add(state);
		}
	}

	/// Every instance's state, BORROWED under the same discipline as FindPrefabInstanceByRoot.
	public List<PrefabInstanceState> PrefabInstances => mPrefabInstances;

	/// The instance whose root is `rootEntityId`, or null.
	///
	/// BORROWED, and only until the instance is torn down. A rebuild, a revert or a
	/// snapshot restore destroys and recreates these, so hold the root GUID across one of
	/// those and ask again. Same discipline as an entity: keep the id, not the pointer.
	public PrefabInstanceState FindPrefabInstanceByRoot(Guid rootEntityId)
	{
		if (mPrefabInstanceByRoot.TryGetValue(rootEntityId, let state))
			return state;
		return null;
	}

	/// Drops the state whose root is `rootEntityId`. The ENTITIES are the caller's
	/// business: this is bookkeeping, not a destroy.
	public void RemovePrefabInstance(Guid rootEntityId)
	{
		if (!mPrefabInstanceByRoot.TryGetValue(rootEntityId, let state))
			return;
		// The list keeps its order (the scene saves in it), so the removal is a scan.
		let index = mPrefabInstances.IndexOf(state);
		if (index < 0)
			return;
		UnindexPrefabInstance(state);
		mPrefabInstances.RemoveAt(index);
		delete state;
	}

	/// Drops `state` from the root index, pointing the root at the next state that shares it,
	/// if any. `state` is still in the list when this is called.
	private void UnindexPrefabInstance(PrefabInstanceState state)
	{
		if (!mPrefabInstanceByRoot.TryGetValue(state.RootEntityId, let indexed))
			return;
		if (indexed !== state)
			return;
		for (let other in mPrefabInstances)
		{
			if ((other !== state) && (other.RootEntityId == state.RootEntityId))
			{
				mPrefabInstanceByRoot[state.RootEntityId] = other;
				return;
			}
		}
		mPrefabInstanceByRoot.Remove(state.RootEntityId);
	}

	/// Visits every instance whose ROOT still resolves, PRUNING as it goes: a state whose
	/// root entity was destroyed is dropped here rather than through a destroy hook, so
	/// nothing has to be kept in step.
	public void ForEachPrefabInstance(delegate void(PrefabInstanceState) fn)
	{
		int write = 0;
		for (int i = 0; i < mPrefabInstances.Count; i++)
		{
			if (!FindEntity(mPrefabInstances[i].RootEntityId).IsAssigned)
			{
				// Every state on this root is pruned too, so the root leaves the index.
				mPrefabInstanceByRoot.Remove(mPrefabInstances[i].RootEntityId);
				delete mPrefabInstances[i];
				continue;
			}
			if (write != i)
				mPrefabInstances[write] = mPrefabInstances[i];
			fn(mPrefabInstances[write]);
			write++;
		}
		mPrefabInstances.Count = write;
	}

	public int PrefabInstanceCount => mPrefabInstances.Count;

	/// Drops ALL instance bookkeeping. Restoring a snapshot repopulates it from the stream.
	public void ClearPrefabInstances()
	{
		mPrefabInstanceByRoot.Clear();
		ClearAndDeleteItems!(mPrefabInstances);
	}

	public void AddPendingPrefabInstance(PendingPrefabInstance pending)
	{
		if (pending != null)
			mPendingPrefabs.Add(pending);
	}

	/// Moves out every parked descriptor; the caller owns what it gets.
	public void TakePendingPrefabInstances(List<PendingPrefabInstance> outPending)
	{
		outPending.AddRange(mPendingPrefabs);
		mPendingPrefabs.Clear();
	}

	public int PendingPrefabInstanceCount => mPendingPrefabs.Count;

	/// A NON consuming walk of the parked descriptors, so a load then save with no resolve
	/// in between re-emits them verbatim and stays lossless.
	public void ForEachPendingPrefabInstance(delegate void(PendingPrefabInstance) fn)
	{
		for (let pending in mPendingPrefabs)
		{
			if (pending != null)
				fn(pending);
		}
	}

	/// Parks a parent link a load could not make: `parent` is not in the scene yet (a member of a
	/// parked instance, there once the instance respawns).
	public void AddPendingParent(Guid child, Guid parent) => mPendingParents[child] = parent;

	/// The parent a load parked for `child`, or the nil guid.
	public Guid PendingParent(Guid child) => mPendingParents.TryGetValue(child, let parent) ? parent : Guid();

	/// Makes every parked parent link whose two ends are now in the scene, and drops it. A link
	/// to a parent that never came back is dropped too: the child stays a root.
	public void LinkPendingParents()
	{
		for (let pair in mPendingParents)
		{
			let child = FindEntity(pair.key);
			let parent = FindEntity(pair.value);
			if (child.IsAssigned && parent.IsAssigned && !GetParent(child).IsAssigned)
				SetParent(child, parent);
		}
		mPendingParents.Clear();
	}

	// ---- transform hierarchy ----

	[Scriptable]
	public void SetLocalTransform(EntityHandle entity, Transform transform)
	{
		if (!IsValid(entity))
			return;
		mTransforms[(int)entity.Index].Local = transform;
		MarkDirty(entity);
	}

	[Scriptable]
	public Transform GetLocalTransform(EntityHandle entity)
		=> IsValid(entity) ? mTransforms[(int)entity.Index].Local : Transform();

	[Scriptable]
	public void SetLocalPosition(EntityHandle entity, Float3 position)
	{
		if (!IsValid(entity))
			return;
		mTransforms[(int)entity.Index].Local.Position = position;
		MarkDirty(entity);
	}

	[Scriptable]
	public void SetLocalRotation(EntityHandle entity, Quaternion rotation)
	{
		if (!IsValid(entity))
			return;
		mTransforms[(int)entity.Index].Local.Rotation = rotation;
		MarkDirty(entity);
	}

	[Scriptable]
	public void SetLocalScale(EntityHandle entity, Float3 scale)
	{
		if (!IsValid(entity))
			return;
		mTransforms[(int)entity.Index].Local.Scale = scale;
		MarkDirty(entity);
	}

	/// The world matrix, this frame's even when read mid-update: an entity moved since the last
	/// UpdateTransforms (or under a moved ancestor, the dirt reaching down to it) is composed
	/// fresh up its parent chain, and the rest answer from the cache. A script in onUpdate after
	/// physics wrote this frame's pose read last frame's from the cache. The cache itself and
	/// the previous matrix move only in UpdateTransforms.
	[Scriptable]
	public Float4x4 GetWorldMatrix(EntityHandle entity)
	{
		if (!IsValid(entity))
			return Float4x4.Identity();
		if (mTransforms[(int)entity.Index].Dirty)
			return ComposeWorldMatrix(entity);
		return mTransforms[(int)entity.Index].WorldMatrix;
	}

	public Float4x4 GetPrevWorldMatrix(EntityHandle entity)
		=> IsValid(entity) ? mTransforms[(int)entity.Index].PrevWorldMatrix : Float4x4.Identity();

	/// The translation ROW of the world matrix, this being a row vector convention.
	[Scriptable]
	public Float3 GetWorldPosition(EntityHandle entity)
	{
		let world = GetWorldMatrix(entity);
		return .(world.M[3][0], world.M[3][1], world.M[3][2]);
	}

	/// The rotation in the world: the entity's own turn and every ancestor's, scale aside, as
	/// GetWorldPosition is its place. Identity for a dead entity or a degenerate (zero scale)
	/// one. A guard's lantern, a child tipped down, aims where the guard's turn and its own send
	/// it, whatever the guard's parent is.
	[Scriptable]
	public Quaternion GetWorldRotation(EntityHandle entity)
	{
		Decompose(GetWorldMatrix(entity), ?, let rotation, ?);
		return rotation;
	}

	/// The scale in the world: the entity's own and every ancestor's, per axis (a basis axis's
	/// length). One for a dead entity or a degenerate (zero scale) one. Under a rotated parent
	/// with an uneven scale the world shears, and an axis's length is all a scale can say of it.
	[Scriptable]
	public Float3 GetWorldScale(EntityHandle entity)
	{
		Decompose(GetWorldMatrix(entity), ?, ?, let scale);
		return scale;
	}

	/// Whether the world matrix was recomputed in the most recent UpdateTransforms: it
	/// moved, was reparented, or a dirty ancestor cascaded through it. Read in
	/// PostTransform.
	public bool IsTransformUpdatedThisFrame(EntityHandle entity)
		=> IsValid(entity) && mTransforms[(int)entity.Index].UpdatedThisFrame;

	[Scriptable]
	public EntityHandle GetParent(EntityHandle entity)
		=> IsValid(entity) ? mTransforms[(int)entity.Index].Parent : .Invalid;

	/// The first entity in the ROOT sibling list. Walk it with GetNextSibling for list
	/// order, which is the order the hierarchy shows and serialization preserves.
	public EntityHandle FirstRoot => mFirstRoot;

	[Scriptable]
	public EntityHandle GetFirstChild(EntityHandle entity)
		=> IsValid(entity) ? mTransforms[(int)entity.Index].FirstChild : .Invalid;

	[Scriptable]
	public EntityHandle GetNextSibling(EntityHandle entity)
		=> IsValid(entity) ? mTransforms[(int)entity.Index].NextSibling : .Invalid;

	public uint32 GetChildCount(EntityHandle entity)
	{
		if (!IsValid(entity))
			return 0;

		uint32 count = 0;
		var child = mTransforms[(int)entity.Index].FirstChild;
		while (child.IsAssigned && IsValid(child))
		{
			count++;
			child = mTransforms[(int)child.Index].NextSibling;
		}
		return count;
	}

	/// Reparents `child` under `parent`, appending at the END of its children. An invalid
	/// parent makes it a root, and passing the parent it already has re-appends it, so this
	/// doubles as move to end.
	///
	/// A reparent that would form a CYCLE is refused rather than corrupting the tree.
	[Scriptable]
	public void SetParent(EntityHandle child, EntityHandle parent)
	{
		if (!IsValid(child))
			return;
		if (parent.IsAssigned && !IsValid(parent))
			return;
		if (child == parent)
			return;
		if (parent.IsAssigned && IsDescendantOf(parent, child))
			return;

		RemoveFromParent(child);
		mTransforms[(int)child.Index].Parent = parent;
		if (parent.IsAssigned)
			AppendToList(child, ref mTransforms[(int)parent.Index].FirstChild,
				ref mTransforms[(int)parent.Index].LastChild);
		else
			AppendToList(child, ref mFirstRoot, ref mLastRoot);

		MarkDirty(child);
		// The ancestor chain changed, so the subtree's effective state has to resettle.
		RefreshEffectiveActive(child);
		mRevision++;
	}

	/// The editor's reparent: the entity STAYS PUT in the world and its local transform is
	/// recomputed against the new parent.
	///
	/// The world matrices are composed fresh from the local chain rather than read from the
	/// cache, so this is right even when the cached transforms are dirty. A refused move
	/// changes nothing.
	[Scriptable]
	public void SetParent(EntityHandle child, EntityHandle parent, bool keepWorldTransform)
	{
		if (!keepWorldTransform)
		{
			SetParent(child, parent);
			return;
		}
		if (!IsValid(child))
			return;

		let childWorld = ComposeWorldMatrix(child);
		let before = mRevision;
		SetParent(child, parent);
		if (mRevision != before)
			ApplyWorldAsLocal(child, childWorld);
	}

	/// Sibling ORDERING: moves `child` under `sibling`'s parent, immediately before it, or
	/// into the root list when `sibling` is a root. Same guards as SetParent, and O(1).
	[Scriptable]
	public void MoveBefore(EntityHandle child, EntityHandle sibling)
	{
		if (!IsValid(child) || !IsValid(sibling))
			return;
		if (child == sibling)
			return;
		if (mTransforms[(int)sibling.Index].PrevSibling == child)
			return;

		let parent = mTransforms[(int)sibling.Index].Parent;
		if (parent.IsAssigned && IsDescendantOf(parent, child))
			return;

		RemoveFromParent(child);

		let prevOfSibling = mTransforms[(int)sibling.Index].PrevSibling;
		mTransforms[(int)child.Index].Parent = parent;
		mTransforms[(int)child.Index].NextSibling = sibling;
		mTransforms[(int)child.Index].PrevSibling = prevOfSibling;

		if (prevOfSibling.IsAssigned)
			mTransforms[(int)prevOfSibling.Index].NextSibling = child;
		else if (parent.IsAssigned)
			mTransforms[(int)parent.Index].FirstChild = child;
		else
			mFirstRoot = child;

		mTransforms[(int)sibling.Index].PrevSibling = child;

		MarkDirty(child);
		// The splice may have changed the parent as well as the position.
		RefreshEffectiveActive(child);
		mRevision++;
	}

	[Scriptable]
	public void MoveBefore(EntityHandle child, EntityHandle sibling, bool keepWorldTransform)
	{
		if (!keepWorldTransform)
		{
			MoveBefore(child, sibling);
			return;
		}
		if (!IsValid(child))
			return;

		let childWorld = ComposeWorldMatrix(child);
		let before = mRevision;
		MoveBefore(child, sibling);
		if (mRevision != before)
			ApplyWorldAsLocal(child, childWorld);
	}

	/// A world matrix composed FRESH up the parent chain, independent of the cache, which
	/// is only current right after UpdateTransforms.
	public Float4x4 ComposeWorldMatrix(EntityHandle entity)
	{
		var world = Float4x4.Identity();
		var current = entity;
		while (IsValid(current))
		{
			world = world * mTransforms[(int)current.Index].Local.ToMatrix();
			current = mTransforms[(int)current.Index].Parent;
		}
		return world;
	}

	/// The two pass world matrix update.
	///
	/// First clear last frame's updated flags and snapshot the previous world matrix for
	/// anything that STOPPED moving; then recompute the dirty subtrees, parent before
	/// child.
	[Scriptable]
	public void UpdateTransforms()
	{
		var transformScope = ProfileScope("Scene.UpdateTransforms");
		defer transformScope.Dispose();
		let count = (uint32)mTransforms.Count;
		if (count == 0)
			return;

		for (let index in mTransformsUpdatedThisFrame)
		{
			if (index >= (uint32)mTransforms.Count)
				continue;
			mTransforms[(int)index].UpdatedThisFrame = false;
			if (!mTransforms[(int)index].Dirty && mEntities[(int)index].Alive)
				mTransforms[(int)index].PrevWorldMatrix = mTransforms[(int)index].WorldMatrix;
		}
		mTransformsUpdatedThisFrame.Clear();

		// Recurse from every dirty subtree TOP: a dirty entity whose parent is clean, or
		// who has none. MarkDirty propagates downward, so an interior dirty node always has
		// a dirty parent. A freshly REPARENTED entity under a clean parent is a top that a
		// roots only scan misses, and its world matrix would stay stale until something
		// moved the parent, which is how a pasted child ends up drawn at the origin.
		for (uint32 i < count)
		{
			if (!mTransforms[(int)i].Dirty || !mEntities[(int)i].Alive)
				continue;

			let parent = mTransforms[(int)i].Parent;
			if (!parent.IsAssigned)
				UpdateTransformRecursive(i, Float4x4.Identity());
			else if (!mTransforms[(int)parent.Index].Dirty)
				// The parent is clean, so its cached world matrix is current.
				UpdateTransformRecursive(i, mTransforms[(int)parent.Index].WorldMatrix);
		}
	}

	/// The entity indices whose world matrix was recomputed most recently.
	///
	/// LIFETIME HAZARD: an index here may belong to an entity destroyed since, so gate a
	/// read on IsValid. Rewritten every UpdateTransforms.
	public Span<uint32> TransformsUpdatedThisFrame => mTransformsUpdatedThisFrame;

	// ---- change lists: moved, and activity ----
	//
	// A consumer that mirrors entities (a retained render scene, a spatial index) registers a
	// list once, and from then on every change of its kind appends the entity to it, once until
	// the consumer clears it: whatever calls UpdateTransforms or SetActive, and however many pass
	// before it reads. Entries are handles of the entity that changed: one destroyed since reads
	// as invalid (IsValid), never as the slot's next entity. Empty for an unknown list, and
	// BORROWED until the next change or clear. A scene with no list of a kind pays one test per
	// change for it.

	/// Moved: every world matrix recompute.
	public ChangeListId AddMovedList() => mMovedLists.Add();
	public void RemoveMovedList(ChangeListId list) => mMovedLists.Remove(list);
	public Span<EntityHandle> Moved(ChangeListId list) => mMovedLists.Entries(list);
	public void ClearMoved(ChangeListId list) => mMovedLists.Clear(list);

	/// Activity: every entity whose effective activity flips (IsEffectivelyActive), whether its
	/// own flag changed, an ancestor's did, or a reparent put it under an inactive parent or out
	/// from under one. OnEntityActiveChanged tells only the entity whose own flag changed.
	public ChangeListId AddActivityList() => mActivityLists.Add();
	public void RemoveActivityList(ChangeListId list) => mActivityLists.Remove(list);
	public Span<EntityHandle> ActivityChanged(ChangeListId list) => mActivityLists.Entries(list);
	public void ClearActivityChanged(ChangeListId list) => mActivityLists.Clear(list);

	// ---- per scene systems ----

	/// Constructs and adds a system, one per type, which the scene OWNS. Its OnSceneCreate
	/// runs at once.
	public T AddSystem<T>() where T : SceneSystem, new, delete
	{
		let system = new T();
		mSystems.Add(system);
		mSystemsByType[TypeKey<T>()] = system;
		InsertSortedSystem(system);
		system.AttachScene(this);
		system.OnSceneCreate(this);
		return system;
	}

	public T GetSystem<T>() where T : SceneSystem
	{
		if (mSystemsByType.TryGetValue(TypeKey<T>(), let found))
			return (T)found;
		return null;
	}

	public bool HasSystem<T>() where T : SceneSystem => mSystemsByType.ContainsKey(TypeKey<T>());

	/// Every system, managers and plain alike, in UpdateOrder. What a settings inspector
	/// and a scene save both walk.
	public Span<SceneSystem> Systems => mSortedSystems;

	/// The world space box `entity` fills, as every system that measures entities
	/// (ISceneEntityBounds) answers it, merged: a mesh and its collider give the box holding
	/// both. False when no system has anything on the entity to measure.
	public bool EntityWorldBounds(EntityHandle entity, out AABB outBounds)
	{
		outBounds = AABB.Empty();
		var any = false;
		for (let system in mSortedSystems)
		{
			let measures = system.AsEntityBounds;
			if ((measures != null) && measures.EntityBounds(this, entity, let measured) && measured.IsValid())
			{
				outBounds = any ? Merge(outBounds, measured) : measured;
				any = true;
			}
		}
		return any;
	}

	/// The palette `mesh` is skinned with this frame, from the system that poses it
	/// (ISkinningPaletteSource). False when none does: the mesh draws in its bind pose.
	public bool FindSkinningPalette(EntityHandle mesh, out SkinningPalette outPalette)
	{
		outPalette = .();
		for (let system in mSortedSystems)
		{
			let source = system.AsSkinningPaletteSource;
			if ((source != null) && source.SkinningPaletteOf(mesh, out outPalette) && (outPalette.Current != null)
				&& (outPalette.BoneCount > 0))
				return true;
		}
		outPalette = .();
		return false;
	}

	/// Every palette source's PosedVersion together: it changes when any mesh of the scene
	/// starts or stops being posed, by any source, or a source comes or goes.
	public uint64 SkinningPaletteVersion()
	{
		var hash = FnvOffsetBasis;
		for (let system in mSortedSystems)
		{
			let source = system.AsSkinningPaletteSource;
			if (source == null)
				continue;
			// The system is the source: its identity marks one coming or going. &* because FNV
			// relies on the multiply wrapping.
			hash = (hash ^ (uint64)(int)Internal.UnsafeCastToPtr(system)) &* FnvPrime;
			hash = (hash ^ source.PosedVersion) &* FnvPrime;
		}
		return hash;
	}

	/// The closest hit of a ray on the scene's drawn surfaces, as every system that answers
	/// rays against what it draws (ISceneSurfaceQuery) finds it: along unit `direction` from
	/// `origin` within `maxDistance`, on the entities `accept` takes (null takes all). False on
	/// a miss.
	public bool RaycastSurface(Float3 origin, Float3 direction, float maxDistance, delegate bool(EntityHandle entity) accept, out SceneSurfaceHit outHit)
	{
		outHit = .();
		var any = false;
		var reach = maxDistance;
		for (let system in mSortedSystems)
		{
			let query = system.AsSurfaceQuery;
			if ((query != null) && query.RaycastSurface(this, origin, direction, reach, accept, let hit) && (hit.Distance <= reach))
			{
				reach = hit.Distance; // the next system need only beat it
				outHit = hit;
				any = true;
			}
		}
		return any;
	}

	/// Visits every component manager, in UpdateOrder.
	public void ForEachManager(delegate void(ComponentManagerBase) fn)
	{
		for (let system in mSortedSystems)
		{
			if (let manager = system.AsComponentManager)
				fn(manager);
		}
	}

	/// The serializable manager with this id on disk, or null. What routes a component
	/// record back to its pool on load.
	public ComponentManagerBase FindManagerBySerializationId(StringView typeId)
	{
		for (let system in mSortedSystems)
		{
			if (let manager = system.AsComponentManager)
			{
				if (manager.IsSerializable && (manager.SerializationTypeId == typeId))
					return manager;
			}
		}
		return null;
	}

	/// The manager storing `componentType`, or null.
	///
	/// This is the scene side of "get this entity's component of that type": a caller holds
	/// the scene, the entity and the manager, and re-resolves the LIVE component on every
	/// access. Never a stashed component pointer: the pool swap removes, so an address can
	/// move or, worse, come to point at a different entity's component. The MANAGER pointer
	/// is scene owned and stable for the scene's life, so this lookup happens once.
	public ComponentManagerBase FindManagerByComponentType(Type componentType)
	{
		for (let system in mSortedSystems)
		{
			if (let manager = system.AsComponentManager)
			{
				if (manager.ComponentType == componentType)
					return manager;
			}
		}
		return null;
	}

	/// The system whose settings block has the id `settingsId` (`environment`), or null: for data
	/// that names a scene's settings as text (a property track's target).
	public SceneSystem FindSystemBySettingsId(StringView settingsId)
	{
		if (settingsId.IsEmpty)
			return null;
		for (let system in mSortedSystems)
		{
			if (system.SettingsId == settingsId)
				return system;
		}
		return null;
	}

	/// The component manager whose component type's reflected name is `name`, or null: for data
	/// that names a component as text (an animation track's target).
	public ComponentManagerBase FindManagerByComponentName(StringView name)
	{
		let typeName = scope String();
		for (let system in mSortedSystems)
		{
			if (let manager = system.AsComponentManager)
			{
				if (manager.ComponentType == null)
					continue;
				typeName.Clear();
				manager.ComponentType.GetName(typeName);
				if (typeName == name)
					return manager;
			}
		}
		return null;
	}

	/// Removes and destroys the system registered under `systemType`; a manager's pool dies
	/// with it. Returns whether there was one.
	///
	/// The hot reload seam: a plugin contributed manager leaves a live scene BEFORE its
	/// module's registrations reverse, while the code that built it is still mapped.
	public bool RemoveSystem(uint64 systemType)
	{
		if (!mSystemsByType.TryGetValue(systemType, let system))
			return false;

		mSystemsByType.Remove(systemType);
		if (let manager = system.AsComponentManager)
			mLeavingManagers.Remove(manager); // its components go with it
		mSortedSystems.Remove(system);
		if (mSystems.Remove(system))
			delete system;
		return true;
	}

	public bool RemoveSystem<T>() where T : SceneSystem => RemoveSystem(TypeKey<T>());

	// ---- records awaiting the code that understands them ----

	public void AddUnresolvedComponent(UnresolvedComponent record)
		=> mUnresolvedComponents.Add(record);

	public Span<UnresolvedComponent> UnresolvedComponents => mUnresolvedComponents;

	/// Moves out every record for `typeId`; the caller takes ownership of what it gets.
	public void TakeUnresolvedComponents(StringView typeId, List<UnresolvedComponent> outRecords)
	{
		for (int i = mUnresolvedComponents.Count - 1; i >= 0; i--)
		{
			if (mUnresolvedComponents[i].TypeId == typeId)
			{
				outRecords.Add(mUnresolvedComponents[i]);
				mUnresolvedComponents.RemoveAt(i);
			}
		}
	}

	public void ClearUnresolvedComponents() => ClearAndDeleteItems!(mUnresolvedComponents);

	public void ClearUnresolvedSettings() => ClearAndDeleteItems!(mUnresolvedSettings);

	/// Moves out every unresolved component and settings record, in order; the caller takes
	/// ownership of what it gets.
	public void TakeUnresolvedRecords(List<UnresolvedComponent> outComponents, List<UnresolvedSettings> outSettings)
	{
		outComponents.AddRange(mUnresolvedComponents);
		mUnresolvedComponents.Clear();
		outSettings.AddRange(mUnresolvedSettings);
		mUnresolvedSettings.Clear();
	}

	public void AddUnresolvedSettings(UnresolvedSettings record) => mUnresolvedSettings.Add(record);

	public Span<UnresolvedSettings> UnresolvedSettingsRecords => mUnresolvedSettings;

	/// Moves out the record for `systemId`, if there is one. Ownership goes with it.
	public UnresolvedSettings TakeUnresolvedSettings(StringView systemId)
	{
		for (int i = 0; i < mUnresolvedSettings.Count; i++)
		{
			if (mUnresolvedSettings[i].SystemId == systemId)
			{
				let record = mUnresolvedSettings[i];
				mUnresolvedSettings.RemoveAt(i);
				return record;
			}
		}
		return null;
	}

	// ---- events ----

	/// This scene's bus: its run's (IRun.Events), so a scene's emit and the run's bus are one
	/// object and there is no relay to cross. A scene has no bus of its own and never drains it;
	/// its run does. The run is set before assembly, so a system binding in OnSceneCreate sees
	/// the very bus its emits land on. Null on a scene outside every run (a tool's scratch scene),
	/// which never emits.
	public EventBus Events => (mRun != null) ? mRun.Events : null;

	/// The run that owns this scene: its bus is the scene's, and run scoped systems group the
	/// scene by it (its audio nests under the run's, so the run's stop, pause and mute reach it).
	/// Null is outside every run (a tool's scratch scene, a test's).
	public IRun Run => mRun;
	public void SetRun(IRun run)
	{
		if (mRunFlushQueued && (mRun != null) && ((Object)mRun !== (Object)run))
		{
			// The old run's flush would reach the scene through a run it left: the queued destroys
			// wait for the next step instead.
			mRun.Mutations.Cancel(this);
			mRunFlushQueued = false;
		}
		mRun = run;
	}

	// ---- entity events ----

	/// Adds a listener for this scene's entity events (borrowed; remove it before it goes). Not
	/// during a post. A sink already added is not added twice.
	public void AddEntityEventSink(IEntityEventSink sink)
	{
		System.Diagnostics.Debug.Assert(!mPostingEntityEvent, "an entity event sink added during a post");
		for (let existing in mEntityEventSinks)
		{
			if (existing === sink)
				return;
		}
		mEntityEventSinks.Add(sink);
	}

	public void RemoveEntityEventSink(IEntityEventSink sink)
	{
		System.Diagnostics.Debug.Assert(!mPostingEntityEvent, "an entity event sink removed during a post");
		for (int i < mEntityEventSinks.Count)
		{
			if (mEntityEventSinks[i] === sink)
			{
				mEntityEventSinks.RemoveAt(i);
				return;
			}
		}
	}

	/// Whether anything listens: a poster with nothing to tell builds no event.
	public bool WantsEntityEvents => !mEntityEventSinks.IsEmpty;

	/// Tells every sink, at once and in the order they were added. The scene stores nothing; each
	/// sink keeps its own queue and delivers at its own safe point.
	public void PostEntityEvent(EntityEvent entityEvent)
	{
		// A sink only takes the event in (it queues it); one that posted again would clear the flag
		// under the outer post, and the asserts on adding and removing sinks would miss it.
		System.Diagnostics.Debug.Assert(!mPostingEntityEvent, "an entity event posted from a sink");
		mPostingEntityEvent = true;
		for (let sink in mEntityEventSinks)
			sink.OnEntityEvent(this, entityEvent);
		mPostingEntityEvent = false;
	}

	// ---- play and edit state ----

	public bool IsStarted => mStarted;
	public bool SimulationEnabled => mSimulationEnabled;
	public void SetSimulationEnabled(bool enabled) => mSimulationEnabled = enabled;

	// ---- per scene time ----

	/// Each scene owns its time scale and its accumulator, so pausing or slowing one scene
	/// never touches another beside it.
	public float TimeScale
	{
		get => mTimeScale;
		set => mTimeScale = (value < 0.0f) ? 0.0f : value;
	}

	/// The fixed lane's step and its spiral of death clamp.
	public void SetFixedTiming(float step, uint32 maxSteps)
	{
		mStepper.Step = step;
		mStepper.MaxSteps = maxSteps;
	}

	public float FixedTimeStep => mStepper.Step;
	public uint32 MaxFixedSteps => mStepper.MaxSteps;

	/// The interpolation weight for a fixed rate consumer, such as physics pose smoothing.
	/// Published by AdvanceTime after its steps.
	public float FixedAlpha => mFixedAlpha;

	/// The frame drive: accumulate `scaledDelta`, which is already context and scene
	/// scaled, run a fixed update per whole step, and publish the leftover as FixedAlpha.
	/// A test wanting exact control calls FixedUpdate itself.
	public uint32 AdvanceTime(float scaledDelta)
	{
		let steps = mStepper.Advance(scaledDelta);
		mFramesSinceFixedStep++;
		// The fixed step walks the scene as Update does: what it destroys waits for the end.
		let outermost = !mIsUpdating;
		mIsUpdating = true;
		for (uint32 i < steps)
		{
			// Which step of the frame this is, for what reads once-a-frame edges (actions).
			var frame = FixedStepFrame(i, mFramesSinceFixedStep);
			let previous = FixedStepFrames.Enter(&frame);
			FixedUpdate(mStepper.Step);
			FixedStepFrames.Exit(previous);
		}
		if (steps > 0)
			mFramesSinceFixedStep = 0;
		mFixedAlpha = mStepper.Alpha;
		if (outermost)
		{
			mIsUpdating = false;
			ProcessPendingDestroys();
		}
		return steps;
	}

	/// Enters play: simulation on, systems told.
	public void Start()
	{
		if (mStarted)
			return;

		// Authored locals become world matrices BEFORE a system hears about it: world
		// matrices are identity until the first update, and a start callback that samples
		// them, building a physics body or reading a spawn point, must see the authored
		// layout rather than everything piled at the origin.
		UpdateTransforms();

		mStarted = true;
		mSimulationEnabled = true;
		for (let system in mSortedSystems)
			system.OnSceneStarted();
	}

	public void Stop()
	{
		if (!mStarted)
			return;
		for (let system in mSortedSystems)
			system.OnSceneStopped();
		mStarted = false;
	}

	// ---- the update loop ----

	/// One frame: pending component initialisation, the gameplay phases, the transform
	/// recompute, extraction, then deferred destruction.
	///
	/// Phases run in ScenePhase order and, within a phase, systems in UpdateOrder. A
	/// simulation only system is skipped while simulation is off.
	public void Update(float deltaTime)
	{
		var updateScope = ProfileScope("Scene.Update");
		defer updateScope.Dispose();
		mIsUpdating = true;

		InitializePendingComponents();
		RunPhase(.PreUpdate, deltaTime);
		RunPhase(.Update, deltaTime);
		RunPhase(.AsyncUpdate, deltaTime);
		RunPhase(.PostUpdate, deltaTime);

		// The scene drains NO event bus: only the owning run scope does, since the scene
		// has no bus of its own.
		UpdateTransforms();
		RunPhase(.PostTransform, deltaTime);

		mIsUpdating = false;
		using (ProfileScope("Scene.Cleanup"))
			ProcessPendingDestroys();
	}

	public void FixedUpdate(float fixedDeltaTime)
	{
		for (let system in mSortedSystems)
		{
			if (system.IsSimulationOnly && !mSimulationEnabled)
				continue;
			system.OnFixedUpdate(fixedDeltaTime);
		}
	}

	/// Initialises components added since the last call, across every manager.
	public void InitializePendingComponents()
	{
		for (let system in mSortedSystems)
		{
			if (let manager = system.AsComponentManager)
				manager.InitializePendingComponents();
		}
	}

	// ---- internals ----

	private static uint64 TypeKey<T>()
	{
		let name = scope String();
		typeof(T).GetFullName(name);
		return TypeIdOf(name);
	}

	private EntityHandle CreateEntityInternal(Guid id, StringView name)
	{
		uint32 index;
		if (!mFreeList.IsEmpty)
		{
			index = mFreeList.PopBack();
		}
		else
		{
			index = (uint32)mEntities.Count;
			mEntities.Add(new EntitySlot());
			mTransforms.Add(.());
		}

		let slot = mEntities[(int)index];
		slot.Generation++;
		slot.Alive = true;
		slot.Active = true;
		// Created as an active ROOT, so there is no ancestor to dark it.
		slot.EffectiveActive = true;
		slot.PersistentId = id;
		slot.Name.Set(name);

		// Identity local, no links, not dirty.
		mTransforms[(int)index] = .();

		mAliveCount++;
		mRevision++;

		let handle = EntityHandle(index, slot.Generation);
		mIdMap[id] = handle;
		// A new entity starts at the root.
		AppendToList(handle, ref mFirstRoot, ref mLastRoot);
		return handle;
	}

	private void DestroyEntityImmediate(EntityHandle entity)
	{
		if (!IsValid(entity))
			return; // gone already (a destroy queued twice)
		let index = entity.Index;

		// The subtree goes first.
		DestroyChildren(index);

		RemoveFromParent(entity);

		// Managers free their components here.
		for (let system in mSortedSystems)
			system.OnEntityDestroyed(entity);
		// Its own hooks ran while it was still valid, so one may have parented an entity under it.
		// That child goes with it, as one moved in during a child's destroy does; left linked, it
		// would name the freed slot as its parent and sit in no child list and among no roots.
		DestroyChildren(index);

		let slot = mEntities[(int)index];
		mIdMap.Remove(slot.PersistentId);
		slot.Reset();

		// The slot's next entity is a different one: it is listed afresh when it changes. The
		// handle already listed stays, and reads as invalid.
		mMovedLists.Unlist(index);
		mActivityLists.Unlist(index);

		mFreeList.Add(index);
		mAliveCount--;
		mRevision++;
		mTransforms[(int)index] = .();
	}

	/// Destroys every child of the entity at `index`, following the list as hooks change it. The
	/// first child is read again after each one goes: each unlinks itself, and a destroy hook may
	/// have moved a sibling (reparented it here or away), so a next sibling read before the destroy
	/// could name an entity no longer there.
	private void DestroyChildren(uint32 index)
	{
		var child = mTransforms[(int)index].FirstChild;
		while (child.IsAssigned)
		{
			if (!IsValid(child))
			{
				// A link to the dead: cut.
				mTransforms[(int)index].FirstChild = .Invalid;
				mTransforms[(int)index].LastChild = .Invalid;
				break;
			}
			DestroyEntityImmediate(child);
			child = mTransforms[(int)index].FirstChild;
		}
	}

	/// Recomputes the cached effective active bit for `entity`'s whole subtree against its
	/// CURRENT parent chain.
	///
	/// A branch whose own flag is false is not descended into: its descendants are already
	/// cached false whatever is above them, and that induction is what keeps the walk cheap.
	private void RefreshEffectiveActive(EntityHandle entity)
	{
		if (!IsValid(entity))
			return;

		let parent = mTransforms[(int)entity.Index].Parent;
		let parentEffective = parent.IsAssigned ? mEntities[(int)parent.Index].EffectiveActive : true;

		let stack = scope List<(uint32 index, bool parentEffective)>();
		stack.Add((entity.Index, parentEffective));

		while (!stack.IsEmpty)
		{
			let item = stack.PopBack();
			let slot = mEntities[(int)item.index];
			let effective = slot.Active && item.parentEffective;

			if ((slot.EffectiveActive == effective) && !slot.Active)
				continue;

			if ((slot.EffectiveActive != effective) && mActivityLists.Any)
				mActivityLists.Note(EntityHandle(item.index, slot.Generation));
			slot.EffectiveActive = effective;
			var child = mTransforms[(int)item.index].FirstChild;
			while (child.IsAssigned)
			{
				stack.Add((child.Index, effective));
				child = mTransforms[(int)child.Index].NextSibling;
			}
		}
	}

	/// Marks an entity dirty, cascading DOWN the subtree and UP to its ancestors.
	///
	/// Up as well as down, because UpdateTransforms walks from dirty tops: a dirty child
	/// under a clean parent would otherwise never be reached from above.
	private void MarkDirty(EntityHandle entity)
	{
		if (!entity.IsAssigned)
			return;
		if (mTransforms[(int)entity.Index].Dirty)
			return;

		mTransforms[(int)entity.Index].Dirty = true;

		var child = mTransforms[(int)entity.Index].FirstChild;
		while (child.IsAssigned && IsValid(child))
		{
			let next = mTransforms[(int)child.Index].NextSibling;
			MarkDirty(child);
			child = next;
		}
		// Down only: a parent is not moved by its child. Marking it too dirtied the parent's other
		// children and, up the chain, the whole tree, so one moved entity recomputed (and reported
		// as updated) everything under its root. UpdateTransforms starts from each dirty entity
		// whose parent is clean, so a dirty subtree needs nothing marked above it.
	}

	/// Rewrites `child`'s LOCAL transform so its world matrix stays `childWorld` under its
	/// current parent: the keep world half of a reparent. Row vector, so the local is the
	/// world times the parent's inverse.
	private void ApplyWorldAsLocal(EntityHandle child, Float4x4 childWorld)
	{
		let parent = mTransforms[(int)child.Index].Parent;
		let local = parent.IsAssigned
			? childWorld * Inverse(ComposeWorldMatrix(parent))
			: childWorld;
		SetLocalTransform(child, Transform.FromMatrix(local));
	}

	private void UpdateTransformRecursive(uint32 index, Float4x4 parentWorld)
	{
		mTransforms[(int)index].PrevWorldMatrix = mTransforms[(int)index].WorldMatrix;
		mTransforms[(int)index].WorldMatrix = mTransforms[(int)index].Local.ToMatrix() * parentWorld;
		mTransforms[(int)index].Dirty = false;
		mTransforms[(int)index].UpdatedThisFrame = true;
		mTransformsUpdatedThisFrame.Add(index);
		if (mMovedLists.Any)
			mMovedLists.Note(EntityHandle(index, mEntities[(int)index].Generation));

		let myWorld = mTransforms[(int)index].WorldMatrix;
		var child = mTransforms[(int)index].FirstChild;
		while (child.IsAssigned && IsValid(child))
		{
			let childIndex = child.Index;
			UpdateTransformRecursive(childIndex, myWorld);
			child = mTransforms[(int)childIndex].NextSibling;
		}
	}

	/// O(1) append to a head and tail sibling list; the tail pointer is what avoids a walk.
	private void AppendToList(EntityHandle entity, ref EntityHandle head, ref EntityHandle tail)
	{
		mTransforms[(int)entity.Index].NextSibling = .Invalid;
		mTransforms[(int)entity.Index].PrevSibling = tail;

		if (!head.IsAssigned)
		{
			head = entity;
			tail = entity;
			return;
		}
		mTransforms[(int)tail.Index].NextSibling = entity;
		tail = entity;
	}

	/// O(1) splice out through the back pointer, with no walk to find the predecessor.
	private void RemoveFromParent(EntityHandle child)
	{
		let parent = mTransforms[(int)child.Index].Parent;
		let prev = mTransforms[(int)child.Index].PrevSibling;
		let next = mTransforms[(int)child.Index].NextSibling;

		if (prev.IsAssigned)
			mTransforms[(int)prev.Index].NextSibling = next;
		if (next.IsAssigned)
			mTransforms[(int)next.Index].PrevSibling = prev;

		if (parent.IsAssigned)
		{
			if (mTransforms[(int)parent.Index].FirstChild == child)
				mTransforms[(int)parent.Index].FirstChild = next;
			if (mTransforms[(int)parent.Index].LastChild == child)
				mTransforms[(int)parent.Index].LastChild = prev;
		}
		else
		{
			if (mFirstRoot == child)
				mFirstRoot = next;
			if (mLastRoot == child)
				mLastRoot = prev;
		}

		mTransforms[(int)child.Index].Parent = .Invalid;
		mTransforms[(int)child.Index].NextSibling = .Invalid;
		mTransforms[(int)child.Index].PrevSibling = .Invalid;
	}

	/// Whether `entity` IS `ancestor` or sits below it. Walked upward, which is the short
	/// direction.
	private bool IsDescendantOf(EntityHandle entity, EntityHandle ancestor)
	{
		var current = entity;
		while (current.IsAssigned && IsValid(current))
		{
			if (current == ancestor)
				return true;
			current = mTransforms[(int)current.Index].Parent;
		}
		return false;
	}

	/// A scope name per phase the update runs.
	private static StringView PhaseScopeName(ScenePhase phase)
	{
		switch (phase)
		{
		case .PreUpdate: return "Scene.Phase.PreUpdate";
		case .Update: return "Scene.Phase.Update";
		case .AsyncUpdate: return "Scene.Phase.AsyncUpdate";
		case .PostUpdate: return "Scene.Phase.PostUpdate";
		case .PostTransform: return "Scene.Phase.PostTransform";
		default: return "Scene.Phase";
		}
	}

	private void RunPhase(ScenePhase phase, float deltaTime)
	{
		var phaseScope = ProfileScope(PhaseScopeName(phase));
		defer phaseScope.Dispose();
		for (let system in mSortedSystems)
		{
			if (system.IsSimulationOnly && !mSimulationEnabled)
				continue;
			system.OnUpdate(phase, deltaTime);
		}
	}

	/// Insertion sort by UpdateOrder, ascending and STABLE: two systems with the same order
	/// keep the order they were added in, which is the only tie break an author controls.
	private void InsertSortedSystem(SceneSystem system)
	{
		mSortedSystems.Add(system);
		int i = mSortedSystems.Count - 1;
		while ((i > 0) && (mSortedSystems[i - 1].UpdateOrder > system.UpdateOrder))
		{
			mSortedSystems[i] = mSortedSystems[i - 1];
			mSortedSystems[i - 1] = system;
			i--;
		}
	}

	/// Destroys what was queued meanwhile, and what their destroy hooks queue (a behaviour's
	/// onDestroy may destroy more), until none is left: no hook destroys under the walk of the
	/// subtree going.
	///
	/// SNAPSHOT each round, because destroying a subtree can queue more, and the stale entries a
	/// nested destroy leaves behind are skipped by the validity check.
	private void ProcessPendingDestroys()
	{
		// The components marked leaving go first, each told as a removal tells it.
		if (!mLeavingManagers.IsEmpty)
		{
			let managers = scope List<ComponentManagerBase>();
			managers.AddRange(mLeavingManagers);
			mLeavingManagers.Clear();
			for (let manager in managers)
				manager.RemoveLeaving();
		}
		if (mPendingDestroys.IsEmpty)
			return;

		let outermost = !mIsUpdating;
		mIsUpdating = true;
		let batch = scope List<EntityHandle>();
		while (!mPendingDestroys.IsEmpty)
		{
			batch.Clear();
			batch.AddRange(mPendingDestroys);
			mPendingDestroys.Clear();

			for (let entity in batch)
			{
				if (IsValid(entity))
					DestroyEntityImmediate(entity);
			}
		}
		if (outermost)
			mIsUpdating = false;
	}
}
