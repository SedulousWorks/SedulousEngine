using System;
using Sedulous.Audio;
using Sedulous.Core;
using Sedulous.Runtime;

namespace AudioMiniaudio;

/// AudioMiniaudio.Engine: the Engine part of the engine's official miniaudio package, loaded by
/// every host whose project enables it. It provides the audio.backend slot: its load registers the
/// miniaudio backend and makes it the active one, before the audio plugin's subsystem opens its
/// output (audio depends on the slot, so this loads first), and its unload takes it out again, as
/// its code goes with the plugin. The part registers itself when the program starts, so linking it
/// is all a host does; the project's entry enables it.
[AlwaysInclude]
class AudioMiniaudioEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");
	public const String cPluginId = "audio_miniaudio";

	static this()
	{
		PluginRegistry.Register(new AudioMiniaudioEnginePart());
	}

	public override StringView PluginId => cPluginId;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		MiniaudioAudioBackend.Register();
	}

	public override void Unload(PluginContext context)
	{
		MiniaudioAudioBackend.Unregister();
	}
}
