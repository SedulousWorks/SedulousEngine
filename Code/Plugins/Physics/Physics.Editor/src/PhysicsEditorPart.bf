using System;
using Sedulous.Runtime;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Physics;

/// Physics.Editor: the Editor part of the engine's official physics package, which only the editor
/// loads. Load adds the collision shape page with its thumbnails and what physics adds to the scene
/// editor (the collider gizmos, the collision groups and the notes); Unload takes each back, since
/// they run this part's code.
[AlwaysInclude]
class PhysicsEditorPart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	/// The page factory's key while loaded; nought while not.
	private uint64 mPage = 0;
	private bool mLoaded = false;

	static this()
	{
		PluginRegistry.Register(new PhysicsEditorPart());
	}

	public override StringView PluginId => "physics";
	public override PluginPartKind Kind => .Editor;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		let editor = context.Find<EditorContext>();
		let services = context.Find<AssetPageServicesSource>();
		if ((editor == null) || (services == null))
			return;
		mPage = CollisionShapeEditor.Register(editor, services);
		PhysicsSceneEditor.Register();
		mLoaded = true;
	}

	public override void Unload(PluginContext context)
	{
		let editor = context.Find<EditorContext>();
		if ((editor != null) && mLoaded)
		{
			PhysicsSceneEditor.Unregister();
			CollisionShapeEditor.Unregister(editor, mPage);
		}
		mPage = 0;
		mLoaded = false;
	}
}
