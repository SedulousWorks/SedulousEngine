using System;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;

namespace Sedulous.Render;

/// What a MeshScene object draws, apart from where: what its batch is chosen by, and what each
/// instance carries.
///
/// The mesh and the materials are BORROWED: the scene's batch keeps its own list of the
/// materials, so the span need only last the call, but the mesh and every material must outlive
/// the objects that draw with them. The overrides need only last the call too: the scene keeps a
/// copy of its own, names and all.
struct MeshObjectDescription
{
	public StaticMesh Mesh = null;
	/// Its material per slot (SubMesh.MaterialIndex), at least one.
	public Span<Material> Materials = .();
	public uint16 Category = RenderCategories.Opaque;
	public bool Skinned = false;
	public bool CastShadows = true;
	/// Material properties of its own (borrowed for the call: the scene keeps a copy), and their
	/// version: it draws alone, a batch of one, with material instances of its own, kept by
	/// `Scene` (the scene's serial) and `EntityId`.
	public Span<MaterialPropertyOverride> Overrides = .();
	public uint32 OverrideVersion = 0;
	public uint64 Scene = 0;
	/// Linear.
	public Color Color = .(1.0f, 1.0f, 1.0f, 1.0f);
	public float Fade = 0.0f;
	public float LodBias = 0.0f;
	/// Minus one is automatic.
	public int32 ForceLod = -1;
	public uint64 EntityId = 0;

	public this() {}
}
