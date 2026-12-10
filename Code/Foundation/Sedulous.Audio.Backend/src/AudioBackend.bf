using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Audio;

// What the engine asks of an audio library: an output (a device, or none) mixing a small graph of
// nodes. Groups nest and carry a gain; voices play decoded PCM or pull it from a stream the engine
// decodes; filters, a delay, an engine DSP stage and a two way splitter sit between them; every
// node's output connects to another node's input, ending at the endpoint. The engine builds its
// mixer from these (the buses, each run's and scene's groups, the voices' distance low-pass and
// reverb send) and keeps every policy above them: the voice pool and its stealing, the bus tree,
// runs and scenes, music. A backend registers an IAudioBackend; AudioFeatures says what it has,
// and the engine asks it, never a backend's id.
//
// Threading: every call is on the caller's thread. A backend calls an IAudioDsp and reads an
// IAudioPcmSource on its own mixing thread.

/// A node in an output's graph: a group, a voice, a filter, a delay, a DSP stage or a splitter.
/// Nought is none.
struct AudioNodeId : IEquatable<AudioNodeId>
{
	public uint32 Value = 0;

	public this() {}
	public this(uint32 value) { Value = value; }

	public bool IsValid => Value != 0;
	public bool Equals(AudioNodeId other) => Value == other.Value;
	public static bool operator==(AudioNodeId a, AudioNodeId b) => a.Value == b.Value;
}

/// Decoded PCM a voice plays, shared by every voice of one clip. Nought is none.
struct AudioBufferId
{
	public uint32 Value = 0;

	public this() {}
	public this(uint32 value) { Value = value; }

	public bool IsValid => Value != 0;
}

enum AudioFilterKind : uint8
{
	Lowpass,
	Highpass
}

/// What a backend has. The engine plays without what is missing and says so once.
struct AudioFeatures
{
	/// A group may feed another group (runs and scenes under buses).
	public bool NestedGroups = true;
	/// Low-pass and high-pass nodes (bus effects, the distance low-pass).
	public bool Filters = true;
	/// The delay node (a bus effect).
	public bool Delay = true;
	/// An engine DSP stage on a group (the reverb).
	public bool DspStages = true;
	/// A two way split with a gain per way (the reverb send).
	public bool Splitters = true;
	/// 3D voices: position, attenuation, panning to the listener.
	public bool Spatial = true;
	/// Pitch from voice and listener velocity.
	public bool Doppler = true;
	/// Directional voices.
	public bool Cones = true;
	/// Voices pulling from an engine stream.
	public bool Streams = true;
	/// Listeners a voice may attach to (the closest wins).
	public uint32 MaxListeners = 1;

	public this() {}
}

/// The engine's own processing on a group's way to its parent (the reverb), run by the backend on
/// its MIXING THREAD: `framesIn` and `framesOut` hold `frames` interleaved frames of `channels`.
interface IAudioDsp
{
	void Process(float* framesIn, float* framesOut, uint32 frames, uint32 channels);
}

/// A stream the engine decodes ahead, read by the backend on its MIXING THREAD.
interface IAudioPcmSource
{
	uint32 Channels { get; }
	uint32 SampleRate { get; }
	/// Reads up to `frames` frames into `outFrames`; returns how many. Fewer than asked while the
	/// stream has not ended is an underrun: the backend plays silence for the rest.
	uint64 Read(float* outFrames, uint64 frames);
	/// True once the stream's last frame has been read (it does not loop).
	bool Ended { get; }
}

/// How a voice is heard in 3D.
struct AudioSpatialParams
{
	public AudioAttenuationModel AttenuationModel = .Inverse;
	public float MinDistance = 1.0f;
	public float MaxDistance = 100.0f;
	public float Rolloff = 1.0f;
	public float DopplerFactor = 1.0f;
	/// The cone, in radians: two pi for both angles is no cone.
	public float ConeInnerRadians = Math.PI_f * 2.0f;
	public float ConeOuterRadians = Math.PI_f * 2.0f;
	public float ConeOuterGain = 0.0f;

	public this() {}
}

/// A voice to make: over a buffer, or pulling from a stream.
struct AudioVoiceDesc
{
	/// What it plays when set.
	public AudioBufferId Buffer = .();
	/// Else what it pulls. BORROWED: it outlives the voice.
	public IAudioPcmSource Stream = null;
	public bool Spatial = false;

	public this() {}
}

struct AudioOutputSettings
{
	/// Mix on demand (Pull) with no device.
	public bool Headless = false;
	/// The headless rate; a device uses its own.
	public uint32 SampleRate = 48000;
	/// The headless channel count.
	public uint32 Channels = 2;
	public uint32 ListenerCount = 1;

	public this() {}
}

/// One output and its graph. Nodes are made unconnected and stopped (a group started); connect
/// each to where it feeds, then start it.
abstract class IAudioOutput
{
	// ---- the output ----
	public abstract bool HasDevice { get; }
	public abstract uint32 SampleRate { get; }
	public abstract uint32 Channels { get; }
	public abstract uint32 ListenerCount { get; }
	public abstract void SetMasterVolume(float volume);
	/// Stops and restarts the device (the app in the background); voices keep their place.
	public abstract void Suspend();
	public abstract void Resume();
	/// Mixes `frames` frames with no device, which is how a headless output advances.
	public abstract void Pull(uint64 frames);

