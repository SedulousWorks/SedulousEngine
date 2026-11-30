using Sedulous.Core;

namespace Sedulous.Physics;

struct JointTag
{
}

/// A joint the world made: stale once destroyed, so a kept copy never names the next joint in its
/// slot.
typealias JointId = Handle<JointTag>;
