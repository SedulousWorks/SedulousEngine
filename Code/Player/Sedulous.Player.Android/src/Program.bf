using System;
using Sedulous.Player.AndroidMain;

namespace Sedulous.Player.Android;

/// The stock ANDROID player: the Android startup over the engine's plugins, which the player links.
class Program
{
	public static int Main(String[] args) => AndroidPlayerMain.Run(args);
}
