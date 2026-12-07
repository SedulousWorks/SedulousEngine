using System;
using Sedulous.Input;
using Sedulous.Shell;

namespace Sedulous.Input.Tests;

/// The scripted mouse keeps the frame's steps as a device does: in order, each where it happened.
class ScriptedMouseTests
{
	private static ScriptedInput MouseEntry(ScriptedInputKind kind, float x, float y, bool down)
	{
		var input = ScriptedInput();
		input.Kind = kind;
		input.Button = .Left;
		input.X = x;
		input.Y = y;
		input.Down = down;
		return input;
	}

	[Test]
	public static void TheScriptedMouseKeepsTheFramesStepsInOrderAndALetGoFrameItsRelease()
	{
		let source = scope ScriptedInputSource();
		var shift = ScriptedInput();
		shift.Kind = .Key;
		shift.Key = .LeftShift;
		shift.Down = true;
		Test.Assert(source.Add(shift));
		Test.Assert(source.Add(MouseEntry(.MouseMove, 100.0f, 40.0f, false)));
		Test.Assert(source.Add(MouseEntry(.MouseButton, 0.0f, 0.0f, true)));

		source.Advance(0.0);
		let steps = source.Mouse.Steps;
		Test.Assert(steps.Length == 2);
		Test.Assert(steps[0].Kind == .Move);
		Test.Assert(steps[1].Kind == .Down);
		Test.Assert(steps[1].Button == .Left);
		Test.Assert((steps[1].At.X == 100.0f) && (steps[1].At.Y == 40.0f));
		Test.Assert(steps[1].Modifiers == .LeftShift, "the keys held as it went down");

		// Released as a frame of its own: its steps are the release alone.
		source.ReleaseAll();
		let released = source.Mouse.Steps;
		Test.Assert(released.Length == 1);
		Test.Assert(released[0].Kind == .Up);
	}
}
