using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Profiler;
using Sedulous.Render;
using Sedulous.Resource;
using Sedulous.Scene;

namespace Sedulous.Engine.Render;

/// Keeps a MeshScene in step with a scene's mesh components.
///
/// Once a frame, where extraction runs, it turns what changed into calls: the mesh manager's
/// marks (a component added, written, read in or set by a script) and removals, the scene's
/// moved list and its activity list, the palette sources' posed meshes, and the few meshes that
/// change every frame (a skinned mesh's posed bounds and its pose, its animator's palettes for the
/// frame). A mesh at rest costs it nothing. What it gives an object is what
/// extraction gives the mesh's item (RenderExtract.FillMeshRenderData): the same world sphere,
/// mesh, materials, category, colour, fade and material properties of its own.
///
/// The mesh scene borrows each object's mesh and materials; they are the components' own, kept
/// alive by whoever keeps the components'. Its overrides it copies.
class MeshSceneFeeder
{
	private struct Held
	{
		public EntityHandle Entity = .Invalid;
		public MeshObjectHandle Object = .();
		/// The Uid of the mesh it was placed with: another mesh's bounds differ. A Uid, not the
		/// mesh: a freed mesh's address can be handed to the next one made.
		public uint64 MeshUid = 0;
		public bool Skinned = false;
		/// Listed in mItemMeshes.
		public bool Items = false;
		/// The sync that last placed it (each is placed once a sync).
		public uint64 Placed = 0;

		public this() {}
	}

	/// A mesh this sync places (moved, or skinned), and where its new place is worked out.
	private struct Placing
	{
		public EntityHandle Entity;
		public StaticMesh Mesh;
		public MeshObjectHandle Object;
		public bool Skinned;

		public this(EntityHandle entity, StaticMesh mesh, MeshObjectHandle object, bool skinned)
		{
			Entity = entity;
			Mesh = mesh;
			Object = object;
			Skinned = skinned;
		}
	}

	private Scene mScene;
	private MeshScene mMeshes;
	/// What the scene's references resolve through (optional). BORROWED.
	private ResourceManager mResources;
	/// The resources' product generation the meshes were last described at.
	private uint64 mProductGeneration = 0;
	/// The manager it last started on; its marking is on while it is fed.
	private MeshComponentManager mManager = null;
	private ChangeListId mMoved;
	private ChangeListId mActivity;
	/// By entity index.
	private List<Held> mHeld = new .() ~ delete _;
	/// Their posed bounds change every frame.
	private List<EntityHandle> mSkinned = new .() ~ delete _;
	/// A mesh not resolved yet (a late cook, an async load): tried again each frame.
	private List<EntityHandle> mPending = new .() ~ delete _;
	/// By entity index, the entity mPending lists there: each is listed once.
	private List<EntityHandle> mPendingOf = new .() ~ delete _;
	/// The pending list a sync walks while the next one fills.
	private List<EntityHandle> mRetrying = new .() ~ delete _;
	/// ItemMeshes.
	private List<EntityHandle> mItemMeshes = new .() ~ delete _;
	/// Scratch: a description's materials.
	private List<Material> mSlots = new .() ~ delete _;
	private uint64 mSyncSerial = 0;
	/// The scene's SkinningPaletteVersion when last asked.
	private uint64 mPosedVersion = 0;
	/// Scratch: this sync's placements, and their new places and poses, by placement.
	private List<Placing> mToPlace = new .() ~ delete _;
	private List<MeshPlacement> mPlacements = new .() ~ delete _;
	private List<MeshPose> mPoses = new .() ~ delete _;

	/// All are BORROWED and must outlive the feeder. `resources` (optional) is what the scene's
	/// references resolve through: when its product generation moves (a reload, a late load, an
	/// eviction), the next Sync describes every mesh again, since a product swapped behind a
	/// reference marks no component.
	public this(Scene scene, MeshScene meshes, ResourceManager resources = null)
	{
		mScene = scene;
		mMeshes = meshes;
		mResources = resources;
		mMoved = scene.AddMovedList();
		mActivity = scene.AddActivityList();
	}

	public ~this()
	{
		mScene.RemoveMovedList(mMoved);
		mScene.RemoveActivityList(mActivity);
		if ((mManager != null) && (mScene.GetSystem<MeshComponentManager>() === mManager))
			mManager.SetMarking(false);
	}

