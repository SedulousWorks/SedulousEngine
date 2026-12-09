using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;

// A clip and its engines share the clip's id and its destruction hook.
using internal Sedulous.Audio;

namespace Sedulous.Audio;

/// The audio engine: the mixer, over an audio backend's output (IAudioOutput).
///
/// It keeps every policy above the backend: the buses and their effects, each run's and scene's
/// groups, the voice pool, music, the distance low-pass and the reverb, built from the output's
/// graph of nodes. Clips are decoded by the engine (AudioCodec): in full before they play, or ahead
/// of the voice for a streamed clip and one kept compressed (AudioPcmStream), so every backend is
/// handed the same samples. The backend is the active one of AudioBackends; with none registered
/// there is no audio.
///
/// A FIXED voice pool with generation checked handles, priority stealing and a recent play
/// merge, rather than unbounded voices: a game that can spawn a thousand sounds in a frame
/// will, and the pool is what makes that survivable.
///
/// Stopping and pausing ALWAYS fade, over about ten milliseconds, and a voice is reaped on
/// the caller's own thread once the fade lands. An instant cut is a click, and a click is the
/// most audible thing an engine can do.
///
/// HEADLESS mode opens no device at all and pumps the mixer from the update, so the whole
/// state machine runs deterministically in a test, in the cooker, and on a machine with no
/// sound card. Asking for a device and not getting one falls back to it rather than failing.
///
/// Every call belongs on ONE thread, the caller's; the backend owns the device and the mixing
/// thread. A stream's decoding ahead runs as a job on the global job system, or in Update where
/// there is no worker.
class AudioEngine
{
	private const float cDegreesToRadians = 3.14159265358979323846f / 180.0f;

	/// A clip decoded for the output, and the buffers made over it. The output does not copy, so
	/// this owns the frames; the clip being destroyed takes this entry out first (ForgetClip).
	private class RegisteredClip
	{
		public List<float> DecodedFrames = new .() ~ delete _;
		public AudioBufferId Buffer = .();
		/// The spatial downmix.
		public List<float> MonoFrames = new .() ~ delete _;
		public AudioBufferId MonoBuffer = .();
		/// Did not decode: not tried again.
		public bool Failed = false;
	}

	/// A stream voice's decoding ahead, and the job filling it now (null or done: none).
	private class EngineStream
	{
		public AudioPcmStream Stream = new .() ~ delete _;
		public Counter Fill = null ~ delete _;
		/// What it decodes: a clip being destroyed waits for its fill (ForgetClip). BORROWED.
		public AudioClip Clip = null;

		public bool Filling => (Fill != null) && (Fill.Value != 0);
	}

	private struct DedupeEntry
	{
		public double Time;
		public VoiceHandle Handle;
	}

	/// One link of an effect chain.
	private struct BusEffectNode
	{
		public AudioBusEffectKind Kind;
		public AudioNodeId Node;
		/// Set only for a reverb, whose state lives here rather than in the backend.
		public ReverbNode Reverb;
	}

	/// The engine's reverb as the output's DSP stage: the maths is ours, the node is the backend's.
	private class ReverbNode : IAudioDsp
	{
		public AudioNodeId Node = .();
		public FreeverbState State = new .() ~ delete _;

		/// One block, ON THE AUDIO THREAD. Anything but stereo passes straight through: Freeverb's
		/// topology IS a stereo one, and a wrong-width guess is worse than no reverb.
		public void Process(float* framesIn, float* framesOut, uint32 frames, uint32 channels)
		{
			if ((channels == 2) && State.IsInitialized)
				State.ProcessStereo(framesIn, framesOut, frames);
			else
				Internal.MemCpy(framesOut, framesIn, (int)frames * (int)channels * sizeof(float));
		}
	}

	/// A named custom bus, realised as one more group parented per the layout.
	private class CustomBusData
	{
		public String Name = new .() ~ delete _;
		/// The parent when there is no custom one.
		public AudioBus FixedParent = .Master;
		/// An index into the custom buses, or negative.
		public int32 ParentCustom = -1;
		public float Volume = 1.0f;
		public bool Muted = false;
		public AudioNodeId Group = .();
		public List<BusEffectNode> Effects = new .() ~ delete _;
		/// Runs' and scenes' child groups under this bus, made lazily, the way the fixed buses
		/// have a child per run and per scene: a voice on this bus routes scene child, run child,
		/// this bus, so the run's and the scene's stop, pause, mute and gains reach it through
		/// the graph.
		public Dictionary<uint64, AudioNodeId> RunChildren = new .() ~ delete _;
		public Dictionary<uint64, AudioNodeId> SceneChildren = new .() ~ delete _;
	}

	/// A value eased from `From` to `To` over `Duration` seconds; inactive is settled.
	private struct VoiceRamp
	{
		public float From = 0.0f;
		public float To = 0.0f;
		public float Elapsed = 0.0f;
		public float Duration = 0.0f;
		public bool Active = false;

		public this() {}

		public void Start(float current, float target, float seconds) mut
		{
			From = current;
			To = target;
			Elapsed = 0.0f;
			Duration = seconds;
			Active = true;
		}

		/// Advances by `dt` and answers the value now, eased in and out so a speed up has no
		/// corner.
		public float Advance(float dt) mut
		{
			Elapsed += dt;
			if (Elapsed >= Duration)
			{
				Active = false;
				return To;
			}
			let t = Elapsed / Duration;
			return From + (To - From) * (t * t * (3.0f - 2.0f * t));
		}
	}

	/// One pool slot.
	private class VoiceSlot
	{
		public AudioNodeId Voice = .();
		/// A stream voice's decoding ahead (OWNED until retired).
		public EngineStream Stream = null;
		/// While it plays; invalid when free.
		public VoiceHandle Handle = .();
		public VoiceState State = .Free;
		public uint8 Priority = 0;
		/// When it was played (mPlaySerial): the oldest of a tie is taken.
		public uint64 Started = 0;
		public bool Spatial = false;
		public bool Looping = false;

		/// Non empty means it routes through a named bus.
		public String CustomBusName = new .() ~ delete _;

		public Float3 Position = .(0, 0, 0);
		public float Volume = 1.0f;
		public float Pitch = 1.0f;
		/// SetVoiceVolume and SetVoicePitch over a duration.
		public VoiceRamp VolumeRamp = .();
		public VoiceRamp PitchRamp = .();
		public AudioBus Bus = .Effects;
		public uint64 SceneGroup = 0;
		/// The run this voice belongs to: its own, or its scene group's.
		public uint64 RunGroup = 0;
		/// BORROWED: the caller keeps the clip alive.
		public AudioClip Clip = null;

		/// A splitter at the END of the chain: its first output is the dry path to the group,
		/// its second feeds the scene's send reverb in parallel. Null when the voice was
		/// played with no send.
		public AudioNodeId SplitterNode = .();
		public float ReverbSend = 0.0f;

		/// The distance filter, between the voice and its group.
		public AudioNodeId LowpassNode = .();
		public float LowpassFloorHz = 0.0f;
		public float LowpassMinDistance = 1.0f;
		public float LowpassMaxDistance = 100.0f;
		public float LowpassCutoffHz = 0.0f;
	}

	/// A stolen voice's tail, fading out where nothing can address it.
	private class DyingVoice
	{
		public AudioNodeId Voice = .();
		public AudioNodeId Lowpass = .();
		public AudioNodeId Splitter = .();
		public EngineStream Stream = null;
		public AudioClip Clip = null;
	}

	/// One scene's child groups, made lazily under each bus it actually uses.
	private class SceneGroupData
	{
		/// The run whose groups this scene nests under; nought is the buses.
		public uint64 RunGroup = 0;
		public AudioNodeId[AudioBus.Count] Groups;
		public bool Paused = false;

		/// The zone reverb on the scene's own effects group.
		public ReverbNode Reverb = null;
		public float ReverbWet = 0.0f;

		/// The per voice send target: a WET ONLY reverberator fed by the voices' splitters,
		/// straight into the effects bus. A zone retunes its room; whether it is heard is the
		/// VOICE's own knob rather than the zone's.
		public ReverbNode SendReverb = null;
	}

	/// One running game's groups: a child under each bus the run uses (lazy), the run's own
	/// bus gains, its music slot, and its whole run pause, mute and volume. The scene groups of
	/// the run parent under these instead of the buses.
	private class RunGroupData
	{
		/// The run's own gain for one of a layout's custom buses, kept by name across a
		/// rebuild.
		public class NamedGain
		{
			public String Name = new .() ~ delete _;
			public float Gain = 1.0f;
			public bool Muted = false;
		}

		public AudioNodeId[AudioBus.Count] Groups;
		public float[AudioBus.Count] BusGain = .(1.0f, 1.0f, 1.0f, 1.0f);
		public bool[AudioBus.Count] BusMuted;
		public float Volume = 1.0f;
		public bool Paused = false;
		public bool Muted = false;
		/// Ramps toward nought (muted) or one over cRunMuteFadeSeconds.
		public float MuteFactor = 1.0f;
		public VoiceHandle MusicVoice = .();
		public List<NamedGain> NamedGains = new .() ~ DeleteContainerAndItems!(_);

		public NamedGain FindNamed(StringView name)
		{
			for (let entry in NamedGains)
			{
				if (entry.Name == name)
					return entry;
			}
			return null;
		}

		public NamedGain EnsureNamed(StringView name)
		{
			if (let found = FindNamed(name))
				return found;
			let entry = new NamedGain();
			entry.Name.Set(name);
			NamedGains.Add(entry);
			return entry;
		}
	}

	/// How long muting or unmuting a run takes, so moving the audible Game tab cross fades
	/// rather than clicks.
	private const float cRunMuteFadeSeconds = 0.1f;

	private AudioEngineSettings mSettings;
	private bool mHeadless = false;
	private bool mInitialized = false;
	/// Suspend stopped the output.
	private bool mSuspended = false;

	/// The backend's output, OWNED; null when audio is off.
	private IAudioOutput mOutput = null;
	private AudioFeatures mFeatures = .();
	/// The features already reported missing (Lacks).
	private uint32 mWarnedLacks = 0;

	private float mMasterVolume = 1.0f;

	private AudioNodeId[AudioBus.Count] mBusGroups;
	private float[AudioBus.Count] mBusVolume = .(1.0f, 1.0f, 1.0f, 1.0f);
	private bool[AudioBus.Count] mBusMuted;
	private List<BusEffectNode>[AudioBus.Count] mBusEffects =
		.(new .(), new .(), new .(), new .()) ~ { for (var list in _) delete list; };

	private List<VoiceSlot> mVoices = new .() ~ DeleteContainerAndItems!(_);
	/// A playing voice's handle, to its index in mVoices.
	private HandlePool<VoiceTag, uint32> mHandles = new .() ~ delete _;
	private uint32 mVoiceCount = 0;
	private uint32 mStreamVoiceCount = 0;
	/// Counts voices played (VoiceSlot.Started).
	private uint64 mPlaySerial = 0;

	private List<DyingVoice> mDyingVoices = new .() ~ DeleteContainerAndItems!(_);
	/// Streams whose voice is gone while a fill job still runs on them: freed once it is done.
	private List<EngineStream> mRetiredStreams = new .() ~ DeleteContainerAndItems!(_);

