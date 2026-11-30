using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Audio;
using static Sedulous.Audio.Tests.AudioEngineFixture;

namespace Sedulous.Audio.Tests;

/// The engine's core state machine, pumped headlessly: handles across slot generations,
/// fade then reap, pause and resume, the voice setters, the buses, and the cursor.
class AudioEngineTests
{
	/// A fresh engine has no voices, and every degenerate play is refused rather than
	/// faulting: a null clip, an empty one, and one whose bytes decode to nothing.
	///
	/// Every call on a bogus handle is a no-op too, since a handle outliving its voice is
	/// the NORMAL case rather than a caller's mistake.
	[Test]
	public static void AnEmptyOrInvalidPlayIsRefusedSafely()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		Test.Assert(engine.IsHeadless);
		Test.Assert(engine.ActiveVoiceCount == 0);

		Test.Assert(!engine.Play(null).IsValid);

		let empty = scope AudioClip();
		Test.Assert(!engine.Play(empty).IsValid);

		let garbage = scope AudioClip();
		for (int i < 64)
			garbage.EncodedData.Add((uint8)i);
		Test.Assert(!engine.Play(garbage).IsValid);

		let bogus = VoiceHandle(3, 7);
		Test.Assert(!engine.IsValidHandle(bogus));
		Test.Assert(!engine.IsPlaying(bogus));
		engine.Stop(bogus);
		engine.SetPaused(bogus, true);
		engine.SetVoiceVolume(bogus, 0.5f);
		engine.SetVoicePosition(bogus, .(1, 2, 3), .(0, 0, 0));
		engine.Update(0.1f);
	}

	/// One engine's voice names nothing in another, though both sit in the same slot.
	[Test]
	public static void AVoiceOfOneEngineIsNotAnothers()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let other = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(1.0f);
		defer delete clip;

		let mine = engine.Play(clip);
		let theirs = other.Play(clip);
		Test.Assert(mine.IsValid && theirs.IsValid);
		Test.Assert(mine.Index == theirs.Index, "the same slot in each engine");
		Test.Assert(!other.IsValidHandle(mine));
		Test.Assert(!engine.IsValidHandle(theirs));
		other.Stop(mine); // not its voice: its own plays on
		Test.Assert(other.IsPlaying(theirs));
	}

	/// A one shot runs out and reaps, and the NEXT play lands in the same slot with a new
	/// generation: the old handle stays dead, which is the whole point of the generation.
	[Test]
	public static void AOneShotReapsAndItsHandleNeverComesBack()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(0.1f);
		defer delete clip;

		let first = engine.Play(clip);
		Test.Assert(first.IsValid);
		Test.Assert(engine.IsPlaying(first));
		Test.Assert(engine.ActiveVoiceCount == 1);

		for (int i = 0; (i < 6) && engine.IsValidHandle(first); i++)
			engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(first));
		Test.Assert(engine.ActiveVoiceCount == 0);

		let second = engine.Play(clip);
		Test.Assert(second.IsValid);
		// The freed slot comes back under a new handle: the old one stays dead.
		Test.Assert(second.Index == first.Index);
		Test.Assert(second != first);
		Test.Assert(!engine.IsValidHandle(first));
		Test.Assert(engine.IsPlaying(second));
	}

	/// Stopping ALWAYS fades, and the voice stays addressable while it does: an instant cut
	/// is a click, and a click is the most audible thing an engine can do.
	[Test]
	public static void StopFadesFirstAndReapsAfterwards()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(0.5f);
		defer delete clip;

		var parameters = AudioPlayParams();
		parameters.Loop = true;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		engine.Update(0.05f);
		Test.Assert(engine.IsPlaying(voice));

		engine.Stop(voice);
		Test.Assert(engine.GetVoiceStatus(voice, let status));
		Test.Assert(status.Stopping);
		Test.Assert(!engine.IsPlaying(voice));
		// Still addressable: the fade is in flight, not finished.
		Test.Assert(engine.IsValidHandle(voice));

		// A hundred milliseconds is far past the ten the fade takes.
		engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(voice));
		Test.Assert(engine.ActiveVoiceCount == 0);
	}

	/// Pausing fades out but KEEPS the voice and its cursor; resuming fades back in.
	[Test]
	public static void PauseKeepsTheVoiceAndResumeFadesItBack()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(0.3f);
		defer delete clip;

		var parameters = AudioPlayParams();
		parameters.Loop = true;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);

		engine.SetPaused(voice, true);
		Test.Assert(!engine.IsPlaying(voice));
		Test.Assert(engine.IsValidHandle(voice));

		// A paused voice is never reaped by the passage of time, however long it is left.
		for (int i < 10)
			engine.Update(0.1f);
		Test.Assert(engine.GetVoiceStatus(voice, let status));
		Test.Assert(status.Paused);

		engine.SetPaused(voice, false);
		Test.Assert(engine.IsPlaying(voice));
	}

	/// Pitch and volume ease over a duration and hold while the voice is paused, and a timed
	/// stop fades out over its time: what a game needs to speed its music up as a clock runs
	/// down.
	[Test]
	public static void PitchAndVolumeEaseHoldWhilePausedAndATimedStopFadesOverItsTime()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(0.5f);
		defer delete clip;
		var parameters = AudioPlayParams();
		parameters.Loop = true;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		bool Near(float a, float b) => Math.Abs(a - b) < 1e-4f;

		// Eased: unchanged at once, half way at half time (the ease is symmetric), there at the
		// end.
		engine.SetVoicePitch(voice, 2.0f, 1.0f);
		engine.SetVoiceVolume(voice, 0.2f, 1.0f);
		Test.Assert(engine.GetVoiceStatus(voice, var status));
		Test.Assert(Near(status.Pitch, 1.0f));
		engine.Update(0.25f); // Update takes at most a quarter second a step: its hitch clamp
		engine.Update(0.25f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Near(status.Pitch, 1.5f));
		Test.Assert(Near(status.Volume, 0.6f));

		// Paused, the ease holds its place; resumed, it finishes.
		engine.SetPaused(voice, true);
		engine.Update(0.25f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Near(status.Pitch, 1.5f));
		engine.SetPaused(voice, false);
		engine.Update(0.25f);
		engine.Update(0.25f);
		engine.Update(0.1f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Near(status.Pitch, 2.0f));
		Test.Assert(Near(status.Volume, 0.2f));

		// A plain set lands at once and ends any ease; a rate of nought is held off (it would
		// stall the voice).
		engine.SetVoicePitch(voice, 0.5f, 1.0f);
		engine.SetVoicePitch(voice, 0.0f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Near(status.Pitch, 0.01f));
		engine.Update(0.25f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Near(status.Pitch, 0.01f));

		// A timed stop: fading (no longer playing) for its time, then reaped.
		engine.Stop(voice, 0.5f);
		Test.Assert(!engine.IsPlaying(voice));
		engine.Update(0.2f);
		Test.Assert(engine.IsValidHandle(voice));
		for (int i < 6)
			engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(voice));
	}

	/// The setters land on the slot AND on the backend, and un-looping a voice lets it run
	/// out: a live change has to reach the mixer, not just the bookkeeping.
	[Test]
	public static void TheVoiceSettersLand()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(0.5f);
		defer delete clip;

		var parameters = AudioPlayParams();
		parameters.Spatial = true;
		parameters.Loop = true;
		parameters.Pitch = 1.5f;
		parameters.Volume = 0.75f;

		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		Test.Assert(engine.GetVoiceStatus(voice, var status));
		Test.Assert(Near(status.Pitch, 1.5f));
		Test.Assert(Near(status.Volume, 0.75f));
		Test.Assert(status.Spatial);

		engine.SetVoicePitch(voice, 0.5f);
		engine.SetVoiceVolume(voice, 0.25f);
		engine.SetVoicePan(voice, -0.5f);
		engine.SetVoicePosition(voice, .(3, 4, 5), .(1, 0, 0));
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Near(status.Pitch, 0.5f));
		Test.Assert(Near(status.Volume, 0.25f));
		Test.Assert(Near(status.Position.X, 3.0f));
		Test.Assert(Near(status.Position.Z, 5.0f));

		engine.SetVoiceLooping(voice, false);
		for (int i = 0; (i < 20) && engine.IsValidHandle(voice); i++)
			engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(voice));
	}

	/// A spatial play of a stereo clip is downmixed and still plays: the mono guard warns
	/// once and fixes the imaging rather than refusing the play.
	[Test]
	public static void ASpatialStereoClipIsDownmixedAndStillPlays()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let stereo = MakeToneClip(0.2f, 8000, 2);
		defer delete stereo;

		var parameters = AudioPlayParams();
		parameters.Spatial = true;
		let voice = engine.Play(stereo, parameters);
		Test.Assert(voice.IsValid);
		Test.Assert(engine.IsPlaying(voice));

		engine.Update(0.05f);
		engine.Stop(voice);
		engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(voice));
	}

	[Test]
	public static void StopAllFadesEveryVoiceOut()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clipA = MakeToneClip(1.0f);
		let clipB = MakeToneClip(1.0f, 4000, 1);
		defer { delete clipA; delete clipB; }

		var parameters = AudioPlayParams();
		parameters.Loop = true;
		let voiceA = engine.Play(clipA, parameters);
		let voiceB = engine.Play(clipB, parameters);
		Test.Assert(voiceA.IsValid);
		Test.Assert(voiceB.IsValid);

		engine.StopAll();
		engine.Update(0.2f);
		Test.Assert(engine.ActiveVoiceCount == 0);
		Test.Assert(!engine.IsValidHandle(voiceA));
		Test.Assert(!engine.IsValidHandle(voiceB));
	}

	/// The bus knobs are independent, and a mute REMEMBERS the level it will come back to
	/// rather than overwriting it with silence.
	[Test]
	public static void TheBusVolumesAndMutesAreIndependent()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		Test.Assert(Near(engine.BusVolume(.Master), 1.0f));

		engine.SetBusVolume(.Music, 0.3f);
		Test.Assert(Near(engine.BusVolume(.Music), 0.3f));
		Test.Assert(Near(engine.BusVolume(.Effects), 1.0f));

		engine.SetBusMuted(.Music, true);
		Test.Assert(engine.BusMuted(.Music));
		Test.Assert(Near(engine.BusVolume(.Music), 0.3f));

		engine.SetBusMuted(.Music, false);
		Test.Assert(!engine.BusMuted(.Music));
		Test.Assert(Near(engine.BusVolume(.Music), 0.3f));
	}

	/// The master gain clamps at silence but is NOT clamped above one: a boost is a
	/// legitimate ask, whereas a negative gain would invert the phase.
	[Test]
	public static void TheMasterVolumeClampsAtSilenceAndAllowsABoost()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		Test.Assert(Near(engine.MasterVolume, 1.0f));

		engine.SetMasterVolume(0.25f);
		Test.Assert(Near(engine.MasterVolume, 0.25f));

		engine.SetMasterVolume(-3.0f);
		Test.Assert(Near(engine.MasterVolume, 0.0f));

		engine.SetMasterVolume(2.0f);
		Test.Assert(Near(engine.MasterVolume, 2.0f));
	}

	/// The reported cursor is the voice's TRUE one: it advances with the data the mixer
	/// consumed rather than with wall time, holds still while paused, and wraps on a loop.
	[Test]
	public static void TheCursorFollowsTheMixerAndWrapsOnALoop()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(1.0f);
		defer delete clip;

		var parameters = AudioPlayParams();
		parameters.AllowDedupe = false;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);

		Test.Assert(engine.GetVoiceStatus(voice, var status));
		let start = status.CursorSeconds;
		Test.Assert(start >= 0.0f);
		Test.Assert(start < 0.05f);

		// About three hundred milliseconds of mixing.
		for (int i < 18)
			engine.Update(1.0f / 60.0f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(status.CursorSeconds > (start + 0.2f));
		Test.Assert(status.CursorSeconds < 0.6f);
		let mid = status.CursorSeconds;

		engine.SetPaused(voice, true);
		for (int i < 12)
			engine.Update(1.0f / 60.0f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Near(status.CursorSeconds, mid, 0.02f));
		engine.SetPaused(voice, false);

		// A quarter second loop pumped for six tenths reads back INSIDE the clip.
		let shortClip = MakeToneClip(0.25f, 8000, 1);
		defer delete shortClip;

		var loopParams = AudioPlayParams();
		loopParams.Loop = true;
		loopParams.AllowDedupe = false;
		let looping = engine.Play(shortClip, loopParams);
		Test.Assert(looping.IsValid);
		for (int i < 36)
			engine.Update(1.0f / 60.0f);
		Test.Assert(engine.GetVoiceStatus(looping, out status));
		Test.Assert(engine.IsPlaying(looping));
		Test.Assert(status.CursorSeconds >= 0.0f);
		Test.Assert(status.CursorSeconds < 0.26f);
	}

	/// Suspended for the background, the voices stay where they are.
	[Test]
	public static void SuspendedForTheBackgroundTheVoicesStayWhereTheyAre()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(0.3f);
		defer delete clip;

		var parameters = AudioPlayParams();
		parameters.Loop = true;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		Test.Assert(!engine.IsSuspended);

		engine.Suspend();
		Test.Assert(engine.IsSuspended);
		engine.Suspend(); // once is enough; a second changes nothing
		Test.Assert(engine.IsSuspended);
		Test.Assert(engine.IsValidHandle(voice), "the output stops, not the voices");
		Test.Assert(engine.IsPlaying(voice));

		engine.Resume();
		Test.Assert(!engine.IsSuspended);
		Test.Assert(engine.IsPlaying(voice));
		engine.Stop(voice);
		engine.Update(0.1f);
	}

	/// A voice starts part way into its clip when asked, and a seek moves its cursor; it plays on
	/// from there. The active voices list it.
	[Test]
	public static void AVoiceStartsPartWayIntoItsClipAndASeekMovesItsCursor()
	{
		let engine = scope AudioEngine(HeadlessSettings!());
		let clip = MakeToneClip(2.0f);
		defer delete clip;
		var parameters = AudioPlayParams();
		parameters.AllowDedupe = false;
		parameters.StartSeconds = 1.0f;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		Test.Assert(engine.GetVoiceStatus(voice, var status));
		Test.Assert(Math.Abs(status.CursorSeconds - 1.0f) < 0.03f, scope $"started at {status.CursorSeconds}");
		let active = scope List<VoiceHandle>();
		engine.ActiveVoices(active);
		Test.Assert((active.Count == 1) && (active[0] == voice));

		engine.Update(0.1f);
		engine.SeekVoice(voice, 0.25f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Math.Abs(status.CursorSeconds - 0.25f) < 0.02f, scope $"sought to {status.CursorSeconds}");
		engine.Update(0.1f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert((status.CursorSeconds > 0.3f) && (status.CursorSeconds < 0.45f), scope $"played on to {status.CursorSeconds}");
	}
}
