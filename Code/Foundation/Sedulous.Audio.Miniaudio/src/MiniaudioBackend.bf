using System;
using System.Collections;
using Sedulous.Core;
using miniaudio_Beef;

namespace Sedulous.Audio;

/// The miniaudio backend: an IAudioOutput over a miniaudio engine. Groups are its sound groups,
/// voices its sounds over decoded frames the engine holds or over a callback reading the engine's
/// stream, filters and the delay its nodes, the engine's DSP stage a custom node, the splitter
/// its own. Every piece of the mixer's miniaudio contact is here.
class MiniaudioBackend : IAudioBackend
{
	public override StringView Id => MiniaudioAudioBackend.Id;

	public override AudioFeatures Features
	{
		get
		{
			var features = AudioFeatures();
			features.MaxListeners = 4;
			return features;
		}
	}

	public override IAudioOutput CreateOutput(AudioOutputSettings settings)
	{
		let output = new MiniaudioOutput();
		if (!output.Open(settings))
		{
			delete output;
			return null;
		}
		return output;
	}
}

/// The miniaudio backend's registration, by whoever plays through it (the default application when
/// nothing else registered one, its plugin's part as a host loads it, or a test suite).
static class MiniaudioAudioBackend
{
	public const String Id = "miniaudio";

	/// Registers the miniaudio backend (replacing one of its id) and makes it the active one.
	public static void Register()
	{
		AudioBackends.Register(new MiniaudioBackend());
		AudioBackends.SetActive(Id);
	}

	/// Takes it out of the registry; false when it was not there.
	public static bool Unregister() => AudioBackends.Unregister(Id);
}

class MiniaudioOutput : IAudioOutput
{
	/// A filter's order. Two poles is enough to hear and cheap enough to run per voice.
	private const uint32 cFilterOrder = 2;

	private enum NodeKind : uint8
	{
		Free,
		Endpoint,
		Group,
		Voice,
		Lowpass,
		Highpass,
		Delay,
		Dsp,
		Splitter
	}

	private struct Node
	{
		public NodeKind Kind;
		/// The miniaudio object: a sound, a group or a node.
		public void* Object;
		/// A buffer voice's length (the loop's end when none is given); nought for a stream voice.
		public uint64 BufferFrames;
		public bool OverBuffer;
	}

	private struct Buffer
	{
		public float* Frames;
		public uint64 FrameCount;
		public uint32 Channels;
		public uint32 SampleRate;
		public bool Used;
	}

	private mab_engine* mEngine = null;
	private bool mDevice = false;
	private List<Node> mNodes = new .() ~ delete _;
	private List<uint32> mFree = new .() ~ delete _;
	private List<Buffer> mBuffers = new .() ~ delete _;
	private List<uint32> mFreeBuffers = new .() ~ delete _;
	/// A headless pull's mix, thrown away.
	private List<float> mScratch = new .() ~ delete _;

	public bool Open(AudioOutputSettings settings)
	{
		let listeners = Math.Clamp(settings.ListenerCount, 1, 4);
		mEngine = settings.Headless
			? mab_engine_create(listeners, 1, (settings.Channels != 0) ? settings.Channels : 2,
				(settings.SampleRate != 0) ? settings.SampleRate : 48000)
			: mab_engine_create(listeners, 0, 0, 0);
		if (mEngine == null)
			return false;
		mDevice = !settings.Headless;
		var endpoint = Node();
		endpoint.Kind = .Endpoint;
		endpoint.Object = mab_engine_get_endpoint(mEngine);
		mNodes.Add(endpoint); // id 1
		return true;
	}

	public ~this()
	{
		if (mEngine != null)
		{
			// Voices first (they feed the filters and groups), then the rest from the newest down.
			for (int i < mNodes.Count)
			{
				if (mNodes[i].Kind == .Voice)
					DestroyNode(.((uint32)i + 1));
			}
			for (int i = mNodes.Count; i > 0; i--)
			{
				if ((mNodes[i - 1].Kind != .Free) && (mNodes[i - 1].Kind != .Endpoint))
					DestroyNode(.((uint32)i));
			}
			mab_engine_destroy(mEngine);
		}
	}

	// ---- the output ----

	public override bool HasDevice => mDevice;
	public override uint32 SampleRate => mab_engine_get_sample_rate(mEngine);
	public override uint32 Channels => mab_engine_get_channels(mEngine);
	public override uint32 ListenerCount => mab_engine_get_listener_count(mEngine);
	public override void SetMasterVolume(float volume) => mab_engine_set_volume(mEngine, volume);

	public override void Suspend()
	{
		if (mDevice)
			mab_engine_stop(mEngine);
	}