	/// Brings the mesh scene up to date, once a frame after the scene's transforms are current.
	/// The first call, or the first after the scene gains a mesh manager, adds every mesh.
	public void Sync()
	{
		let manager = mScene.GetSystem<MeshComponentManager>();
		if (manager == null)
			return;
		if (manager !== mManager)
		{
			Start(manager);
			return;
		}
		// Each mesh is placed once a sync: one placed when described is not placed again below (a
		// second placement would take its new world as the previous one, and lose its motion).
		mSyncSerial++;
		// Removals first: a component removed and added again is in both lists, dropped then added;
		// and an entity whose index was taken by another is dropped before the other is described.
		for (let entity in manager.Removed())
			Drop(entity);
		// A product swapped behind a reference (a reload, a late load) marks no component: when
		// the resources say any product changed, every mesh is described again, on that frame
		// alone.
		if ((mResources != null) && (mResources.ProductGeneration != mProductGeneration))
		{
			mProductGeneration = mResources.ProductGeneration;
			manager.ForEach(scope (component, entity) => { AddOrSet(entity, component); });
		}
		using (ProfileScope("MeshFeed.Marked"))
		{
			for (let entity in manager.Marked())
			{
				let component = manager.Get(entity);
				if (component != null)
					AddOrSet(entity, component);
			}
		}
		// An animator that starts or stops posing a mesh writes nothing of the mesh's: when any
		// palette source says the meshes it poses changed, each mesh whose being posed differs from
		// its description is described again.
		let posedVersion = mScene.SkinningPaletteVersion();
		if (posedVersion != mPosedVersion)
		{
			mPosedVersion = posedVersion;
			for (int i < mHeld.Count)
			{
				let entity = mHeld[i].Entity;
				let component = (entity.IsAssigned && mScene.IsValid(entity)) ? manager.Get(entity) : null;
				if ((component != null) && (IsSkinned(entity) != mHeld[i].Skinned))
					AddOrSet(entity, component);
			}
		}
		// The frame's moved meshes and every skinned one (its posed bounds follow its pose, which
		// changes every frame), each once, placed together.
		using (ProfileScope("MeshFeed.Place"))
		{
			mToPlace.Clear();
			for (let entity in mScene.Moved(mMoved))
			{
				let component = mScene.IsValid(entity) ? manager.Get(entity) : null;
				if (component != null)
					ToPlace(entity, component);
			}
			int kept = 0;
			for (int i < mSkinned.Count)
			{
				let entity = mSkinned[i];
				let component = mScene.IsValid(entity) ? manager.Get(entity) : null;
				let held = (component != null) ? Find(entity) : null;
				if ((held == null) || !held.Skinned)
					continue; // no longer skinned, or gone: off the list
				ToPlace(entity, component);
				mSkinned[kept++] = entity;
			}
			mSkinned.Count = kept;
			PlaceAll();
		}
		for (let entity in mScene.ActivityChanged(mActivity))
		{
			let component = mScene.IsValid(entity) ? manager.Get(entity) : null;
			let held = (component != null) ? Find(entity) : null;
			if (held != null)
				mMeshes.SetVisible(held.Object, Visible(entity, component));
		}
		// Meshes not resolved yet are tried again until they are; one still not resolved goes
		// back on the pending list.
		Swap!(mPending, mRetrying);
		mPending.Clear();
		for (let entity in mRetrying)
		{
			mPendingOf[(int)entity.Index] = .Invalid; // listed again if still unresolved
			let component = mScene.IsValid(entity) ? manager.Get(entity) : null;
			if (component != null)
				AddOrSet(entity, component);
		}
		mRetrying.Clear();
		manager.ClearMarked();
		mScene.ClearMoved(mMoved);
		mScene.ClearActivityChanged(mActivity);
	}

	/// Another resource manager (the editor replaces its own): every mesh is described again at
	/// the next Sync, through the new one. BORROWED.
	public void SetResources(ResourceManager resources)
	{
		mResources = resources;
		mProductGeneration = uint64.MaxValue;
	}

	/// The meshes with a slot the mesh scene does not draw (a blended one): their items are still
	/// extracted each frame (RenderExtract.ExtractMeshItemsInto), for depth order against sprites
	/// and particles.
	public Span<EntityHandle> ItemMeshes => .(mItemMeshes.Ptr, mItemMeshes.Count);

