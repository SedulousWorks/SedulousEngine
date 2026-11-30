using System;
using System.Collections;
using Sedulous.Engine.Run;

namespace Sedulous.Engine.GameScript.Tests;

/// `Display` to a game script: it lists the present modes its run offers, reads the one the window
/// presents in and switches to another by its name, through the run's facade, whose choose hook (the
/// host's: the player presents in it and keeps the choice) hears it. A mode the run does not offer is
/// refused, and so is one the window refused; a run that offers none lists nothing.
class DisplayFacadeRunTests
{
	[Test]
	public static void AGameScriptListsThePresentModesReadsTheCurrentOneAndSwitchesByName()
	{
		let run = scope GameRun("scratch_display_run");
		let display = run.Instance.Display;
		display.Add("vsync");
		display.Add("mailbox");
		display.Add("immediate");
		display.CurrentMode = "vsync";
		let presented = scope List<String>();
		defer { ClearAndDeleteItems!(presented); }
		// Refuses mailbox, as a window whose swap chain could not be made again would.
		display.SetOnChoose(new [&] (name) => { presented.Add(new String(name)); return name != "mailbox"; });

		let game = run.Class("Game", """
			class Game
			{
				string listed = "";
				string before = "";
				string after = "";
				bool switched = false;
				bool unknown = true;
				bool refused = true;
				void onStart()
				{
					array<string> modes;
					Display.PresentModes(modes);
					for (uint i = 0; i < modes.length(); i++)
					{
						if (i > 0)
							listed += ",";
						listed += modes[i];
					}
					before = Display.PresentMode();
					switched = Display.SetPresentMode("immediate");
					unknown = Display.SetPresentMode("uncapped");
					refused = Display.SetPresentMode("mailbox");
					after = Display.PresentMode();
				}
			}
			""");
		Test.Assert(run.Instance.StartRunBehavior(game));
		run.Step();
		Test.Assert(run.Prop("listed").AsString == "vsync,mailbox,immediate", scope String(run.Prop("listed").AsString));
		Test.Assert(run.Prop("before").AsString == "vsync");
		Test.Assert(run.PropBool("switched"));
		Test.Assert(!run.PropBool("unknown"), "uncapped is not offered");
		Test.Assert(!run.PropBool("refused"), "the window refused mailbox");
		Test.Assert(run.Prop("after").AsString == "immediate");
		Test.Assert(display.CurrentMode == "immediate");
		Test.Assert((presented.Count == 2) && (presented[0] == "immediate") && (presented[1] == "mailbox"), "the unknown name asked for nothing");
		run.Instance.StopRunBehavior();

		// A run that offers none lists nothing, reads an empty name and refuses a set.
		display.Clear();
		let none = scope List<StringView>();
		display.PresentModes(none);
		Test.Assert(none.IsEmpty);
		Test.Assert(display.PresentMode().IsEmpty);
		Test.Assert(!display.SetPresentMode("vsync"));
		Test.Assert(presented.Count == 2);
	}
}
