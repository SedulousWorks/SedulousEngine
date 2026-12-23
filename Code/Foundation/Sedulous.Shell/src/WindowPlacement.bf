using System;

namespace Sedulous.Shell;

/// Where a window goes and how big it is, in the global frame windows are placed in: what an
/// application remembers of its main window between runs and puts back. Width and Height are the
/// window's size when not maximized, the size it returns to.
struct WindowPlacement
{
	/// The share of a screen's usable room a window takes on a first run.
	public const float cFirstRunShare = 0.8f;

	public int32 X;
	public int32 Y;
	public uint32 Width;
	public uint32 Height;
	/// False: the system places the window (no screens are known).
	public bool Positioned;
	public bool Maximized;

	/// A first run's place: cFirstRunShare of the primary screen's usable room (the first screen
	/// with none primary), centred in it, and maximized. With no screens, `fallbackWidth` x
	/// `fallbackHeight` where the system puts it.
	public static WindowPlacement FirstRun(Span<Screen> screens, uint32 fallbackWidth, uint32 fallbackHeight)
	{
		var place = WindowPlacement();
		place.Maximized = true;
		let primary = Primary(screens);
		if (primary < 0)
		{
			place.Width = fallbackWidth;
			place.Height = fallbackHeight;
			return place;
		}
		let screen = screens[primary];
		place.Width = Math.Max((uint32)1, (uint32)((float)screen.UsableWidth * cFirstRunShare));
		place.Height = Math.Max((uint32)1, (uint32)((float)screen.UsableHeight * cFirstRunShare));
		place.X = screen.UsableX + (int32)((screen.UsableWidth - place.Width) / 2);
		place.Y = screen.UsableY + (int32)((screen.UsableHeight - place.Height) / 2);
		place.Positioned = true;
		return place;
	}

	/// `saved` brought onto the screens there are now: on the screen it overlaps most, made no
	/// larger than that screen's usable room and moved inside it. A place on no screen there is
	/// (one since unplugged) takes the first run's place, keeping whether it was maximized. With
	/// no screens known, the saved size where the system puts it.
	public static WindowPlacement OntoScreens(WindowPlacement saved, Span<Screen> screens)
	{
		if (screens.IsEmpty)
		{
			var unplaced = saved;
			unplaced.Positioned = false;
			return unplaced;
		}
		int best = -1;
		int64 bestArea = 0;
		for (int i < screens.Length)
		{
			let area = Overlap(saved, screens[i]);
			if (area > bestArea)
			{
				bestArea = area;
				best = i;
			}
		}
		if (best < 0)
		{
			var fresh = FirstRun(screens, saved.Width, saved.Height);
			fresh.Maximized = saved.Maximized;
			return fresh;
		}
		let screen = screens[best];
		var placed = saved;
		placed.Width = Math.Clamp(saved.Width, (uint32)1, Math.Max((uint32)1, screen.UsableWidth));
		placed.Height = Math.Clamp(saved.Height, (uint32)1, Math.Max((uint32)1, screen.UsableHeight));
		placed.X = Math.Clamp(saved.X, screen.UsableX, screen.UsableX + (int32)(screen.UsableWidth - placed.Width));
		placed.Y = Math.Clamp(saved.Y, screen.UsableY, screen.UsableY + (int32)(screen.UsableHeight - placed.Height));
		placed.Positioned = true;
		return placed;
	}

	/// The primary screen's index, the first's with none primary; -1 with no screens.
	private static int Primary(Span<Screen> screens)
	{
		for (int i < screens.Length)
		{
			if (screens[i].Primary)
				return i;
		}
		return screens.IsEmpty ? -1 : 0;
	}

	/// The area a place shares with a screen's usable room.
	private static int64 Overlap(WindowPlacement place, Screen screen)
	{
		let left = Math.Max((int64)place.X, (int64)screen.UsableX);
		let top = Math.Max((int64)place.Y, (int64)screen.UsableY);
		let right = Math.Min((int64)place.X + place.Width, (int64)screen.UsableX + screen.UsableWidth);
		let bottom = Math.Min((int64)place.Y + place.Height, (int64)screen.UsableY + screen.UsableHeight);
		return ((right > left) && (bottom > top)) ? (right - left) * (bottom - top) : 0;
	}
}
