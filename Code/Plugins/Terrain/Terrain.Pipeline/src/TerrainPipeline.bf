using Sedulous.Core.Serialization;

namespace Terrain;

/// Registration for the terrain authoring types.
static class TerrainPipeline
{
	/// Registers the terrain and splatmap assets into the global registry unless another is given,
	/// which is how a caller runs two tables with different registrations in one process. Named here,
	/// not generated: the plugin's parts share one namespace, so a namespace-wide registry would reach
	/// the other parts' types.
	public static void RegisterAll(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(TerrainAsset.TypeId, () => new TerrainAsset());
		target.Register(SplatmapAsset.TypeId, () => new SplatmapAsset());
	}
}
