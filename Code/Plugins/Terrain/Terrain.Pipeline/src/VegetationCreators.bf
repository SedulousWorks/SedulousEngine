using System;
using Sedulous.Core;
using Sedulous.Content;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Vegetation.Pipeline;

/// The vegetation domain's New Asset creator: an empty mask for the Paint Vegetation brush to
/// fill; its page raises the plane count when a second layer wants one.
static class VegetationCreators
{
	public static void Register(AssetCreatorRegistry registry)
	{
		registry.Register(Make());
	}

	/// File > New's mask, added through the plugin's pipeline services: recorded against the
	/// plugin, and taken out again as it unloads.
	public static void AddCreators(PipelinePluginServices services)
	{
		services.AddCreator(Make());
	}

	private static AssetCreator Make()
	{
		return new AssetCreator("Vegetation Mask", "Terrain", typeof(VegetationMaskAsset), new (context) =>
			{
				let asset = scope VegetationMaskAsset();
				asset.Width = 1024;
				asset.Height = 1024;
				asset.PlaneCount = 1;
				return AssetCreator.CreateWritten(context.Target, context.NameOr("VegetationMask"), typeof(VegetationMaskAsset), asset);
			});
	}
}
