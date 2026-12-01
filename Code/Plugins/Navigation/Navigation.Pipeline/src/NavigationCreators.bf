using System;
using Sedulous.Core;
using Sedulous.Content;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;

namespace Sedulous.Navigation.Pipeline;

/// The navigation domain's New Asset creator: an empty zone, which Bake fills with its navmesh
/// sidecar later.
static class NavigationCreators
{
	/// File > New's navigation zone, recorded against the plugin that adds it.
	public static void AddCreators(PipelinePluginServices services)
	{
		services.AddCreator(new AssetCreator("Navigation Zone", "", typeof(NavigationZoneAsset), new (context) =>
			{
				let target = context.Target;
				if (target == null)
					return null;
				let instance = target.CreateInstance(target.UniqueInstanceName(context.NameOr("NavZone"), .. scope .()), typeof(NavigationZoneAsset).GetFullName(.. scope .()));
				if (instance == null)
					return null;
				if (NavigationZoneStorage.Write(instance, scope NavigationZoneAsset()) case .Err)
					return null;
				return instance;
			}));
	}
}