	// ---- PCM ----
	/// `frames` (interleaved, `channels` wide) stay the caller's and outlive the buffer.
	public abstract AudioBufferId CreateBuffer(Span<float> frames, uint32 channels, uint32 sampleRate);
	public abstract void DestroyBuffer(AudioBufferId buffer);

	// ---- the graph ----
	/// Where the mix leaves the graph.
	public abstract AudioNodeId Endpoint { get; }
	/// A group: its inputs summed, with a gain, started (playing) when made.
	public abstract AudioNodeId CreateGroup();
	public abstract AudioNodeId CreateFilter(AudioFilterKind kind, float cutoffHz);
	public abstract void SetFilterCutoff(AudioNodeId filter, float cutoffHz);
	public abstract AudioNodeId CreateDelay(float seconds, float decay);
	/// `dsp` outlives the node.
	public abstract AudioNodeId CreateDsp(IAudioDsp dsp);
	/// Two outputs, each with its own gain (one when made).
	public abstract AudioNodeId CreateSplitter();
	/// A voice; it starts stopped.
	public abstract AudioNodeId CreateVoice(AudioVoiceDesc desc);
	/// Destroys `node`; what fed it is left unconnected.
	public abstract void DestroyNode(AudioNodeId node);
	/// Connects `from`'s output `output` (nought, or one on a splitter) to `to`.
	public abstract bool Connect(AudioNodeId from, uint32 output, AudioNodeId to);
	public abstract void SetOutputGain(AudioNodeId node, uint32 output, float gain);

	// ---- playing (groups and voices) ----
	public abstract void SetVolume(AudioNodeId node, float volume);
	/// Starts (or resumes) `node`; with `fadeInMilliseconds` it rises from silence over that.
	public abstract void Start(AudioNodeId node, uint64 fadeInMilliseconds);
	/// Fades `node` to silence over `fadeMilliseconds`, then stops it where it is.
	public abstract void Stop(AudioNodeId node, uint64 fadeMilliseconds);
	/// Fades a playing `node` up from silence over `fadeMilliseconds`, from where it is.
	public abstract void FadeIn(AudioNodeId node, uint64 fadeMilliseconds);
	public abstract bool IsPlaying(AudioNodeId node);

	// ---- voices ----
	/// True once a voice that does not loop has played its last frame.
	public abstract bool AtEnd(AudioNodeId voice);
	public abstract void SetPitch(AudioNodeId voice, float pitch);
	public abstract void SetPan(AudioNodeId voice, float pan);
	public abstract void SetLooping(AudioNodeId voice, bool looping);
	/// The loop's frames over a buffer (an end of nought is the buffer's end).
	public abstract void SetLoopPoints(AudioNodeId voice, uint64 startFrame, uint64 endFrame);
	/// Moves a buffer voice to `seconds`.
	public abstract void Seek(AudioNodeId voice, float seconds);
	public abstract float CursorSeconds(AudioNodeId voice);
	public abstract void SetSpatialParams(AudioNodeId voice, AudioSpatialParams parameters);
	public abstract void SetPosition(AudioNodeId voice, Float3 position, Float3 velocity);

	// ---- listeners ----
	public abstract void SetListener(uint32 index, Float3 position, Float3 forward, Float3 up, Float3 velocity);
	public abstract void SetListenerEnabled(uint32 index, bool enabled);
}

/// An audio library.
abstract class IAudioBackend
{
	/// "miniaudio".
	public abstract StringView Id { get; }
	public abstract AudioFeatures Features { get; }
	/// An output, OWNED by the caller, or null when it cannot open one (no device: ask again
	/// headless).
	public abstract IAudioOutput CreateOutput(AudioOutputSettings settings);
}

/// The backends registered: a backend's library registers and an engine reads.
static class AudioBackends
{
	private static List<IAudioBackend> sBackends = new .() ~ DeleteContainerAndItems!(_);
	private static String sActive = new .() ~ delete _;

	/// Adds `backend`, OWNED from now, replacing (and deleting) one with its id. The first
	/// registered is active until another is chosen.
	public static void Register(IAudioBackend backend)
	{
		if (backend == null)
			return;
		for (int i < sBackends.Count)
		{
			if (sBackends[i].Id == backend.Id)
			{
				if (sBackends[i] !== backend)
					delete sBackends[i];
				sBackends[i] = backend;
				return;
			}
		}
		sBackends.Add(backend);
		if (sActive.IsEmpty)
			sActive.Set(backend.Id);
	}

	/// Removes and deletes the backend `id`; false when there is none. When it was active, the
	/// first left becomes active.
	public static bool Unregister(StringView id)
	{
		for (int i < sBackends.Count)
		{
			if (sBackends[i].Id == id)
			{
				let wasActive = sActive == id;
				delete sBackends[i];
				sBackends.RemoveAt(i);
				if (wasActive)
				{
					sActive.Clear();
					if (!sBackends.IsEmpty)
						sActive.Set(sBackends[0].Id);
				}
				return true;
			}
		}
		return false;
	}

	/// The backend `id`, or null. BORROWED.
	public static IAudioBackend Find(StringView id)
	{
		for (let backend in sBackends)
		{
			if (backend.Id == id)
				return backend;
		}
		return null;
	}

	/// Makes `id` the backend new engines open; false (nothing changes) when it is not registered.
	public static bool SetActive(StringView id)
	{
		if (Find(id) == null)
			return false;
		sActive.Set(id);
		return true;
	}

	/// The backend new engines open, or null when none is registered. BORROWED.
	public static IAudioBackend Active => Find(sActive);
}
