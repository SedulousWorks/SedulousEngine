using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.GUI;

namespace Sedulous.GUI.Shell.Tests;

/// A mouse whose frame the test writes out: where the pointer ended, and the steps that led there.
class StepMouse : Sedulous.Shell.IMouse
{
	public Float2 At = .(0.0f, 0.0f);
	public List<Sedulous.Shell.MouseStep> StepList = new .() ~ delete _;

	public void Move(float x, float y) => StepList.Add(.(.Move, .Left, .(x, y)));
	public void Down(float x, float y) => StepList.Add(.(.Down, .Left, .(x, y)));
	public void Up(float x, float y) => StepList.Add(.(.Up, .Left, .(x, y)));

	public float X => At.X;
	public float Y => At.Y;
	public float GlobalX => At.X;
	public float GlobalY => At.Y;
	public float DeltaX => 0.0f;
	public float DeltaY => 0.0f;
	public float ScrollX => 0.0f;
	public float ScrollY => 0.0f;
	// The polled edges a frame's steps leave, which the GUI no longer reads: a release then a press
	// reads as pressed, released and held at once.
	public bool IsButtonDown(Sedulous.Shell.MouseButton button) => false;
	public bool IsButtonPressed(Sedulous.Shell.MouseButton button) => false;
	public bool IsButtonReleased(Sedulous.Shell.MouseButton button) => false;
	public Span<Sedulous.Shell.MouseStep> Steps => StepList;
	public bool RelativeMode => false;
	public void SetRelativeMode(bool enabled) {}
	public bool CursorVisible => true;
	public void SetCursorVisible(bool visible) {}
	public void SetCursor(Sedulous.Shell.CursorType cursor) {}
	public void SetGlobalCapture(bool enabled) {}
}

/// A button the frames click, recording what reaches it.
class ClickBed
{
	public SceneRoot Root = BridgeFixtures.NewScene(400.0f, 200.0f) ~ _.ReleaseRef();
	public Node Button = BridgeFixtures.NewPanel(.(0.0f, 0.0f), .(100.0f, 100.0f)) ~ _.ReleaseRef();
	public GuiInputBridge Bridge ~ delete _;
	public int Clicks = 0;
	/// The presses and releases, in order.
	public List<EventType> Seen = new .() ~ delete _;
	/// Where the moves over it were.
	public List<Float2> Moves = new .() ~ delete _;

	public this()
	{
		Root.AddChild(Button);
		Bridge = new GuiInputBridge(Root.EventDispatcher);
		Button.AddEventListener(.MouseClick, new (e) => { Clicks++; });
		Button.AddEventListener(.MouseDown, new (e) => { Seen.Add(e.Type); });
		Button.AddEventListener(.MouseUp, new (e) => { Seen.Add(e.Type); });
		Button.AddEventListener(.MouseMove, new (e) => { Moves.Add(((MouseEvent)e).Position); });
	}

	public void Frame(StepMouse mouse)
	{
		Bridge.PumpDevices(mouse, null, null);
		mouse.StepList.Clear();
	}
}

/// The bridge replays the frame's mouse steps: each click, release and move where and in the order
/// it happened, whatever the polled place and edges say.
class BridgeStepTests
{
	/// A slow frame: the button went down and up over the button, and the pointer had moved off it
	/// by the frame's end. Polled, the click landed where the pointer ended and missed.
	[Test]
	public static void AClickLandsWhereItHappenedNotWhereThePointerEndedTheFrame()
	{
		let bed = scope ClickBed();
		let mouse = scope StepMouse();
		mouse.Move(50.0f, 50.0f);
		mouse.Down(50.0f, 50.0f);
		mouse.Up(52.0f, 50.0f);
		mouse.Move(300.0f, 50.0f);
		mouse.At = .(300.0f, 50.0f);
		bed.Frame(mouse);
		Test.Assert(bed.Clicks == 1);
	}

	[Test]
	public static void TwoClicksInOneFrameAreTwoClicks()
	{
		let bed = scope ClickBed();
		let mouse = scope StepMouse();
		mouse.At = .(50.0f, 50.0f);
		mouse.Down(50.0f, 50.0f);
		mouse.Up(50.0f, 50.0f);
		mouse.Down(50.0f, 50.0f);
		mouse.Up(50.0f, 50.0f);
		bed.Frame(mouse);
		Test.Assert(bed.Clicks == 2);
	}

	/// Polled, a release then a press in one frame arrived as a press then a release: the GUI took
	/// the button for up while it was held, and the real release came later with no press before it.
	[Test]
	public static void AReleaseThenAPressInOneFrameArriveInThatOrderAndTheButtonStaysHeld()
	{
		let bed = scope ClickBed();
		let mouse = scope StepMouse();
		mouse.At = .(50.0f, 50.0f);
		mouse.Down(50.0f, 50.0f);
		bed.Frame(mouse);
		mouse.Up(50.0f, 50.0f);
		mouse.Down(50.0f, 50.0f);
		bed.Frame(mouse);
		Test.Assert(bed.Seen.Count == 3);
		Test.Assert(bed.Seen[0] == .MouseDown);
		Test.Assert(bed.Seen[1] == .MouseUp);
		Test.Assert(bed.Seen[2] == .MouseDown);
		Test.Assert(bed.Clicks == 1);
		// Its release, frames later, ends the held press with a second click.
		mouse.Up(50.0f, 50.0f);
		bed.Frame(mouse);
		Test.Assert(bed.Clicks == 2);
	}

	[Test]
	public static void ADragGetsEveryPointTheFrameMovedThrough()
	{
		let bed = scope ClickBed();
		let mouse = scope StepMouse();
		mouse.At = .(40.0f, 50.0f);
		mouse.Down(10.0f, 50.0f);
		mouse.Move(20.0f, 50.0f);
		mouse.Move(30.0f, 50.0f);
		mouse.Move(40.0f, 50.0f);
		bed.Frame(mouse);
		Test.Assert(bed.Moves.Count >= 3);
		Test.Assert(bed.Moves[0].X == 20.0f);
		Test.Assert(bed.Moves[1].X == 30.0f);
		Test.Assert(bed.Moves[2].X == 40.0f);
	}
}
