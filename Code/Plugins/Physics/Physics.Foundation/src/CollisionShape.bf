using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Physics;

namespace Sedulous.Physics.Resource;

/// The runtime product a collider binds, which hands its geometry, and its cache when the world's
/// backend made it, to the world as a cooked shape.
class CollisionShape
{
	public ShapeGeometry Geometry = new .() ~ delete _;
	public String CacheBackend = new .() ~ delete _;
	public List<uint8> Cache = new .() ~ delete _;

	/// The geometry's triangles, three vertices each: what the gizmo, the page and the thumbnail
	/// draw.
	public List<Float3> Outline = new .() ~ delete _;

	public bool Convex => Geometry.Convex;

	/// Takes a cook's result, its outline included (a shape cooked in place, with no content
	/// database).
	public void Assign(CookedShape cooked)
	{
		Geometry.CopyFrom(cooked.Geometry);
		CacheBackend.Set(cooked.CacheBackend);
		Cache.Set(cooked.Cache);
		Outline.Clear();
		Geometry.Triangles(Outline);
	}

	/// The cache when `backend` made it, else empty (the world builds from the geometry).
	/// BORROWED: the shape lives as long as the resource does, and a body reads it only while it
	/// is being created.
	public Span<uint8> CacheFor(StringView backend)
	{
		if (Cache.IsEmpty || (CacheBackend != backend))
			return default;
		return Cache;
	}
}
