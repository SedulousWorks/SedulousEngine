using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;

namespace Sedulous.Render;

/// One mesh draw: a mesh and a material at a world transform.
///
/// Every pointer here is BORROWED for the frame; the producer keeps the resources alive.
class MeshRenderData : RenderData
{
	/// Subclasses inherit the stamp, which is what makes a MultiMeshRenderData answer Mesh too.
	public this()
	{
		Kind = .Mesh;
	}

	public Float4x4 World = .Identity();
	/// A per instance tint.
	public Color Color = .(1.0f, 1.0f, 1.0f, 1.0f);
	/// A slot no record holds yet.
	public const uint32 cNoInstanceSlot = 0xFFFFFFFF;
	/// Its record's slot in the mesh renderer's instance table, which the renderer sets each
	/// frame before any pass resolves it; cNoInstanceSlot until then.
	public uint32 InstanceSlot = cNoInstanceSlot;
	/// The screen door fade, nought (solid) to one (gone). A faded mesh draws in the Masked
	/// category (out of the depth prepass, whose depth would hide what shows through it) with
	/// the DITHER variant, its fade riding the instance's MeshDrawOffsets.Fade or, drawn alone,
	/// the object block. Shadows ignore it.
	public float Fade = 0.0f;

	public StaticMesh Mesh = null;
	public Material Material = null;

	/// Optional per submesh materials, indexed by each submesh's material index. When they
	/// are here each submesh draws with its own; otherwise the one material covers the mesh.
	public Material* SubmeshMaterials = null;
	public uint32 SubmeshMaterialCount = 0;

	/// Whether `other` draws with the same per submesh materials (an instanced run draws every
	/// instance with its head's).
	public bool SameSubmeshMaterials(MeshRenderData other)
	{
		if (SubmeshMaterialCount != other.SubmeshMaterialCount)
			return false;
		for (uint32 i < SubmeshMaterialCount)
		{
			if (SubmeshMaterials[i] !== other.SubmeshMaterials[i])
				return false;
		}
		return true;
	}
	/// A multi material mesh whose slots draw in different categories (a pane's glass blended,
	/// its frame opaque) comes as one item per category: this item draws only the submeshes
	/// whose material is in its Category (RenderCategories.MeshSlotCategory).
	public bool CategorySlots = false;

	/// Material properties set for this mesh alone, borrowed from its owner for the frame, and
	/// their version, which changes whenever they do. A mesh with any draws alone (it never
	/// batches), with an instance of its own for each slot it overrides; the depth and shadow
	/// passes use the shared material. A name may be an effect group's, `Effect.Property`
	/// (`Wind.Strength`): it changes how an active effect moves the visible mesh, its shadow and
	/// pick following the shared material.
	public MaterialPropertyOverride* Overrides = null;
	public uint32 OverrideCount = 0;
	public uint32 OverrideVersion = 0;

	/// GPU skinning: the per bone matrices, borrowed for the frame from an animation player.
	/// With these and a skinned mesh the renderer uploads them and draws the skinned
	/// permutation; without them the mesh draws in its bind pose.
	public Float4x4* BoneMatrices = null;
	/// Last frame's, for motion vectors. Null reuses the current ones, which is a pose that
	/// did not move.
	public Float4x4* PreviousBoneMatrices = null;
	public uint32 BoneCount = 0;
	/// Where the renderer put this item's palette in its bone pool this frame (current, then
	/// previous), written once per frame by the mesh renderer's skinning upload so the passes
	/// read it here, not from a map per instance per pass. `BoneSlotted` is false for an item the
	/// pool could not take (it draws in its bind pose) and for every item before the upload.
	public uint32 BoneBase = 0;
	public uint32 PrevBoneBase = 0;
	public bool BoneSlotted = false;

	/// The level of detail knobs, copied from the component at extraction. The SELECTION is
	/// per view, since extraction is one snapshot shared by every view.
	public float LodBias = 0.0f;
	/// Minus one is automatic.
	public int32 ForceLod = -1;

	/// True when this is really an instanced SET. The resolve loop sees mesh data and
	/// branches on this rather than asking what type it is.
	public bool MultiMesh = false;

	/// Takes every field of `other`, the render data's own with them: another item of the same
	/// mesh (RenderExtract.SplitMeshByCategory).
	public void CopyFrom(MeshRenderData other)
	{
		Category = other.Category;
		RendererId = other.RendererId;
		Kind = other.Kind;
		WorldCenter = other.WorldCenter;
		WorldRadius = other.WorldRadius;
		WorldBounds = other.WorldBounds;
		SortBatchKey = other.SortBatchKey;
		CastShadows = other.CastShadows;
		EntityId = other.EntityId;
		World = other.World;
		Color = other.Color;
		InstanceSlot = other.InstanceSlot;
		Fade = other.Fade;
		Mesh = other.Mesh;
		Material = other.Material;
		SubmeshMaterials = other.SubmeshMaterials;
		SubmeshMaterialCount = other.SubmeshMaterialCount;
		CategorySlots = other.CategorySlots;
		Overrides = other.Overrides;
		OverrideCount = other.OverrideCount;
		OverrideVersion = other.OverrideVersion;
		BoneMatrices = other.BoneMatrices;
		PreviousBoneMatrices = other.PreviousBoneMatrices;
		BoneCount = other.BoneCount;
		BoneBase = other.BoneBase;
		PrevBoneBase = other.PrevBoneBase;
		BoneSlotted = other.BoneSlotted;
		LodBias = other.LodBias;
		ForceLod = other.ForceLod;
		MultiMesh = other.MultiMesh;
	}
}
