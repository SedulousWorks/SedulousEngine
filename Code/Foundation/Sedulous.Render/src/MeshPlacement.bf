using System;
using Sedulous.Core;

namespace Sedulous.Render;

/// One object's new place, for MeshScene.SetTransforms.
struct MeshPlacement
{
	public MeshObjectHandle Object = .();
	public Float4x4 World = .Identity();
	public AABB LocalBounds = .();

	public this() {}

	public this(MeshObjectHandle object, Float4x4 world, AABB localBounds)
	{
		Object = object;
		World = world;
		LocalBounds = localBounds;
	}
}
