using System;
using Sedulous.Geometry;
using Sedulous.Materials;

namespace Sedulous.Render;

/// A MeshScene batch, as a frame reads it: what it draws with, and the slots its members hold,
/// at `FirstSlot` and on (`MemberCount` of them, inside `Capacity`).
struct MeshBatchView
{
	public StaticMesh Mesh = null;
	/// The batch's own list: good until the batch changes.
	public Span<Material> Materials = .();
	public uint16 Category = RenderCategories.Opaque;
	public bool Skinned = false;
	/// Its members fade (the dithered forward), each by its own amount.
	public bool Faded = false;
	/// An object with overrides, drawn alone.
	public bool Alone = false;
	public uint32 FirstSlot = 0;
	public uint32 MemberCount = 0;
	public uint32 Capacity = 0;

	public this() {}

	public this(StaticMesh mesh, Span<Material> materials, uint16 category, bool skinned, bool faded, bool alone,
		uint32 firstSlot, uint32 memberCount, uint32 capacity)
	{
		Mesh = mesh;
		Materials = materials;
		Category = category;
		Skinned = skinned;
		Faded = faded;
		Alone = alone;
		FirstSlot = firstSlot;
		MemberCount = memberCount;
		Capacity = capacity;
	}
}