	/// Compares the mesh scene with `extracted`, a fresh extraction of the same scene
	/// (RenderExtract.ExtractSceneInto) after Sync: every item the mesh scene draws
	/// (MeshScene.DrawnFromMeshScene) has its entity's object, at the same sphere, with the same
	/// mesh, first material, colour and fade, in a batch that draws its category; and no more
	/// objects are visible than those items' meshes. Returns how many differ, the first described in
	/// `first` (optional). A missed change is a stale mesh, which extraction cannot have: this finds one.
	public uint32 Compare(ExtractedScene extracted, String first = null)
	{
		uint32 differing = 0;
		void Differ(EntityHandle entity, StringView what)
		{
			if ((differing++ == 0) && (first != null))
			{
				first.Clear();
				first.AppendF("entity {}:{}: {}", entity.Index, entity.Generation, what);
			}
		}
		uint32 drawn = 0;
		uint64 lastEntity = uint64.MaxValue; // a split mesh's items sit together: its object is checked once
		for (let data in extracted.Items)
		{
			if ((data == null) || !MeshScene.DrawnFromMeshScene(data))
				continue;
			let item = (MeshRenderData)data;
			let entity = EntityHandle(EntityTag.Index(item.EntityId), EntityTag.Generation(item.EntityId));
			let handle = ObjectOf(entity);
			if (!mMeshes.IsValid(handle))
			{
				Differ(entity, "drawn by extraction, missing from the mesh scene");
				continue;
			}
			if (item.EntityId == lastEntity)
				continue; // another item of the same split mesh
			lastEntity = item.EntityId;
			drawn++;
			let sphere = mMeshes.Spheres[(int)handle.Index];
			let batch = mMeshes.Batch(mMeshes.BatchOf(handle));
			let record = mMeshes.Records[(int)mMeshes.SlotOf(handle)];
			let description = mMeshes.Description(handle.Index);
			if (sphere.W < 0.0f)
			{
				Differ(entity, "drawn by extraction, hidden in the mesh scene");
			}
			else if (!Close(sphere.X, item.WorldCenter.X) || !Close(sphere.Y, item.WorldCenter.Y) ||
				!Close(sphere.Z, item.WorldCenter.Z) || !Close(sphere.W, item.WorldRadius))
			{
				Differ(entity, "bounds differ");
			}
			else if ((batch.Mesh !== item.Mesh) || batch.Materials.IsEmpty ||
				((batch.Materials[0] != null) && (batch.Materials[0] !== item.Material)))
			{
				Differ(entity, "mesh or material differs");
			}
			else if (!MeshScene.BatchDrawsIn(batch, item.Category))
			{
				Differ(entity, "category differs");
			}
			else if (!Close(record.Tint.R, item.Color.R) || !Close(record.Tint.G, item.Color.G) ||
				!Close(record.Tint.B, item.Color.B) || !Close(record.Tint.A, item.Color.A) ||
				!Close(description.Fade, item.Fade))
			{
				Differ(entity, "colour or fade differs");
			}
			else if (description.CastShadows != item.CastShadows)
			{
				Differ(entity, "shadow casting differs");
			}
		}
		// Nothing drawn that extraction does not draw.
		uint32 visible = 0;
		for (uint32 batchIndex = 0; batchIndex < mMeshes.BatchIndexEnd; batchIndex++)
		{
			if (!mMeshes.IsBatch(batchIndex) || !MeshScene.BatchPathDraws(mMeshes.Batch(batchIndex)))
				continue;
			for (let member in mMeshes.BatchMembers(batchIndex))
			{
				if (mMeshes.Spheres[(int)member].W >= 0.0f)
					visible++;
			}
		}
		if (visible > drawn)
			Differ(.Invalid, "the mesh scene shows meshes extraction does not");
		return differing;
	}

	/// Equal within a thousandth, relative past one.
	private static bool Close(float a, float b) => Math.Abs(a - b) <= 1e-3f * Math.Max(1.0f, Math.Abs(a));

	/// The meshes waiting for their mesh to resolve, each listed once.
	public int PendingCount => mPending.Count;

	/// The object the mesh scene holds for `entity`'s mesh, or an unassigned handle.
	public MeshObjectHandle ObjectOf(EntityHandle entity)
	{
		if ((entity.Index >= (uint32)mHeld.Count) || (mHeld[(int)entity.Index].Entity != entity))
			return .();
		return mHeld[(int)entity.Index].Object;
	}

	/// A manager met for the first time (or a new one): what was held for an old one goes, and
	/// every mesh it has is added; from then on only what changes is sent.
	private void Start(MeshComponentManager manager)
	{
		for (let held in mHeld)
		{
			if (held.Object.IsAssigned)
				mMeshes.Remove(held.Object);
		}
		mHeld.Clear();
		mSkinned.Clear();
		mPending.Clear();
		mPendingOf.Clear();
		mItemMeshes.Clear();
		mManager = manager;
		mProductGeneration = (mResources != null) ? mResources.ProductGeneration : 0;
		mPosedVersion = mScene.SkinningPaletteVersion(); // each mesh is asked when described
		manager.SetMarking(true);
		manager.ForEach(scope (component, entity) => { AddOrSet(entity, component); });
		manager.ClearMarked();
		mScene.ClearMoved(mMoved);
		mScene.ClearActivityChanged(mActivity);
	}