	private Dictionary<uint64, SceneGroupData> mSceneGroups = new .() ~ delete _;
	private uint64 mNextSceneGroupId = 1;
	private Dictionary<uint64, RunGroupData> mRunGroups = new .() ~ delete _;
	private uint64 mNextRunGroupId = 1;

	/// Keyed by the clip's InstanceId, never its address: a clip freed and another made at the
	/// same address must not inherit what was registered for the first. A clip being destroyed
	/// takes its entries out (ForgetClip).
	private Dictionary<uint64, RegisteredClip> mRegisteredClips = new .() ~ delete _;
	private Dictionary<uint64, DedupeEntry> mRecentPlays = new .() ~ delete _;

	/// Every engine alive, which a clip being destroyed tells (ForgetClip).
	private static List<AudioEngine> sEngines = new .() ~ delete _;
	private static Monitor sEnginesLock = new .() ~ delete _;

	private List<CustomBusData> mCustomBuses = new .() ~ DeleteContainerAndItems!(_);

	private Float3 mListenerPosition = .(0, 0, 0);
	private VoiceHandle mMusicVoice = .();

	private double mTimeSeconds = 0.0;
	private bool mWarnedMonoDownmix = false;
	private bool mWarnedStreamStereoSpatial = false;
	private bool mWarnedUnknownBusName = false;


	public this(AudioEngineSettings settings = null)
	{
		using (sEnginesLock.Enter())
			sEngines.Add(this);
		// Its OWN copy, so the caller may keep, change or free what it passed.
		mSettings = new AudioEngineSettings();
		if (settings != null)
			mSettings.CopyFrom(settings);

		let backend = AudioBackends.Active;
		if (backend == null)
		{
			Console.Error.WriteLine("Audio: no audio backend is registered, so audio is off");
			return;
		}
		mFeatures = backend.Features;
		mHeadless = mSettings.Headless;
		if (!InitializeEngine(backend, mHeadless) && !mHeadless)
		{
			Console.Error.WriteLine("Audio: no playback device available, so the engine runs headless: the voices advance silently and the handles stay valid");
			mHeadless = true;
			InitializeEngine(backend, true);
		}

		if (!mInitialized)
		{
			Console.Error.WriteLine("Audio: the engine failed to initialise, so audio is off");
			return;
		}
		if (!mFeatures.NestedGroups)
			Console.Error.WriteLine(scope $"Audio: the audio backend '{backend.Id}' has no nested groups, so run and scene gains and pauses do not reach their voices");

		InitializeBusGroups();

		mVoiceCount = mSettings.VoiceCount;
		mStreamVoiceCount = mSettings.StreamVoiceCount;
		for (uint32 i = 0; i < (mVoiceCount + mStreamVoiceCount); i++)
			mVoices.Add(new VoiceSlot());
	}

	public ~this()
	{
		using (sEnginesLock.Enter())
			sEngines.Remove(this);
		Shutdown();
		delete mSettings;
	}

	/// A clip that was played is being destroyed: every engine stops the voices playing it, its
	/// dying tails included, and lets go of what it registered for it, before the bytes they read
	/// go. Called from the clip's destructor, on the thread that destroys it.
	internal static void ForgetClip(AudioClip clip)
	{
		let engines = scope List<AudioEngine>();
		using (sEnginesLock.Enter())
			engines.AddRange(sEngines);
		for (let engine in engines)
			engine.Forget(clip);
	}

	private void Forget(AudioClip clip)
	{
		for (let slot in mVoices)
		{
			if (slot.Clip === clip)
				ReleaseSlot(slot);
		}
		for (int i = mDyingVoices.Count - 1; i >= 0; i--)
		{
			if (mDyingVoices[i].Clip === clip)
				ReapDyingVoice(i);
		}
		// A stream retired while its fill still runs reads the clip's bytes or its source: that fill
		// ends before they go.
		for (int i = mRetiredStreams.Count - 1; i >= 0; i--)
		{
			let stream = mRetiredStreams[i];
			if (stream.Clip !== clip)
				continue;
			FinishFill(stream);
			delete stream;
			mRetiredStreams.RemoveAt(i);
		}
		let key = clip.InstanceId;
		// The buffers over the decoded frames go before the frames do.
		if (mRegisteredClips.GetAndRemove(key) case .Ok(let registered))
		{
			DestroyBuffers(registered.value);
			delete registered.value;
		}
		mRecentPlays.Remove(key);
	}

	/// True when mixing without a device, whether that was asked for or fallen back to.
	public bool IsHeadless => mHeadless;

	/// Stops the output, the voices kept where they are: the app going to the background, where a
	/// phone's platform wants it silent. A headless engine has no output to stop, so only the
	/// state changes.
	public void Suspend()
	{
		if (mSuspended)
			return;
		mSuspended = true;
		if (mInitialized)
			mOutput.Suspend();
	}

	/// Starts the output again, the voices going on from where they were.
	public void Resume()
	{
		if (!mSuspended)
			return;
		mSuspended = false;
		if (mInitialized)
			mOutput.Resume();
	}

	public bool IsSuspended => mSuspended;

	// ==================== the frame ====================

	/// The caller's tick: reaps the voices whose fade or stream finished, advances the merge
	/// clock, and, headless, pumps the elapsed time through the mixer.
	public void Update(float deltaTime)
	{
		if (!mInitialized)
			return;

		var delta = deltaTime;
		if (delta < 0.0f)
			delta = 0.0f;
		// A hitch clamp: a long stall must not pump a second of audio in one go.
		if (delta > 0.25f)
			delta = 0.25f;

		mTimeSeconds += delta;

		// The runs' mute ramps: a muted run fades out, and an unmuted one back in, over a short
		// window instead of clicking, so moving the audible Game tab cross fades.
		let rampStep = delta / cRunMuteFadeSeconds;
		for (let entry in mRunGroups)
		{
			let run = entry.value;
			let target = run.Muted ? 0.0f : 1.0f;
			if (run.MuteFactor != target)
			{
				run.MuteFactor = (run.MuteFactor < target) ? Math.Min(run.MuteFactor + rampStep, target)
					: Math.Max(run.MuteFactor - rampStep, target);
				ApplyRunGains(entry.key, run);
			}
		}

		// Decode ahead for every stream voice before the mix reads it.
		for (let slot in mVoices)
		{
			if (slot.Stream != null)
				ScheduleFill(slot.Stream);
		}
		for (let dying in mDyingVoices)
		{
			if (dying.Stream != null)
				ScheduleFill(dying.Stream);
		}

		// Headless, the mixer advances in the caller's time.
		if (mHeadless && (delta > 0.0f))
			mOutput.Pull((uint64)((double)delta * mOutput.SampleRate));

		// Streams whose fill outlived their voice.
		for (int i = mRetiredStreams.Count - 1; i >= 0; i--)
		{
			if (!mRetiredStreams[i].Filling)
			{
				FinishFill(mRetiredStreams[i]);
				delete mRetiredStreams[i];
				mRetiredStreams.RemoveAt(i);
			}
		}

		// The stolen tails: reaped as their fades land.
		for (int i = mDyingVoices.Count - 1; i >= 0; i--)
		{
			if (!mOutput.IsPlaying(mDyingVoices[i].Voice))
				ReapDyingVoice(i);
		}

		for (var slot in mVoices)
		{
			if (slot.State == .Free)
				continue;

			UpdateVoiceLowpass(slot);

			// The eased volume and pitch: held while the voice is paused, so a pause keeps its
			// place.
			if ((slot.State == .Playing) || (slot.State == .Stopping))
			{
				if (slot.VolumeRamp.Active)
				{
					slot.Volume = slot.VolumeRamp.Advance(delta);
					mOutput.SetVolume(slot.Voice, slot.Volume * ((slot.Clip != null) ? slot.Clip.Gain : 1.0f));
				}
				if (slot.PitchRamp.Active)
				{
					slot.Pitch = slot.PitchRamp.Advance(delta);
					mOutput.SetPitch(slot.Voice, slot.Pitch);
				}
			}

			// A voice that has finished, or whose fade to stop has landed, releases here on
			// the caller's own thread rather than from under the mixer.
			if (slot.State == .Stopping)
			{
				if (!mOutput.IsPlaying(slot.Voice))
					ReleaseSlot(slot);
				continue;
			}

			if ((slot.State == .Playing) && !slot.Looping && mOutput.AtEnd(slot.Voice))
				ReleaseSlot(slot);
		}
	}

	/// What the backend lacks, said once each: `bit` is the feature's own.
	private void Lacks(uint32 bit, StringView what)
	{
		if ((mWarnedLacks & bit) != 0)
			return;
		mWarnedLacks |= bit;
		Console.Error.WriteLine(scope $"Audio: the audio backend has no {what}, so it is played without it (said once)");
	}

	// ==================== voices ====================

