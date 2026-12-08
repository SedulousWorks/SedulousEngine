using System;

namespace Sedulous.Physics;

/// A handle to a body the world made. Opaque: only the backend that made it reads its bits (Jolt
/// keeps its index and sequence number in the low 32, so a stale handle does not address whatever
/// took the slot: the sequence half moves on).
struct BodyId
{
	public const uint64 Invalid = uint64.MaxValue;

	public uint64 Value = Invalid;

	public this() {}
	public this(uint64 value) { Value = value; }

	public bool IsValid => Value != Invalid;

	[Commutable]
	public static bool operator==(BodyId a, BodyId b) => a.Value == b.Value;
}
