using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;

namespace Sedulous.Settings;

/// When a store was last saved, a section of its own beside its values: Unix seconds, set at each
/// write that holds a change and carried by a copy, so the order of a game's saves does not hang on
/// file dates (a copy or a cloud sync rewrites those). Nought is a store never saved.
class SaveInfo : ISerializable
{
	public int64 SavedAt = 0;

	/// Makes the section loadable by its type name. Safe to call again.
	public static void Register(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(TypeIdOf("Sedulous.Settings.SaveInfo"), () => new SaveInfo());
	}

	public void Serialize(ISerializer ar)
	{
		SerializeValue(ar, "savedAt", ref SavedAt);
	}
}