	/// Starts a voice.
	///
	/// An invalid handle comes back when the clip has nothing to play or the pool is full of
	/// higher priority voices. A same clip play within the merge window answers the existing
	/// voice's handle rather than stacking a duplicate.
	public VoiceHandle Play(AudioClip clip, AudioPlayParams parameters = .())
	{
		if (!mInitialized || (clip == null))
			return .();
		if (!clip.Stream && clip.EncodedData.IsEmpty)
			return .();
		if (clip.Stream && (clip.StreamSource == null))
			return .();

		let clipKey = clip.InstanceId;
		clip.mPlayed = true;

		// The recent play merge: a repeat inside the window folds into the voice already
		// going. An opt out play neither merges NOR arms the window, or a persistent source
		// would swallow the legitimate one shots that follow it.
		if (parameters.AllowDedupe)
		{
			if (mRecentPlays.TryGetValue(clipKey, let recent))
			{
				if (((mTimeSeconds - recent.Time) < mSettings.DedupeWindowSeconds)
					&& (Resolve(recent.Handle) != null))
					return recent.Handle;
			}
		}

		// A streamed clip, and one kept compressed, decode ahead of the voice; the rest decode whole
		// before it plays.
		let decodesAhead = clip.Stream || clip.KeepCompressed;
		let spatial = parameters.Spatial && mFeatures.Spatial;
		if (parameters.Spatial && !mFeatures.Spatial)
			Lacks(1 << 3, "3D voices");
		let wantMonoDownmix = spatial && (clip.Channels > 1) && !decodesAhead;
		if (spatial && (clip.Channels > 1))
			WarnAboutSpatialMultichannel(decodesAhead);

		// What the voice plays: a buffer of the decoded clip, or a stream decoding it ahead.
		var desc = AudioVoiceDesc();
		desc.Spatial = spatial;
		EngineStream stream = null;
		if (decodesAhead)
		{
			if (!mFeatures.Streams)
			{
				Lacks(1 << 4, "stream voices (streamed and compressed clips)");
				return .();
			}
			stream = new EngineStream();
			stream.Clip = clip;
			if (!stream.Stream.Open(clip))
			{
				delete stream;
				Console.Error.WriteLine("Audio: a clip failed to decode, so it is not playable");
				return .();
			}
			desc.Stream = stream.Stream;
		}
		else
		{
			let registered = EnsureRegistered(clip, wantMonoDownmix);
			if (registered == null)
				return .();
			desc.Buffer = (wantMonoDownmix && registered.MonoBuffer.IsValid) ? registered.MonoBuffer : registered.Buffer;
		}

		let slotIndex = AcquireSlot(clip.Stream, parameters.Priority);
		if (slotIndex < 0)
		{
			RetireStream(ref stream);
			return .();
		}
		let slot = mVoices[slotIndex];

		// A scene group's voice belongs to the scene's run; a scene less voice to its own.
		var runGroup = parameters.RunGroup;
		if (parameters.SceneGroup != 0)
			runGroup = mSceneGroups.TryGetValue(parameters.SceneGroup, let sceneData) ? sceneData.RunGroup : 0;

		// A known custom bus overrides the fixed one. An unknown name warns once and falls
		// back: a typo in content must never silence a game.
		var group = GroupFor(parameters.SceneGroup, runGroup, parameters.Bus);
		var customBusIndex = -1;
		if (!parameters.BusName.IsEmpty)
		{
			customBusIndex = FindCustomBus(parameters.BusName);
			if ((customBusIndex >= 0) && mCustomBuses[customBusIndex].Group.IsValid)
			{
				group = CustomGroupFor(parameters.SceneGroup, runGroup, (int32)customBusIndex);
			}
			else
			{
				customBusIndex = -1;
				if (!mWarnedUnknownBusName)
				{
					mWarnedUnknownBusName = true;
					Console.Error.WriteLine(scope $"Audio: a play addressed the unknown custom bus '{parameters.BusName}', so it used the fixed bus instead; further such warnings are suppressed");
				}
			}
		}

		slot.Voice = mOutput.CreateVoice(desc);
		if (!slot.Voice.IsValid)
		{
			RetireStream(ref stream);
			Console.Error.WriteLine("Audio: a voice failed to start for a clip");
			return .();
		}
		slot.Stream = stream;
		if (group.IsValid)
			mOutput.Connect(slot.Voice, 0, group);

		slot.State = parameters.StartPaused ? .Paused : .Playing;
		slot.Priority = parameters.Priority;
		slot.Started = ++mPlaySerial;
		slot.Spatial = spatial;
		slot.Position = parameters.Position;
		slot.Volume = parameters.Volume;
		slot.Pitch = parameters.Pitch;
		slot.VolumeRamp = .();
		slot.PitchRamp = .();
		slot.Bus = parameters.Bus;
		slot.CustomBusName.Clear();
		if (customBusIndex >= 0)
			slot.CustomBusName.Set(parameters.BusName);
		slot.SceneGroup = parameters.SceneGroup;
		slot.RunGroup = runGroup;
		slot.Clip = clip;
		slot.Looping = parameters.Loop || clip.Loop;

		if (spatial)
			SpliceDistanceLowpass(slot, parameters, group);
		SpliceReverbSend(slot, parameters, group);
		ApplyVoiceParams(slot, parameters, clip);
		if (parameters.StartSeconds > 0.0f)
			SeekSlot(slot, parameters.StartSeconds);
		// A stream's first blocks are decoded now, so the voice has them when it starts.
		if ((stream != null) && !stream.Filling)
			stream.Stream.Fill();

		// A paused scene's or run's group is halted, so a voice started under it stays frozen
		// until it resumes, on a custom bus as on a fixed one.
		if (!parameters.StartPaused)
			mOutput.Start(slot.Voice, 0);

		let made = mHandles.Allocate((uint32)slotIndex);
		slot.Handle = .(made.Index, made.Generation);
		let handle = slot.Handle;
		if (parameters.AllowDedupe)
			mRecentPlays[clipKey] = .() { Time = mTimeSeconds, Handle = handle };
		return handle;
	}

	/// A spatial play of a multi channel clip is a mistake worth naming once.
	///
	/// Three dimensional imaging wants ONE channel: a stereo source placed at a point is two
	/// sources at that point, which images as nothing in particular. A clip decoded whole is
	/// downmixed for real; one decoded ahead (streamed, or kept compressed) plays as it is, since
	/// decoding it twice to fix an import is worse than the imaging.
	private void WarnAboutSpatialMultichannel(bool decodesAhead)
	{
		if (decodesAhead)
		{
			if (!mWarnedStreamStereoSpatial)
			{
				mWarnedStreamStereoSpatial = true;
				Console.Error.WriteLine("Audio: a STREAMED or compressed multi channel clip is being spatialised; reimport it forced to mono for correct imaging; further such warnings are suppressed");
			}
		}
		else if (!mWarnedMonoDownmix)
		{
			mWarnedMonoDownmix = true;
			Console.Error.WriteLine("Audio: a multi channel clip is being spatialised, so it is downmixed to mono at play; reimport it forced to mono to avoid the cost; further such warnings are suppressed");
		}
	}

	/// Splices the distance filter between the voice and its group. It is wholly per voice; a
	/// floor of nought puts no node in the chain at all.
	private void SpliceDistanceLowpass(VoiceSlot slot, AudioPlayParams parameters, AudioNodeId group)
	{
		if ((parameters.DistanceLowpassHz <= 0.0f) || !group.IsValid)
			return;
		if (!mFeatures.Filters)
		{
			Lacks(1 << 1, "filters (bus effects, the distance low-pass)");
			return;
		}

		let node = mOutput.CreateFilter(.Lowpass, OpenCutoffHz);
		if (!node.IsValid)
			return;

		if (mOutput.Connect(node, 0, group) && mOutput.Connect(slot.Voice, 0, node))
		{
			slot.LowpassNode = node;
			slot.LowpassFloorHz = parameters.DistanceLowpassHz;
			slot.LowpassMinDistance = parameters.MinDistance;
			slot.LowpassMaxDistance = parameters.MaxDistance;
			// Nought forces the first mapping to land rather than being read as unchanged.
			slot.LowpassCutoffHz = 0.0f;
		}
		else
		{
			mOutput.DestroyNode(node);
			mOutput.Connect(slot.Voice, 0, group);
		}
	}

	/// Splices the send: a splitter at the end of the chain whose first output is the dry
	/// path and whose second feeds the scene's send reverb in PARALLEL.
	private void SpliceReverbSend(VoiceSlot slot, AudioPlayParams parameters, AudioNodeId group)
	{
		if ((parameters.ReverbSend <= 0.0f) || (parameters.SceneGroup == 0) || !group.IsValid)
			return;
		if (!mFeatures.Splitters)
		{
			Lacks(1 << 5, "splitters (the reverb send)");
			return;
		}

		let sendReverb = EnsureSceneSendReverb(parameters.SceneGroup);
		if (sendReverb == null)
			return;

		let send = Clamp(parameters.ReverbSend, 0.0f, 1.0f);
		let splitter = mOutput.CreateSplitter();
		if (!splitter.IsValid)
			return;

		// The chain's current end feeds the splitter, and the splitter feeds both paths.
		let tail = slot.LowpassNode.IsValid ? slot.LowpassNode : slot.Voice;
		if (mOutput.Connect(splitter, 0, group) && mOutput.Connect(splitter, 1, sendReverb.Node)
			&& mOutput.Connect(tail, 0, splitter))
		{
			mOutput.SetOutputGain(splitter, 1, send);
			slot.SplitterNode = splitter;
			slot.ReverbSend = send;
		}
		else
		{
			mOutput.DestroyNode(splitter);
			mOutput.Connect(tail, 0, group);
		}
	}

	private void ApplyVoiceParams(VoiceSlot slot, AudioPlayParams parameters, AudioClip clip)
	{
		mOutput.SetVolume(slot.Voice, parameters.Volume * clip.Gain);
		mOutput.SetPitch(slot.Voice, parameters.Pitch);

		let loopEnd = (clip.LoopEndFrame > 0) ? clip.LoopEndFrame : 0;
		if (slot.Stream != null)
		{
			// A stream's loop is its writer's: it wraps the decoder.
			slot.Stream.Stream.SetLooping(slot.Looping);
			slot.Stream.Stream.SetLoopPoints(clip.LoopStartFrame, loopEnd);
		}
		else
		{
			mOutput.SetLooping(slot.Voice, slot.Looping);
			if (slot.Looping && ((clip.LoopStartFrame > 0) || (clip.LoopEndFrame > 0)))
				mOutput.SetLoopPoints(slot.Voice, clip.LoopStartFrame, loopEnd);
		}

		if (slot.Spatial)
		{
			var spatial = AudioSpatialParams();
			spatial.AttenuationModel = parameters.AttenuationModel;
			spatial.MinDistance = parameters.MinDistance;
			spatial.MaxDistance = parameters.MaxDistance;
			spatial.Rolloff = parameters.Rolloff;
			spatial.DopplerFactor = parameters.DopplerFactor;
			if ((parameters.ConeInnerAngleDegrees < 360.0f) || (parameters.ConeOuterAngleDegrees < 360.0f))
			{
				spatial.ConeInnerRadians = parameters.ConeInnerAngleDegrees * cDegreesToRadians;
				spatial.ConeOuterRadians = parameters.ConeOuterAngleDegrees * cDegreesToRadians;
				spatial.ConeOuterGain = parameters.ConeOuterGain;
			}
			mOutput.SetSpatialParams(slot.Voice, spatial);
			mOutput.SetPosition(slot.Voice, parameters.Position, parameters.Velocity);
		}
		else
		{
			mOutput.SetPan(slot.Voice, parameters.Pan);
		}
	}

	/// Fades out over the stop window and then reaps. Safe on a stale handle.
	public void Stop(VoiceHandle handle) => Stop(handle, 0.0f);

	/// The same, fading out over `fadeSeconds`, at least the click free stop window.
	public void Stop(VoiceHandle handle, float fadeSeconds)
	{
		let slot = Resolve(handle);
		if (slot == null)
			return;

		// A paused voice is silent already, so there is nothing to fade out of.
		if (slot.State == .Paused)
		{
			ReleaseSlot(slot);
			return;
		}

		if (slot.State != .Stopping)
		{
			let fade = Math.Max((uint64)(Math.Max(fadeSeconds, 0.0f) * 1000.0f + 0.5f), FadeMilliseconds);
			mOutput.Stop(slot.Voice, fade);
			slot.State = .Stopping;
		}
	}

	public void StopAll()
	{
		for (int i < mVoices.Count)
		{
			if (mVoices[i].State != .Free)
				Stop(mVoices[i].Handle);
		}
	}

	/// Pausing fades out but KEEPS the cursor; resuming fades back in.
	public void SetPaused(VoiceHandle handle, bool paused)
	{
		let slot = Resolve(handle);
		if ((slot == null) || (slot.State == .Stopping))
			return;

		if (paused)
		{
			if (slot.State == .Paused)
				return;
			mOutput.Stop(slot.Voice, FadeMilliseconds);
			slot.State = .Paused;
			return;
		}

		if (slot.State != .Paused)
			return;

		mOutput.Start(slot.Voice, FadeMilliseconds);
		slot.State = .Playing;
	}

	/// Moves the voice's cursor to `seconds` into its clip (a sequence keeping a sound on its
	/// playhead). A stream decodes on from there, its cursor told at once.
	public void SeekVoice(VoiceHandle handle, float seconds)
	{
		let slot = Resolve(handle);
		if (slot == null)
			return;
		SeekSlot(slot, seconds);
	}

