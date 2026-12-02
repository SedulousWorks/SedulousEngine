using Sedulous.Core.Serialization;

namespace Navigation;

/// Registers the navigation editor's section types, as the plugin's Editor part loads; a section
/// the user's settings file kept before then is read on its first ask. Listed rather than
/// generated: the plugin's parts share one namespace, and a generated registry would reach the
/// other parts' types.
static class NavigationEditorSerializables
{
	public static void RegisterAll(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(NavigationEditorSettings.TypeId, () => new NavigationEditorSettings());
	}
}
