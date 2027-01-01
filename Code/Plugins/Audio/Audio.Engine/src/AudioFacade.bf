using System;
using Sedulous.Core;
using Sedulous.Audio;
using Sedulous.Resource;
using Sedulous.Run;
using Sedulous.Script;

namespace Sedulous.Engine.Audio;

/// `Audio`: the run's music and one shots, by asset id, and the buses. The subsystem's own
/// (AudioSubsystem makes and offers them): one to scripts outside every run, on the application's
/// services, and one per run, among the run's services, which its scripts find first.
///
/// One per run: a run's own carries the run, so
/// what its scripts play goes into the run (the run's stop, pause and mute reach it) and its
/// bus volumes are the run's own (a game's options sliders never move the editor's buses or
/// another run's). A facade with no run plays outside every run, on the engine's buses.
[Scriptable, ServiceFacade("Audio")]
class AudioFacade
{
	/// BORROWED: the subsystem. The resources come through a getter, read per call, since
	/// an application's manager may be handed over after the facade is made.
	private AudioSubsystem mAudio;
	private delegate ResourceManager() mResources ~ delete _;
	/// BORROWED: the run this facade plays into (a ApplicationRun); null is outside every run.
	private IRun mRun;

	public this(AudioSubsystem audio, delegate ResourceManager() resources, IRun run = null)
	{
		mAudio = audio;
		mResources = resources;
		mRun = run;
	}

	private ResourceManager Resources => (mResources != null) ? mResources() : null;
	private Proxy<AudioClip> Clip(Guid id) => ((Resources != null) && (id != Guid())) ? Resources.Bind<AudioClip>(id) : default;
	private Proxy<SoundCue> Cue(Guid id) => ((Resources != null) && (id != Guid())) ? Resources.Bind<SoundCue>(id) : default;
	/// A voice played by id: what it plays stays loaded while it does (nothing else holds it).
	private VoiceHandle Held(VoiceHandle voice, ResourceHandle handle)
	{
		mAudio?.HoldWhilePlaying(voice, handle);
		return voice;
	}
	private AudioEngine Engine => mAudio?.Engine;
	/// The run's group, made on first use; nought outside a run.
	private uint64 RunGroup => ((mAudio != null) && (mRun != null)) ? mAudio.RunGroupFor(mRun) : 0;

	/// A clip once, on a bus; an invalid voice when the clip did not resolve.
	[Scriptable]
	public VoiceHandle PlayOneShot(Guid clip, AudioBus bus = .Effects, float volume = 1.0f, float pitch = 1.0f)
	{
		let resolved = Clip(clip);
		return ((resolved.Get != null) && (mAudio != null)) ? Held(mAudio.PlayOneShot(resolved.Get, bus, volume, pitch, RunGroup), resolved.Handle) : .();
	}
	[Scriptable]
	public VoiceHandle PlayOneShot3D(Guid clip, Float3 position)
	{
		let resolved = Clip(clip);
		var parameters = AudioPlayParams();
		parameters.RunGroup = RunGroup;
		return ((resolved.Get != null) && (mAudio != null)) ? Held(mAudio.PlayOneShot3D(resolved.Get, position, parameters), resolved.Handle) : .();
	}
	[Scriptable]
	public VoiceHandle PlayCue(Guid cue, AudioBus bus = .Effects)
	{
		let resolved = Cue(cue);
		return ((resolved.Get != null) && (mAudio != null)) ? Held(mAudio.PlayCueOneShot(resolved.Get, bus, RunGroup), resolved.Handle) : .();
	}
	[Scriptable]
	public VoiceHandle PlayCue3D(Guid cue, Float3 position)
	{
		let resolved = Cue(cue);
		var parameters = AudioPlayParams();
		parameters.RunGroup = RunGroup;
		return ((resolved.Get != null) && (mAudio != null)) ? Held(mAudio.PlayCueOneShot3D(resolved.Get, position, parameters), resolved.Handle) : .();
	}
	/// The music track, cross faded from the run's last.
	[Scriptable]
	public VoiceHandle PlayMusic(Guid clip, float crossFadeSeconds = 1.0f, float volume = 1.0f)
	{
		let resolved = Clip(clip);
		return ((resolved.Get != null) && (mAudio != null)) ? Held(mAudio.PlayMusic(resolved.Get, crossFadeSeconds, volume, RunGroup), resolved.Handle) : .();
	}
	/// The run's music, faded out.
	[Scriptable]
	public void StopMusic(float fadeSeconds = 1.0f) => mAudio?.StopMusic(fadeSeconds, RunGroup);

