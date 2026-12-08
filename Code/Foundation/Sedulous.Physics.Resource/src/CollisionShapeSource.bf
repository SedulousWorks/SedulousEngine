using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Physics;

namespace Sedulous.Physics.Resource;

/// The cooked record for a collision shape: the geometry (the truth, in no backend's terms) and
/// one backend's prepared form of it as a cache. Points are flat floats, three per point; the
/// indices are three per triangle (a hull's faces, or the mesh).
[Serializable]
class CollisionShapeSource
{
	/// A hull, which may be dynamic, rather than a triangle mesh.
	public bool Convex = false;
	public List<float> Points = new .() ~ delete _;
	public List<uint32> Indices = new .() ~ delete _;
	/// A mesh's material slot per triangle (empty: all nought).
	public List<uint32> TriangleSlots = new .() ~ delete _;
	/// The backend that made Cache ("jolt"); empty: none.
	public String CacheBackend = new .() ~ delete _;
	/// That backend's binary shape state.
	public List<uint8> Cache = new .() ~ delete _;

	/// Takes a cook's result.
	public void Assign(CookedShape cooked)
	{
		let geometry = cooked.Geometry;
		Convex = geometry.Convex;
		Points.Clear();
		for (let p in geometry.Points)
		{
			Points.Add(p.X);
			Points.Add(p.Y);
			Points.Add(p.Z);
		}
		Indices.Set(geometry.Indices);
		TriangleSlots.Set(geometry.TriangleSlots);
		CacheBackend.Set(cooked.CacheBackend);
		Cache.Set(cooked.Cache);
	}
}
