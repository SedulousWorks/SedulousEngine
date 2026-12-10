using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Settings;

namespace Sedulous.Audio;

/// The audio plugin's project settings, read from the project's entry for the plugin when it loads
/// (PluginContext.Settings<T>) and edited in Project Settings.
[Reflect(.All)]
class AudioSettings : ISerializable
{
	/// The cooked mixer (an AudioBusLayoutAsset) applied when the game's run starts; nil is the
	/// built-in neutral four buses.
	[Setting("Default bus layout", "AudioBusLayoutAsset", "(built-in)", "Audio")]
	public Guid DefaultBusLayoutId = .();

	public void Serialize(ISerializer ar)
	{
		SerializeValue(ar, "defaultBusLayoutId", ref DefaultBusLayoutId);
	}
}
