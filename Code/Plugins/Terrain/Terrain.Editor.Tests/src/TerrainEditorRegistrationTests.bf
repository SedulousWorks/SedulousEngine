using System;
using Sedulous.Editor.Core;
using Sedulous.Editor.ViewportTools;
using Sedulous.Editor.App;
using Sedulous.Editor.Vegetation;
using Sedulous.Terrain.Pipeline;
using Sedulous.Vegetation.Pipeline;

namespace Sedulous.Editor.Terrain.Tests;

/// What the terrain plugin's Editor part registers, and the counterpart that takes each back as
/// the plugin unloads: the brushes, their panels, the splatmap thumbnails, the pages and the
/// import previews.
static class TerrainEditorRegistrationTests
{
	private static bool PreviewFor(EditorContext context, Type type)
	{
		let found = context.ImportPreviews.Find(type);
		return (found != null) && (found.AssetType == type);
	}

	/// The scene view's terrain and vegetation brushes, their panels and the splatmap thumbnails
	/// go as the plugin unloads, and come back as it loads again.
	[Test]
	public static void TheSceneToolsGoAndComeBack()
	{
		let context = scope EditorContext();
		let thumbnails = scope ThumbnailService();
		context.Thumbnails = thumbnails;
		defer { context.Thumbnails = null; }
		let panels = ViewportToolPanelRegistry.Global;

		// From nothing of the plugin's (another test may have left its brushes registered).
		TerrainEditor.UnregisterSceneTools(context);
		VegetationEditor.UnregisterViewportTools();
		VegetationEditor.UnregisterToolPanels();
		let providers = ViewportToolProviderRegistry.Count;

		TerrainEditor.RegisterSceneTools(context);
		VegetationEditor.RegisterViewportTools();
		VegetationEditor.RegisterToolPanels();
		Test.Assert(ViewportToolProviderRegistry.Count == providers + 2, "the terrain's brushes and the vegetation's");
		Test.Assert(thumbnails.GeneratorCount == 1, "the splatmap thumbnails");
		for (let id in StringView[5]("terrain.sculpt", "terrain.splat", "terrain.hole", "vegetation.paint", "vegetation.scatter"))
			Test.Assert(panels.FindByToolId(id) != null, scope String(id));

		VegetationEditor.UnregisterToolPanels();
		VegetationEditor.UnregisterViewportTools();
		TerrainEditor.UnregisterSceneTools(context);
		Test.Assert(ViewportToolProviderRegistry.Count == providers);
		Test.Assert(thumbnails.GeneratorCount == 0, "splatmaps fall back to their icon");
		for (let id in StringView[5]("terrain.sculpt", "terrain.splat", "terrain.hole", "vegetation.paint", "vegetation.scatter"))
			Test.Assert(panels.FindByToolId(id) == null, scope String(id));

		// Loading again restores them.
		TerrainEditor.RegisterSceneTools(context);
		VegetationEditor.RegisterViewportTools();
		VegetationEditor.RegisterToolPanels();
		Test.Assert(ViewportToolProviderRegistry.Count == providers + 2);
		Test.Assert((panels.FindByToolId("terrain.sculpt") != null) && (panels.FindByToolId("vegetation.paint") != null));
		TerrainEditor.UnregisterSceneTools(context); // the service is this test's
		TerrainEditor.RegisterViewportTools();
		TerrainEditor.RegisterToolPanels();
	}

	/// The Terrain and Vegetation Mask pages and the splatmap's and mask's import previews go by
	/// the keys their registration answered.
	[Test]
	public static void ThePagesAndPreviewsGoByTheirKeys()
	{
		let context = scope EditorContext();
		let services = scope AssetPageServicesSource();
		let terrain = TerrainEditor.Register(context, services);
		let mask = VegetationEditor.Register(context, services);
		Test.Assert((terrain != 0) && (mask != 0) && (terrain != mask));
		Test.Assert(context.Pages.FindFactory(typeof(TerrainAsset)) != null);
		Test.Assert(context.Pages.FindFactory(typeof(VegetationMaskAsset)) != null);
		Test.Assert(PreviewFor(context, typeof(SplatmapAsset)) && PreviewFor(context, typeof(VegetationMaskAsset)));

		VegetationEditor.Unregister(context, mask);
		Test.Assert(context.Pages.FindFactory(typeof(VegetationMaskAsset)) == null);
		Test.Assert(!PreviewFor(context, typeof(VegetationMaskAsset)));
		Test.Assert(context.Pages.FindFactory(typeof(TerrainAsset)) != null, "the terrain's stays");
		Test.Assert(PreviewFor(context, typeof(SplatmapAsset)));

		TerrainEditor.Unregister(context, terrain);
		Test.Assert(context.Pages.FindFactory(typeof(TerrainAsset)) == null);
		Test.Assert(!PreviewFor(context, typeof(SplatmapAsset)));
	}
}
