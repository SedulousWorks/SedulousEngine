using System;
using Sedulous.Core;

namespace Sedulous.Audio;

struct VoiceTag
{
}

/// A voice the engine plays: stale once it stops or is stolen, so a kept copy never reaches the
/// voice that took its place in the fixed pool.
///
/// The engine names its voices with a Core handle (Handle<VoiceTag>) and hands out this copy of
/// it, which scripts can hold: the same index and generation, and invalid when the generation is
/// nought, as a Core handle is.
[Scriptable(.AllPublic)]
struct VoiceHandle
{
	public uint32 Index = Handle<VoiceTag>.cInvalidIndex;
	public uint32 Generation = 0;

	public this() {}

	public this(uint32 index, uint32 generation)
	{
		Index = index;
		Generation = generation;
	}

	public bool IsValid => Generation != 0;

	/// [Commutable] so Beef derives the inequality from this one declaration; without it
	/// every use of it warns, and a warning costs the whole incremental build.
	[Commutable]
	public static bool operator==(VoiceHandle a, VoiceHandle b) =>
		(a.Index == b.Index) && (a.Generation == b.Generation);
}