	private void AddOrSet(EntityHandle entity, MeshComponent* component)
	{
		let mesh = component.Mesh.Get;
		if (mesh == null)
		{
			// Not resolved yet (a late cook, an async load): tried again next frame, listed once
			// however often it is described meanwhile.
			Drop(entity);
			if (entity.Index >= (uint32)mPendingOf.Count)
				mPendingOf.Resize((int)entity.Index + 1, EntityHandle.Invalid);
			if (mPendingOf[(int)entity.Index] != entity)
			{
				mPendingOf[(int)entity.Index] = entity;
				mPending.Add(entity);
			}
			return;
		}
		// The description extraction gives the mesh's item.
		mSlots.Clear();
		if (component.Materials != null)
		{
			for (let reference in component.Materials)
				mSlots.Add(reference.Get);
		}
		if (mSlots.IsEmpty)
			mSlots.Add(null); // no material: the renderer's default draws it
		let skinned = IsSkinned(entity);
		var description = MeshObjectDescription();
		description.Mesh = mesh;
		description.Materials = .(mSlots.Ptr, mSlots.Count);
		description.Fade = Math.Clamp(component.Fade, 0.0f, 1.0f);
		description.CastShadows = component.CastShadows;
		// A faded opaque mesh leaves the depth prepass, as extraction sorts it.
		description.Category = RenderCategories.MeshSlotCategory(mSlots[0], description.Fade);
		description.Skinned = skinned;
		// Its own material properties, borrowed for the call: the mesh scene keeps a copy.
		let overrides = component.MaterialOverrides;
		if ((overrides != null) && !overrides.IsEmpty)
			description.Overrides = .(overrides.Ptr, overrides.Count);
		description.OverrideVersion = component.MaterialOverrideVersion;
		description.Scene = mScene.Serial;
		description.Color = ToLinear(component.Color); // authored sRGB to linear, as extracted
		description.LodBias = component.LodBias;
		description.ForceLod = component.ForceLod;
		description.EntityId = RenderExtract.PackEntity(entity);

		if (entity.Index >= (uint32)mHeld.Count)
			mHeld.Resize((int)entity.Index + 1, Held());
		var held = ref mHeld[(int)entity.Index];
		if ((held.Entity != entity) || !mMeshes.IsValid(held.Object))
		{
			// A stale holder of the index (its entity gone, never dropped) takes its object with it:
			// left in the mesh scene, nothing would ever remove it, and it would be drawn for good.
			// Nothing when there is none.
			mMeshes.Remove(held.Object);
			ListItems(ref held, false); // and leaves the list
			held = Held();
			held.Entity = entity;
			held.Object = mMeshes.Add(description, mScene.GetWorldMatrix(entity), mesh.Bounds);
			held.MeshUid = mesh.Uid; // placed with this mesh's bounds
		}
		else
		{
			mMeshes.Set(held.Object, description);
		}
		if (skinned && !held.Skinned && !mSkinned.Contains(entity))
			mSkinned.Add(entity);
		held.Skinned = skinned;
		let otherMesh = held.MeshUid != mesh.Uid;
		held.MeshUid = mesh.Uid;
		if (skinned || otherMesh)
			Place(entity, component); // its posed bounds, or a new mesh's, not those it was given
		// A slot drawn in neither opaque nor masked (blended) stays an extracted item.
		var items = false;
		for (let slot in mSlots)
		{
			let category = RenderCategories.MeshSlotCategory((slot != null) ? slot : mSlots[0], description.Fade);
			items = items || ((category != RenderCategories.Opaque) && (category != RenderCategories.Masked));
		}
		ListItems(ref held, items);
		if (!skinned)
			mMeshes.SetPose(held.Object, .()); // no longer skinned: no bones to upload
		mMeshes.SetVisible(held.Object, Visible(entity, component));
	}

	private void Drop(EntityHandle entity)
	{
		let held = Find(entity);
		if (held == null)
			return;
		mMeshes.Remove(held.Object);
		ListItems(ref *held, false);
		*held = Held();
	}

