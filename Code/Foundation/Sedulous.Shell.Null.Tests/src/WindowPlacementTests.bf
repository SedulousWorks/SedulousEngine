using System;
using Sedulous.Shell;

namespace Sedulous.Shell.Null.Tests;

/// Where a main window goes: a first run's share of the primary screen, centred and maximized,
/// and a remembered place brought back onto the screens there are.
class WindowPlacementTests
{
	private static Screen Make(int32 x, int32 y, uint32 width, uint32 height, uint32 taskbar, bool primary)
	{
		var screen = Screen();
		screen.Id = 1;
		screen.X = x;
		screen.Y = y;
		screen.Width = width;
		screen.Height = height;
		screen.UsableX = x;
		screen.UsableY = y;
		screen.UsableWidth = width;
		screen.UsableHeight = height - taskbar;
		screen.Primary = primary;
		return screen;
	}

	private static WindowPlacement Saved(int32 x, int32 y, uint32 width, uint32 height, bool maximized)
	{
		var place = WindowPlacement();
		place.X = x;
		place.Y = y;
		place.Width = width;
		place.Height = height;
		place.Positioned = true;
		place.Maximized = maximized;
		return place;
	}

	[Test]
	public static void AFirstRunTakesMostOfThePrimaryScreensUsableRoomCentredAndMaximized()
	{
		Screen[2] screens = .(Make(-1920, 0, 1920, 1080, 0, false), Make(0, 0, 2560, 1440, 40, true));
		let place = WindowPlacement.FirstRun(screens, 1600, 900);
		Test.Assert(place.Width == 2048); // 80% of 2560
		Test.Assert(place.Height == 1120); // 80% of the 1400 the taskbar leaves
		Test.Assert(place.X == 256);
		Test.Assert(place.Y == 140);
		Test.Assert(place.Positioned);
		Test.Assert(place.Maximized);
	}

	[Test]
	public static void WithNoScreensAFirstRunTakesTheFallbackSizeWhereTheSystemPutsIt()
	{
		let place = WindowPlacement.FirstRun(.(), 1600, 900);
		Test.Assert(place.Width == 1600);
		Test.Assert(place.Height == 900);
		Test.Assert(!place.Positioned);
		Test.Assert(place.Maximized);
	}

	[Test]
	public static void ASavedPlaceOnAScreenComesBackAsItWas()
	{
		Screen[2] screens = .(Make(0, 0, 2560, 1440, 40, true), Make(2560, 0, 1920, 1080, 0, false));
		let saved = Saved(2700, 100, 1200, 800, false);
		let placed = WindowPlacement.OntoScreens(saved, screens);
		Test.Assert(placed.X == saved.X);
		Test.Assert(placed.Y == saved.Y);
		Test.Assert(placed.Width == saved.Width);
		Test.Assert(placed.Height == saved.Height);
		Test.Assert(!placed.Maximized);
	}

	[Test]
	public static void ASavedPlacePartlyOffItsScreenIsMovedAndShrunkInsideIt()
	{
		Screen[1] screens = .(Make(0, 0, 1920, 1080, 40, true));
		let placed = WindowPlacement.OntoScreens(Saved(1500, -50, 2400, 900, false), screens);
		Test.Assert(placed.Width == 1920);
		Test.Assert(placed.Height == 900);
		Test.Assert(placed.X == 0);
		Test.Assert(placed.Y == 0);
	}

	[Test]
	public static void ASavedPlaceOnAScreenNoLongerThereTakesTheFirstRunsPlaceAndKeepsItsMaximize()
	{
		Screen[1] screens = .(Make(0, 0, 1920, 1080, 0, true));
		let placed = WindowPlacement.OntoScreens(Saved(3000, 200, 1200, 800, false), screens);
		Test.Assert(placed.Width == 1536);
		Test.Assert(placed.Height == 864);
		Test.Assert(placed.X == 192);
		Test.Assert(placed.Y == 108);
		Test.Assert(!placed.Maximized);
	}

	/// The null window records a maximize, and a test plays the user restoring it.
	[Test]
	public static void TheNullWindowRecordsAMaximize()
	{
		let shell = scope NullShell();
		let window = shell.MainWindow;
		Test.Assert(!window.IsMaximized);
		window.Maximize();
		Test.Assert(window.IsMaximized);
		(window as NullWindow).SetMaximized(false);
		Test.Assert(!window.IsMaximized);
	}
}