	private void SeekSlot(VoiceSlot slot, float seconds)
	{
		let at = Math.Max(0.0f, seconds);
		if (slot.Stream != null)
		{
			let pcm = slot.Stream.Stream;
			pcm.Seek((uint64)((double)at * pcm.SampleRate));
			ScheduleFill(slot.Stream);
		}
		else if (slot.Voice.IsValid)
		{
			mOutput.Seek(slot.Voice, at);
		}
	}

	public bool IsPlaying(VoiceHandle handle)
	{
		let slot = Resolve(handle);
		return (slot != null) && (slot.State == .Playing);
	}

	public bool IsValidHandle(VoiceHandle handle) => Resolve(handle) != null;

	public bool GetVoiceStatus(VoiceHandle handle, out VoiceStatus outStatus)
	{
		outStatus = .();
		let slot = Resolve(handle);
		if (slot == null)
			return false;

		outStatus.Active = true;
		outStatus.Playing = (slot.State == .Playing);
		outStatus.Paused = (slot.State == .Paused);
		outStatus.Stopping = (slot.State == .Stopping);
		outStatus.Spatial = slot.Spatial;
		outStatus.Volume = slot.Volume;
		outStatus.Pitch = slot.Pitch;
		outStatus.Bus = slot.Bus;
		outStatus.BusName = slot.CustomBusName;
		outStatus.Priority = slot.Priority;
		outStatus.Position = slot.Position;
		outStatus.LowpassCutoffHz = slot.LowpassCutoffHz;
		outStatus.ReverbSend = slot.ReverbSend;

		outStatus.CursorSeconds = (slot.Stream != null) ? slot.Stream.Stream.CursorSeconds : mOutput.CursorSeconds(slot.Voice);

		return true;
	}

	/// The volume at once, or eased there over `seconds` (Update advances it; a later set
	/// retargets from where it is).
	public void SetVoiceVolume(VoiceHandle handle, float volume, float seconds = 0.0f)
	{
		let slot = Resolve(handle);
		if (slot == null)
			return;
		let target = Math.Max(volume, 0.0f);
		if (seconds > 0.0f)
		{
			slot.VolumeRamp.Start(slot.Volume, target, seconds);
			return;
		}
		slot.VolumeRamp = .();
		slot.Volume = target;
		mOutput.SetVolume(slot.Voice, target * ((slot.Clip != null) ? slot.Clip.Gain : 1.0f));
	}

	/// The pitch, the playback rate (1.2 plays twenty percent faster and higher), at once or
	/// eased there over `seconds`.
	public void SetVoicePitch(VoiceHandle handle, float pitch, float seconds = 0.0f)
	{
		let slot = Resolve(handle);
		if (slot == null)
			return;
		let target = Math.Max(pitch, 0.01f); // a rate of nought would stall the voice for good
		if (seconds > 0.0f)
		{
			slot.PitchRamp.Start(slot.Pitch, target, seconds);
			return;
		}
		slot.PitchRamp = .();
		slot.Pitch = target;
		mOutput.SetPitch(slot.Voice, target);
	}

	public void SetVoicePan(VoiceHandle handle, float pan)
	{
		let slot = Resolve(handle);
		if (slot == null)
			return;
		mOutput.SetPan(slot.Voice, pan);
	}

	public void SetVoiceLooping(VoiceHandle handle, bool loop)
	{
		let slot = Resolve(handle);
		if (slot == null)
			return;
		slot.Looping = loop;
		if (slot.Stream != null)
			slot.Stream.Stream.SetLooping(loop);
		else
			mOutput.SetLooping(slot.Voice, loop);
	}

	/// The per frame spatial sync. The velocity is what shifts the pitch of something moving.
	public void SetVoicePosition(VoiceHandle handle, Float3 position, Float3 velocity)
	{
		let slot = Resolve(handle);
		if (slot == null)
			return;
		slot.Position = position;
		mOutput.SetPosition(slot.Voice, position, velocity);
	}

	/// Scales the send live. A no op on a voice played without one: the splitter only splices
	/// at the play, the graph not being rewireable under a running voice for free.
	public void SetVoiceReverbSend(VoiceHandle handle, float send)
	{
		let slot = Resolve(handle);
		if ((slot == null) || !slot.SplitterNode.IsValid)
			return;
		slot.ReverbSend = Clamp(send, 0.0f, 1.0f);
		mOutput.SetOutputGain(slot.SplitterNode, 1, slot.ReverbSend);
	}

	/// The addressable voices now, appended to `outVoices` (what a debugger lists, or a test that
	/// did not start the voice itself looks for).
	public void ActiveVoices(List<VoiceHandle> outVoices)
	{
		for (int i < mVoices.Count)
		{
			if (mVoices[i].State != .Free)
				outVoices.Add(mVoices[i].Handle);
		}
	}

	/// The ADDRESSABLE voices: the slots a live generation owns. A stolen voice leaves this
	/// count the instant it is stolen, its handle dying then, even though its tail is still
	/// mixing for a few milliseconds.
	public int ActiveVoiceCount
	{
		get
		{
			var count = 0;
			for (let slot in mVoices)
			{
				if (slot.State != .Free)
					count++;
			}
			return count;
		}
	}

	/// The stolen tails still fading. They are unaddressable and bounded.
	public int DyingVoiceCount => mDyingVoices.Count;

	// ==================== the pool ====================

	/// Through the pool, which is what tells a playing voice from one stopped or stolen since, or
	/// another engine's.
	private VoiceSlot Resolve(VoiceHandle handle)
	{
		let index = mHandles.Get(Handle<VoiceTag>(handle.Index, handle.Generation));
		if (index == null)
			return null;
		let slot = mVoices[(int)*index];
		return (slot.State != .Free) ? slot : null;
	}

	/// The squared distance to the listener, which is all an ordering needs.
	private float DistanceToListener(VoiceSlot slot)
	{
		if (!slot.Spatial)
			return 0.0f;

		let delta = slot.Position - mListenerPosition;
		return Dot(delta, delta);
	}

	/// Whether `candidate` goes before `held` among voices of one priority: the farther from the
	/// listener, else the older (2D voices are all at distance 0: the oldest goes, not the first
	/// slot, which is the voice just started there).
	private bool StealsBefore(VoiceSlot candidate, VoiceSlot held)
	{
		let a = DistanceToListener(candidate);
		let b = DistanceToListener(held);
		return (a != b) ? (a > b) : (candidate.Started < held.Started);
	}

	/// Whether a pool has a free slot: a voice played now would take no other's.
	private bool HasFreeSlot(bool streamPool)
	{
		let first = streamPool ? (int)mVoiceCount : 0;
		let last = streamPool ? (int)(mVoiceCount + mStreamVoiceCount) : (int)mVoiceCount;
		for (int i = first; (i < last) && (i < mVoices.Count); i++)
		{
			if (mVoices[i].State == .Free)
				return true;
		}
		return false;
	}

	/// Whether `clip` played now would find a free voice (in its pool: the streamed one for a
	/// streamed clip), taking no other voice's.
	public bool HasFreeVoiceFor(AudioClip clip) => (clip != null) && HasFreeSlot(clip.Stream);

	/// Whether the in-memory pool (or the streamed one) has a free voice.
	public bool HasFreeVoice(bool streamPool = false) => HasFreeSlot(streamPool);

	/// A free slot, else the lowest priority strictly below the newcomer, else the FARTHEST
	/// (then oldest) voice of equal priority. Negative when nothing may be taken.
	///
	/// Distance breaks a tie because the farthest of several equally important sounds is the
	/// one whose loss is least audible.
	private int AcquireSlot(bool streamPool, uint8 priority)
	{
		let first = streamPool ? (int)mVoiceCount : 0;
		let last = streamPool ? (int)(mVoiceCount + mStreamVoiceCount) : (int)mVoiceCount;

		for (int i = first; i < last; i++)
		{
			if (mVoices[i].State == .Free)
				return i;
		}

		var victim = -1;
		var victimPriority = priority;
		for (int i = first; i < last; i++)
		{
			if ((mVoices[i].Priority < victimPriority)
				|| ((victim >= 0) && (mVoices[i].Priority == victimPriority)
					&& StealsBefore(mVoices[i], mVoices[victim])))
			{
				victim = i;
				victimPriority = mVoices[i].Priority;
			}
		}

		if (victim < 0)
		{
			// Nothing below it, so the farthest of EQUAL priority.
			for (int i = first; i < last; i++)
			{
				if (mVoices[i].Priority != priority)
					continue;
				if ((victim < 0) || StealsBefore(mVoices[i], mVoices[victim]))
					victim = i;
			}
		}

		if (victim >= 0)
		{
			StealSlot(mVoices[victim]);
			return victim;
		}
		return -1;
	}

	/// The victim's handle dies NOW and its slot is reused at once, but its sound fades on the
	/// dying list rather than clicking off. A silent victim releases immediately: there is
	/// nothing audible to protect.
	private void StealSlot(VoiceSlot slot)
	{
		if (!slot.Voice.IsValid || (slot.State == .Paused)
			|| (mSettings.DyingVoiceCapacity == 0))
		{
			ReleaseSlot(slot);
			return;
		}

		while (mDyingVoices.Count >= (int)mSettings.DyingVoiceCapacity)
			ReapDyingVoice(0);

		mOutput.Stop(slot.Voice, StealFadeMilliseconds);

		let dying = new DyingVoice();
		dying.Voice = slot.Voice;
		dying.Lowpass = slot.LowpassNode;
		dying.Splitter = slot.SplitterNode;
		dying.Stream = slot.Stream;
		dying.Clip = slot.Clip;
		mDyingVoices.Add(dying);

		// The chain HANDS OVER whole: the slot keeps none of it.
		slot.Voice = .();
		slot.LowpassNode = .();
		slot.SplitterNode = .();
		slot.Stream = null;
		ClearSlot(slot);
	}

	private void ReapDyingVoice(int index)
	{
		let dying = mDyingVoices[index];
		// The voice first: once it is gone nothing reads its stream or feeds its filters.
		FreeNode(ref dying.Voice);
		FreeNode(ref dying.Lowpass);
		FreeNode(ref dying.Splitter);
		RetireStream(ref dying.Stream);

		delete dying;
		mDyingVoices.RemoveAt(index);
	}

	private void ReleaseSlot(VoiceSlot slot)
	{
		// The voice first: once it is gone nothing reads its stream or feeds its filters.
		FreeNode(ref slot.Voice);
		FreeNode(ref slot.LowpassNode);
		FreeNode(ref slot.SplitterNode);
		RetireStream(ref slot.Stream);
		ClearSlot(slot);
	}

	private void FreeNode(ref AudioNodeId node)
	{
		if (node.IsValid)
		{
			mOutput.DestroyNode(node);
			node = .();
		}
	}

	// ==================== streams: decoded ahead of the voice ====================

	/// Decodes ahead for `stream` if it wants it and no fill runs on it: as a job where the global
	/// job system has workers, else here.
	private void ScheduleFill(EngineStream stream)
	{
		if (stream.Filling || !stream.Stream.WantsFill)
			return;
		if (HasGlobalJobSystem() && (GlobalJobs().WorkerCount > 0))
		{
			FinishFill(stream);
			stream.Fill = new Counter(1);
			let pcm = stream.Stream;
			GlobalJobs().Submit(new () => pcm.Fill(), stream.Fill);
			return;
		}
		stream.Stream.Fill();
	}