	// ---- by content path: the asset as the project names it ("Audio/Jump") ----
	// A path resolves by type: a clip plays, a cue resolves one weighted variant. One that
	// names nothing playable gives an invalid voice; a script never faults over content.

	[Scriptable]
	public VoiceHandle PlayOneShotPath(StringView path, AudioBus bus = .Effects) =>
		((mAudio != null) && (Resources != null)) ? mAudio.PlayOneShotByPath(Resources, path, bus, RunGroup) : .();
	[Scriptable]
	public VoiceHandle PlayOneShot3DPath(StringView path, Float3 position) =>
		((mAudio != null) && (Resources != null)) ? mAudio.PlayOneShot3DByPath(Resources, path, position, RunGroup) : .();
	[Scriptable]
	public VoiceHandle PlayCuePath(StringView path, AudioBus bus = .Effects) =>
		((mAudio != null) && (Resources != null)) ? mAudio.PlayCueByPath(Resources, path, bus, RunGroup) : .();
	/// The music track by path, cross faded from the run's last.
	[Scriptable]
	public VoiceHandle PlayMusicPath(StringView path, float crossFadeSeconds = 1.0f) =>
		((mAudio != null) && (Resources != null)) ? mAudio.PlayMusicByPath(Resources, path, Math.Max(crossFadeSeconds, 0.0f), RunGroup) : .();

	// ---- a playing voice: what a game changes while it plays (its music's speed) ----

	/// The run's music voice, invalid when none is playing.
	[Scriptable]
	public VoiceHandle MusicVoice() => (Engine != null) ? Engine.MusicVoice(RunGroup) : .();
	[Scriptable]
	public bool IsVoicePlaying(VoiceHandle voice) => (Engine != null) && Engine.IsPlaying(voice);
	/// Stops a voice, fading out over `fadeSeconds` (at least the click free window).
	[Scriptable]
	public void StopVoice(VoiceHandle voice, float fadeSeconds = 0.0f) => Engine?.Stop(voice, fadeSeconds);
	[Scriptable]
	public void SetVoicePaused(VoiceHandle voice, bool paused) => Engine?.SetPaused(voice, paused);
	/// The volume at once, or eased there over `seconds`.
	[Scriptable]
	public void SetVoiceVolume(VoiceHandle voice, float volume, float seconds = 0.0f) => Engine?.SetVoiceVolume(voice, volume, seconds);
	/// The pitch, the playback rate (tempo and pitch together: 1.2 plays twenty percent faster
	/// and higher), at once or eased there over `seconds`.
	[Scriptable]
	public void SetVoicePitch(VoiceHandle voice, float pitch, float seconds = 0.0f) => Engine?.SetVoicePitch(voice, pitch, seconds);
	/// Moves a voice's playhead to `seconds` into its clip (a cutscene keeping its sound on its
	/// timeline, a track resumed where it was left).
	[Scriptable]
	public void SeekVoice(VoiceHandle voice, float seconds) => Engine?.SeekVoice(voice, seconds);
	/// Where a voice's playhead is, in seconds into its clip; nought for a voice that is gone.
	[Scriptable]
	public float VoicePosition(VoiceHandle voice)
	{
		let engine = Engine;
		if (engine == null)
			return 0.0f;
		return engine.GetVoiceStatus(voice, let status) ? status.CursorSeconds : 0.0f;
	}
	/// A clip's length in seconds; nought when the id names no clip.
	[Scriptable]
	public float ClipDuration(Guid clip)
	{
		let resolved = Clip(clip);
		return (resolved.Get != null) ? resolved.Get.DurationSeconds : 0.0f;
	}

