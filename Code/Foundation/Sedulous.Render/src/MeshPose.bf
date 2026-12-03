using System;
using Sedulous.Core;

namespace Sedulous.Render;

/// A MeshScene object's pose this frame: its palette and last frame's (BORROWED from its animator
/// for the frame, as an item's are; null previous reuses the current), and how many bones each
/// holds.
struct MeshPose
{
	public Float4x4* Current = null;
	public Float4x4* Previous = null;
	public uint32 BoneCount = 0;

	public this() {}

	public this(Float4x4* current, Float4x4* previous, uint32 boneCount)
	{
		Current = current;
		Previous = previous;
		BoneCount = boneCount;
	}
}
