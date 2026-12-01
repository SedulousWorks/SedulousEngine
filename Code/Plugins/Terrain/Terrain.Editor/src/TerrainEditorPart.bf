using System;
using Sedulous.Runtime;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;
using Sedulous.Editor.Vegetation;

namespace Sedulous.Editor.Terrain;

/// Terrain.Editor: the Editor part of the engine's official terrain package, which only the editor
/// loads. Load adds, where the editor offers its context and page services, the scene view's
/// terrain brushes (sculpt, paint layers, cut holes) and vegetation brushes (paint vegetation,
/// paint props) with their panels, the splatmap thumbnails, and the Terrain and Vegetation Mask
/// pages with their import previews; Unload takes each back, since they run this part's code.
[AlwaysInclude]
class TerrainEditorPart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	/// The page factories' keys while loaded; nought while not.
	private uint64 mTerrainPage = 0;
	private uint64 mMaskPage = 0;
	private bool mLoaded = false;

	static this()
	{
		PluginRegistry.Register(new TerrainEditorPart());
	}

	public override StringView PluginId => "terrain";
	public override PluginPartKind Kind => .Editor;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		let editor = context.Find<EditorContext>();
		let services = context.Find<AssetPageServicesSource>();
		if ((editor == null) || (services == null))
			return;
		TerrainEditor.RegisterSceneTools(editor); // sculpt, paint layers, cut holes; their panels; splatmap thumbnails
		VegetationEditor.RegisterViewportTools(); // paint vegetation, paint props
		VegetationEditor.RegisterToolPanels();
		mTerrainPage = TerrainEditor.Register(editor, services);
		mMaskPage = VegetationEditor.Register(editor, services);
		mLoaded = true;
	}

	public override void Unload(PluginContext context)
	{
		let editor = context.Find<EditorContext>();
		if ((editor != null) && mLoaded)
		{
			VegetationEditor.Unregister(editor, mMaskPage);
			TerrainEditor.Unregister(editor, mTerrainPage);
			VegetationEditor.UnregisterToolPanels();
			VegetationEditor.UnregisterViewportTools();
			TerrainEditor.UnregisterSceneTools(editor);
		}
		mTerrainPage = 0;
		mMaskPage = 0;
		mLoaded = false;
	}
}