	public override void Resume()
	{
		if (mDevice)
			mab_engine_start(mEngine);
	}

	public override void Pull(uint64 frames)
	{
		let channels = Channels;
		if (channels == 0)
			return;
		const uint64 cChunkFrames = 1024;
		if (mScratch.Count < (int)(cChunkFrames * channels))
			mScratch.Resize((int)(cChunkFrames * channels));
		var remaining = frames;
		while (remaining > 0)
		{
			uint64 read = 0;
			if ((mab_engine_read_pcm_frames(mEngine, mScratch.Ptr, Math.Min(remaining, cChunkFrames), &read) != 0)
				|| (read == 0))
				break;
			remaining -= read;
		}
	}

	// ---- PCM ----

	public override AudioBufferId CreateBuffer(Span<float> frames, uint32 channels, uint32 sampleRate)
	{
		if ((channels == 0) || (sampleRate == 0) || frames.IsEmpty)
			return .();
		var buffer = Buffer();
		buffer.Frames = frames.Ptr;
		buffer.FrameCount = (uint64)frames.Length / channels;
		buffer.Channels = channels;
		buffer.SampleRate = sampleRate;
		buffer.Used = true;
		if (!mFreeBuffers.IsEmpty)
		{
			let index = mFreeBuffers.PopBack();
			mBuffers[(int)index] = buffer;
			return .(index + 1);
		}
		mBuffers.Add(buffer);
		return .((uint32)mBuffers.Count);
	}

	public override void DestroyBuffer(AudioBufferId id)
	{
		if (BufferOf(id) != null)
		{
			mBuffers[(int)id.Value - 1] = .();
			mFreeBuffers.Add(id.Value - 1);
		}
	}

	// ---- the graph ----

	public override AudioNodeId Endpoint => .(1);

	public override AudioNodeId CreateGroup()
	{
		let group = mab_sound_group_create(mEngine, 0, null);
		return (group != null) ? Add(.Group, group) : .();
	}

	public override AudioNodeId CreateFilter(AudioFilterKind kind, float cutoffHz)
	{
		let cutoff = Math.Max(cutoffHz, 10.0f);
		if (kind == .Lowpass)
		{
			let node = mab_lpf_node_create(mEngine, cutoff, cFilterOrder);
			return (node != null) ? Add(.Lowpass, node) : .();
		}
		let node = mab_hpf_node_create(mEngine, cutoff, cFilterOrder);
		return (node != null) ? Add(.Highpass, node) : .();
	}

	public override void SetFilterCutoff(AudioNodeId id, float cutoffHz)
	{
		let node = NodeOf(id);
		if (node == null)
			return;
		let cutoff = Math.Max(cutoffHz, 10.0f);
		if (node.Kind == .Lowpass)
			mab_lpf_node_set_cutoff((mab_node*)node.Object, mEngine, cutoff, cFilterOrder);
		else if (node.Kind == .Highpass)
			mab_hpf_node_set_cutoff((mab_node*)node.Object, mEngine, cutoff, cFilterOrder);
	}

	public override AudioNodeId CreateDelay(float seconds, float decay)
	{
		let frames = (uint32)(Math.Max(seconds, 0.001f) * (float)SampleRate);
		let node = mab_delay_node_create(mEngine, frames, Math.Clamp(decay, 0.0f, 0.99f));
		return (node != null) ? Add(.Delay, node) : .();
	}

	public override AudioNodeId CreateDsp(IAudioDsp dsp)
	{
		let node = mab_custom_node_create(mEngine, => DspProcess, Internal.UnsafeCastToPtr((Object)dsp));
		return (node != null) ? Add(.Dsp, node) : .();
	}

	public override AudioNodeId CreateSplitter()
	{
		let node = mab_splitter_node_create(mEngine);
		return (node != null) ? Add(.Splitter, node) : .();
	}

	public override AudioNodeId CreateVoice(AudioVoiceDesc desc)
	{
		var voice = Node();
		voice.Kind = .Voice;
		mab_sound* sound = null;
		if (let buffer = BufferOf(desc.Buffer))
		{
			sound = mab_sound_create_from_pcm(mEngine, buffer.Frames, buffer.FrameCount, buffer.Channels,
				buffer.SampleRate, 0);
			voice.BufferFrames = buffer.FrameCount;
			voice.OverBuffer = true;
		}
		else if (desc.Stream != null)
		{
			sound = mab_sound_create_from_callback(mEngine, => StreamRead, Internal.UnsafeCastToPtr((Object)desc.Stream),
				desc.Stream.Channels, desc.Stream.SampleRate, 0);
		}
		if (sound == null)
			return .();
		mab_sound_set_spatialization_enabled(sound, desc.Spatial ? 1 : 0);
		if (desc.Spatial)
			mab_sound_set_positioning_absolute(sound);
		voice.Object = sound;
		return Add(voice);
	}