	/// Waits for the stream's fill job, if any, to be done and let go of its counter.
	private static void FinishFill(EngineStream stream)
	{
		if (stream.Fill == null)
			return;
		// A counter reaching nought may still be in its job's hands for a moment: the wait fences
		// that (and runs the job here while it has not started).
		if (HasGlobalJobSystem())
			GlobalJobs().Wait(stream.Fill);
		DeleteAndNullify!(stream.Fill);
	}

	/// After its voice is gone (nothing reads it any more): freed now, or once its fill is done.
	private void RetireStream(ref EngineStream stream)
	{
		if (stream == null)
			return;
		if (stream.Filling)
		{
			mRetiredStreams.Add(stream);
		}
		else
		{
			FinishFill(stream);
			delete stream;
		}
		stream = null;
	}

	/// Frees the slot and its handle, which is what makes every copy of the handle to what was
	/// there answer no from now on.
	private void ClearSlot(VoiceSlot slot)
	{
		slot.LowpassFloorHz = 0.0f;
		slot.LowpassCutoffHz = 0.0f;
		slot.ReverbSend = 0.0f;
		slot.State = .Free;
		slot.Clip = null;
		slot.SceneGroup = 0;
		slot.RunGroup = 0;
		slot.CustomBusName.Clear();
		mHandles.Free(Handle<VoiceTag>(slot.Handle.Index, slot.Handle.Generation));
		slot.Handle = .();
	}

	private uint64 FadeMilliseconds =>
		(uint64)((mSettings.StopFadeSeconds > 0.0f ? mSettings.StopFadeSeconds : 0.0f)
			* 1000.0f + 0.5f);

	private uint64 StealFadeMilliseconds =>
		(uint64)((mSettings.StealFadeSeconds > 0.0f ? mSettings.StealFadeSeconds : 0.0f)
			* 1000.0f + 0.5f);

	/// Glides the cutoff: fully open within the near distance, falling to the voice's floor by
	/// the far one.
	///
	/// It is only reconfigured on an AUDIBLE change, since reconfiguring a filter is not free
	/// and a voice moving a millimetre does not need one.
	private void UpdateVoiceLowpass(VoiceSlot slot)
	{
		if (!slot.LowpassNode.IsValid)
			return;

		let delta = slot.Position - mListenerPosition;
		let distance = Sqrt(Dot(delta, delta));
		let range = Max(slot.LowpassMaxDistance - slot.LowpassMinDistance, 0.001f);
		let t = Clamp((distance - slot.LowpassMinDistance) / range, 0.0f, 1.0f);
		let open = OpenCutoffHz;
		let cutoff = open + (slot.LowpassFloorHz - open) * t;

		if ((slot.LowpassCutoffHz > 0.0f)
			&& (Abs(cutoff - slot.LowpassCutoffHz) < (slot.LowpassCutoffHz * 0.01f)))
			return;

		mOutput.SetFilterCutoff(slot.LowpassNode, cutoff);
		slot.LowpassCutoffHz = cutoff;
	}

	// ==================== clips: decoded before they play ====================

	/// Decodes a clip once for the output, and its mono downmix when a spatial play wants it.
	///
	/// The output holds the frames BY REFERENCE, so the entry owns them for as long as anything
	/// can play them.
	private RegisteredClip EnsureRegistered(AudioClip clip, bool wantMono)
	{
		let key = clip.InstanceId;

		RegisteredClip entry;
		if (!mRegisteredClips.TryGetValue(key, out entry))
		{
			entry = new RegisteredClip();
			mRegisteredClips[key] = entry;
		}
		if (entry.Failed)
			return null;

		if (!entry.Buffer.IsValid)
		{
			if (AudioCodec.DecodeToFloat(clip.EncodedBytes, 0, entry.DecodedFrames, let channels, ?))
				entry.Buffer = mOutput.CreateBuffer(entry.DecodedFrames, channels, clip.SampleRate);
			if (!entry.Buffer.IsValid)
			{
				entry.Failed = true;
				Console.Error.WriteLine("Audio: a clip failed to decode, so it is not playable");
				return null;
			}
		}

		if (wantMono && !entry.MonoBuffer.IsValid)
		{
			if (AudioCodec.DecodeToFloat(clip.EncodedBytes, 1, entry.MonoFrames, ?, ?))
				entry.MonoBuffer = mOutput.CreateBuffer(entry.MonoFrames, 1, clip.SampleRate);
		}

		return entry;
	}

	private void DestroyBuffers(RegisteredClip entry)
	{
		if (mOutput == null)
			return;
		if (entry.Buffer.IsValid)
			mOutput.DestroyBuffer(entry.Buffer);
		if (entry.MonoBuffer.IsValid)
			mOutput.DestroyBuffer(entry.MonoBuffer);
		entry.Buffer = .();
		entry.MonoBuffer = .();
	}

	// ==================== the graph's shape ====================

	/// Where the filter sits with no muffling at all: just under Nyquist, with a ceiling at
	/// twenty kilohertz on the high rates.
	private float OpenCutoffHz => Min(20000.0f, (float)mOutput.SampleRate * 0.45f);

	/// The node a bus's output feeds when it carries NO effects: Master for the leaves, and
	/// the graph's endpoint for Master itself.
	private AudioNodeId BusParentNode(int bus)
	{
		if (bus == (int)AudioBus.Master)
			return mOutput.Endpoint;
		return mBusGroups[(int)AudioBus.Master];
	}

	/// The voice chain's LAST node, which is what attaches to the group: the splitter's dry
	/// output if there is one, else the distance filter, else the voice itself.
	private static AudioNodeId VoiceOutputNode(VoiceSlot slot)
	{
		if (slot.SplitterNode.IsValid)
			return slot.SplitterNode;
		if (slot.LowpassNode.IsValid)
			return slot.LowpassNode;
		return slot.Voice;
	}

	/// A group feeding `parent` (made started), or none.
	private AudioNodeId MakeGroup(AudioNodeId parent)
	{
		let group = mOutput.CreateGroup();
		if (group.IsValid && parent.IsValid)
			mOutput.Connect(group, 0, parent);
		return group;
	}

	private void InitializeBusGroups()
	{
		// Master first, since the leaves parent to it.
		for (int bus = 0; bus < AudioBus.Count; bus++)
			mBusGroups[bus] = MakeGroup(BusParentNode(bus));
	}

	private bool InitializeEngine(IAudioBackend backend, bool withoutDevice)
	{
		var settings = AudioOutputSettings();
		settings.Headless = withoutDevice;
		settings.SampleRate = (mSettings.SampleRate != 0) ? mSettings.SampleRate : 48000;
		settings.Channels = 2;
		settings.ListenerCount = Clamp(mSettings.ListenerCount, (uint32)1, Math.Max(mFeatures.MaxListeners, (uint32)1));
		mOutput = backend.CreateOutput(settings);
		mInitialized = (mOutput != null);
		// A master volume set before the engine came up still has to land.
		if (mInitialized && (mMasterVolume != 1.0f))
			mOutput.SetMasterVolume(mMasterVolume);
		return mInitialized;
	}

	/// Tears the graph down from the leaves up, so nothing is destroyed while something else
	/// still feeds it.
	private void Shutdown()
	{
		if (mInitialized)
		{
			while (!mDyingVoices.IsEmpty)
				ReapDyingVoice(mDyingVoices.Count - 1);

			for (var slot in mVoices)
				ReleaseSlot(slot);

			let groupIds = scope List<uint64>();
			for (let entry in mSceneGroups)
				groupIds.Add(entry.key);
			for (let id in groupIds)
				DestroySceneGroupData(id);

			let runIds = scope List<uint64>();
			for (let entry in mRunGroups)
				runIds.Add(entry.key);
			for (let id in runIds)
				DestroyRunGroupData(id);

			for (let bus in mCustomBuses)
				DestroyCustomBus(bus);
			mCustomBuses.Clear();

			for (int bus = 0; bus < AudioBus.Count; bus++)
				ClearBusEffects(bus);
			for (int bus = AudioBus.Count - 1; bus >= 0; bus--)
				FreeNode(ref mBusGroups[bus]);
			mInitialized = false;
		}

		// A stream a fill job still holds is freed once that job is done.
		for (let stream in mRetiredStreams)
		{
			FinishFill(stream);
			delete stream;
		}
		mRetiredStreams.Clear();

		// The output goes before the decoded clips its buffers read.
		DeleteAndNullify!(mOutput);
		for (let entry in mRegisteredClips)
			delete entry.value;
		mRegisteredClips.Clear();
	}

	// ==================== the reverb ====================

	/// The engine's reverb as a DSP stage, or null when the backend has none.
	private ReverbNode CreateReverbNode(AudioReverbParams parameters)
	{
		if (!mFeatures.DspStages)
		{
			Lacks(1 << 0, "DSP stages (the reverb)");
			return null;
		}
		let reverb = new ReverbNode();
		reverb.State.Initialize(mOutput.SampleRate);
		reverb.State.SetParams(parameters);
		reverb.Node = mOutput.CreateDsp(reverb);
		if (!reverb.Node.IsValid)
		{
			delete reverb;
			return null;
		}
		return reverb;
	}

	private void DestroyReverbNode(ReverbNode reverb)
	{
		if (reverb == null)
			return;
		FreeNode(ref reverb.Node);
		delete reverb;
	}

	// ==================== effect chains ====================

	/// Frees every node in the chain. The caller re-attaches the source FIRST, so nothing is
	/// destroyed while the graph still points at it.
	private void ClearEffectChain(List<BusEffectNode> chain)
	{
		for (var effect in chain)
		{
			if (effect.Kind == .Reverb)
				DestroyReverbNode(effect.Reverb);
			else
				FreeNode(ref effect.Node);
		}
		chain.Clear();
	}

	private void ClearBusEffects(int bus)
	{
		if (mBusGroups[bus].IsValid)
			mOutput.Connect(mBusGroups[bus], 0, BusParentNode(bus));
		ClearEffectChain(mBusEffects[bus]);
	}

	/// Rebuilds one bus's chain: group, then each effect in order, then the parent.
	private void BuildBusEffects(int bus, List<AudioBusEffectDesc> effects)
	{
		ClearBusEffects(bus);
		if (!mBusGroups[bus].IsValid)
			return;
		BuildEffectChain(mBusGroups[bus], mBusEffects[bus], BusParentNode(bus), effects);
	}

	/// The generic splice, shared by the fixed buses and the named ones: source, then each
	/// effect in order, then the parent. The chain must be empty on entry.
	///
	/// An effect that fails to build, or that the backend lacks, is SKIPPED rather than breaking
	/// the chain, so it costs its own effect and nothing downstream of it.
	private void BuildEffectChain(AudioNodeId source, List<BusEffectNode> chain, AudioNodeId parent,
		List<AudioBusEffectDesc> effects)
	{
		var upstream = source;
		for (let desc in effects)
		{
			var effect = BusEffectNode();
			effect.Kind = desc.Kind;

			switch (desc.Kind)
			{
			case .Lowpass, .Highpass:
				if (!mFeatures.Filters)
				{
					Lacks(1 << 1, "filters (bus effects, the distance low-pass)");
					continue;
				}
				effect.Node = mOutput.CreateFilter((desc.Kind == .Lowpass) ? .Lowpass : .Highpass, desc.FrequencyHz);
			case .Delay:
				if (!mFeatures.Delay)
				{
					Lacks(1 << 2, "delay (a bus effect)");
					continue;
				}
				effect.Node = mOutput.CreateDelay(desc.DelaySeconds, desc.DelayDecay);
			case .Reverb:
				var parameters = AudioReverbParams();
				parameters.RoomSize = desc.RoomSize;
				parameters.Damping = desc.Damping;
				parameters.Wet = desc.WetLevel;
				effect.Reverb = CreateReverbNode(parameters);
				if (effect.Reverb != null)
					effect.Node = effect.Reverb.Node;
			case .None:
				continue;
			}

			if (!effect.Node.IsValid)
				continue;

			mOutput.Connect(upstream, 0, effect.Node);
			upstream = effect.Node;
			chain.Add(effect);
		}

		mOutput.Connect(upstream, 0, parent);
	}

