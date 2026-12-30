using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.RHI;
using Sedulous.Render;
using Sedulous.Resource;
using Sedulous.Scene;
using Sedulous.Sprites;
using Sedulous.Texture.Resource;

namespace Sedulous.Engine.Render;

/// Reading a scene's render components into the snapshot the renderer consumes.
///
/// THE one way seam: this layer knows about both the scene and the renderer, and the renderer
/// knows about neither. Everything here runs AFTER the scene's transforms are current.
static class RenderExtract
{
	/// An authored (sRGB) colour's RGB, decoded to linear.
	private static Float3 Linear3(Color c)
	{
		let l = ToLinear(c);
		return .(l.R, l.G, l.B);
	}

	/// Below this many meshes the parallel path costs more than it saves. The win is at
	/// thousands of renderables, so the threshold is set conservatively.
	public const uint32 ParallelExtractThreshold = 256;

	/// Packs an entity into the opaque id the renderer carries for picking. Opaque to the
	/// renderer, which never takes it apart.
	public static uint64 PackEntity(EntityHandle entity) =>
		EntityTag.Pack(entity.Index, entity.Generation); // the one layout the pick readback decodes

	/// The key of what the renderer keeps across frames for one entity (an instanced set's
	/// buffer, a reflection probe's cube): the scene's serial with the entity. Scenes drawn in
	/// one frame (two editor pages, a page and its play) reuse entity handles, and a key of the
	/// entity alone gave their entities one buffer or one cube.
	public static uint64 PersistentKey(Scene scene, EntityHandle entity)
	{
		uint64[2] identity = .(scene.Serial, PackEntity(entity));
		return HashBytes(&identity[0], sizeof(uint64[2]));
	}

	/// A multi material mesh's items: `data` for its first slot's category and, when its other
	/// slots draw in other categories (a pane's glass beside its frame), a copy for each from
	/// `copy` (null: none made), each marked to draw only its own category's submeshes. Returns
	/// how many copies it made.
	public static uint32 SplitMeshByCategory(MeshRenderData data, delegate MeshRenderData() copy)
	{
		if (data.SubmeshMaterials == null)
			return 0;
		uint16[4] others = default;
		uint32 count = 0;
		for (uint32 i < data.SubmeshMaterialCount)
		{
			let category = RenderCategories.MeshSlotCategory(data.SubmeshMaterials[i], data.Fade);
			var seen = category == data.Category;
			for (uint32 k = 0; (k < count) && !seen; k++)
				seen = others[k] == category;
			if (!seen && (count < 4))
				others[count++] = category;
		}
		if (count == 0)
			return 0;
		data.CategorySlots = true;
		uint32 made = 0;
		for (uint32 k < count)
		{
			if (let other = copy())
			{
				other.CopyFrom(data);
				other.Category = others[k];
				made++;
			}
		}
		return made;
	}

	/// The world space bounding sphere radius of a local box under a transform.
	///
	/// The diagonal half extent scaled by the LARGEST axis scale, read off the basis rows
	/// under the row vector convention. Conservative, and cheap enough to do per renderable.
	public static float WorldBoundsRadius(AABB local, Float4x4 world)
	{
		let sx = Length(Float3(world.M[0][0], world.M[0][1], world.M[0][2]));
		let sy = Length(Float3(world.M[1][0], world.M[1][1], world.M[1][2]));
		let sz = Length(Float3(world.M[2][0], world.M[2][1], world.M[2][2]));
		return Length(local.Extents()) * Max(sx, Max(sy, sz));
	}

