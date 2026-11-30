using System;
using Sedulous.Runtime;
using Sedulous.VFS;
using Sedulous.VFS.Pak;

namespace Sedulous.Engine.Player;

/// What a player run was asked for on the way in.
class PlayerOptions
{
	public String ProjectDir = new .() ~ delete _;
	/// A source database path. Empty takes the manifest's own default scene.
	public String SceneOverride = new .() ~ delete _;
	/// A quality level's label to start at, ahead of the saved choice; not kept. Empty starts
	/// where the game would.
	public String QualityOverride = new .() ~ delete _;
	/// A present mode's name to start in, ahead of the saved choice; not kept.
	public String PresentModeOverride = new .() ~ delete _;
	/// The mode the window is made in, from the manifest and PresentModeOverride where the host reads
	/// them before the window exists (the desktop's); the run's start switches to the player's
	/// saved choice.
	public Sedulous.RHI.PresentMode PresentMode = .Fifo;
	/// Above nought exits after that many seconds, which is what a smoke run wants.
	public float ExitAfterSeconds = 0.0f;
	/// The game's mounts made by the host (an Android app's, read from its APK); null, they come
	/// from ProjectDir. OWNED until the application takes them at startup.
	public IFileSystem GameRoot = null ~ delete _;
	public PakFileSystem ContentPak = null ~ delete _;
}
