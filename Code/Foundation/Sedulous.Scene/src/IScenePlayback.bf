using System;

namespace Sedulous.Scene;

/// A system whose components play and then end (particles: an effect that runs out; audio: a
/// sound that is not looping), so a transient entity can tell when everything under it has
/// finished.
interface IScenePlayback
{
	/// Whether `entity` has a component of this system that is playing, or that is set to play
	/// and has not started yet (its content still loading). False when it has none, or it ended.
	bool IsPlaying(EntityHandle entity);
}
