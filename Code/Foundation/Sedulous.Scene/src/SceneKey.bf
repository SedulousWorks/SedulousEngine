using System;

namespace Sedulous.Scene;

/// A scene's identity as a value: what a render view, an overlay view and an input binding
/// compare to tell scenes apart, never reaching the scene. It is the scene's Serial, which no
/// other scene in the process has had, so a key kept past its scene matches no scene made
/// since, where an address could have been reused. The zero key names no scene.
struct SceneKey : IHashable
{
	public uint64 Serial = 0;

	public this() {}

	public this(uint64 serial)
	{
		Serial = serial;
	}

	/// Whether this key names a scene (not whether that scene still exists).
	public bool IsAssigned => Serial != 0;

	[Commutable]
	public static bool operator==(SceneKey a, SceneKey b) => a.Serial == b.Serial;

	public int GetHashCode() => (int)Serial;
}