	/// Puts a held mesh on the item list, or takes it off.
	private void ListItems(ref Held held, bool items)
	{
		if (held.Items == items)
			return;
		held.Items = items;
		if (items)
		{
			mItemMeshes.Add(held.Entity);
			return;
		}
		let at = mItemMeshes.IndexOf(held.Entity);
		if (at >= 0)
			mItemMeshes.RemoveAtFast(at);
	}

	/// Lists a held mesh for this sync's PlaceAll, once.
	private void ToPlace(EntityHandle entity, MeshComponent* component)
	{
		let held = Find(entity);
		let mesh = component.Mesh.Get;
		if ((held == null) || (held.Placed == mSyncSerial) || (mesh == null))
			return;
		held.Placed = mSyncSerial;
		mToPlace.Add(.(entity, mesh, held.Object, held.Skinned));
	}

	/// Places this sync's listed meshes: each one's world, posed bounds and palettes are worked
	/// out apart from every other's (across the job system when there are enough, as extraction
	/// asks the same of the scene), each job writing its own entries alone; then the mesh scene
	/// takes them in one call, and the skinned their poses.
	private void PlaceAll()
	{
		let count = (int32)mToPlace.Count;
		mPlacements.Count = count;
		mPoses.Count = count;
		let simulating = mScene.SimulationEnabled;
		if ((count >= (int32)MeshScene.cParallelPlacements) && HasGlobalJobSystem())
		{
			GlobalJobs().ParallelFor(count, scope [&] (k) => Measure(k, simulating));
		}
		else
		{
			for (int32 k < count)
				Measure(k, simulating);
		}
		mMeshes.SetTransforms(.(mPlacements.Ptr, mPlacements.Count));
		for (int k < count)
		{
			if (mToPlace[k].Skinned)
				mMeshes.SetPose(mToPlace[k].Object, mPoses[k]); // its palettes are this frame's
		}
	}

	/// One placement's world, bounds and pose, into its own entries of mPlacements and mPoses.
	private void Measure(int32 k, bool simulating)
	{
		let placing = mToPlace[k];
		// The bounds extraction culls by: the bind pose's, or a pose reaching past it (an arm raised).
		var bounds = placing.Mesh.Bounds;
		var pose = MeshPose();
		if (placing.Skinned && mScene.FindSkinningPalette(placing.Entity, var palette))
		{
			if (placing.Mesh.PosedBounds(.(palette.Current, (int)palette.BoneCount), let posed))
				bounds = posed;
			// A scene not simulating (a paused Game tab) keeps no previous pose, as extraction does:
			// the animator's last two poses stay a step apart, and drawn as motion they would
			// shimmer under TAA.
			pose = MeshPose(palette.Current, simulating ? palette.Previous : null, palette.BoneCount);
		}
		mPlacements[k] = .(placing.Object, mScene.GetWorldMatrix(placing.Entity), bounds);
		mPoses[k] = pose;
	}

	private void Place(EntityHandle entity, MeshComponent* component)
	{
		let held = Find(entity);
		let mesh = component.Mesh.Get;
		if ((held == null) || (mesh == null))
			return;
		held.Placed = mSyncSerial; // not placed again this sync
		// The bounds extraction culls by: the bind pose's, or a pose reaching past it (an arm raised).
		var bounds = mesh.Bounds;
		SkinningPalette palette = .();
		AABB posed;
		let posedNow = held.Skinned && mScene.FindSkinningPalette(entity, out palette);
		if (posedNow && mesh.PosedBounds(.(palette.Current, (int)palette.BoneCount), out posed))
			bounds = posed;
		// Its palettes are this frame's: the frame's bone upload reads them. A scene not simulating
		// (a paused Game tab) keeps no previous pose, as extraction does: the animator's last two
		// poses stay a step apart, and drawn as motion they would shimmer under TAA.
		let previous = mScene.SimulationEnabled ? palette.Previous : null;
		mMeshes.SetPose(held.Object, posedNow
			? MeshPose(palette.Current, previous, palette.BoneCount)
			: MeshPose());
		mMeshes.SetTransform(held.Object, mScene.GetWorldMatrix(entity), bounds);
	}

	/// Whether something poses the mesh now: a mesh whose animator went draws static.
	private bool IsSkinned(EntityHandle entity) =>
		mScene.FindSkinningPalette(entity, var palette) && (palette.Current != null);

	private bool Visible(EntityHandle entity, MeshComponent* component) =>
		component.Visible && mScene.IsEffectivelyActive(entity);

	private Held* Find(EntityHandle entity)
	{
		if ((entity.Index >= (uint32)mHeld.Count) || (mHeld[(int)entity.Index].Entity != entity))
			return null;
		return &mHeld[(int)entity.Index];
	}
}