	// ==================== named custom buses ====================

	private int FindCustomBus(StringView name)
	{
		for (int i = 0; i < mCustomBuses.Count; i++)
		{
			if (mCustomBuses[i].Name == name)
				return i;
		}
		return -1;
	}

	private AudioNodeId CustomBusParentNode(CustomBusData bus)
	{
		if ((bus.ParentCustom >= 0) && (bus.ParentCustom < (int32)mCustomBuses.Count)
			&& mCustomBuses[bus.ParentCustom].Group.IsValid)
			return mCustomBuses[bus.ParentCustom].Group;

		let fixedIndex = (int)bus.FixedParent;
		return mBusGroups[fixedIndex].IsValid
			? mBusGroups[fixedIndex]
			: BusParentNode((int)AudioBus.Master);
	}

	/// A removed bus hands its live voices back to their fixed fallback: a voice SURVIVES a
	/// layout rebuild, and only its routing changes.
	private void DetachVoicesFromCustomBus(CustomBusData bus)
	{
		for (var slot in mVoices)
		{
			if ((slot.State == .Free) || (slot.CustomBusName != bus.Name))
				continue;

			let fallback = GroupFor(slot.SceneGroup, slot.RunGroup, slot.Bus);
			if (fallback.IsValid)
				mOutput.Connect(VoiceOutputNode(slot), 0, fallback);
			slot.CustomBusName.Clear();
		}
	}

	private void DestroyCustomBus(CustomBusData bus)
	{
		DetachVoicesFromCustomBus(bus);
		// The scenes' children first, which may hang under the runs', then the runs'.
		for (let child in bus.SceneChildren.Values)
			mOutput.DestroyNode(child);
		bus.SceneChildren.Clear();
		for (let child in bus.RunChildren.Values)
			mOutput.DestroyNode(child);
		bus.RunChildren.Clear();
		ClearEffectChain(bus.Effects);
		if (bus.Group.IsValid)
			mOutput.DestroyNode(bus.Group);
		delete bus;
	}

	/// Reconciles the live set with the layout BY NAME: a kept bus updates in place and its
	/// voices keep playing, a removed one falls its voices back, a new one splices in.
	///
	/// A parent cycle is defused to Master. The cooker rejects one, so this is the runtime's
	/// backstop rather than its first line.
	private void RebuildCustomBuses(List<AudioNamedBus> desired)
	{
		// The filter: named, and the first occurrence of a name wins.
		let wanted = scope List<AudioNamedBus>();
		for (let named in desired)
		{
			if (named.Name.IsEmpty)
				continue;

			var duplicate = false;
			for (let seen in wanted)
			{
				if (seen.Name == named.Name)
				{
					duplicate = true;
					break;
				}
			}
			if (duplicate)
			{
				Console.Error.WriteLine(scope $"Audio: the bus layout names the custom bus '{named.Name}' twice, so the repeat is ignored");
				continue;
			}
			if (AudioBusNames.TryParse(named.Name, let alias))
			{
				Console.Error.WriteLine(scope $"Audio: the custom bus '{named.Name}' shadows a fixed bus, so it is ignored");
				continue;
			}
			wanted.Add(named);
		}

		// The buses the layout no longer names.
		for (int i = mCustomBuses.Count - 1; i >= 0; i--)
		{
			var keep = false;
			for (let named in wanted)
			{
				if (named.Name == mCustomBuses[i].Name)
				{
					keep = true;
					break;
				}
			}
			if (!keep)
			{
				DestroyCustomBus(mCustomBuses[i]);
				mCustomBuses.RemoveAt(i);
			}
		}

		// The missing groups, parented to Master and re-parented below.
		for (let named in wanted)
		{
			if (FindCustomBus(named.Name) >= 0)
				continue;

			let bus = new CustomBusData();
			bus.Name.Set(named.Name);
			bus.Group = MakeGroup(mBusGroups[(int)AudioBus.Master]);
			mCustomBuses.Add(bus);
		}

		// The parents: a fixed bus name, another custom bus's name, or nothing, which is
		// Master.
		for (let named in wanted)
		{
			let index = FindCustomBus(named.Name);
			if (index < 0)
				continue;

			let bus = mCustomBuses[index];
			bus.FixedParent = .Master;
			bus.ParentCustom = -1;
			if (named.Parent.IsEmpty)
				continue;

			if (AudioBusNames.TryParse(named.Parent, let fixedBus))
			{
				bus.FixedParent = fixedBus;
			}
			else
			{
				let parent = FindCustomBus(named.Parent);
				if ((parent >= 0) && (parent != index))
					bus.ParentCustom = (int32)parent;
				else
					Console.Error.WriteLine(scope $"Audio: the custom bus '{named.Name}' names the unknown parent '{named.Parent}', so it is parented to Master");
			}
		}

		// The cycles, each broken at the first member that sees itself.
		for (int i = 0; i < mCustomBuses.Count; i++)
		{
			var cursor = mCustomBuses[i].ParentCustom;
			var steps = 0;
			while ((cursor >= 0) && (steps <= mCustomBuses.Count))
			{
				if (cursor == (int32)i)
				{
					Console.Error.WriteLine(scope $"Audio: the custom bus '{mCustomBuses[i].Name}' is part of a parent CYCLE, so it is parented to Master");
					mCustomBuses[i].ParentCustom = -1;
					mCustomBuses[i].FixedParent = .Master;
					break;
				}
				cursor = mCustomBuses[cursor].ParentCustom;
				steps++;
			}
		}

		// The settings, and each bus's chain into its parent.
		for (let named in wanted)
		{
			let index = FindCustomBus(named.Name);
			if (index < 0)
				continue;

			let bus = mCustomBuses[index];
			bus.Volume = (named.Settings.Volume < 0.0f) ? 0.0f : named.Settings.Volume;
			bus.Muted = named.Settings.Muted;
			if (!bus.Group.IsValid)
				continue;

			mOutput.SetVolume(bus.Group, bus.Muted ? 0.0f : bus.Volume);
			let groupNode = bus.Group;
			mOutput.Connect(groupNode, 0, CustomBusParentNode(bus));
			ClearEffectChain(bus.Effects);
			BuildEffectChain(groupNode, bus.Effects, CustomBusParentNode(bus),
				named.Settings.Effects);
		}

		// A re-parented bus changes each run's gain down its chain: they are applied again.
		for (let entry in mRunGroups)
			ApplyRunGains(entry.key, entry.value);
	}

	// ==================== scene groups ====================

	private static int BusIndex(AudioBus bus) => ((int)bus < AudioBus.Count) ? (int)bus : (int)AudioBus.Effects;

	/// The group a voice on this bus, in this scene or run, belongs to: the scene's child (under
	/// its run's child, or the bus outside a run), else the run's child, else the bus. The child
	/// groups are created LAZILY, so a scene or run that never plays on a bus never pays for one.
	private AudioNodeId GroupFor(uint64 sceneGroup, uint64 runGroup, AudioBus bus)
	{
		let busIndex = BusIndex(bus);

		if (sceneGroup != 0)
		{
			if (mSceneGroups.TryGetValue(sceneGroup, let groups))
			{
				if (!groups.Groups[busIndex].IsValid)
				{
					let parent = RunParentFor(groups.RunGroup, busIndex);
					if (parent.IsValid)
						groups.Groups[busIndex] = MakeGroup(parent);
					// A group born into a paused scene starts halted, or it would play.
					if (groups.Groups[busIndex].IsValid && groups.Paused)
						mOutput.Stop(groups.Groups[busIndex], 0);
				}
				if (groups.Groups[busIndex].IsValid)
					return groups.Groups[busIndex];
			}
		}
		return RunParentFor(runGroup, busIndex);
	}

	// ==================== run groups ====================

	/// A run's effective gain on one of its bus groups: the run's gain for that bus times its
	/// Master gain (once, not twice, on the Master group itself), its volume and its mute ramp.
	private static float RunGroupGain(RunGroupData run, int busIndex)
	{
		let master = (int)AudioBus.Master;
		let masterGain = run.BusMuted[master] ? 0.0f : run.BusGain[master];
		if (busIndex == master)
			return masterGain * run.Volume * run.MuteFactor;
		let busGain = run.BusMuted[busIndex] ? 0.0f : run.BusGain[busIndex];
		return busGain * masterGain * run.Volume * run.MuteFactor;
	}

	/// The run wide part of every gain the run carries: its Master gain, volume and mute ramp.
	private static float RunVoiceGain(RunGroupData run)
	{
		let master = (int)AudioBus.Master;
		return (run.BusMuted[master] ? 0.0f : run.BusGain[master]) * run.Volume * run.MuteFactor;
	}

	private RunGroupData FindRun(uint64 runGroup)
	{
		if (runGroup == 0)
			return null;
		return mRunGroups.TryGetValue(runGroup, let run) ? run : null;
	}

	/// The run's child group under a bus, made lazily, or the bus itself outside a run.
	private AudioNodeId RunParentFor(uint64 runGroup, int busIndex)
	{
		if (let run = FindRun(runGroup))
		{
			if (!run.Groups[busIndex].IsValid && mBusGroups[busIndex].IsValid)
			{
				run.Groups[busIndex] = MakeGroup(mBusGroups[busIndex]);
				if (run.Groups[busIndex].IsValid)
				{
					mOutput.SetVolume(run.Groups[busIndex], RunGroupGain(run, busIndex));
					// A group born into a paused run starts halted, or it would play.
					if (run.Paused)
						mOutput.Stop(run.Groups[busIndex], 0);
				}
			}
			if (run.Groups[busIndex].IsValid)
				return run.Groups[busIndex];
		}
		return mBusGroups[busIndex];
	}

	/// A run's gain on its child under custom bus `index`: its own gains down the bus's chain
	/// (each custom ancestor's by name, then the fixed bus the chain roots in) under its Master
	/// gain, volume and mute ramp, which is what its children under the fixed buses carry.
	private float RunCustomGain(RunGroupData run, int32 index)
	{
		var gain = 1.0f;
		var root = AudioBus.Master;
		var cursor = index;
		var steps = 0;
		while ((cursor >= 0) && (cursor < mCustomBuses.Count) && (steps++ <= mCustomBuses.Count))
		{
			let bus = mCustomBuses[cursor];
			if (let named = run.FindNamed(bus.Name))
				gain *= named.Muted ? 0.0f : named.Gain;
			root = bus.FixedParent;
			cursor = bus.ParentCustom;
		}
		if (root != .Master)
			gain *= run.BusMuted[(int)root] ? 0.0f : run.BusGain[(int)root];
		return gain * RunVoiceGain(run);
	}

