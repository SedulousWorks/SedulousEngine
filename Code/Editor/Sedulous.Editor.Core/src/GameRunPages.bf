using System;

namespace Sedulous.Editor.Core;

/// A page that runs the game (a Game tab), as the editor's own tools ask it: whether its run holds
/// play in editor's saves, which it writes as it stops. Play in editor implements it.
interface IGameRunPage
{
	/// A run is going, or waits on the cook to start.
	bool HoldsPlaySaves { get; }
}

static class GameRunPages
{
	/// Whether a Game tab's run holds play in editor's saves now, so what would write them waits.
	public static bool AnyHoldsPlaySaves(EditorContext context)
	{
		for (let page in context.OpenPages)
		{
			let run = page as IGameRunPage;
			if ((run != null) && run.HoldsPlaySaves)
				return true;
		}
		return false;
	}
}
