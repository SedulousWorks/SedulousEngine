using System;
using Sedulous.Core;
using Sedulous.Graphics;
using Sedulous.Graphics.Null;
using Sedulous.RHI;
using Sedulous.RHI.Null; // NullSwapChain's fault hooks
using Sedulous.Shell;
using Sedulous.Shell.Null;
using Sedulous.Profiler;

namespace Sedulous.Graphics.Tests;

/// The render host over the null RHI and the null shell, with no GPU anywhere.
///
/// Headless is the point: device bring up, a window's frame begin and end, the frame in
/// flight ring, several windows in one frame, resize, and the skip paths are all
/// questions about the HOST's bookkeeping, and answering them on real hardware would say
/// nothing more while making the suite unrunnable on a machine without a GPU.
class GraphicsHostTests
{
	[Test]
	public static void ADeviceComesUpOverTheNullBackend()
	{
		Test.Assert(NullGraphics.CreateDevice() case .Ok(let device));
		defer delete device;

		Test.Assert(device.Raw != null);
		Test.Assert(device.GraphicsQueue != null);
		Test.Assert(device.FramesInFlight == 2);
		Test.Assert(device.CurrentFrame == 0);
		// What it runs on, as an About box names it.
		Test.Assert(!device.AdapterName.IsEmpty);
		Test.Assert(device.ApiName == "Null");
		Test.Assert(GraphicsDevice.NameOf(.DX12) == "Direct3D 12");
	}

	/// A frames-in-flight of zero would divide by zero on the first AdvanceFrame, so it
	/// is clamped to one rather than refused: asking for no pipelining is a coherent
	/// request, asking for a ring of length zero is not.
	[Test]
	public static void AZeroFrameRingIsClampedToOne()
	{
		Test.Assert(NullGraphics.CreateDevice(0) case .Ok(let device));
		defer delete device;

		Test.Assert(device.FramesInFlight == 1);
		device.AdvanceFrame();
		Test.Assert(device.CurrentFrame == 0, "a ring of one never leaves slot zero");
	}

	[Test]
	public static void AWindowRendersAndTheRingAdvances()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;

		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;

		var frame0 = window.BeginFrame();
		Test.Assert(frame0.Valid);
		Test.Assert(frame0.FrameIndex == 0);
		Test.Assert(frame0.Window === window);
		Test.Assert(frame0.Encoder != null);
		Test.Assert(frame0.BackbufferView.IsValid);
		window.EndFrame(ref frame0);
		device.AdvanceFrame();
		Test.Assert(device.CurrentFrame == 1);

		// The next frame takes the next ring slot.
		var frame1 = window.BeginFrame();
		Test.Assert(frame1.Valid);
		Test.Assert(frame1.FrameIndex == 1);
		window.EndFrame(ref frame1);
		device.AdvanceFrame();
		Test.Assert(device.CurrentFrame == 0, "wraps at two frames in flight");

