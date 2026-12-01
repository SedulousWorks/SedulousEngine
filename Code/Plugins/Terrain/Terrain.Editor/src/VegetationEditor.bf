using Sedulous.Vegetation.Pipeline;
using Sedulous.Editor.Core;
using Sedulous.Editor.ViewportTools;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Vegetation;

/// The vegetation editor's composition: the scene view's brushes (paint vegetation, paint props) and
/// their panels, process wide, and the vegetation mask's page. Each registration has its
/// counterpart, which the terrain plugin's Editor part calls as it unloads.
static class VegetationEditor
{
	private static VegetationViewportToolProvider sProvider = null ~ delete _;

	/// The vegetation mask page and the mask's import preview; a page asks `services` (borrowed:
	/// the editor's, or a test's, which outlives the context) for its services when it is made. The
	/// factory's key, for Unregister.
	public static uint64 Register(EditorContext context, AssetPageServicesSource services)
	{
		let key = context.Pages.Register(new VegetationMaskPageFactory(services));
		ImageFilePreviewFactory.Register(context, typeof(VegetationMaskAsset));
		return key;
	}

	/// Removes the page factory `key` names and the mask's import preview.
	public static void Unregister(EditorContext context, uint64 key)
	{
		context.RemovePageFactory(key);
		context.ImportPreviews.Remove(typeof(VegetationMaskAsset));
	}

	/// The brushes' panels, once for the process.
	public static void RegisterToolPanels() => VegetationToolPanels.Register();

	/// Takes the brushes' panels back.
	public static void UnregisterToolPanels() => VegetationToolPanels.Unregister();

	/// Both brushes into every viewport tool set, once for the process.
	public static void RegisterViewportTools()
	{
		if (sProvider == null)
			sProvider = new VegetationViewportToolProvider();
		ViewportToolProviderRegistry.Register(sProvider);
	}

	/// Takes the brushes back: pages opened after offer none.
	public static void UnregisterViewportTools()
	{
		if (sProvider != null)
			ViewportToolProviderRegistry.Unregister(sProvider);
	}
}