	/// A fixed bus's volume: the run's own in a run, the engine's outside one.
	[Scriptable]
	public void SetBusVolume(AudioBus bus, float volume)
	{
		let engine = Engine;
		if (engine == null)
			return;
		let clamped = Math.Clamp(volume, 0.0f, 4.0f);
		let run = RunGroup;
		if (run != 0)
			engine.SetRunBusVolume(run, bus, clamped);
		else
			engine.SetBusVolume(bus, clamped);
	}
	[Scriptable]
	public float BusVolume(AudioBus bus)
	{
		let engine = Engine;
		if (engine == null)
			return 1.0f;
		let run = RunGroup;
		return (run != 0) ? engine.RunBusVolume(run, bus) : engine.BusVolume(bus);
	}
	[Scriptable]
	public void SetBusMuted(AudioBus bus, bool muted)
	{
		let engine = Engine;
		if (engine == null)
			return;
		let run = RunGroup;
		if (run != 0)
			engine.SetRunBusMuted(run, bus, muted);
		else
			engine.SetBusMuted(bus, muted);
	}
	[Scriptable]
	public bool BusMuted(AudioBus bus)
	{
		let engine = Engine;
		if (engine == null)
			return false;
		let run = RunGroup;
		return (run != 0) ? engine.RunBusMuted(run, bus) : engine.BusMuted(bus);
	}

	/// A bus's volume by name: the four fixed names (master, effects, music, ui, any case)
	/// first, then the applied layout's named buses; the run's own in a run, the bus's
	/// outside one. An unknown name changes nothing.
	[Scriptable]
	public void SetNamedBusVolume(StringView name, float volume)
	{
		let engine = Engine;
		if (engine == null)
			return;
		let clamped = Math.Clamp(volume, 0.0f, 4.0f);
		if (AudioBusNames.TryParse(name, let fixedBus))
		{
			SetBusVolume(fixedBus, clamped);
			return;
		}
		let run = RunGroup;
		if (run != 0)
			engine.SetRunNamedBusVolume(run, name, clamped);
		else
			engine.SetNamedBusVolume(name, clamped);
	}
	[Scriptable]
	public float NamedBusVolume(StringView name)
	{
		let engine = Engine;
		if (engine == null)
			return 1.0f;
		if (AudioBusNames.TryParse(name, let fixedBus))
			return BusVolume(fixedBus);
		let run = RunGroup;
		if (run != 0)
			return engine.RunNamedBusVolume(run, name);
		// An unknown bus reads as untouched, full volume, not silent.
		return engine.HasNamedBus(name) ? engine.NamedBusVolume(name) : 1.0f;
	}
	[Scriptable]
	public void SetNamedBusMuted(StringView name, bool muted)
	{
		let engine = Engine;
		if (engine == null)
			return;
		if (AudioBusNames.TryParse(name, let fixedBus))
		{
			SetBusMuted(fixedBus, muted);
			return;
		}
		let run = RunGroup;
		if (run != 0)
			engine.SetRunNamedBusMuted(run, name, muted);
		else
			engine.SetNamedBusMuted(name, muted);
	}
	[Scriptable]
	public bool NamedBusMuted(StringView name)
	{
		let engine = Engine;
		if (engine == null)
			return false;
		if (AudioBusNames.TryParse(name, let fixedBus))
			return BusMuted(fixedBus);
		let run = RunGroup;
		return (run != 0) ? engine.RunNamedBusMuted(run, name) : engine.NamedBusMuted(name);
	}
}
