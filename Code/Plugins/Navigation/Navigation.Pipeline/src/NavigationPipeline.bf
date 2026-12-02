using Sedulous.Core.Serialization;

namespace Navigation;

/// Registration for the navigation authoring types. Listed rather than generated: the plugin's
/// parts share one namespace, and a generated registry would reach the other parts' types.
static class NavigationPipeline
{
	public static void RegisterAll(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(NavigationZoneAsset.TypeId, () => new NavigationZoneAsset());
	}
}