	private void ApplyRunGains(uint64 runGroup, RunGroupData run)
	{
		for (int bus < AudioBus.Count)
		{
			if (run.Groups[bus].IsValid)
				mOutput.SetVolume(run.Groups[bus], RunGroupGain(run, bus));
		}
		for (int i < mCustomBuses.Count)
		{
			if (mCustomBuses[i].RunChildren.TryGetValue(runGroup, let child))
				mOutput.SetVolume(child, RunCustomGain(run, (int32)i));
		}
	}

	/// The run's child under custom bus `index`, made lazily; the bus itself outside a run.
	private AudioNodeId CustomRunChild(uint64 runGroup, int32 index)
	{
		let bus = mCustomBuses[index];
		let run = FindRun(runGroup);
		if ((run == null) || !bus.Group.IsValid)
			return bus.Group;
		if (bus.RunChildren.TryGetValue(runGroup, let found))
			return found;
		let child = MakeGroup(bus.Group);
		if (!child.IsValid)
			return bus.Group;
		mOutput.SetVolume(child, RunCustomGain(run, index));
		if (run.Paused)
			mOutput.Stop(child, 0);
		bus.RunChildren[runGroup] = child;
		return child;
	}

	/// The group a voice on custom bus `index` attaches to: its scene's child (under its run's
	/// child, or the bus outside a run), else its run's child, else the bus itself.
	private AudioNodeId CustomGroupFor(uint64 sceneGroup, uint64 runGroup, int32 index)
	{
		let bus = mCustomBuses[index];
		if (!bus.Group.IsValid)
			return .();
		let runParent = CustomRunChild(runGroup, index);
		SceneGroupData sceneData = null;
		if ((sceneGroup == 0) || !mSceneGroups.TryGetValue(sceneGroup, out sceneData))
			return runParent;
		if (bus.SceneChildren.TryGetValue(sceneGroup, let found))
			return found;
		let child = MakeGroup(runParent);
		if (!child.IsValid)
			return runParent;
		if (sceneData.Paused)
			mOutput.Stop(child, 0);
		bus.SceneChildren[sceneGroup] = child;
		return child;
	}

	/// Pauses or resumes a group with the declick a scene group's pause uses.
	private void SetGroupPaused(AudioNodeId group, bool paused)
	{
		if (paused)
			mOutput.Stop(group, FadeMilliseconds);
		else
			mOutput.Start(group, FadeMilliseconds);
	}

	private void DestroyRunGroupData(uint64 runGroup)
	{
		if (!mRunGroups.TryGetValue(runGroup, let run))
			return;

		// Its scenes' groups first: they are children of the run's.
		let scenes = scope List<uint64>();
		for (let entry in mSceneGroups)
		{
			if (entry.value.RunGroup == runGroup)
				scenes.Add(entry.key);
		}
		for (let id in scenes)
			DestroySceneGroupData(id);

		for (var slot in mVoices)
		{
			if ((slot.State != .Free) && (slot.RunGroup == runGroup))
				ReleaseSlot(slot);
		}
		for (let bus in mCustomBuses)
		{
			if (bus.RunChildren.GetAndRemove(runGroup) case .Ok(let child))
				mOutput.DestroyNode(child.value);
		}
		for (int bus < AudioBus.Count)
		{
			if (run.Groups[bus].IsValid)
				mOutput.DestroyNode(run.Groups[bus]);
		}
		delete run;
		mRunGroups.Remove(runGroup);
	}

	private void DestroySceneGroupData(uint64 sceneGroup)
	{
		if (!mSceneGroups.TryGetValue(sceneGroup, let data))
			return;

		for (var slot in mVoices)
		{
			if ((slot.State != .Free) && (slot.SceneGroup == sceneGroup))
				ReleaseSlot(slot);
		}
		for (let bus in mCustomBuses)
		{
			if (bus.SceneChildren.GetAndRemove(sceneGroup) case .Ok(let child))
				mOutput.DestroyNode(child.value);
		}

		DestroyReverbNode(data.Reverb);
		DestroyReverbNode(data.SendReverb);
		for (int bus = 0; bus < AudioBus.Count; bus++)
		{
			if (data.Groups[bus].IsValid)
				mOutput.DestroyNode(data.Groups[bus]);
		}
		delete data;
		mSceneGroups.Remove(sceneGroup);
	}

	/// The scene's send target, created on first use: a WET ONLY reverb straight into the
	/// Effects bus, fed by the voices' own splitters.
	private ReverbNode EnsureSceneSendReverb(uint64 sceneGroup)
	{
		if (!mSceneGroups.TryGetValue(sceneGroup, let data))
			return null;

		if (data.SendReverb == null)
		{
			var parameters = AudioReverbParams();
			// A full tail, because the SEND level is the voice's own knob; and no dry at all,
			// because the dry path already reaches the bus.
			parameters.Wet = 1.0f;
			parameters.Dry = 0.0f;
			data.SendReverb = CreateReverbNode(parameters);
			if ((data.SendReverb != null) && mBusGroups[(int)AudioBus.Effects].IsValid)
				mOutput.Connect(data.SendReverb.Node, 0, mBusGroups[(int)AudioBus.Effects]);
		}
		return data.SendReverb;
	}

	// ==================== the listener ====================

	public void SetListenerTransform(Float3 position, Float3 forward, Float3 up, Float3 velocity)
	{
		SetListenerTransformIndexed(0, position, forward, up, velocity);
	}

	/// Moves one listener, for split screen. A spatial voice attenuates and pans against the
	/// CLOSEST enabled listener.
	public void SetListenerTransformIndexed(uint32 index, Float3 position, Float3 forward,
		Float3 up, Float3 velocity)
	{
		if (!mInitialized || (index >= mOutput.ListenerCount))
			return;

		// The steal heuristic and the distance filter both track listener nought.
		if (index == 0)
			mListenerPosition = position;

		mOutput.SetListener(index, position, forward, up, velocity);
	}

	public void SetListenerEnabled(uint32 index, bool enabled)
	{
		if (!mInitialized || (index >= mOutput.ListenerCount))
			return;
		mOutput.SetListenerEnabled(index, enabled);
	}

	public uint32 ListenerCount => mInitialized ? mOutput.ListenerCount : 0;

	// ==================== master and buses ====================

	/// The engine's own output gain, above every bus.
	///
	/// It is the editor's knob for auditioning at a comfortable level; a game reaches for the
	/// bus volumes instead.
	public void SetMasterVolume(float volume)
	{
		mMasterVolume = (volume < 0.0f) ? 0.0f : volume;
		if (mInitialized)
			mOutput.SetMasterVolume(mMasterVolume);
	}

	public float MasterVolume => mMasterVolume;

	public void SetBusVolume(AudioBus bus, float volume)
	{
		let index = (int)bus;
		if (index >= AudioBus.Count)
			return;

		mBusVolume[index] = (volume < 0.0f) ? 0.0f : volume;
		// A muted bus keeps its volume as the level it will come back to.
		if (mBusGroups[index].IsValid && !mBusMuted[index])
			mOutput.SetVolume(mBusGroups[index], mBusVolume[index]);
	}

	public float BusVolume(AudioBus bus)
	{
		let index = (int)bus;
		return (index < AudioBus.Count) ? mBusVolume[index] : 0.0f;
	}

	public void SetBusMuted(AudioBus bus, bool muted)
	{
		let index = (int)bus;
		if (index >= AudioBus.Count)
			return;

		mBusMuted[index] = muted;
		if (mBusGroups[index].IsValid)
			mOutput.SetVolume(mBusGroups[index], muted ? 0.0f : mBusVolume[index]);
	}

	public bool BusMuted(AudioBus bus)
	{
		let index = (int)bus;
		return (index < AudioBus.Count) && mBusMuted[index];
	}

	/// Applies a whole layout: the fixed buses' tuning and chains, then the named ones.
	public void ApplyBusLayout(AudioBusLayout layout)
	{
		if (!mInitialized)
			return;

		for (int bus = 0; bus < AudioBus.Count; bus++)
		{
			let settings = layout.Buses[bus];
			SetBusVolume((AudioBus)bus, settings.Volume);
			SetBusMuted((AudioBus)bus, settings.Muted);
			BuildBusEffects(bus, settings.Effects);
		}

		RebuildCustomBuses(layout.CustomBuses);
	}

	/// The live effect count on a fixed bus, which is what a test and a diagnostic read.
	public uint32 BusEffectCount(AudioBus bus)
	{
		let index = (int)bus;
		return (index < AudioBus.Count) ? (uint32)mBusEffects[index].Count : 0;
	}

	// ==================== named buses ====================

	public bool HasNamedBus(StringView name) => FindCustomBus(name) >= 0;

	public uint32 NamedBusCount => (uint32)mCustomBuses.Count;

	public void SetNamedBusVolume(StringView name, float volume)
	{
		let index = FindCustomBus(name);
		if (index < 0)
			return;

		let bus = mCustomBuses[index];
		bus.Volume = (volume < 0.0f) ? 0.0f : volume;
		if (bus.Group.IsValid && !bus.Muted)
			mOutput.SetVolume(bus.Group, bus.Volume);
	}

	/// Nought when the name is not one of ours, which is also a silent bus's answer: the
	/// caller that must tell them apart asks whether the bus exists.
	public float NamedBusVolume(StringView name)
	{
		let index = FindCustomBus(name);
		return (index >= 0) ? mCustomBuses[index].Volume : 0.0f;
	}

	public void SetNamedBusMuted(StringView name, bool muted)
	{
		let index = FindCustomBus(name);
		if (index < 0)
			return;

		let bus = mCustomBuses[index];
		bus.Muted = muted;
		if (bus.Group.IsValid)
			mOutput.SetVolume(bus.Group, muted ? 0.0f : bus.Volume);
	}

	public bool NamedBusMuted(StringView name)
	{
		let index = FindCustomBus(name);
		return (index >= 0) && mCustomBuses[index].Muted;
	}

	public uint32 NamedBusEffectCount(StringView name)
	{
		let index = FindCustomBus(name);
		return (index >= 0) ? (uint32)mCustomBuses[index].Effects.Count : 0;
	}

	// ==================== music ====================

	/// Starts a track on the Music bus, cross fading the one already going.
	///
	/// Music carries NO scene group, so it survives a scene swap; and it runs through the
	/// same graph as everything else rather than around it. Each run has its own music slot
	/// (run nought is the one outside every run), so two runs never cross fade each other's.
	public VoiceHandle PlayMusic(AudioClip clip, float crossFadeSeconds = 1.0f,
		float volume = 1.0f, uint64 runGroup = 0)
	{
		let fadeMs = (uint64)(Max(crossFadeSeconds, 0.0f) * 1000.0f + 0.5f);
		let run = FindRun(runGroup);

		// The incumbent fades out over the SAME window the newcomer fades in.
		let current = Resolve((run != null) ? run.MusicVoice : mMusicVoice);
		if ((current != null) && (current.State != .Stopping))
		{
			mOutput.Stop(current.Voice, fadeMs);
			current.State = .Stopping;
		}
		SetMusicVoice(run, .());

		var parameters = AudioPlayParams();
		parameters.Bus = .Music;
		parameters.Loop = true;
		parameters.Volume = volume;
		// Replaying the same track RESTARTS it rather than merging into what is playing.
		parameters.AllowDedupe = false;
		parameters.RunGroup = (run != null) ? runGroup : 0;

		let handle = Play(clip, parameters);
		let slot = Resolve(handle);
		if ((slot != null) && (fadeMs > 0))
			mOutput.FadeIn(slot.Voice, fadeMs);

		SetMusicVoice(run, handle);
		return handle;
	}

