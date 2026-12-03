using System;

namespace Sedulous.Render;

/// An object in a MeshScene: its index and the generation it was made in, so a handle kept past
/// its object's removal reads as gone, never as the object that took its index.
struct MeshObjectHandle : IHashable
{
	public const uint32 cNone = 0xFFFFFFFF;

	public uint32 Index = cNone;
	public uint32 Generation = 0;

	public this() {}

	public this(uint32 index, uint32 generation)
	{
		Index = index;
		Generation = generation;
	}

	/// Whether the scene ever gave it out: an Add refused returns one unassigned. NOT whether its
	/// object is still there, which is MeshScene.IsValid's question.
	public bool IsAssigned => Index != cNone;

	[Commutable]
	public static bool operator==(MeshObjectHandle a, MeshObjectHandle b)
		=> (a.Index == b.Index) && (a.Generation == b.Generation);

	public int GetHashCode() => (int)(((uint64)Generation << 32) | Index);
}
