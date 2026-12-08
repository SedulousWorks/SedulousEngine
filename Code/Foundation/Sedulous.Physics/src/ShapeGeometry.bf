using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Physics;

/// A cooked shape's geometry, in no backend's terms: the truth every backend builds its shape
/// from. A convex hull is its corner points with its faces as triangles over them; a triangle mesh
/// is its vertices, its triangles and a material slot per triangle.
class ShapeGeometry
{
	public bool Convex = false;
	public List<Float3> Points = new .() ~ delete _;
	/// Three per triangle, counter-clockwise seen from outside.
	public List<uint32> Indices = new .() ~ delete _;
	/// A mesh's material slot per triangle (empty: all nought); a hull has none.
	public List<uint32> TriangleSlots = new .() ~ delete _;

	public void Clear()
	{
		Convex = false;
		Points.Clear();
		Indices.Clear();
		TriangleSlots.Clear();
	}

	public void CopyFrom(ShapeGeometry other)
	{
		Convex = other.Convex;
		Points.Set(other.Points);
		Indices.Set(other.Indices);
		TriangleSlots.Set(other.TriangleSlots);
	}

	/// The geometry as a body description carries it: spans over these lists, which must outlive
	/// the view.
	public ShapeGeometryView View => .(Convex, Points, Indices, TriangleSlots);

	/// The triangles, three positions each, appended: what an outline or a thumbnail draws.
	public void Triangles(List<Float3> outTriangles) => View.Triangles(outTriangles);
}

/// A ShapeGeometry as a body description carries it: spans over lists the caller keeps.
struct ShapeGeometryView
{
	public bool Convex = false;
	public Span<Float3> Points = default;
	public Span<uint32> Indices = default;
	public Span<uint32> TriangleSlots = default;

	public this() {}

	public this(bool convex, Span<Float3> points, Span<uint32> indices, Span<uint32> triangleSlots)
	{
		Convex = convex;
		Points = points;
		Indices = indices;
		TriangleSlots = triangleSlots;
	}

	/// The triangles, three positions each, appended; an index past the points reads as the
	/// origin.
	public void Triangles(List<Float3> outTriangles)
	{
		for (int i = 0; i + 2 < Indices.Length; i += 3)
		{
			for (int v < 3)
			{
				let index = Indices[i + v];
				outTriangles.Add((index < (uint32)Points.Length) ? Points[index] : .(0, 0, 0));
			}
		}
	}
}

/// What a cook makes: the geometry, and the backend's prepared form of it (Jolt's saved shape),
/// which loads faster than building from the geometry. CacheBackend names the backend that made
/// the cache.
class CookedShape
{
	public ShapeGeometry Geometry = new .() ~ delete _;
	public String CacheBackend = new .() ~ delete _;
	public List<uint8> Cache = new .() ~ delete _;

	public void Clear()
	{
		Geometry.Clear();
		CacheBackend.Clear();
		Cache.Clear();
	}
}

/// The backend this library builds its worlds on.
static class PhysicsBackend
{
	/// Its id ("jolt"), as a cooked shape's CacheBackend names it.
	public const String Id = "jolt";
}
