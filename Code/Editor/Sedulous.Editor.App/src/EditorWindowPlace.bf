using System;
using Sedulous.Shell;
using Sedulous.Settings;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.App;

/// The editor's main window between runs: put where the user left it, or on a first run most of
/// the primary screen, centred and maximized; watched while the editor runs, and remembered when
/// it closes.
class EditorWindowPlace
{
	/// The window's size where no screen is known.
	public const uint32 cFallbackWidth = 1600;
	public const uint32 cFallbackHeight = 900;

	private WindowPlacement mPlace;
	private bool mApplied = false;

	/// Where the window goes this run: the remembered place brought onto the screens there are,
	/// or a first run's.
	public static WindowPlacement Initial(Settings store, Span<Screen> screens)
	{
		let saved = store.Find<EditorWindowSettings>();
		if ((saved == null) || (saved.Width == 0) || (saved.Height == 0))
			return WindowPlacement.FirstRun(screens, cFallbackWidth, cFallbackHeight);
		var place = WindowPlacement();
		place.X = saved.X;
		place.Y = saved.Y;
		place.Width = saved.Width;
		place.Height = saved.Height;
		place.Positioned = saved.Positioned;
		place.Maximized = saved.Maximized;
		if (!saved.Positioned)
			return place; // no place to bring back: the size, the maximize, and the system's choice of where
		return WindowPlacement.OntoScreens(place, screens);
	}

	/// Puts `window` at `place` (still hidden, so it shows there): its size, its position where the
	/// application places windows (`placesWindows`), and maximized when it was.
	public void Apply(IWindow window, WindowPlacement place, bool placesWindows)
	{
		window.SetSize(place.Width, place.Height);
		if (place.Positioned && placesWindows)
			window.SetPosition(place.X, place.Y);
		if (place.Maximized)
			window.Maximize();
		mPlace = place;
		mPlace.Positioned = place.Positioned && placesWindows;
		mApplied = true;
	}

	/// Once a frame: the window's size and place while it is neither maximized nor minimized (what
	/// it returns to), and whether it is maximized while it is not minimized. Nothing before
	/// Apply: a window the editor did not place is not its to remember.
	public void Observe(IWindow window, bool placesWindows)
	{
		if (!mApplied || (window == null) || window.IsMinimized)
			return;
		mPlace.Maximized = window.IsMaximized;
		if (mPlace.Maximized)
			return;
		mPlace.Width = window.Width;
		mPlace.Height = window.Height;
		mPlace.Positioned = placesWindows;
		if (placesWindows)
		{
			mPlace.X = window.X;
			mPlace.Y = window.Y;
		}
	}

	/// Writes what Observe saw into `store`; false when there was nothing to write or the store
	/// already holds it.
	public bool Remember(Settings store)
	{
		if (!mApplied || (mPlace.Width == 0) || (mPlace.Height == 0))
			return false;
		let current = store.Find<EditorWindowSettings>();
		if ((current != null) && (current.X == mPlace.X) && (current.Y == mPlace.Y)
			&& (current.Width == mPlace.Width) && (current.Height == mPlace.Height)
			&& (current.Positioned == mPlace.Positioned) && (current.Maximized == mPlace.Maximized))
			return false;
		let section = store.Section<EditorWindowSettings>();
		section.X = mPlace.X;
		section.Y = mPlace.Y;
		section.Width = mPlace.Width;
		section.Height = mPlace.Height;
		section.Positioned = mPlace.Positioned;
		section.Maximized = mPlace.Maximized;
		return true;
	}
}