	public void StopMusic(float fadeSeconds = 1.0f, uint64 runGroup = 0)
	{
		let run = FindRun(runGroup);
		let slot = Resolve((run != null) ? run.MusicVoice : mMusicVoice);
		if ((slot != null) && (slot.State != .Stopping))
		{
			mOutput.Stop(slot.Voice, (uint64)(Max(fadeSeconds, 0.0f) * 1000.0f + 0.5f));
			slot.State = .Stopping;
		}
		SetMusicVoice(run, .());
	}

	/// The music voice of a run, or of the slot outside every run.
	public VoiceHandle MusicVoice(uint64 runGroup = 0)
	{
		let run = FindRun(runGroup);
		return (run != null) ? run.MusicVoice : mMusicVoice;
	}

	private void SetMusicVoice(RunGroupData run, VoiceHandle handle)
	{
		if (run != null)
			run.MusicVoice = handle;
		else
			mMusicVoice = handle;
	}

	// ==================== scenes ====================

	/// A scene's groups; a scene of a run nests under the run's groups.
	public uint64 CreateSceneGroup(uint64 runGroup = 0)
	{
		if (!mInitialized)
			return 0;

		let id = mNextSceneGroupId++;
		let data = new SceneGroupData();
		data.RunGroup = (FindRun(runGroup) != null) ? runGroup : 0;
		mSceneGroups[id] = data;
		return id;
	}

	// ==================== runs ====================
	//
	// Everything one running game plays (a ApplicationRun: the player's, each play in editor
	// Game tab's), one level above its scenes' groups. A run has its own child group under
	// each bus, carrying the run's own bus gains (a game's volume sliders never touch the
	// editor's or another run's buses), its music slot, and stop, pause, mute and volume for
	// the whole run.

	public uint64 CreateRunGroup()
	{
		if (!mInitialized)
			return 0;
		let id = mNextRunGroupId++;
		mRunGroups[id] = new RunGroupData();
		return id;
	}

	/// Stops and frees every voice of the run and its scene groups at once, then drops it.
	public void DestroyRunGroup(uint64 runGroup)
	{
		if (runGroup != 0)
			DestroyRunGroupData(runGroup);
	}

	/// Fade stops every voice of the run, its scenes' and its music included.
	public void StopRunGroup(uint64 runGroup, float fadeSeconds = 0.1f)
	{
		let run = FindRun(runGroup);
		if (run == null)
			return;
		let fadeMs = (uint64)(Max(fadeSeconds, 0.0f) * 1000.0f + 0.5f);
		for (var slot in mVoices)
		{
			if ((slot.State == .Free) || (slot.RunGroup != runGroup))
				continue;
			if (slot.State == .Paused)
			{
				ReleaseSlot(slot); // silent already
			}
			else if (slot.State != .Stopping)
			{
				mOutput.Stop(slot.Voice, fadeMs);
				slot.State = .Stopping;
			}
		}
		run.MusicVoice = .();
		// A paused run's group nodes are halted, so its voices' fades would never land: the
		// groups resume (silently, since the voices are fading) so the reap can finish.
		if (run.Paused)
			SetRunGroupPaused(runGroup, false);
	}

	/// Halts the run in place (its voices freeze with their cursors); resuming fades it back.
	public void SetRunGroupPaused(uint64 runGroup, bool paused)
	{
		let run = FindRun(runGroup);
		if ((run == null) || (run.Paused == paused))
			return;
		run.Paused = paused;
		// Halting the run's group node freezes every voice beneath it in place, its scenes'
		// included, with the same declick as a scene group's pause.
		for (int bus < AudioBus.Count)
		{
			if (run.Groups[bus].IsValid)
				SetGroupPaused(run.Groups[bus], paused);
		}
		// Its children under the custom buses halt the same way.
		for (let bus in mCustomBuses)
		{
			if (bus.RunChildren.TryGetValue(runGroup, let child))
				SetGroupPaused(child, paused);
		}
	}

	public bool IsRunGroupPaused(uint64 runGroup) => (FindRun(runGroup) != null) && FindRun(runGroup).Paused;

	/// Silences the run while its voices keep advancing (an unfocused Game tab); muting and
	/// unmuting ramp over a short cross fade, advanced by Update.
	public void SetRunGroupMuted(uint64 runGroup, bool muted)
	{
		if (let run = FindRun(runGroup))
			run.Muted = muted;
	}

	public bool IsRunGroupMuted(uint64 runGroup) => (FindRun(runGroup) != null) && FindRun(runGroup).Muted;

	public void SetRunGroupVolume(uint64 runGroup, float volume)
	{
		if (let run = FindRun(runGroup))
		{
			run.Volume = Max(volume, 0.0f);
			ApplyRunGains(runGroup, run);
		}
	}

	/// The run's own gain for a bus; its Master gain scales every bus of the run.
	public void SetRunBusVolume(uint64 runGroup, AudioBus bus, float volume)
	{
		let run = FindRun(runGroup);
		if ((run == null) || ((int)bus >= AudioBus.Count))
			return;
		run.BusGain[(int)bus] = Max(volume, 0.0f);
		ApplyRunGains(runGroup, run);
	}

	/// One when the run is unknown.
	public float RunBusVolume(uint64 runGroup, AudioBus bus)
	{
		let run = FindRun(runGroup);
		return ((run == null) || ((int)bus >= AudioBus.Count)) ? 1.0f : run.BusGain[(int)bus];
	}

	public void SetRunBusMuted(uint64 runGroup, AudioBus bus, bool muted)
	{
		let run = FindRun(runGroup);
		if ((run == null) || ((int)bus >= AudioBus.Count))
			return;
		run.BusMuted[(int)bus] = muted;
		ApplyRunGains(runGroup, run);
	}

	public bool RunBusMuted(uint64 runGroup, AudioBus bus)
	{
		let run = FindRun(runGroup);
		return (run != null) && ((int)bus < AudioBus.Count) && run.BusMuted[(int)bus];
	}

	/// The run's own gain for a layout's custom bus, by name: kept across a layout rebuild,
	/// and folded into the run's gains for the bus's descendants.
	public void SetRunNamedBusVolume(uint64 runGroup, StringView name, float volume)
	{
		if (let run = FindRun(runGroup))
		{
			run.EnsureNamed(name).Gain = Max(volume, 0.0f);
			ApplyRunGains(runGroup, run);
		}
	}

	public float RunNamedBusVolume(uint64 runGroup, StringView name)
	{
		let named = FindRun(runGroup)?.FindNamed(name);
		return (named != null) ? named.Gain : 1.0f;
	}

	public void SetRunNamedBusMuted(uint64 runGroup, StringView name, bool muted)
	{
		if (let run = FindRun(runGroup))
		{
			run.EnsureNamed(name).Muted = muted;
			ApplyRunGains(runGroup, run);
		}
	}

	public bool RunNamedBusMuted(uint64 runGroup, StringView name)
	{
		let named = FindRun(runGroup)?.FindNamed(name);
		return (named != null) && named.Muted;
	}

	/// Stops and frees every voice in the group at once, then drops the group.
	public void DestroySceneGroup(uint64 sceneGroup)
	{
		if (sceneGroup != 0)
			DestroySceneGroupData(sceneGroup);
	}

	/// Fades the group's output and halts its voices in place; resuming fades them back.
	public void SetSceneGroupPaused(uint64 sceneGroup, bool paused)
	{
		if (!mSceneGroups.TryGetValue(sceneGroup, let data) || (data.Paused == paused))
			return;

		data.Paused = paused;
		for (int bus = 0; bus < AudioBus.Count; bus++)
		{
			let group = data.Groups[bus];
			if (!group.IsValid)
				continue;

			// The same fade then stop declick as a voice's: halting the group node freezes every
			// voice routed through it in place.
			SetGroupPaused(group, paused);
		}

		// Its children under the custom buses halt the same way: a voice on a named bus routes
		// through the scene's child of that bus.
		for (let bus in mCustomBuses)
		{
			if (bus.SceneChildren.TryGetValue(sceneGroup, let child))
				SetGroupPaused(child, paused);
		}
	}

	public bool IsSceneGroupPaused(uint64 sceneGroup)
	{
		return mSceneGroups.TryGetValue(sceneGroup, let data) && data.Paused;
	}

	/// Fade stops every voice in the group; they reap as their fades land.
	public void StopSceneGroup(uint64 sceneGroup)
	{
		if (sceneGroup == 0)
			return;

		for (int i = 0; i < mVoices.Count; i++)
		{
			if ((mVoices[i].State != .Free) && (mVoices[i].SceneGroup == sceneGroup))
				Stop(mVoices[i].Handle);
		}
	}

	/// The scene's zone reverb, spliced on its Effects child group.
	///
	/// A wet of nought before anything is built stays a bypass: the node is only created when
	/// there is something to hear, and once created it STAYS spliced and its parameters update
	/// live rather than being torn down and rebuilt.
	public void SetSceneReverb(uint64 sceneGroup, AudioReverbParams parameters)
	{
		if (!mSceneGroups.TryGetValue(sceneGroup, let data))
			return;

		if (data.Reverb == null)
		{
			if (parameters.Wet <= 0.0f)
			{
				data.ReverbWet = 0.0f;
				return;
			}

			// The splice is on the scene's own child group: group, reverb, then the bus.
			let group = GroupFor(sceneGroup, 0, .Effects);
			if (!group.IsValid || (group == mBusGroups[(int)AudioBus.Effects]))
				return;

			data.Reverb = CreateReverbNode(parameters);
			if (data.Reverb == null)
				return;

			let effectsNode = mBusGroups[(int)AudioBus.Effects];
			mOutput.Connect(data.Reverb.Node, 0, effectsNode);
			mOutput.Connect(group, 0, data.Reverb.Node);
		}

		data.ReverbWet = Clamp(parameters.Wet, 0.0f, 1.0f);
		var applied = AudioReverbParams();
		applied.RoomSize = parameters.RoomSize;
		applied.Damping = parameters.Damping;
		applied.Dry = parameters.Dry;
		applied.Wet = data.ReverbWet;
		data.Reverb.State.SetParams(applied);

		// The send reverb shares the room's character but stays wet only and fully open: the
		// send level lives on each voice's own splitter.
		if (data.SendReverb != null)
		{
			var sendParams = AudioReverbParams();
			sendParams.RoomSize = parameters.RoomSize;
			sendParams.Damping = parameters.Damping;
			sendParams.Wet = 1.0f;
			sendParams.Dry = 0.0f;
			data.SendReverb.State.SetParams(sendParams);
		}
	}

	public float SceneReverbWet(uint64 sceneGroup)
	{
		return mSceneGroups.TryGetValue(sceneGroup, let data) ? data.ReverbWet : 0.0f;
	}
}
