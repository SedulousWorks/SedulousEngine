using System;
using Sedulous.Runtime;
using Sedulous.Editor.Core;
using Sedulous.Editor.Scene;
using Sedulous.Editor.Mcp;

namespace Sedulous.Editor.Navigation;

/// Navigation.Editor: the Editor part of the engine's official navigation package, which only the
/// editor loads. Load adds the Navigation preferences, the zone's gizmo and its inspector's Bake
/// Navigation action and, where the editor serves MCP, the navigation_bake tool on a scene page;
/// Unload takes each back, since they run this part's code (the tool leaves with the plugin's
/// recorded MCP contribution).
[AlwaysInclude]
class NavigationEditorPart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	private bool mLoaded = false;

	static this()
	{
		PluginRegistry.Register(new NavigationEditorPart());
	}

	public override StringView PluginId => "navigation";
	public override PluginPartKind Kind => .Editor;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		let editor = context.Find<EditorContext>();
		if (editor == null)
			return;
		NavigationEditorPreferences.Register(editor);
		GizmoRendererProviders.Register(=> NavigationEditorTools.AddGizmos);
		NavigationEditorTools.RegisterInspectorExtras();
		if (let tools = context.Find<McpPluginServices>())
			tools.AddTools(new (target) => NavigationEditorTools.RegisterBakeTool(target, editor));
		mLoaded = true;
	}

	public override void Unload(PluginContext context)
	{
		if (!mLoaded)
			return;
		NavigationEditorTools.RemoveInspectorExtras();
		GizmoRendererProviders.Unregister(=> NavigationEditorTools.AddGizmos);
		if (let editor = context.Find<EditorContext>())
			NavigationEditorPreferences.Unregister(editor);
		mLoaded = false;
	}
}
