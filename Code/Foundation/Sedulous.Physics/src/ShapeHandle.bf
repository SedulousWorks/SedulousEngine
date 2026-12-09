using Sedulous.Core;

namespace Sedulous.Physics;

struct ShapeTag
{
}

/// A shape a world prepared once from a cooked shape's data (IPhysicsWorld.CreateShape), for any
/// number of bodies to use: stale once destroyed, as a joint's.
typealias ShapeHandle = Handle<ShapeTag>;
