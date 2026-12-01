using System;
using Sedulous.Core.Serialization;
using Sedulous.Resource;

namespace Terrain;

/// Registration for the terrain resource types.
///
/// Without it an instance writes its references fine and reads them back as null, which looks
/// like a missing asset rather than a missing call.
static class TerrainResources
{
	/// This library's resource module: its type registration and the factory descriptions
	/// the engine composition creates from, built on first use so no static
	/// initialisation order matters. The factories belong here, with the resources they
	/// produce, not with an engine subsystem and not with an executable.
	public static ResourceModule Module => sModule ?? (sModule = new .("terrain", () => RegisterAll(), new .(
		.ByDefault<TerrainResource, TerrainSource, TerrainFactory>(),
		.ByDefault<SplatWeights, SplatWeightsSource, SplatWeightsFactory>())));
	private static ResourceModule sModule ~ delete _;

	/// The manager does not take ownership, so the caller keeps the factories alive for as
	/// long as it keeps the manager.
	public static void AddFactories(ResourceManager manager, TerrainFactory terrains,
		SplatWeightsFactory weights)
	{
		manager.AddFactory(terrains);
		manager.AddFactory(weights);
	}

	/// Registers the terrain's and the splatmap's cooked records into the global registry unless
	/// another is given, which is how a caller runs two tables with different registrations in one
	/// process. Named here, not generated: the plugin's parts share one namespace, so a namespace-wide
	/// registry would reach the other parts' types.
	public static void RegisterAll(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(TerrainSource.TypeId, () => new TerrainSource());
		target.Register(SplatWeightsSource.TypeId, () => new SplatWeightsSource());
	}
}
