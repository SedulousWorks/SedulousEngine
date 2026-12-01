using System;
using Sedulous.Runtime;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Particles;

/// Particles.Editor: the Editor part of the engine's official particles package, which only the
/// editor loads. Load adds the particle effect's page to the editor's page registry and its
/// thumbnails to the thumbnail service, where the editor offers its context and page services;
/// Unload removes both, since they run this part's code.
[AlwaysInclude]
class ParticlesEditorPart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	/// The page factory's key while loaded; nought while not.
	private uint64 mPage = 0;
	/// The thumbnail generator while loaded, the service's; null while not.
	private ParticleThumbnailGenerator mThumbnails = null;

	static this()
	{
		PluginRegistry.Register(new ParticlesEditorPart());
	}

	public override StringView PluginId => "particles";
	public override PluginPartKind Kind => .Editor;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		let editor = context.Find<EditorContext>();
		let services = context.Find<AssetPageServicesSource>();
		if ((editor == null) || (services == null))
			return;
		mPage = ParticleEditor.Register(editor, services);
		if (editor.Thumbnails != null)
		{
			mThumbnails = new ParticleThumbnailGenerator();
			editor.Thumbnails.RegisterSceneGenerator(mThumbnails);
		}
	}

	public override void Unload(PluginContext context)
	{
		if (let editor = context.Find<EditorContext>())
		{
			if (mPage != 0)
				editor.RemovePageFactory(mPage);
			if ((mThumbnails != null) && (editor.Thumbnails != null))
				editor.Thumbnails.RemoveSceneGenerator(mThumbnails);
		}
		mPage = 0;
		mThumbnails = null;
	}
}