	public override void DestroyNode(AudioNodeId id)
	{
		let node = NodeOf(id);
		if ((node == null) || (node.Kind == .Endpoint))
			return;
		switch (node.Kind)
		{
		case .Group: mab_sound_group_destroy((mab_sound_group*)node.Object);
		case .Voice: mab_sound_destroy((mab_sound*)node.Object);
		case .Lowpass: mab_lpf_node_destroy((mab_node*)node.Object);
		case .Highpass: mab_hpf_node_destroy((mab_node*)node.Object);
		case .Delay: mab_delay_node_destroy((mab_node*)node.Object);
		case .Dsp: mab_custom_node_destroy((mab_node*)node.Object);
		case .Splitter: mab_splitter_node_destroy((mab_node*)node.Object);
		case .Free, .Endpoint:
		}
		*node = .();
		mFree.Add(id.Value - 1);
	}

	public override bool Connect(AudioNodeId from, uint32 output, AudioNodeId to)
	{
		let source = GraphNode(from);
		let target = GraphNode(to);
		return (source != null) && (target != null) && (mab_node_attach_output_bus(source, output, target, 0) == 0);
	}

	public override void SetOutputGain(AudioNodeId id, uint32 output, float gain)
	{
		if (let node = GraphNode(id))
			mab_node_set_output_bus_volume(node, output, gain);
	}

	// ---- playing ----

	public override void SetVolume(AudioNodeId id, float volume)
	{
		if (let sound = SoundOf(id))
			mab_sound_set_volume(sound, volume);
	}

	public override void Start(AudioNodeId id, uint64 fadeInMilliseconds)
	{
		let sound = SoundOf(id);
		if (sound == null)
			return;
		// The scheduled stop is cleared first, or starting again would run straight back into a
		// fade already in flight.
		mab_sound_reset_stop_time_and_fade(sound);
		if (fadeInMilliseconds > 0)
			mab_sound_set_fade_in_ms(sound, 0.0f, 1.0f, fadeInMilliseconds);
		mab_sound_start(sound);
	}

	public override void Stop(AudioNodeId id, uint64 fadeMilliseconds)
	{
		let sound = SoundOf(id);
		if (sound == null)
			return;
		if (fadeMilliseconds == 0)
			mab_sound_stop(sound);
		else
			mab_sound_stop_with_fade_ms(sound, fadeMilliseconds);
	}

	public override void FadeIn(AudioNodeId id, uint64 fadeMilliseconds)
	{
		if (let sound = SoundOf(id))
			mab_sound_set_fade_in_ms(sound, 0.0f, 1.0f, fadeMilliseconds);
	}

	public override bool IsPlaying(AudioNodeId id)
	{
		let sound = SoundOf(id);
		return (sound != null) && (mab_sound_is_playing(sound) != 0);
	}

	// ---- voices ----

	public override bool AtEnd(AudioNodeId id)
	{
		let sound = SoundOf(id);
		return (sound != null) && (mab_sound_at_end(sound) != 0);
	}

	public override void SetPitch(AudioNodeId id, float pitch)
	{
		if (let sound = SoundOf(id))
			mab_sound_set_pitch(sound, pitch);
	}

	public override void SetPan(AudioNodeId id, float pan)
	{
		if (let sound = SoundOf(id))
			mab_sound_set_pan(sound, pan);
	}

	public override void SetLooping(AudioNodeId id, bool looping)
	{
		if (let sound = SoundOf(id))
			mab_sound_set_looping(sound, looping ? 1 : 0);
	}

	public override void SetLoopPoints(AudioNodeId id, uint64 startFrame, uint64 endFrame)
	{
		let node = NodeOf(id);
		if ((node == null) || !node.OverBuffer)
			return;
		mab_sound_set_loop_point_frames((mab_sound*)node.Object, startFrame, (endFrame > 0) ? endFrame : node.BufferFrames);
	}

	public override void Seek(AudioNodeId id, float seconds)
	{
		let node = NodeOf(id);
		if ((node != null) && node.OverBuffer)
			ma_sound_seek_to_second((mab_sound*)node.Object, Math.Max(seconds, 0.0f));
	}

	public override float CursorSeconds(AudioNodeId id)
	{
		let node = NodeOf(id);
		if ((node == null) || !node.OverBuffer)
			return 0.0f;
		float cursor = 0.0f;
		return (mab_sound_get_cursor_seconds((mab_sound*)node.Object, &cursor) == 0) ? cursor : 0.0f;
	}

