using Sedulous.Core;

namespace Sedulous.Physics;

struct CharacterTag
{
}

/// A character controller the world made: stale once destroyed, as a joint's.
typealias CharacterId = Handle<CharacterTag>;
