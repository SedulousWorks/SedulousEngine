using System;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Settings;
using Sedulous.Shell;
using Sedulous.Shell.Null;
using Sedulous.VFS;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.App.Tests;

/// The editor's main window between runs: a first run's place, and the place the user left it in
/// put back the next time.
class EditorWindowPlaceTests
{
	private static Screen OneScreen()
	{
		var screen = Screen();
		screen.Id = 1;
		screen.Width = 2560;
		screen.Height = 1440;
		screen.UsableWidth = 2560;
		screen.UsableHeight = 1400;
		screen.Primary = true;
		return screen;
	}

	[Test]
	public static void AFirstRunOpensMostOfTheScreenCentredAndMaximized()
	{
		EditorSerializables.RegisterAll();
		let store = scope Settings();
		Screen[1] screens = .(OneScreen());
		let window = scope NullWindow(1, .());
		let place = scope EditorWindowPlace();
		place.Apply(window, EditorWindowPlace.Initial(store, screens), true);
		Test.Assert(window.Width == 2048);
		Test.Assert(window.Height == 1120);
		Test.Assert(window.X == 256);
		Test.Assert(window.Y == 140);
		Test.Assert(window.IsMaximized);
	}

	[Test]
	public static void ThePlaceTheUserLeavesComesBackTheNextRunThroughTheSettingsFile()
	{
		EditorSerializables.RegisterAll();
		let store = scope Settings();
		Screen[1] screens = .(OneScreen());
		let first = scope NullWindow(1, .());
		let place = scope EditorWindowPlace();
		place.Apply(first, EditorWindowPlace.Initial(store, screens), true);

		// Restored from maximized, moved and sized by the user, then maximized again: the size it
		// returns to is the one it had before.
		first.SetMaximized(false);
		first.SetSize(1200, 700);
		first.SetPosition(300, 200);
		place.Observe(first, true);
		first.SetMaximized(true);
		first.SetSize(2560, 1400);
		first.SetPosition(0, 0);
		place.Observe(first, true);
		// Minimized, it says nothing.
		first.SetMinimized(true);
		first.SetMaximized(false);
		place.Observe(first, true);
		Test.Assert(place.Remember(store));
		Test.Assert(!place.Remember(store), "the store holds it already");

		// Through the settings file.
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_window_place_test", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		CreateDirectory(dir);
		let fs = scope NativeFileSystem(dir);
		Test.Assert(EditorSettingsStore.Save(fs, store) case .Ok);
		let loaded = scope Settings();
		Test.Assert(EditorSettingsStore.Load(fs, loaded) case .Ok);

		let next = scope NullWindow(1, .());
		let again = scope EditorWindowPlace();
		again.Apply(next, EditorWindowPlace.Initial(loaded, screens), true);
		Test.Assert(next.Width == 1200);
		Test.Assert(next.Height == 700);
		Test.Assert(next.X == 300);
		Test.Assert(next.Y == 200);
		Test.Assert(next.IsMaximized);
	}

	[Test]
	public static void WhereTheSystemPlacesWindowsOnlyTheSizeAndTheMaximizeComeBack()
	{
		EditorSerializables.RegisterAll();
		let store = scope Settings();
		let section = store.Section<EditorWindowSettings>();
		section.X = 5000;
		section.Y = 5000;
		section.Width = 1000;
		section.Height = 600;
		section.Positioned = false;
		Screen[1] screens = .(OneScreen());
		let placed = EditorWindowPlace.Initial(store, screens);
		Test.Assert(!placed.Positioned);
		Test.Assert(placed.Width == 1000);
		Test.Assert(!placed.Maximized);

		let window = scope NullWindow(1, .());
		window.SetPosition(10, 20);
		let place = scope EditorWindowPlace();
		place.Apply(window, placed, false);
		Test.Assert(window.X == 10, "not moved");
		Test.Assert(window.Width == 1000);
	}

	[Test]
	public static void AWindowTheEditorDidNotPlaceIsNotRemembered()
	{
		let store = scope Settings();
		let window = scope NullWindow(1, .());
		let place = scope EditorWindowPlace();
		place.Observe(window, true);
		Test.Assert(!place.Remember(store));
		Test.Assert(store.Find<EditorWindowSettings>() == null);
	}
}
