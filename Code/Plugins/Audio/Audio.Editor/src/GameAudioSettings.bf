using System;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Audio;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Audio;

/// The editor's game audio preference, a section of the per user store (the Preferences
/// dialog's Game audio category): with several Game tabs running, hear only the focused one
/// (the default) or every instance at once. It is audio's, so the Game tab names no audio type:
/// the value goes to the audio subsystem of the host the Game tabs play in when it registers and
/// whenever it changes.
[Serializable(1)]
class GameAudioEditorSettings
{
	/// The Preferences category it adds.
	public const String cCategory = "Game audio";

	public bool HearAllInstances = false;

	/// The preference's value; the default when no store or section exists (headless, tests).
	public static bool HearAllRunsPreference(EditorContext context)
	{
		let store = context.UserEditorSettings;
		let section = (store != null) ? store.Find<GameAudioEditorSettings>() : null;
		return (section != null) && section.HearAllInstances;
	}

	/// Registers the Game audio category into the Preferences dialog, and gives its value to the
	/// audio subsystem of the host `services` names (the one the Game tabs play in), now and on
	/// each change. `services` is borrowed and outlives the context.
	public static void Register(EditorContext context, AssetPageServicesSource services)
	{
		Apply(services, HearAllRunsPreference(context));
		let contribution = new EditorSettingsContribution(cCategory);
		contribution.Bools.Add(new EditorSettingsBoolField("Hear every Game tab",
			"With several Game tabs running, mix every instance's sound. Off (the default): only the focused tab is heard, the others run muted.",
			new [=context]() => HearAllRunsPreference(context),
			new [=context, =services](value) =>
			{
				if (let store = context.UserEditorSettings)
				{
					store.Section<GameAudioEditorSettings>().HearAllInstances = value;
					store.MarkChanged<GameAudioEditorSettings>();
				}
				Apply(services, value);
			}));
		context.RegisterEditorSettingsContribution(contribution);
	}

	private static void Apply(AssetPageServicesSource services, bool hearAll)
	{
		let made = services.Make();
		defer delete made;
		let audio = made.Host?.Subsystems?.GetSubsystem<AudioSubsystem>();
		if (audio != null)
			audio.SetHearAllRuns(hearAll);
	}
}

/// Registers the audio editor's [Serializable] types (the game audio preference), so a settings
/// store can rebuild them from a file.
[SerializableRegistry]
static class AudioEditorSerializables
{
	/// The generated registration, and the rename: the game audio preference moved from
	/// Editor.Core, so the choice saved before the move still loads.
	public static void Register(SerializableRegistry registry = null)
	{
		RegisterAll(registry);
		SerializableRenames.Register("Sedulous.Editor.Core.GameAudioEditorSettings", "Sedulous.Editor.Audio.GameAudioEditorSettings");
	}
}
