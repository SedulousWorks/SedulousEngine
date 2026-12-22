using System;
using Sedulous.Core;
using Sedulous.Input;

namespace Sedulous.Input.Tests;

/// Where the pointer is over the game's view, as the runtime reads it each update.
class PointerTests
{
	private const float cStep = 1.0f / 60.0f;

	[Test]
	public static void ThePointerReadsZeroToOneOverItsAreaAFingerBeforeTheMouseAndNoneWhileLocked()
	{
		let runtime = scope ActionRuntime();
		let devices = scope FakeDevices();

		// A mouse over an area of unknown size is no pointer.
		devices.FakeMouse.X = 320.0f;
		devices.FakeMouse.Y = 90.0f;
		runtime.Update(devices, cStep);
		Test.Assert(!runtime.HasPointer);

		// Over a 640 x 360 view: half across, a quarter down.
		devices.FakePointerArea = .(640.0f, 360.0f);
		runtime.Update(devices, cStep);
		Test.Assert(runtime.HasPointer);
		Test.Assert(Math.Abs(runtime.Pointer.X - 0.5f) < 1e-5f);
		Test.Assert(Math.Abs(runtime.Pointer.Y - 0.25f) < 1e-5f);

		// Past the view (a letterbox bar), past 1.
		devices.FakeMouse.X = 700.0f;
		runtime.Update(devices, cStep);
		Test.Assert(runtime.Pointer.X > 1.0f);

		// A finger down is the pointer, already normalised.
		devices.FakeTouch.Set(1, 0.1f, 0.9f);
		runtime.Update(devices, cStep);
		Test.Assert(runtime.HasPointer);
		Test.Assert(Math.Abs(runtime.Pointer.X - 0.1f) < 1e-5f);
		Test.Assert(Math.Abs(runtime.Pointer.Y - 0.9f) < 1e-5f);
		devices.FakeTouch.Remove(1);

		// Locked for mouse look, the mouse points at nothing.
		runtime.SetPointerLock(true);
		runtime.Update(devices, cStep);
		Test.Assert(!runtime.HasPointer);
		runtime.SetPointerLock(false);
		runtime.Update(devices, cStep);
		Test.Assert(runtime.HasPointer);
	}
}
