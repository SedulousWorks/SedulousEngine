using System;
using Sedulous.Core;
using Sedulous.Content;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Terrain.Pipeline;

/// The terrain domain's New Asset creators: a terrain and a splatmap (1024 square by default).
static class TerrainCreators
{
	public static void Register(AssetCreatorRegistry registry)
	{
		registry.Register(MakeTerrain());
		registry.Register(MakeSplatmap());
	}

	/// File > New's terrain and splatmap, added through the plugin's pipeline services: recorded
	/// against the plugin, and taken out again as it unloads.
	public static void AddCreators(PipelinePluginServices services)
	{
		services.AddCreator(MakeTerrain());
		services.AddCreator(MakeSplatmap());
	}

	private static AssetCreator MakeTerrain()
	{
		return new AssetCreator("Terrain", "Terrain", typeof(TerrainAsset), new (context) =>
			AssetCreator.CreateWritten(context.Target, context.NameOr("Terrain"), typeof(TerrainAsset), scope TerrainAsset()));
	}

	private static AssetCreator MakeSplatmap()
	{
		return new AssetCreator("Splatmap", "Terrain", typeof(SplatmapAsset), new (context) =>
			AssetCreator.CreateWritten(context.Target, context.NameOr("Splatmap"), typeof(SplatmapAsset), scope SplatmapAsset()));
	}
}