	/// Fills one mesh record from a component.
	///
	/// A pure read of transforms already computed and of borrowed pointers, which is what
	/// makes it safe to run across components at once once the transforms are current.
	public static void FillMeshRenderData(Scene scene, MeshComponent* component,
		EntityHandle entity, MeshRenderData data)
	{
		// The raw cache is refreshed from the proxies EVERY frame: a few pointer loads, and a
		// late cook or a hot reload heals live rather than pinning whatever was null at
		// resolve time.
		//
		// BORROWED. Material is not reference counted here, and the render data beside it
		// already borrows the primary material the same way, so this follows the same rule
		// rather than introducing a second. It IS a weaker guarantee than a strong reference
		// per entry, which would keep each material alive from extract until the snapshot is
		// recorded; this relies on the material system outliving the frame. Whoever makes
		// materials individually releasable has to revisit it.
		component.MaterialCache.Clear();
		for (int i < component.Materials.Count)
			component.MaterialCache.Add(component.Materials[i].Get);

		let primary = component.MaterialCache.IsEmpty ? null : component.MaterialCache[0];

		data.World = scene.GetWorldMatrix(entity);
		// GPU skinning: the palette of whatever poses the mesh now, borrowed for the frame; none
		// (an animator that went, or never was) draws the mesh static.
		let skinned = scene.FindSkinningPalette(entity, let palette);
		var localBounds = (component.Mesh.Get != null)
			? component.Mesh.Get.Bounds
			: AABB(.(0, 0, 0), .(0, 0, 0));
		// A pose reaching past the bind pose (an arm raised, a walk off the root) culls as posed.
		if (skinned && (component.Mesh.Get != null) && (palette.Current != null)
			&& component.Mesh.Get.PosedBounds(.(palette.Current, (int)palette.BoneCount), var posed))
			localBounds = posed;
		data.WorldCenter = TransformPoint(localBounds.Center(), data.World);
		data.WorldRadius = WorldBoundsRadius(localBounds, data.World);
		data.WorldBounds = TransformAABB(localBounds, data.World);
		data.Color = ToLinear(component.Color); // authored sRGB to linear render data
		data.Mesh = component.Mesh.Get;
		data.Material = primary;
		data.EntityId = PackEntity(entity);
		data.Scene = scene.Serial;
		data.Fade = Math.Clamp(component.Fade, 0.0f, 1.0f);
		data.CastShadows = component.CastShadows;
		// A faded opaque mesh leaves the depth prepass, whose depth would hide what the dither
		// lets through.
		data.Category = RenderCategories.MeshSlotCategory(primary, data.Fade);
		data.BoneMatrices = skinned ? palette.Current : null;
		// Null reuses the current pose: no motion. A scene that is not simulating (the editor's
		// pause, a debugger break) runs no animation, so the pose holds still, but the animator's
		// last two poses stay a step apart: drawn as motion, TAA dropped its history on every
		// skinned character every frame and they shimmered.
		data.PreviousBoneMatrices = (skinned && scene.SimulationEnabled) ? palette.Previous : null;
		data.BoneCount = skinned ? palette.BoneCount : 0;
		// Per view level selection happens in the renderer: ONE snapshot, many views.
		data.LodBias = component.LodBias;
		data.ForceLod = component.ForceLod;

		// Submesh routing ONLY when the mesh is genuinely multi material. A single entry is
		// the whole mesh path, where slot zero is the material above, and taking it keeps the
		// batching intact.
		let multiMaterial = component.MaterialCache.Count > 1;
		data.SubmeshMaterials = multiMaterial ? component.MaterialCache.Ptr : null;
		data.SubmeshMaterialCount = multiMaterial ? (uint32)component.MaterialCache.Count : 0;
		// The batch key keeps opaque draws contiguous by mesh and materials, every slot's, and
		// skinned ones beside each other. The renderer id keeps its default, because the mesh
		// renderer registers first.
		data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(component.Mesh.Get),
			Internal.UnsafeCastToPtr(primary), data.SubmeshMaterials, data.SubmeshMaterialCount)
			^ ((data.BoneMatrices != null) ? 1u : 0u);
		data.CategorySlots = false;
		// Borrowed for the frame, like the material cache.
		let overrides = component.MaterialOverrides;
		let overridden = (overrides != null) && !overrides.IsEmpty;
		data.Overrides = overridden ? overrides.Ptr : null;
		data.OverrideCount = overridden ? (uint32)overrides.Count : 0;
		data.OverrideVersion = component.MaterialOverrideVersion;
	}

	// ---- scene extractors ------------------------------------------------------------------

	/// Fills the snapshot with one record per VISIBLE mesh, serially.
	///
	/// Assumes the transforms are current, and that the snapshot was reset beforehand.
	public static void ExtractSceneInto(Scene scene, ExtractedScene outScene)
	{
		let meshes = scene.GetSystem<MeshComponentManager>();
		if (meshes == null)
			return;

		meshes.ForEach(scope (component, entity) =>
			{
				// An entity that is not effectively active renders nothing.
				if (!scene.IsEffectivelyActive(entity) || !component.Visible
					|| (component.Mesh.Get == null))
					return;

				if (let data = outScene.Add<MeshRenderData>())
				{
					FillMeshRenderData(scene, component, entity, data);
					SplitMeshByCategory(data, scope () => outScene.Add<MeshRenderData>());
				}
			});
	}

	/// The same, spread across the job system when there is one and the scene is big enough.
	///
	/// Each worker fills its OWN arena and item list, so nothing contends, and a single
	/// threaded merge gathers them afterwards. Falls back to the serial path through slot
	/// zero when there is no job system or too little to gain.
	///
	/// The snapshot is reset here; the context's arenas accumulate across the frame, which
	/// is why the caller begins it once per frame rather than per extract.
	public static void ExtractSceneInto(Scene scene, ExtractedScene outScene, RenderContext context)
	{
		outScene.Reset();

		let meshes = scene.GetSystem<MeshComponentManager>();
		if (meshes == null)
			return;

		let count = meshes.Count;
		if (count == 0)
			return;

		context.ResetItems();
		let components = meshes.Dense;
		let owners = meshes.Owners;

		if (HasGlobalJobSystem() && (count >= ParallelExtractThreshold))
		{
			let jobs = GlobalJobs();
			jobs.ParallelFor((int32)count, scope (i) =>
				{
					// The fill REFRESHES the component's per frame material cache, so this
					// writes. Safe here because each component is touched by exactly one job.
					let component = &components[i];
					if (!scene.IsEffectivelyActive(owners[i]) || !component.Visible
						|| (component.Mesh.Get == null))
						return;

					let slot = (uint32)jobs.CurrentSlot;
					let arena = context.Arena(slot);
					let data = new:arena MeshRenderData();
					if (data == null)
						return;

					FillMeshRenderData(scene, component, owners[i], data);
					context.Items(slot).Add(data);
					SplitMeshByCategory(data, scope () =>
						{
							let other = new:arena MeshRenderData();
							if (other != null)
								context.Items(slot).Add(other);
							return other;
						});
				});
		}
		else
		{
			let arena = context.Arena(0);
			let items = context.Items(0);
			for (int32 i < (int32)count)
			{
				let component = &components[i];
				if (!scene.IsEffectivelyActive(owners[i]) || !component.Visible
					|| (component.Mesh.Get == null))
					continue;

				let data = new:arena MeshRenderData();
				if (data == null)
					continue;

				FillMeshRenderData(scene, component, owners[i], data);
				items.Add(data);
				SplitMeshByCategory(data, scope () =>
					{
						let other = new:arena MeshRenderData();
						if (other != null)
							items.Add(other);
						return other;
					});
			}
		}

		context.MergeInto(outScene);
	}

	/// For a scene whose plain meshes a retained mesh scene draws (MeshSceneFeeder): fills the
	/// snapshot with the items of `entities`' meshes that the mesh scene does not draw
	/// (MeshScene.DrawnFromMeshScene: a mesh's blended slots), made as ExtractSceneInto makes
	/// them, the hidden and inactive skipped. Does not reset the snapshot.
	public static void ExtractMeshItemsInto(Scene scene, Span<EntityHandle> entities, ExtractedScene outScene)
	{
		let meshes = scene.GetSystem<MeshComponentManager>();
		if (meshes == null)
			return;
		// Scratch items: a mesh and its copies per category, at most one per category.
		let fresh = scope MeshRenderData();
		let made = scope List<MeshRenderData>();
		for (int i < 5)
			made.Add(scope:: MeshRenderData());
		for (let entity in entities)
		{
			let component = scene.IsValid(entity) ? meshes.Get(entity) : null;
			if ((component == null) || !scene.IsEffectivelyActive(entity) || !component.Visible
				|| (component.Mesh.Get == null))
				continue;
			// The mesh's items as extraction splits them, kept only where the mesh scene does not draw.
			made[0].CopyFrom(fresh); // what a new item starts with, for the fields the fill leaves
			FillMeshRenderData(scene, component, entity, made[0]);
			int count = 1;
			SplitMeshByCategory(made[0], scope [&] () => (count < made.Count) ? made[count++] : null);
			for (int i < count)
			{
				if (MeshScene.DrawnFromMeshScene(made[i]))
					continue;
				if (let item = outScene.Add<MeshRenderData>())
					item.CopyFrom(made[i]);
			}
		}
	}

	/// Fills the snapshot with ONE record per visible instanced set: the set, not its
	/// instances.
	///
	/// Per frame cost is constant in the instance count, because the renderer holds the
	/// transforms in a persistent buffer keyed by the entity and the whole set culls against
	/// one merged bounds.
	public static void ExtractInstancedMeshesInto(Scene scene, ExtractedScene outScene)
	{
		let sets = scene.GetSystem<InstancedMeshComponentManager>();
		if (sets == null)
			return;

		// This frame's members: each active instance member's world transform and clip, on the
		// instanced mesh it names (drawn after that mesh's authored instances).
		sets.ForEach(scope (component, entity) =>
			{
				component.MemberWorld.Clear();
				component.MemberClips.Clear();
				component.MemberTints.Clear();
			});
		if (let members = scene.GetSystem<InstanceMemberComponentManager>())
		{
			members.ForEach(scope (member, entity) =>
				{
					if (!scene.IsEffectivelyActive(entity) || member.InstancedMesh.Id.IsNil)
						return;
					let target = scene.FindEntity(member.InstancedMesh.Id);
					let set = scene.IsValid(target) ? sets.Get(target) : null;
					if (set == null)
						return;
					set.MemberWorld.Add(scene.GetWorldMatrix(entity));
					set.MemberClips.Add(member.Clip);
					set.MemberTints.Add(ToLinear(member.Tint));
				});
		}

		// The compose rebuilds each set's runtime caches every frame, from what it holds: no
		// consumer needs to hear of it.
		sets.ForEachUnmarked(scope (component, entity) =>
			{
				// Gated BEFORE the caches below: an inactive set is simply absent from the
				// snapshot. The renderer draws from the snapshot, and its buffer is only a
				// cache that revalidates by version when the set comes back.
				if (!scene.IsEffectivelyActive(entity) || !component.Visible
					|| (component.Mesh.Get == null) || ((component.Count == 0) && component.MemberWorld.IsEmpty))
					return;

				// The entity relative instances are composed into world space and CACHED,
				// rebuilt only when the authored set changed or the entity moved. The
				// renderer keys its upload on the composed version, so either kind of change
				// re uploads.
				let entityWorld = scene.GetWorldMatrix(entity);
				// A cache of another size than the instances is stale whatever the version says:
				// the draw is told the instances' count, and would read past the cache's end.
				if ((component.ComposedFromVersion != component.Version)
					|| !(component.ComposedEntityWorld == entityWorld)
					|| (component.WorldTransforms.Count != component.Instances.Count)
					|| (component.LinearTints.Count != component.Tints.Count))
				{
					component.WorldTransforms.Clear();
					for (int i < component.Instances.Count)
						component.WorldTransforms.Add(component.Instances[i] * entityWorld);
					component.LinearTints.Clear();
					for (let tint in component.Tints)
						component.LinearTints.Add(ToLinear(tint));

					component.ComposedEntityWorld = entityWorld;
					component.ComposedFromVersion = component.Version;
					component.ComposedVersion++;
				}

				// Members join after the authored instances, every frame (they move): the drawn
				// list is both, re-uploaded each frame they exist.
				let hasMembers = !component.MemberWorld.IsEmpty;
				let drawnCount = component.Count + (uint32)component.MemberWorld.Count;
				if (hasMembers)
				{
					component.DrawTransforms.Clear();
					component.DrawTransforms.AddRange(component.WorldTransforms);
					component.DrawTransforms.AddRange(component.MemberWorld);
					component.ComposedVersion++;
				}
				let drawn = hasMembers ? component.DrawTransforms : component.WorldTransforms;

				// The merged bounds are the union of the mesh's local box under every composed
				// instance, cached the same way and rebuilt only when that set changed.
				if (component.BoundsVersion != component.ComposedVersion)
				{
					let localBounds = component.Mesh.Get.Bounds;
					var merged = AABB.Empty();
					for (let transform in drawn)
					{
						let center = TransformPoint(localBounds.Center(), transform);
						let radius = WorldBoundsRadius(localBounds, transform);
						merged.Expand(center - Float3(radius, radius, radius));
						merged.Expand(center + Float3(radius, radius, radius));
					}
					component.CachedCenter = merged.Center();
					component.CachedRadius = Length(merged.Extents());
					component.BoundsVersion = component.ComposedVersion;
				}

				let data = outScene.Add<MultiMeshRenderData>();
				if (data == null)
					return;

				data.MultiMesh = true;
				data.Key = PersistentKey(scene, entity);
				// BORROWED for the frame, which the snapshot being immutable is what makes safe.
				data.Transforms = drawn.Ptr;
				let tintsMatch = !component.LinearTints.IsEmpty
					&& (component.LinearTints.Count == component.Instances.Count);
				var memberTinted = false;
				for (let tint in component.MemberTints)
					memberTinted |= (tint.R != 1.0f) || (tint.G != 1.0f) || (tint.B != 1.0f) || (tint.A != 1.0f);
				let perInstance = tintsMatch || memberTinted;
				if (perInstance && hasMembers)
				{
					// The authored tints (or the set's colour for each), then each member's tint,
					// times the set's colour where the set authors none.
					let shared = ToLinear(component.Color);
					component.DrawTints.Clear();
					for (int i < component.Instances.Count)
						component.DrawTints.Add(tintsMatch ? component.LinearTints[i] : shared);
					let under = tintsMatch ? Color(1.0f, 1.0f, 1.0f, 1.0f) : shared;
					for (let tint in component.MemberTints)
						component.DrawTints.Add(.(tint.R * under.R, tint.G * under.G, tint.B * under.B, tint.A * under.A));
				}
				data.Tints = perInstance ? (hasMembers ? component.DrawTints.Ptr : component.LinearTints.Ptr) : null;
				data.InstanceCount = drawnCount;
				data.Version = component.ComposedVersion;
				data.Mesh = component.Mesh.Get;
				// The raw material view, refreshed from the refs every frame (as a mesh's), so a
				// late cook or a hot reload heals live; routed per submesh only with several.
				component.MaterialCache.Clear();
				for (int i < component.Materials.Count)
					component.MaterialCache.Add(component.Materials[i].Get);
				let primary = component.MaterialCache.IsEmpty ? null : component.MaterialCache[0];
				let multiMaterial = component.MaterialCache.Count > 1;
				data.Material = primary;
				data.SubmeshMaterials = multiMaterial ? component.MaterialCache.Ptr : null;
				data.SubmeshMaterialCount = multiMaterial ? (uint32)component.MaterialCache.Count : 0;
				data.Color = ToLinear(component.Color);
				// The merged bounds are what let the whole set cull and depth sort as one.
				data.WorldCenter = component.CachedCenter;
				data.WorldRadius = component.CachedRadius;
				data.EntityId = PackEntity(entity);
				data.Scene = scene.Serial;
				data.Category = RenderCategories.CategoryForMaterial(primary);
				data.CastShadows = component.CastShadows;
				data.SortBatchKey = SortKeys.BatchKey(
					Internal.UnsafeCastToPtr(component.Mesh.Get),
					Internal.UnsafeCastToPtr(primary));

				data.PosePool = component.PosePool;
				data.PreviousPosePool = component.PrevPosePool;
				data.PoseCount = component.PoseCount;
				data.PoseBoneCount = component.BoneCount;
				data.PoseAssignment = component.PoseAssignment;
				// The explicit indices are borrowed ONLY when the policy asks for them and the
				// list is the right length; otherwise null leaves the renderer on its hashed
				// default rather than reading a mismatched array.
				let explicitPoses = (component.PoseAssignment == .Explicit) && !hasMembers
					&& (component.PoseIndices.Count == component.Instances.Count);
				data.PoseIndices = explicitPoses ? component.PoseIndices.Ptr : null;
				// A clip per instance: the authored list when it matches the instances (else clip
				// nought), then each member's own.
				let authoredClips = component.InstanceClips.Count == component.Instances.Count;
				if (hasMembers)
				{
					component.DrawClips.Clear();
					for (int i < component.Instances.Count)
						component.DrawClips.Add(authoredClips ? component.InstanceClips[i] : 0);
					component.DrawClips.AddRange(component.MemberClips);
					data.InstanceClips = component.DrawClips.Ptr;
				}
				else
				{
					data.InstanceClips = authoredClips ? component.InstanceClips.Ptr : null;
				}
				data.PosesPerClip = component.PosesPerClip;

				// The renderer id stays nought, since the mesh renderer draws these too, and
				// the world matrix stays identity: the per instance transforms ride above.
			});
	}

	/// The view a sprite or decal draws with: the runtime override WINS, and otherwise the
	/// cooked product behind the reference. Null means there is nothing to draw yet.
	private static TextureViewHandle ResolveView(TextureViewHandle over, Ref<Texture> asset)
	{
		if (over.IsValid)
			return over;

		let product = asset.Get;
		return (product != null) ? product.View : TextureViewHandle.Invalid;
	}

	/// Fills the snapshot with one record per visible sprite. Serial, because sprites are few.
	///
	/// Stamps the sprite renderer's id so emission routes them there, and files them as
	/// transparent so they sort back to front alongside transparent meshes.
	public static void ExtractSpritesInto(Scene scene, ExtractedScene outScene,
		uint16 spriteRendererId)
	{
		let sprites = scene.GetSystem<SpriteComponentManager>();
		if (sprites == null)
			return;

		sprites.ForEach(scope (component, entity) =>
			{
				if (!scene.IsEffectivelyActive(entity) || !component.Visible)
					return;

				// An atlas frame when one is named; else the runtime view override, else the
				// cooked texture behind the reference.
				var quad = SpriteFrameQuad();
				quad.Size = component.Size;
				quad.Offset = SpriteFrameQuad.PivotOffset(component.Size, component.Pivot);
				quad.UvRect = component.UvRect;
				var view = TextureViewHandle.Invalid;
				var sampler = SamplerHandle.Invalid;
				let atlas = String.IsNullOrEmpty(component.Frame) ? null : component.Atlas.Get;
				let frame = (atlas != null) ? atlas.FindFrame(component.Frame) : null;
				if (frame != null)
				{
					let texture = atlas.Texture;
					if (texture != null)
					{
						view = texture.View;
						sampler = texture.Sampler;
					}
					quad = SpriteFrameQuad.Of(frame, atlas.SheetWidth, atlas.SheetHeight,
						atlas.PixelsPerUnit, component.Pivot, component.Size);
				}
				else if (component.Texture.IsValid)
				{
					view = component.Texture; // a raw view has no asset to say how it samples
				}
				else if (let texture = component.TextureAsset.Get)
				{
					view = texture.View;
					sampler = texture.Sampler;
				}
				// A ring or a swirl needs no picture: the renderer gives it white to sample.
				let distorts = component.Blend == .Distortion;
				let needsPicture = !distorts || (component.DistortionShape == .Texture);
				if (!view.IsValid && needsPicture)
					return;

				let data = outScene.Add<SpriteRenderData>();
				if (data == null)
					return;

				// A distortion draws offsets, not colour, in a category of its own. Otherwise drawn
				// after tonemap means world UI, which keeps the colours as authored.
				data.Category = distorts ? RenderCategories.Distortion
					: component.PostTonemap ? RenderCategories.WorldUI
					: RenderCategories.Transparent;
				data.RendererId = spriteRendererId;
				data.WorldCenter = TransformPoint(Float3(0, 0, 0), scene.GetWorldMatrix(entity));
				// Half the billboard's diagonal and its offset from the entity, for frustum
				// culling. The size is already in world units, since the sprite renderer sizes
				// the quad directly, so the entity's scale is deliberately not folded in.
				data.WorldRadius = 0.5f * Length(quad.Size) + Length(quad.Offset);
				data.Size = quad.Size;
				data.Offset = quad.Offset;
				data.UvRect = quad.UvRect;
				data.UvRotated = quad.Rotated;
				data.Tint = ToLinear(component.Tint);
				data.Orientation = (uint32)component.Orientation;
				data.Roll = component.Roll;
				data.Additive = component.Blend == .Additive;
				data.Distortion.Shape = component.DistortionShape;
				data.Distortion.Strength = component.DistortionStrength;
				data.Distortion.Scroll = component.DistortionScroll;
				data.Distortion.Radius = component.DistortionRadius;
				data.Distortion.Width = component.DistortionWidth;
				data.PostTonemap = component.PostTonemap;

				if (component.Orientation == .EntityOriented)
				{
					// The entity's own right and up span the quad. NORMALISED, so the size
					// alone sets the extent, which is the contract every other orientation
					// keeps.
					let world = scene.GetWorldMatrix(entity);
					data.AxisRight = Normalized(Float3(world.M[0][0], world.M[0][1], world.M[0][2]));
					data.AxisUp = Normalized(Float3(world.M[1][0], world.M[1][1], world.M[1][2]));
				}

				data.Texture = view;
				data.Sampler = sampler;
			});
	}

	/// Fills the snapshot's decal list. Serial, because decals are few.
	public static void ExtractDecalsInto(Scene scene, ExtractedScene outScene)
	{
		let decals = scene.GetSystem<DecalComponentManager>();
		if (decals == null)
			return;

		decals.ForEach(scope (component, entity) =>
			{
				if (!scene.IsEffectivelyActive(entity) || !component.Visible)
					return;

				let view = ResolveView(component.Texture, component.TextureAsset);
				if (!view.IsValid)
					return;

				var instance = DecalInstance();
				// The size is baked in as an EXTRA scale under the entity transform, in row
				// vector order, so the entity's rotation aims the projection axis while the
				// size sets the box extents.
				instance.World = Float4x4.Scale(component.Size) * scene.GetWorldMatrix(entity);
				instance.Color = ToLinear(component.Color);
				instance.FadeStart = component.FadeStart;
				instance.FadeEnd = component.FadeEnd;
				instance.Texture = view;
				outScene.AddDecal(instance);
			});
	}

	/// Whether a camera can draw into `texture`, which it does as a colour attachment: an imported
	/// image (sampled only) or a depth texture is refused, as every backend would refuse the pass.
	public static bool CanRenderInto(IDevice device, TextureHandle texture)
	{
		let desc = (device != null) ? device.Describe(texture) : null;
		return (desc != null) && desc.Usage.HasFlag(.RenderTarget) && !TextureFormats.IsDepthFormat(desc.Format);
	}

	/// The first unrenderable target is logged.
	private static bool sUnrenderableTargetLogged = false;

	/// The scene's target cameras due on frame `frameNumber`: effectively active, with a live
	/// target texture, and on their TargetInterval. Manager order, so a fixed set of target
	/// cameras keeps its view order (and so its per view history) from frame to frame.
	public static void CollectTargetCameras(Scene scene, uint64 frameNumber, List<TargetCameraView> outViews)
	{
		outViews.Clear();
		let cameras = scene.GetSystem<CameraComponentManager>();
		if (cameras == null)
			return;
		cameras.ForEach(scope [&] (component, entity) =>
			{
				let target = component.Target.Get;
				if ((target == null) || (!target.GpuTexture.IsValid) || !scene.IsEffectivelyActive(entity))
					return;
				if (!CanRenderInto(target.Device, target.GpuTexture))
				{
					if (!sUnrenderableTargetLogged)
					{
						GlobalLog(.Warning, "Render: camera '{}': its target is not a render texture, not drawn", scene.GetEntityName(entity));
						sUnrenderableTargetLogged = true;
					}
					return;
				}
				if ((frameNumber % Math.Max(component.TargetInterval, 1)) != 0)
					return; // the texture keeps the image it last drew
				let world = scene.GetWorldMatrix(entity);
				var view = TargetCameraView();
				view.Target = target;
				view.Camera.Camera.View = Inverse(world);
				view.Camera.Camera.Projection = component.MakeProjection((float)target.Width / (float)Math.Max(target.Height, 1));
				view.Camera.Camera.Position = TransformPoint(Float3(0, 0, 0), world);
				view.Camera.Camera.FarZ = component.ClipPlanes.FarZ;
				view.Camera.ClearColor = ToLinear(component.ClearColor);
				outViews.Add(view);
			});
	}

	/// Whether the view's camera blends what it draws after the tone map on encoded values. A
	/// host's own camera (`hostCamera`, an editor page's) takes the scene's primary camera's
	/// choice, so the page shows the blending the game does.
	public static bool CameraBlendsEncoded(Scene scene, EntityHandle camera, bool hostCamera)
	{
		let cameras = scene.GetSystem<CameraComponentManager>();
		if (cameras == null)
			return false;
		var chosen = camera;
		if (!chosen.IsAssigned && hostCamera)
		{
			var ignored = ViewCamera();
			ExtractPrimaryCamera(scene, ref ignored, null, 0.0f, &chosen);
		}
		if (!chosen.IsAssigned)
			return false;
		let component = cameras.Get(chosen);
		return (component != null) && (component.PostTonemapBlending == .Encoded);
	}

	/// Reads the scene's view camera: the one a claim on the view names (a sequence's camera cut),
	/// else the primary camera. False when there is none.
	///
	/// The view is the INVERSE of the entity's world matrix, and the projection comes from the
	/// component's own fields, with `aspect`, when given, for the shape the view draws into.
	/// `outEntity`, when given, receives the camera's entity (left as is when there is none).
	public static bool ExtractPrimaryCamera(Scene scene, ref ViewCamera outCamera,
		Color* outClear = null, float aspect = 0.0f, EntityHandle* outEntity = null)
	{
		let cameras = scene.GetSystem<CameraComponentManager>();
		if (cameras == null)
			return false;

		CameraComponent* chosen = null;
		var picked = EntityHandle.Invalid;

		// A claim on the view (a sequence's camera cut) comes before the primary camera, when it
		// names a camera that can be the view.
		let claimed = cameras.ClaimedView;
		if (claimed.IsAssigned && scene.IsValid(claimed) && scene.IsEffectivelyActive(claimed))
		{
			let component = cameras.Get(claimed);
			if ((component != null) && !component.HasTarget)
			{
				chosen = component;
				picked = claimed;
			}
		}

		if (chosen == null)
		{
			cameras.ForEach(scope [&] (component, entity) =>
				{
					// An INACTIVE primary is skipped, so the choice falls through to the next one
					// rather than the scene losing its camera.
					// So is one with a target, which draws into its texture.
					if ((chosen != null) || !component.Primary || component.HasTarget || !scene.IsEffectivelyActive(entity))
						return;
					chosen = component;
					picked = entity;
				});
		}
		if (chosen == null)
			return false;

		let world = scene.GetWorldMatrix(picked);
		outCamera = ViewCamera();
		outCamera.View = Inverse(world);
		// The shape of what the view draws into, when the caller knows it; the authored aspect
		// only stands in when it does not.
		outCamera.Projection = chosen.MakeProjection((aspect > 0.0f) ? aspect : chosen.Aspect);
		outCamera.Position = TransformPoint(Float3(0, 0, 0), world);
		outCamera.FarZ = chosen.ClipPlanes.FarZ;
		if (outClear != null)
			*outClear = ToLinear(chosen.ClearColor);
		if (outEntity != null)
			*outEntity = picked;
		return true;
	}

	/// Packs every enabled light into the snapshot as a shading input.
	///
	/// The FIRST enabled directional light that casts becomes the scene's shadow caster; its
	/// cascades are fitted to the camera later, when the frame is built.
	/// A light component at `world` as the renderer lights with it: position, forward, linear
	/// colour, cone cosines. The shadow fields stay unset; extraction assigns those. LightAt
	/// builds its lights the same way, so the two cannot drift.
	public static GpuLight MakeGpuLight(in LightComponent component, Float4x4 world)
	{
		var light = GpuLight();
		light.PositionWS = TransformPoint(Float3(0, 0, 0), world);
		// Forward is -Z, which is the third basis row negated under the row vector convention.
		light.DirectionWS = Normalized(Float3(-world.M[2][0], -world.M[2][1], -world.M[2][2]));
		// Authored values are not trusted: a negative range, a negative intensity or an inner cone
		// wider than the outer one shade nonsense (the spot falloff divides by inner - outer).
		light.Range = Math.Max(component.Range, 0.0f);
		let lightColor = ToLinear(component.Color);
		light.Color = .(lightColor.R, lightColor.G, lightColor.B);
		light.Intensity = Math.Max(component.Intensity, 0.0f);
		light.Type = (float)(uint32)component.Type;
		let outer = Math.Clamp(component.OuterAngle, 0.0f, Math.PI_f * 0.5f);
		light.InnerCos = Math.Cos(Math.Clamp(component.InnerAngle, 0.0f, outer));
		light.OuterCos = Math.Cos(outer);
		light.ShadowStrength = component.ShadowStrength;
		return light;
	}

	/// How far a ray looks for what stands between a point and a directional light (the sun or
	/// the moon): past any level, so only what is really overhead shades it.
	private const float cDirectionalOcclusionReach = 1000.0f;
	/// A ray toward a local light stops this short of it, so the lamp's own glass or holder,
	/// when it has a collider, does not count as standing in its way.
	private const float cLightClearance = 0.05f;

	/// How much light reaches `position` (linear RGB, the units lights are authored in): every
	/// enabled light with the renderer's own range falloff and spot cone, plus the ambient. A
	/// light that casts shadows is stopped by what stands between, by its shadow strength (a ray
	/// through the scene's solid surfaces among the collision groups in `groupMask`, so render
	/// does not depend on physics); one without shadows shines through walls, as it does on
	/// screen. The light a surface facing each light would get, before its colour and angle: a
	/// CPU estimate of the shading for a light meter or a guard's eye, not a read of the frame
	/// (the sky's image based light is not in it). Ask from a point off any surface: a ray that
	/// starts inside a wall is stopped by it.
	public static Float3 LightAt(Scene scene, Float3 position, uint32 groupMask = 0xFFFFFFFF)
	{
		var total = Float3(0.0f, 0.0f, 0.0f);
		if (scene == null)
			return total;
		if (let environment = scene.GetSystem<EnvironmentSystem>())
		{
			// As ExtractEnvironmentInto reads it.
			let settings = environment.Effective;
			total = Linear3(settings.AmbientColor) * settings.AmbientIntensity;
		}
		let lights = scene.GetSystem<LightComponentManager>();
		if (lights == null)
			return total;

		// The scene's solid surfaces (physics), if any.
		ISceneRayQuery rays = null;
		for (let system in scene.Systems)
		{
			if (rays == null)
				rays = system.AsRayQuery;
		}

		lights.ForEach(scope [&] (component, entity) =>
			{
				if (!scene.IsEffectivelyActive(entity) || !component.Enabled)
					return;
				let light = MakeGpuLight(*component, scene.GetWorldMatrix(entity));
				let falloff = light.FalloffAt(position);
				if (falloff <= 0.0f)
					return;
				var lit = 1.0f;
				// Only a light that casts shadows is stopped by a wall: one that does not
				// lights through it on screen too, and the answer follows what the player sees.
				if (component.CastsShadows && (rays != null))
				{
					var direction = -light.DirectionWS;
					var reach = cDirectionalOcclusionReach;
					if (component.Type != .Directional)
					{
						let toLight = light.PositionWS - position;
						let distance = Length(toLight);
						direction = toLight / Math.Max(distance, 1e-4f);
						reach = distance - cLightClearance;
					}
					// The shader lerps toward lit by the shadow's strength.
					if ((reach > 0.0f) && rays.CastRay(position, direction, reach, groupMask, ?))
						lit = 1.0f - component.ShadowStrength;
				}
				total += light.Color * (light.Intensity * falloff * lit);
			});
		return total;
	}

	/// A spot or point light asking for a shadow while the atlas tiles are shared out.
	private struct ShadowCandidate
	{
		/// Its index among the scene's extracted lights.
		public int Light = 0;
		public LocalShadowCaster Caster = .();
		/// A spot takes one tile, a point six (its cube faces).
		public uint32 Tiles = 1;
		/// The view's distance to the light's reach, nought inside it.
		public float Nearness = 0.0f;
		/// The view's distance to the light itself, which breaks ties.
		public float Distance = 0.0f;
		public bool Chosen = false;

		public this() {}
	}

	/// Whether every field a shader reads of `light` is a number: one NaN (an intensity typed in, a
	/// position from a NaN transform) reaches every pixel the light touches, and through the
	/// clustered and shadow passes the whole frame.
	private static bool IsLightFinite(GpuLight light)
	{
		bool Finite3(Float3 v) => v.X.IsFinite && v.Y.IsFinite && v.Z.IsFinite;
		return Finite3(light.PositionWS) && light.Range.IsFinite && Finite3(light.Color) && light.Intensity.IsFinite
			&& Finite3(light.DirectionWS) && light.InnerCos.IsFinite && light.OuterCos.IsFinite;
	}

	public static void ExtractLightsInto(Scene scene, ExtractedScene outScene)
	{
		let lights = scene.GetSystem<LightComponentManager>();
		if (lights == null)
			return;

		let found = scope List<GpuLight>();
		let candidates = scope List<ShadowCandidate>();
		var haveShadow = false;

		lights.ForEach(scope [&] (component, entity) =>
			{
				if (!scene.IsEffectivelyActive(entity) || !component.Enabled)
					return;

				var light = MakeGpuLight(*component, scene.GetWorldMatrix(entity));
				if (!IsLightFinite(light))
					return; // draws nothing rather than NaN-ing the frame

				if (!haveShadow && component.CastsShadows && (component.Type == .Directional))
				{
					haveShadow = true;
					// Marks this light as shadowed for the forward shader.
					light.ShadowIndex = 0.0f;
					var directional = DirectionalShadow();
					directional.Direction = light.DirectionWS;
					directional.Valid = true;
					// The light's own shadow controls ride with it to the cascades.
					directional.NormalBias = component.ShadowNormalBias;
					directional.DepthBias = ShadowBiasDefaults.DepthBias * component.ShadowDepthBiasScale;
					directional.Strength = component.ShadowStrength;
					outScene.SetDirectionalShadow(directional);
				}

				if (component.CastsShadows && ((component.Type == .Spot) || (component.Type == .Point)))
				{
					var candidate = ShadowCandidate();
					candidate.Light = found.Count;
					candidate.Tiles = (component.Type == .Point) ? 6u : 1u;
					candidate.Caster.Type = (uint32)component.Type;
					candidate.Caster.PositionWS = light.PositionWS;
					candidate.Caster.DirectionWS = light.DirectionWS;
					candidate.Caster.Range = component.Range;
					candidate.Caster.OuterAngle = component.OuterAngle;
					candidate.Caster.IsStatic = (component.ShadowUpdate == .Static);
					candidate.Caster.NormalBias = component.ShadowNormalBias;
					candidate.Caster.DepthBias = ShadowBiasDefaults.LocalDepthBias * component.ShadowDepthBiasScale;
					if (outScene.HasViewOrigin)
					{
						candidate.Distance = Length(light.PositionWS - outScene.ViewOrigin);
						candidate.Nearness = Math.Max(0.0f, candidate.Distance - component.Range);
					}
					candidates.Add(candidate);
				}

				found.Add(light);
			});

		// Local (spot and point) shadows share an atlas of MaxLocalShadowTiles a layer, the
		// realtime and the static layer each their own. More lights may ask than fit, so they
		// are chosen by how near the view is to each one's reach, nearest first (the order they
		// came in breaks ties, and is all there is without a view): a light far off gives its
		// tiles to one beside the camera. A light that does not fit is unshadowed, and a smaller
		// one later in the ranking may still fit.
		let ranked = scope List<int>();
		for (int i < candidates.Count)
			ranked.Add(i);
		ranked.Sort(scope (a, b) =>
			{
				let x = candidates[a];
				let y = candidates[b];
				if (x.Nearness != y.Nearness)
					return x.Nearness <=> y.Nearness;
				if (x.Distance != y.Distance)
					return x.Distance <=> y.Distance;
				return a <=> b; // a stable ranking: the order they came in
			});
		var realtimeTiles = 0u;
		var staticTiles = 0u;
		for (let i in ranked)
		{
			var candidate = ref candidates[i];
			let layerTiles = candidate.Caster.IsStatic ? staticTiles : realtimeTiles;
			if (layerTiles + candidate.Tiles <= RenderLimits.MaxLocalShadowTiles)
			{
				candidate.Chosen = true;
				if (candidate.Caster.IsStatic)
					staticTiles += candidate.Tiles;
				else
					realtimeTiles += candidate.Tiles;
			}
		}

		// The chosen register in the order they came in, not the ranking's: tiles follow that
		// order, so moving the camera reshuffles nothing (the static layer's cached tiles stay
		// valid) until the chosen set itself changes. Each one's shadow index is its BASE entry
		// into the local shadow buffer; the shadow system builds the matrices at frame time.
		var flatEntries = 0u;
		for (let candidate in candidates)
		{
			if (!candidate.Chosen)
				continue;
			found[candidate.Light].ShadowIndex = (float)flatEntries;
			outScene.AddLocalShadowCaster(candidate.Caster);
			flatEntries += candidate.Tiles;
		}
		for (let light in found)
			outScene.AddLight(light);
	}

	/// Reads the scene's environment into the snapshot.
	///
	/// A scene with no environment system keeps the snapshot's own dim default, which is what
	/// makes a bare scene still visible rather than black.
	public static void ExtractEnvironmentInto(Scene scene, ExtractedScene outScene)
	{
		let system = scene.GetSystem<EnvironmentSystem>();
		if (system == null)
			return;

		// The scene's own clock, which is what the WIND sway reads.
		outScene.SetTime(system.TimeSeconds, system.PrevTimeSeconds);

		let settings = system.Effective; // the scene's values, or its profile's
		// The environment's colours are authored sRGB, like every colour; the sky and ambient
		// snapshots carry them decoded. The flat fill is premultiplied here, so the snapshot
		// carries one colour rather than a colour and a scale that every reader has to remember
		// to combine.
		outScene.SetAmbient(Linear3(settings.AmbientColor) * settings.AmbientIntensity);

		var sky = SkySnapshot();
		sky.Mode = settings.SkyMode;
		sky.Intensity = settings.SkyIntensity;
		sky.BackgroundIntensity = settings.SkyBackgroundIntensity;
		sky.Rotation = settings.SkyRotation;
		sky.Horizon = Linear3(settings.SkyHorizon);
		sky.Zenith = Linear3(settings.SkyZenith);
		sky.Ground = Linear3(settings.SkyGround);
		sky.SunIntensity = settings.SunIntensity;
		sky.SunAngularSize = settings.SunAngularSize;
		sky.Turbidity = settings.Turbidity;
		sky.IblDiffuseIntensity = settings.IblDiffuseIntensity;
		sky.IblSpecularIntensity = settings.IblSpecularIntensity;
		// The sun's shadow reach rides the snapshot to the view's cascades.
		outScene.SetShadowSettings(.(settings.ShadowDistance, settings.ShadowCascadeSplit, settings.ShadowFadeDistance));

		// The resolved product, for the textured modes. The uid is what the lighting watches:
		// it rebuilds its environment products when the texture swaps, whether that was a pick
		// or a hot reload.
		if (let skyTexture = settings.SkyTexture.Get)
		{
			sky.Texture = skyTexture.View;
			sky.TextureUid = skyTexture.Uid;
			sky.TextureIsCube = skyTexture.IsCube;
		}

		outScene.SetSky(sky);
	}

	/// Reads the scene's reflection probes into the snapshot, capped at what the renderer can
	/// bind. The probe system captures and prefilters them at frame time.
	public static void ExtractReflectionProbesInto(Scene scene, ExtractedScene outScene)
	{
		let probes = scene.GetSystem<ReflectionProbeComponentManager>();
		if (probes == null)
			return;

		var count = 0u;
		probes.ForEach(scope [&] (component, entity) =>
			{
				if (!scene.IsEffectivelyActive(entity) || !component.Enabled
					|| (count >= RenderLimits.MaxReflectionProbes))
					return;

				let world = scene.GetWorldMatrix(entity);
				var probe = ReflectionProbe();
				probe.Key = PersistentKey(scene, entity);
				probe.Center = TransformPoint(Float3(0, 0, 0), world);
				probe.HalfExtents = component.HalfExtents;
				probe.BlendDistance = component.BlendDistance;
				probe.Intensity = component.Intensity;
				probe.Priority = component.Priority;
				probe.Update = component.Update;
				probe.Parallax = component.Parallax;
				probe.CaptureRequest = component.CaptureRequests;
				outScene.AddReflectionProbe(probe);
				count++;
			});
	}
}
