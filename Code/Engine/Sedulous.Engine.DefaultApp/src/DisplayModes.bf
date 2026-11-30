using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Graphics;
using Sedulous.Engine.Project;
using Sedulous.Engine.Run;

namespace Sedulous.Engine.DefaultApp;

/// The player's present mode, a section of the game's user settings: the mode's name.
[Serializable(1)]
class DisplayUserSettings
{
	public String PresentMode = new .() ~ delete _;
}

/// Registration for the display user settings section, which loading the file instantiates by its
/// name.
[SerializableRegistry]
static class DisplayUserSettingsTypes
{
}

/// How a run's window presents. The player and the editor's Game tab both fill their run's
/// Display here; the player also keeps a choice in the user's settings, a section of the file
/// beside the game's other per-user settings, so the next run starts in it.
static class DisplayModes
{
	/// The window's present mode a project's setting names.
	public static Sedulous.RHI.PresentMode PresentModeOf(WindowPresentMode mode)
	{
		switch (mode)
		{
		case .Mailbox: return .Mailbox;
		case .Immediate: return .Immediate;
		case .Vsync: return .Fifo;
		}
	}

	/// The name of the mode a run starts in: `asked` (a command line's, for this run) when a mode
	/// has that name, else `saved` (the player's choice) when one has, else the project's setting.
	public static StringView StartupPresentMode(ProjectSettings settings, StringView saved, StringView asked = "")
	{
		if (PresentModes.Find(asked, let fromCommandLine))
			return PresentModes.Name(fromCommandLine);
		if (PresentModes.Find(saved, let fromSave))
			return PresentModes.Name(fromSave);
		return PresentModes.Name(PresentModeOf(settings.PresentMode));
	}

	/// Fills `display` with every mode offered by name, presenting in `current`.
	public static void Offer(DisplayFacade display, StringView current)
	{
		display.Clear();
		for (let entry in PresentModes.Named)
			display.Add(entry.Name);
		display.CurrentMode = current;
	}

	/// The choice kept in `user` (empty: none).
	public static StringView Saved(Sedulous.Settings.Settings user)
	{
		let saved = user.Find<DisplayUserSettings>();
		return (saved != null) ? saved.PresentMode : "";
	}

	/// Keeps `name` as the choice in `user`.
	public static void Keep(Sedulous.Settings.Settings user, StringView name)
	{
		user.Section<DisplayUserSettings>().PresentMode.Set(name);
		user.MarkChanged<DisplayUserSettings>();
	}
}
