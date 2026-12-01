using Sedulous.Terrain.Pipeline;
using Sedulous.Editor.Core;
using Sedulous.Editor.ViewportTools;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Terrain;

/// The terrain editor's composition on the GUI: the scene view's brushes (sculpt, paint layers,
/// cut holes), their panels, the splatmap thumbnails and the Terrain asset page. Each registration
/// has its counterpart, which the terrain plugin's Editor part calls as it unloads.
static class TerrainEditor
{
	private static TerrainViewportToolProvider sProvider = null ~ delete _;
	/// The splatmap thumbnails while registered (the service's); null while not.
	private static SplatmapThumbnailGenerator sThumbnails = null;

	/// The terrain's part of the scene view: its brushes, their panels and the splatmap
	/// thumbnails. The brushes and panels are process wide.
	public static void RegisterSceneTools(EditorContext context)
	{
		RegisterViewportTools();
		RegisterToolPanels();
		if ((context.Thumbnails != null) && (sThumbnails == null))
		{
			sThumbnails = new SplatmapThumbnailGenerator();
			context.Thumbnails.RegisterGenerator(sThumbnails);
		}
	}

	/// Takes the scene view's part back: pages opened after offer no terrain brush, and splatmaps
	/// fall back to their icon.
	public static void UnregisterSceneTools(EditorContext context)
	{
		UnregisterViewportTools();
		TerrainToolPanels.Unregister();
		if ((sThumbnails != null) && (context.Thumbnails != null))
			context.Thumbnails.RemoveGenerator(sThumbnails);
		sThumbnails = null;
	}

	/// The terrain page and the splatmap's import preview; a page asks `services` (borrowed: the
	/// editor's, or a test's, which outlives the context) for its services when it is made. The
	/// factory's key, for Unregister.
	public static uint64 Register(EditorContext context, AssetPageServicesSource services)
	{
		let key = context.Pages.Register(new TerrainEditorPageFactory(services));
		ImageFilePreviewFactory.Register(context, typeof(SplatmapAsset));
		return key;
	}

	/// Removes the page factory `key` names and the splatmap's import preview.
	public static void Unregister(EditorContext context, uint64 key)
	{
		context.RemovePageFactory(key);
		context.ImportPreviews.Remove(typeof(SplatmapAsset));
	}

	/// The brushes into every viewport tool set, once for the process.
	public static void RegisterViewportTools()
	{
		if (sProvider == null)
			sProvider = new TerrainViewportToolProvider();
		ViewportToolProviderRegistry.Register(sProvider);
	}

	/// Takes the brushes back: pages opened after offer none.
	public static void UnregisterViewportTools()
	{
		if (sProvider != null)
			ViewportToolProviderRegistry.Unregister(sProvider);
	}

	/// The brushes' panels, once for the process.
	public static void RegisterToolPanels() => TerrainToolPanels.Register();
}