	public override void SetSpatialParams(AudioNodeId id, AudioSpatialParams parameters)
	{
		let sound = SoundOf(id);
		if (sound == null)
			return;
		mab_sound_set_attenuation_model(sound, (uint32)parameters.AttenuationModel);
		mab_sound_set_min_distance(sound, parameters.MinDistance);
		mab_sound_set_max_distance(sound, parameters.MaxDistance);
		mab_sound_set_rolloff(sound, parameters.Rolloff);
		mab_sound_set_doppler_factor(sound, parameters.DopplerFactor);
		let noCone = Math.PI_f * 2.0f;
		if ((parameters.ConeInnerRadians < noCone) || (parameters.ConeOuterRadians < noCone))
			mab_sound_set_cone(sound, parameters.ConeInnerRadians, parameters.ConeOuterRadians, parameters.ConeOuterGain);
	}

	public override void SetPosition(AudioNodeId id, Float3 position, Float3 velocity)
	{
		if (let sound = SoundOf(id))
		{
			mab_sound_set_position(sound, position.X, position.Y, position.Z);
			mab_sound_set_velocity(sound, velocity.X, velocity.Y, velocity.Z);
		}
	}

	// ---- listeners ----

	public override void SetListener(uint32 index, Float3 position, Float3 forward, Float3 up, Float3 velocity)
	{
		if (index >= ListenerCount)
			return;
		mab_engine_listener_set_position(mEngine, index, position.X, position.Y, position.Z);
		mab_engine_listener_set_direction(mEngine, index, forward.X, forward.Y, forward.Z);
		mab_engine_listener_set_world_up(mEngine, index, up.X, up.Y, up.Z);
		mab_engine_listener_set_velocity(mEngine, index, velocity.X, velocity.Y, velocity.Z);
	}

	public override void SetListenerEnabled(uint32 index, bool enabled)
	{
		if (index < ListenerCount)
			mab_engine_listener_set_enabled(mEngine, index, enabled ? 1 : 0);
	}

	// ---- the mixing thread ----

	/// The engine's DSP stage, ON THE AUDIO THREAD.
	private static void DspProcess(void* user, float* framesIn, float* framesOut, uint32 frameCount, uint32 channels)
	{
		let dsp = (IAudioDsp)Internal.UnsafeCastToObject(user);
		dsp.Process(framesIn, framesOut, frameCount, channels);
	}

	/// A stream voice's read, ON THE AUDIO THREAD. An underrun plays silence for the rest, so the
	/// voice plays on and picks the stream up; nought only once the stream has ended.
	private static uint64 StreamRead(void* user, float* outFrames, uint64 frames)
	{
		let source = (IAudioPcmSource)Internal.UnsafeCastToObject(user);
		var got = source.Read(outFrames, frames);
		if ((got < frames) && !source.Ended)
		{
			let channels = source.Channels;
			Internal.MemSet(outFrames + got * channels, 0, (int)((frames - got) * channels) * sizeof(float));
			got = frames;
		}
		return got;
	}

	// ---- the table ----

	private AudioNodeId Add(NodeKind kind, void* object)
	{
		var node = Node();
		node.Kind = kind;
		node.Object = object;
		return Add(node);
	}

	private AudioNodeId Add(Node node)
	{
		if (!mFree.IsEmpty)
		{
			let index = mFree.PopBack();
			mNodes[(int)index] = node;
			return .(index + 1);
		}
		mNodes.Add(node);
		return .((uint32)mNodes.Count);
	}

	private Node* NodeOf(AudioNodeId id)
	{
		if ((id.Value == 0) || (id.Value > (uint32)mNodes.Count))
			return null;
		let node = &mNodes[(int)id.Value - 1];
		return (node.Kind != .Free) ? node : null;
	}

	private mab_node* GraphNode(AudioNodeId id)
	{
		let node = NodeOf(id);
		if (node == null)
			return null;
		switch (node.Kind)
		{
		case .Group: return mab_sound_group_get_node((mab_sound_group*)node.Object);
		case .Voice: return mab_sound_get_node((mab_sound*)node.Object);
		default: return (mab_node*)node.Object;
		}
	}

	/// A voice or a group: a group IS a sound to miniaudio, so the sound calls take either.
	private mab_sound* SoundOf(AudioNodeId id)
	{
		let node = NodeOf(id);
		return ((node != null) && ((node.Kind == .Group) || (node.Kind == .Voice))) ? (mab_sound*)node.Object : null;
	}

	private Buffer* BufferOf(AudioBufferId id)
	{
		if ((id.Value == 0) || (id.Value > (uint32)mBuffers.Count) || !mBuffers[(int)id.Value - 1].Used)
			return null;
		return &mBuffers[(int)id.Value - 1];
	}
}
