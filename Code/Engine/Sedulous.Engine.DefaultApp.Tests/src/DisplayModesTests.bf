using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Settings;
using Sedulous.Xml.Serialization;
using Sedulous.Engine.Project;
using Sedulous.Engine.Run;
using Sedulous.Engine.DefaultApp;

namespace Sedulous.Engine.DefaultApp.Tests;

/// How a run's window presents: the mode it starts in (a command line's for one run, else the
/// player's saved choice or a Game tab's for the session, else the project's setting), the modes a
/// run offers its scripts, and a choice kept in the user's settings and read back as the next run's.
class DisplayModesTests
{
	[Test]
	public static void TheModeARunStartsInInOrderOfWhoChoseIt()
	{
		let settings = scope ProjectSettings();
		Test.Assert(DisplayModes.StartupPresentMode(settings, "") == "vsync", "the project's default");

		settings.PresentMode = .Mailbox;
		Test.Assert(DisplayModes.StartupPresentMode(settings, "") == "mailbox");

		// The player's saved choice over the project's, and a command line's over both.
		Test.Assert(DisplayModes.StartupPresentMode(settings, "immediate") == "immediate");
		Test.Assert(DisplayModes.StartupPresentMode(settings, "immediate", "vsync") == "vsync");

		// A name no mode has is passed over.
		Test.Assert(DisplayModes.StartupPresentMode(settings, "uncapped") == "mailbox");
		Test.Assert(DisplayModes.StartupPresentMode(settings, "immediate", "uncapped") == "immediate");

		Test.Assert(DisplayModes.PresentModeOf(.Vsync) == .Fifo);
		Test.Assert(DisplayModes.PresentModeOf(.Mailbox) == .Mailbox);
		Test.Assert(DisplayModes.PresentModeOf(.Immediate) == .Immediate);
	}

	[Test]
	public static void TheRunOffersEveryModeAndAChoiceIsKeptAcrossRuns()
	{
		DisplayUserSettingsTypes.RegisterAll();
		let settings = scope ProjectSettings();

		// The first run: no saved choice, so the project's.
		let display = scope DisplayFacade();
		let user = scope Settings();
		DisplayModes.Offer(display, DisplayModes.StartupPresentMode(settings, DisplayModes.Saved(user)));
		let modes = scope List<StringView>();
		display.PresentModes(modes);
		Test.Assert((modes.Count == 3) && (modes[0] == "vsync") && (modes[1] == "mailbox") && (modes[2] == "immediate"));
		Test.Assert(display.PresentMode() == "vsync");

		// The player's options menu picks immediate: kept in the user's settings, written to their
		// file.
		display.SetOnChoose(new [&] (name) => { DisplayModes.Keep(user, name); return true; });
		Test.Assert(display.SetPresentMode("immediate"));
		Test.Assert(DisplayModes.Saved(user) == "immediate");
		let xml = XmlSerializerFactory();
		defer delete xml;
		let file = scope MemoryStream();
		Test.Assert(user.Save(file, xml) case .Ok);

		// The next run reads the file back and starts in the saved choice.
		let read = scope Settings();
		file.Seek(0, .Begin);
		Test.Assert(read.Load(file, xml) case .Ok);
		let next = scope DisplayFacade();
		DisplayModes.Offer(next, DisplayModes.StartupPresentMode(settings, DisplayModes.Saved(read)));
		Test.Assert(next.PresentMode() == "immediate");
	}
}
