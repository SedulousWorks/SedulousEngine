using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Resource;

namespace Sedulous.Physics.Resource;

/// Builds a cooked collision shape into what a collider binds.
///
/// PURELY CPU: the geometry and the cache are handed to the world as they are, and only built
/// into a shape when a body is created from them, so nothing here touches the backend at all.
class CollisionShapeFactory : IResourceFactory
{
	public uint64 ProductTypeId => ResourceManager.ProductTypeIdOf<CollisionShape>();
	public Type CookedType => typeof(CollisionShapeSource);

	public bool SupportsAsync => true;

	public Object Create(ResourceManager manager, Instance instance) => BuildFrom(instance);

	public Object DecodeStage(Instance instance) => BuildFrom(instance);

	public Object FinalizeStage(ResourceManager manager, Object decoded) => decoded;

	private Object BuildFrom(Instance instance)
	{
		let stored = instance.ReadObject();
		if (stored == null)
			return null;

		let source = stored as CollisionShapeSource;
		if (source == null)
		{
			delete stored;
			return null;
		}
		defer delete source;

		let shape = new CollisionShape();
		let geometry = shape.Geometry;
		geometry.Convex = source.Convex;
		// The points are stored flat and read back in threes; a trailing partial point is dropped
		// rather than read past.
		let pointCount = source.Points.Count / 3;
		for (int v < pointCount)
			geometry.Points.Add(.(source.Points[v * 3 + 0], source.Points[v * 3 + 1], source.Points[v * 3 + 2]));
		geometry.Indices.Set(source.Indices);
		geometry.TriangleSlots.Set(source.TriangleSlots);
		shape.CacheBackend.Set(source.CacheBackend);
		shape.Cache.Set(source.Cache);
		geometry.Triangles(shape.Outline);

		return shape;
	}
}
