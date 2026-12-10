using System;
using Sedulous.Runtime;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Audio;

/// Audio.Editor: the Editor part of the engine's official audio package, which only the editor
/// loads. Load adds the audio pages (the clip's audition page, the sound cue, the bus layout), the
/// sound file import preview, the clip thumbnails and the Game audio preference; Unload takes each
/// back, since they run this part's code.
[AlwaysInclude]
class AudioEditorPart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	/// What Load added, while loaded.
	private AudioEditorRegistration mAdded = .();

	static this()
	{
		PluginRegistry.Register(new AudioEditorPart());
	}

	public override StringView PluginId => "audio";
	public override PluginPartKind Kind => .Editor;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		AudioEditorSerializables.Register();
		let editor = context.Find<EditorContext>();
		let services = context.Find<AssetPageServicesSource>();
		if ((editor == null) || (services == null))
			return;
		mAdded = AudioEditor.Register(editor, services);
	}

	public override void Unload(PluginContext context)
	{
		if (let editor = context.Find<EditorContext>())
			AudioEditor.Unregister(editor, mAdded);
		mAdded = .();
	}
}