		// And the third wraps back to slot zero, which is where the fence wait that guards
		// reuse has to hold up.
		var frame2 = window.BeginFrame();
		Test.Assert(frame2.Valid);
		Test.Assert(frame2.FrameIndex == 0);
		window.EndFrame(ref frame2);
	}

	/// A window's swap chain asks for its sRGB or UNORM twin, and the frame hands the backbuffer's
	/// view in it alongside the plain one: that is what a UI blending encoded values draws through.
	[Test]
	public static void AFrameCarriesTheBackbuffersTwinView()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;

		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;
		Test.Assert(window.Swap.AlternateViewFormat == TextureFormats.SrgbTwin(window.Swap.Format));

		var frame = window.BeginFrame();
		Test.Assert(frame.Valid);
		Test.Assert(frame.BackbufferAlternateView.IsValid);
		Test.Assert(device.Raw.Describe(frame.BackbufferAlternateView).Format == TextureFormats.SrgbTwin(window.Swap.Format));
		Test.Assert(device.Raw.TextureOf(frame.BackbufferAlternateView) == frame.Backbuffer, "a view of the same backbuffer");
		window.EndFrame(ref frame);
	}

	/// Several windows are UNIFORM: they render in the same application frame at the same
	/// ring index, and the device advances once for all of them.
	[Test]
	public static void TwoWindowsRenderIndependentlyInOneFrame()
	{
		let shell = scope NullShell();
		Test.Assert(shell.WindowManager.CreateWindow(WindowSettings()) case .Ok(let second));

		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;

		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let a));
		defer delete a;
		Test.Assert(device.CreateRenderWindow(second, .()) case .Ok(let b));
		defer delete b;

		var frameA = a.BeginFrame();
		var frameB = b.BeginFrame();
		Test.Assert(frameA.Valid);
		Test.Assert(frameB.Valid);
		Test.Assert(frameA.FrameIndex == frameB.FrameIndex, "one ring index for the frame");
		Test.Assert(frameA.Window !== frameB.Window);

		a.EndFrame(ref frameA);
		b.EndFrame(ref frameB);
		device.AdvanceFrame();
		Test.Assert(device.CurrentFrame == 1, "one advance for the whole frame");
	}

	[Test]
	public static void SyncSizeRebuildsTheChainWhenTheWindowChanges()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice() case .Ok(let device));
		defer delete device;

		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;

		Test.Assert(!window.SyncSize(), "nothing has changed yet");

		(shell.MainWindow as NullWindow).Resize(1600, 900);
		Test.Assert(window.SyncSize(), "the change was picked up");
		Test.Assert(window.Swap.Width == 1600);
		Test.Assert(window.Swap.Height == 900);

		Test.Assert(!window.SyncSize(), "stable again");
	}

	/// A frame describes the BACK BUFFER, not the live window.
	///
	/// The two differ for exactly as long as a resize has not been synced, and every
	/// viewport and scissor downstream has to agree with the attachment actually being
	/// rendered into. Reporting the window's size instead puts them out of bounds, which
	/// on WebGPU drops the whole command buffer rather than the one call.
	[Test]
	public static void AFrameReportsTheBackbufferSizeNotTheWindowSize()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice() case .Ok(let device));
		defer delete device;

		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;

		let oldWidth = window.Swap.Width;
		let oldHeight = window.Swap.Height;
		// Resized WITHOUT a SyncSize, so the chain is still at the old size.
		(shell.MainWindow as NullWindow).Resize(oldWidth + 320, oldHeight + 240);

		var frame = window.BeginFrame();
		Test.Assert(frame.Valid);
		Test.Assert(frame.Width == oldWidth);
		Test.Assert(frame.Height == oldHeight);
		window.EndFrame(ref frame);
		device.AdvanceFrame();
	}

	/// A minimised window has no extent to render into, so the frame comes back invalid
	/// and ending it is a harmless no op: the caller skips the window and branches nowhere.
	[Test]
	public static void AMinimizedWindowYieldsAnInvalidFrame()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice() case .Ok(let device));
		defer delete device;

		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;

		(shell.MainWindow as NullWindow).SetMinimized(true);

		var frame = window.BeginFrame();
		Test.Assert(!frame.Valid);
		window.EndFrame(ref frame);
	}

	/// The desc follows the build config and the command line overrides it, so one binary
	/// can be debugged and measured without a rebuild.
	[Test]
	public static void ValidationFollowsTheBuildConfigAndTheCommandLineOverridesIt()
	{
		GraphicsDeviceDesc desc = .();
#if RELEASE
		Test.Assert(!desc.EnableValidation); // an optimized build measures the real cost
#else
		Test.Assert(desc.EnableValidation); // a dev build catches API misuse
#endif
		let configDefault = desc.EnableValidation;

		// No flag, and a null argument list: the default stands.
		String[] none = scope .("editor", "--vulkan");
		Test.Assert(ValidationSelection.FromArguments(none, configDefault) == configDefault);
		Test.Assert(ValidationSelection.FromArguments(null, configDefault) == configDefault);

		String[] off = scope .("editor", "--no-gpu-validation");
		Test.Assert(!ValidationSelection.FromArguments(off, true));
		String[] on = scope .("editor", "--gpu-validation");
		Test.Assert(ValidationSelection.FromArguments(on, false));

		// The last one given wins, and a longer argument sharing a prefix is not a match.
		String[] both = scope .("editor", "--gpu-validation", "--no-gpu-validation");
		Test.Assert(!ValidationSelection.FromArguments(both, true));
		String[] prefix = scope .("editor", "--gpu-validation-extra");
		Test.Assert(!ValidationSelection.FromArguments(prefix, false));
	}

	/// The one call every entry makes (the editor, the player, the samples): the player
	/// ignored --no-gpu-validation while the editor honoured it, so their frame times did not
	/// compare.
	[Test]
	public static void AnExecutablesDeviceTakesBothItsBackendAndItsValidationFlags()
	{
		String[] player = scope .("Sedulous.Player", "--webgpu", "--no-gpu-validation");
		let desc = GraphicsDeviceDesc.FromArguments(player);
		Test.Assert(desc.Backend == .WebGPU);
		Test.Assert(!desc.EnableValidation);

		String[] plain = scope .("Sedulous.Player");
		let defaults = GraphicsDeviceDesc.FromArguments(plain);
		Test.Assert(defaults.Backend == .Vulkan);
		Test.Assert(defaults.EnableValidation == GraphicsDeviceDesc().EnableValidation); // the config's
	}

	/// The backend scan alongside it: it owns no argument but its own, and anything
	/// unrecognised leaves the fallback standing.
	[Test]
	public static void TheBackendComesFromTheCommandLineOrTheFallback()
	{
		String[] vulkan = scope .("editor", "--vk");
		Test.Assert(BackendSelection.FromArguments(vulkan, .Null) == .Vulkan);
		String[] dx12 = scope .("editor", "--d3d12");
		Test.Assert(BackendSelection.FromArguments(dx12, .Null) == .DX12);
		String[] webgpu = scope .("editor", "--wgpu");
		Test.Assert(BackendSelection.FromArguments(webgpu, .Null) == .WebGPU);
		String[] none = scope .("editor", "--project", "Foo");
		Test.Assert(BackendSelection.FromArguments(none, .Null) == .Null);
		Test.Assert(BackendSelection.FromArguments(null, .WebGPU) == .WebGPU);
	}

	/// A profiled frame start times the slot's fence and the image apart.
	[Test]
	public static void AProfiledFrameStartTimesTheSlotsFenceAndTheImageApart()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;
		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;
		let profiler = scope Sedulous.Profiler.Profiler();
		profiler.Arm();
		InitGlobalProfiler(profiler);
		defer ShutdownGlobalProfiler();
		uint32 fences = 0;
		uint32 images = 0;
		// Three frames: the third reuses slot 0, so it waits that slot's fence.
		for (int n < 3)
		{
			profiler.BeginFrame();
			var frame = window.BeginFrame();
			Test.Assert(frame.Valid);
			window.EndFrame(ref frame);
			device.AdvanceFrame();
			profiler.EndFrame();
			let record = profiler.LatestFrame;
			Test.Assert(record != null);
			for (let thread in record.Threads)
			{
				for (let scopeEvent in thread.Scopes)
				{
					let name = profiler.NameOf(scopeEvent.Name);
					fences += (name == "Render.Acquire.Fence") ? 1 : 0;
					images += (name == "Render.Acquire.Image") ? 1 : 0;
				}
			}
		}
		profiler.Disarm();
		Test.Assert(images == 3, "every frame takes an image");
		Test.Assert((fences >= 1) && (fences <= 3), "a slot used before waits its fence");
	}

	/// A window that asks to pre-rotate, on a display that presents turned (a phone held
	/// landscape): the frame is the backbuffer, the window's size turned, and says the turn and the
	/// window's own size; the window is not made again for its backbuffer not matching its size.
	/// One that does not ask draws as the window stands.
	[Test]
	public static void APreRotatedWindowsFrameSaysItsTurnAndTheWindowsSize()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;
		NullGraphics.SetDisplayTurn(device, .Quarter);
		(shell.MainWindow as NullWindow).Resize(2400, 1080);

		var desc = RenderWindowDesc();
		desc.PreRotate = true;
		Test.Assert(device.CreateRenderWindow(shell.MainWindow, desc) case .Ok(let window));
		defer delete window;
		Test.Assert(!window.SyncSize(), "the window's size is what it was made at, turned or not");

		var frame = window.BeginFrame();
		Test.Assert(frame.Valid);
		Test.Assert(frame.PreRotation == .Quarter);
		Test.Assert((frame.Width == 1080) && (frame.Height == 2400));
		Test.Assert((frame.WindowWidth == 2400) && (frame.WindowHeight == 1080));
		window.EndFrame(ref frame);
		device.AdvanceFrame();

		// Turned upright: made again at the window's new size, still turned for the display.
		(shell.MainWindow as NullWindow).Resize(1080, 2400);
		Test.Assert(window.SyncSize());
		var upright = window.BeginFrame();
		Test.Assert(upright.Valid);
		Test.Assert((upright.Width == 2400) && (upright.WindowWidth == 1080));
		window.EndFrame(ref upright);
		device.AdvanceFrame();

		// A window that does not ask: drawn as it stands.
		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let plainWindow));
		defer delete plainWindow;
		var plain = plainWindow.BeginFrame();
		Test.Assert(plain.Valid);
		Test.Assert(plain.PreRotation == .None);
		Test.Assert(plain.Width == plain.WindowWidth);
		plainWindow.EndFrame(ref plain);
		device.AdvanceFrame();
	}

	/// One frame begun and ended; whether it rendered.
	private static bool RenderOne(GraphicsDevice device, RenderWindow window)
	{
		var frame = window.BeginFrame();
		let valid = frame.Valid;
		window.EndFrame(ref frame);
		device.AdvanceFrame();
		return valid;
	}

	/// Only a size change rebuilt the swap chain: one out of date at the window's size (a
	/// surface lost, a display change) failed every acquire, and the window stayed blank.
	[Test]
	public static void ASwapChainOutOfDateAtTheSameSizeIsMadeAgain()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;
		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;
		let swap = window.Swap as NullSwapChain;
		Test.Assert(swap != null);
		Test.Assert(RenderOne(device, window));
		let before = swap.Resizes;

		swap.NextAcquire = .Err(.OutOfDate);
		Test.Assert(!RenderOne(device, window), "this frame is lost");
		Test.Assert(RenderOne(device, window), "the next makes it again, at the same size, and renders");
		Test.Assert(swap.Resizes == before + 1);

		swap.NextPresent = .Err(.OutOfDate); // said by the present instead
		Test.Assert(RenderOne(device, window));
		Test.Assert(RenderOne(device, window));
		Test.Assert(swap.Resizes == before + 2);

		// Any other failure is not a reason to make it again.
		swap.NextAcquire = .Err(.Unknown);
		Test.Assert(!RenderOne(device, window));
		Test.Assert(RenderOne(device, window));
		Test.Assert(swap.Resizes == before + 2);
	}

	/// SyncSize ignored Resize's result and took the new size as done: a failed rebuild was
	/// never tried again, and the window went on at a size its swap chain did not have.
	[Test]
	public static void ARebuildThatFailsKeepsTheOldChainAndIsTriedAgain()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;
		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;
		let swap = window.Swap as NullSwapChain;
		Test.Assert(swap != null);
		let oldWidth = swap.Width;

		(shell.MainWindow as NullWindow).Resize(1600, 900);
		swap.NextResizeFails = true;
		Test.Assert(!window.SyncSize(), "failed: no resize happened");
		Test.Assert(swap.Width == oldWidth, "the old chain stands");
		Test.Assert(RenderOne(device, window), "the next frame tries again, succeeds, and renders");
		Test.Assert(swap.Width == 1600);
	}

	/// A preference for vsync or an uncapped frame rate applies without a restart: the swap chain is
	/// made again in the new mode, and the window keeps rendering.
	[Test]
	public static void AWindowsPresentModeChangesAtOnceItsSwapChainMadeAgainInIt()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;
		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;
		Test.Assert(RenderOne(device, window));
		Test.Assert(window.PresentMode == .Fifo);

		Test.Assert(window.SetPresentMode(.Immediate));
		Test.Assert(window.PresentMode == .Immediate);
		let swap = window.Swap as NullSwapChain;
		Test.Assert(swap != null);
		Test.Assert(swap.PresentMode == .Immediate);
		Test.Assert(swap.Width == shell.MainWindow.PixelWidth);
		Test.Assert(RenderOne(device, window));

		// Marked, since a chain made again may land where the old one was.
		swap.NextResizeFails = true;
		Test.Assert(window.SetPresentMode(.Immediate));
		Test.Assert((window.Swap === swap) && swap.NextResizeFails, "the same mode again leaves the swap chain as it is");
		swap.NextResizeFails = false;

		Test.Assert(window.SetPresentMode(.Fifo));
		Test.Assert((window.Swap as NullSwapChain).PresentMode == .Fifo);
		Test.Assert(RenderOne(device, window));
	}

	/// A surface without the mode (or a driver without tearing) refuses the swap chain: the window
	/// must not be left dark, so it is made again in its old mode.
	[Test]
	public static void APresentModeTheDeviceRefusesLeavesTheWindowInTheModeItHad()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;
		let raw = device.Raw as NullDevice;
		Test.Assert(device.CreateRenderWindow(shell.MainWindow, .()) case .Ok(let window));
		defer delete window;

		raw.RefusePresentMode = true;
		raw.RefusedPresentMode = .Immediate;
		Test.Assert(!window.SetPresentMode(.Immediate));
		Test.Assert(window.PresentMode == .Fifo);
		Test.Assert(window.Swap != null);
		Test.Assert((window.Swap as NullSwapChain).PresentMode == .Fifo);
		Test.Assert(RenderOne(device, window));
	}

	/// No swap chain can be made for a window with no pixels, so the mode waits for the next frame
	/// that has some.
	[Test]
	public static void AMinimizedWindowTakesANewPresentModeWhenItIsShownAgain()
	{
		let shell = scope NullShell();
		Test.Assert(NullGraphics.CreateDevice(2) case .Ok(let device));
		defer delete device;
		let native = shell.MainWindow as NullWindow;
		Test.Assert(device.CreateRenderWindow(native, .()) case .Ok(let window));
		defer delete window;
		let width = native.Width;
		let height = native.Height;

		native.Resize(0, 0);
		Test.Assert(window.SetPresentMode(.Mailbox));
		Test.Assert(window.PresentMode == .Mailbox);
		Test.Assert(!RenderOne(device, window), "nothing to draw into yet");

		native.Resize(width, height);
		Test.Assert(RenderOne(device, window));
		Test.Assert(window.Swap != null);
		Test.Assert((window.Swap as NullSwapChain).PresentMode == .Mailbox);
	}


	[Test]
	public static void APresentModeIsFoundByItsNameAndNamedBack()
	{
		Test.Assert(PresentModes.Find("vsync", let vsync) && (vsync == .Fifo));
		Test.Assert(PresentModes.Find("mailbox", let mailbox) && (mailbox == .Mailbox));
		Test.Assert(PresentModes.Find("immediate", let immediate) && (immediate == .Immediate));
		Test.Assert(!PresentModes.Find("uncapped", ?));
		Test.Assert(!PresentModes.Find("VSync", ?), "names are kept as written");
		for (let entry in PresentModes.Named)
			Test.Assert(PresentModes.Name(entry.Mode) == entry.Name);
		Test.Assert(PresentModes.Name(.FifoRelaxed) == "vsync", "not offered by name");
	}

}
