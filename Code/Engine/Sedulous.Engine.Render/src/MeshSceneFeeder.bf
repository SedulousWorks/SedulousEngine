using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.Resource;
using Sedulous.Scene;

namespace Sedulous.Engine.Render;

/// Keeps a MeshScene in step with a scene's mesh components.
///
/// Once a frame, where extraction runs, it turns what changed into calls: the mesh manager's
/// marks (a component added, written, read in or set by a script) and removals, the scene's
/// moved list and its activity list, and the few meshes that change every frame (a skinned
/// mesh's posed bounds and its pose, its animator's palettes for the frame). A mesh at rest costs it nothing. What it gives an object is what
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

		public this() {}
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
	/// The pending list a sync walks while the next one fills.
	private List<EntityHandle> mRetrying = new .() ~ delete _;
	/// ItemMeshes.
	private List<EntityHandle> mItemMeshes = new .() ~ delete _;
	/// Scratch: a description's materials.
	private List<Material> mSlots = new .() ~ delete _;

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
		// A product swapped behind a reference (a reload, a late load) marks no component: when
		// the resources say any product changed, every mesh is described again, on that frame
		// alone.
		if ((mResources != null) && (mResources.ProductGeneration != mProductGeneration))
		{
			mProductGeneration = mResources.ProductGeneration;
			manager.ForEach(scope (component, entity) => { AddOrSet(entity, component); });
		}
		// Removals first: a component removed and added again is in both lists, dropped then added.
		for (let entity in manager.Removed())
			Drop(entity);
		for (let entity in manager.Marked())
		{
			let component = manager.Get(entity);
			if (component != null)
				AddOrSet(entity, component);
		}
		for (let entity in mScene.Moved(mMoved))
		{
			let component = mScene.IsValid(entity) ? manager.Get(entity) : null;
			if ((component != null) && (Find(entity) != null))
				Place(entity, component);
		}
		for (let entity in mScene.ActivityChanged(mActivity))
		{
			let component = mScene.IsValid(entity) ? manager.Get(entity) : null;
			let held = (component != null) ? Find(entity) : null;
			if (held != null)
				mMeshes.SetVisible(held.Object, Visible(entity, component));
		}
		// A skinned mesh's posed bounds follow its pose, which changes every frame.
		int kept = 0;
		for (int i < mSkinned.Count)
		{
			let entity = mSkinned[i];
			let component = mScene.IsValid(entity) ? manager.Get(entity) : null;
			let held = (component != null) ? Find(entity) : null;
			if ((held == null) || !held.Skinned)
				continue; // no longer skinned, or gone: off the list
			Place(entity, component);
			mSkinned[kept++] = entity;
		}
		mSkinned.Count = kept;
		// Meshes not resolved yet are tried again until they are; one still not resolved goes
		// back on the pending list.
		Swap!(mPending, mRetrying);
		mPending.Clear();
		for (let entity in mRetrying)
		{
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
		mItemMeshes.Clear();
		mManager = manager;
		mProductGeneration = (mResources != null) ? mResources.ProductGeneration : 0;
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
			// Not resolved yet (a late cook, an async load): tried again next frame.
			Drop(entity);
			if (!mPending.Contains(entity))
				mPending.Add(entity);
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
			mMeshes.Remove(held.Object); // a stale one at this index: nothing when there is none
			ListItems(ref held, false); // a stale holder of the index (never dropped) leaves the list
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

	private void Place(EntityHandle entity, MeshComponent* component)
	{
		let held = Find(entity);
		let mesh = component.Mesh.Get;
		if ((held == null) || (mesh == null))
			return;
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
