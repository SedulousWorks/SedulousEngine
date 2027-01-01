using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Audio;

namespace Sedulous.Audio.Tests;

/// An output that plays nothing: every node is a number, and a voice never ends.
class SilentOutput : IAudioOutput
{
	public static uint32 DspStages = 0;
	public static uint32 Splitters = 0;

	private uint32 mNext = 1;
	private uint32 mBuffers = 0;

	private AudioNodeId Next() => .(++mNext);

	public override bool HasDevice => false;
	public override uint32 SampleRate => 48000;
	public override uint32 Channels => 2;
	public override uint32 ListenerCount => 1;
	public override void SetMasterVolume(float volume) {}
	public override void Suspend() {}
	public override void Resume() {}
	public override void Pull(uint64 frames) {}
	public override AudioBufferId CreateBuffer(Span<float> frames, uint32 channels, uint32 sampleRate) => .(++mBuffers);
	public override void DestroyBuffer(AudioBufferId buffer) {}
	public override AudioNodeId Endpoint => .(1);
	public override AudioNodeId CreateGroup() => Next();
	public override AudioNodeId CreateFilter(AudioFilterKind kind, float cutoffHz) => Next();
	public override void SetFilterCutoff(AudioNodeId filter, float cutoffHz) {}
	public override AudioNodeId CreateDelay(float seconds, float decay) => Next();
	public override AudioNodeId CreateDsp(IAudioDsp dsp)
	{
		DspStages++;
		return Next();
	}
	public override AudioNodeId CreateSplitter()
	{
		Splitters++;
		return Next();
	}
	public override AudioNodeId CreateVoice(AudioVoiceDesc desc) => Next();
	public override void DestroyNode(AudioNodeId node) {}
	public override bool Connect(AudioNodeId from, uint32 output, AudioNodeId to) => true;
	public override void SetOutputGain(AudioNodeId node, uint32 output, float gain) {}
	public override void SetVolume(AudioNodeId node, float volume) {}
	public override void Start(AudioNodeId node, uint64 fadeInMilliseconds) {}
	public override void Stop(AudioNodeId node, uint64 fadeMilliseconds) {}
	public override void FadeIn(AudioNodeId node, uint64 fadeMilliseconds) {}
	public override bool IsPlaying(AudioNodeId node) => true;
	public override bool AtEnd(AudioNodeId voice) => false;
	public override void SetPitch(AudioNodeId voice, float pitch) {}
	public override void SetPan(AudioNodeId voice, float pan) {}
	public override void SetLooping(AudioNodeId voice, bool looping) {}
	public override void SetLoopPoints(AudioNodeId voice, uint64 startFrame, uint64 endFrame) {}
	public override void Seek(AudioNodeId voice, float seconds) {}
	public override float CursorSeconds(AudioNodeId voice) => 0.0f;
	public override void SetSpatialParams(AudioNodeId voice, AudioSpatialParams parameters) {}
	public override void SetPosition(AudioNodeId voice, Float3 position, Float3 velocity) {}
	public override void SetListener(uint32 index, Float3 position, Float3 forward, Float3 up, Float3 velocity) {}
	public override void SetListenerEnabled(uint32 index, bool enabled) {}
}

/// A backend with no DSP stages and no splitters: no reverb, and no reverb send.
class PlainBackend : IAudioBackend
{
	public override StringView Id => "plain";

	public override AudioFeatures Features
	{
		get
		{
			var features = AudioFeatures();
			features.DspStages = false;
			features.Splitters = false;
			return features;
		}
	}

	public override IAudioOutput CreateOutput(AudioOutputSettings settings) => new SilentOutput();
}

/// A backend with DSP stages but no splitters: the reverb, but no reverb send.
class NoSplitterBackend : IAudioBackend
{
	public override StringView Id => "nosplit";

	public override AudioFeatures Features
	{
		get
		{
			var features = AudioFeatures();
			features.Splitters = false;
			return features;
		}
	}

	public override IAudioOutput CreateOutput(AudioOutputSettings settings) => new SilentOutput();
}

/// The engine over a backend: streams decoded ahead, the registry, and a backend that lacks
/// things.
class AudioBackendTests
{
	/// A clip streamed from memory, as a pak serves one, or one kept compressed instead.
	private static AudioClip MakeStreamClip(float seconds, bool keepCompressedInstead = false)
	{
		let clip = AudioEngineFixture.MakeToneClip(seconds);
		if (keepCompressedInstead)
		{
			clip.KeepCompressed = true;
			return clip;
		}
		clip.Stream = true;
		clip.StreamSource = new MemoryStreamSource(clip.EncodedBytes);
		clip.EncodedData.Clear();
		return clip;
	}

	[Test]
	public static void AStreamedClipDecodesAheadEndsWhenItDoesNotLoopAndSeeks()
	{
		let clip = MakeStreamClip(0.3f);
		defer delete clip;
		let engine = scope AudioEngine(AudioEngineFixture.HeadlessSettings!());
		var parameters = AudioPlayParams();
		parameters.Bus = .Music;
		parameters.AllowDedupe = false;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		engine.Update(0.1f);
		Test.Assert(engine.GetVoiceStatus(voice, var status));
		Test.Assert((status.CursorSeconds > 0.05f) && (status.CursorSeconds < 0.2f), scope $"{status.CursorSeconds}");

		// A seek is told at once and plays on from there.
		engine.SeekVoice(voice, 0.25f);
		Test.Assert(engine.GetVoiceStatus(voice, out status));
		Test.Assert(Math.Abs(status.CursorSeconds - 0.25f) < 0.005f, scope $"{status.CursorSeconds}");

		// Past its end it is done, and its voice is free again.
		for (int i = 0; (i < 10) && engine.IsValidHandle(voice); i++)
			engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(voice));
		Test.Assert(engine.HasFreeVoice(true));
	}

	/// A source whose streams refuse a seek to their end or past it, as some containers' decoders
	/// refuse a seek to a clip's very end: what a seek the decoder cannot take looks like.
	private class EndRefusingStreamSource : IAudioStreamSource
	{
		private IAudioStreamSource mInner ~ delete _;

		/// Takes OWNERSHIP of `inner`.
		public this(IAudioStreamSource inner)
		{
			mInner = inner;
		}

		public IStream OpenStream()
		{
			let inner = mInner.OpenStream();
			return (inner != null) ? new EndRefusingStream(inner) : null;
		}

		private class EndRefusingStream : IStream
		{
			private IStream mInner ~ delete _;

			public this(IStream inner)
			{
				mInner = inner;
			}

			public override bool IsValid => mInner.IsValid;
			public override int Read(Span<uint8> destination) => mInner.Read(destination);
			public override int Write(Span<uint8> source) => mInner.Write(source);
			public override int64 Seek(int64 offset, SeekOrigin origin)
			{
				var target = offset;
				if (origin == .Current)
					target += mInner.Tell();
				else if (origin == .End)
					target += mInner.Size();
				return (target >= mInner.Size()) ? -1 : mInner.Seek(target, .Begin);
			}
			public override int64 Tell() => mInner.Tell();
			public override int64 Size() => mInner.Size();
		}
	}

	/// A seek the decoder cannot take (some containers refuse one to the clip's very end, or past
	/// it) left the voice playing silence for ever: the stream never told its reader it ended.
	[Test]
	public static void AStreamedClipSoughtWhereItsDecoderCannotSeekEndsThere()
	{
		let engine = scope AudioEngine(AudioEngineFixture.HeadlessSettings!());
		var parameters = AudioPlayParams();
		parameters.Bus = .Music;
		parameters.AllowDedupe = false;
		float[2] seeks = .(0.3f, 5.0f);
		for (let seconds in seeks)
		{
			let clip = MakeStreamClip(0.3f);
			defer delete clip;
			clip.StreamSource = new EndRefusingStreamSource(clip.StreamSource);
			let voice = engine.Play(clip, parameters);
			Test.Assert(voice.IsValid);
			engine.Update(0.1f);
			engine.SeekVoice(voice, seconds);
			for (int i = 0; (i < 10) && engine.IsValidHandle(voice); i++)
				engine.Update(0.1f);
			Test.Assert(!engine.IsValidHandle(voice), scope $"sought to {seconds} s, still playing");
		}
	}

	[Test]
	public static void ALoopingStreamPlaysOnPastItsEndAndAClipKeptCompressedPlaysAndEnds()
	{
		let streamed = MakeStreamClip(0.2f);
		defer delete streamed;
		let compressedClip = MakeStreamClip(0.2f, true);
		defer delete compressedClip;
		let engine = scope AudioEngine(AudioEngineFixture.HeadlessSettings!());
		var parameters = AudioPlayParams();
		parameters.Bus = .Music;
		parameters.Loop = true;
		parameters.AllowDedupe = false;
		let looping = engine.Play(streamed, parameters);
		Test.Assert(looping.IsValid);
		for (int i < 8)
			engine.Update(0.1f);
		Test.Assert(engine.IsPlaying(looping));
		Test.Assert(engine.GetVoiceStatus(looping, let status));
		Test.Assert(status.CursorSeconds < 0.2f, scope $"{status.CursorSeconds}"); // wrapped, not past the end
		// And still going: a stream that ended would hold its cursor where it stopped.
		engine.Update(0.05f);
		Test.Assert(engine.GetVoiceStatus(looping, let later));
		Test.Assert(Math.Abs(later.CursorSeconds - status.CursorSeconds) > 0.01f, scope $"{status.CursorSeconds} then {later.CursorSeconds}");

		var once = AudioPlayParams();
		once.AllowDedupe = false;
		let compressed = engine.Play(compressedClip, once);
		Test.Assert(compressed.IsValid);
		Test.Assert(engine.IsPlaying(compressed));
		for (int i = 0; (i < 6) && engine.IsValidHandle(compressed); i++)
			engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(compressed));
		engine.Stop(looping);
		engine.Update(0.1f);
	}

	[Test]
	public static void TheFirstRegisteredIsActiveUntilAnotherIsChosenAndLeavingHandsItOn()
	{
		// The suite's backend, out of the way while the registry starts empty.
		Test.Assert(AudioBackends.Active.Id == MiniaudioAudioBackend.Id);
		Test.Assert(MiniaudioAudioBackend.Unregister());
		defer MiniaudioAudioBackend.Register();
		Test.Assert(AudioBackends.Active == null);
		AudioBackends.Register(new PlainBackend());
		Test.Assert(AudioBackends.Active != null);
		Test.Assert(AudioBackends.Active.Id == "plain");
		Test.Assert(AudioBackends.Find("plain") != null);
		Test.Assert(!AudioBackends.SetActive("nothing"));
		Test.Assert(AudioBackends.Active.Id == "plain");

		// A second registered stays behind the first until chosen.
		AudioBackends.Register(new NoSplitterBackend());
		Test.Assert(AudioBackends.Active.Id == "plain");
		Test.Assert(AudioBackends.SetActive("nosplit"));
		Test.Assert(AudioBackends.Active.Id == "nosplit");
		Test.Assert(AudioBackends.SetActive("plain"));

		// Leaving while active hands it to the one left.
		Test.Assert(AudioBackends.Unregister("plain"));
		Test.Assert(AudioBackends.Active != null);
		Test.Assert(AudioBackends.Active.Id == "nosplit");
		Test.Assert(AudioBackends.Unregister("nosplit"));
		Test.Assert(AudioBackends.Active == null);
		Test.Assert(!AudioBackends.Unregister("plain"));
	}

	/// What a backend lacks is left out and said once; everything else plays.
	[Test]
	public static void OnABackendWithNoDspStagesOrSplittersTheReverbAndTheSendAreLeftOutAndTheVoicesPlay()
	{
		AudioBackends.Register(new PlainBackend());
		defer AudioBackends.Unregister("plain");
		Test.Assert(AudioBackends.SetActive("plain"));
		SilentOutput.DspStages = 0;
		SilentOutput.Splitters = 0;
		let clip = AudioEngineFixture.MakeToneClip(0.5f);
		defer delete clip;
		{
			let engine = scope AudioEngine(AudioEngineFixture.HeadlessSettings!());
			let layout = scope AudioBusLayout();
			var reverb = AudioBusEffectDesc();
			reverb.Kind = .Reverb;
			var lowpass = AudioBusEffectDesc();
			lowpass.Kind = .Lowpass;
			lowpass.FrequencyHz = 2000.0f;
			layout.Buses[(int)AudioBus.Effects].Effects.Add(reverb);
			layout.Buses[(int)AudioBus.Effects].Effects.Add(lowpass);
			engine.ApplyBusLayout(layout);
			Test.Assert(engine.BusEffectCount(.Effects) == 1); // the low-pass, not the reverb

			let scene = engine.CreateSceneGroup();
			var room = AudioReverbParams();
			room.Wet = 0.5f;
			engine.SetSceneReverb(scene, room);
			var parameters = AudioPlayParams();
			parameters.SceneGroup = scene;
			parameters.ReverbSend = 0.5f;
			let voice = engine.Play(clip, parameters);
			Test.Assert(voice.IsValid);
			Test.Assert(engine.GetVoiceStatus(voice, let status));
			Test.Assert(status.ReverbSend == 0.0f); // played dry
			engine.Update(0.1f);
			Test.Assert(engine.IsPlaying(voice));
			engine.DestroySceneGroup(scene);
		}
		Test.Assert(SilentOutput.DspStages == 0);
		Test.Assert(SilentOutput.Splitters == 0);
	}

	/// Registering miniaudio makes it the active backend, though another was registered first.
	[Test]
	public static void RegisteringMiniaudioMakesItActiveOverOneRegisteredBefore()
	{
		AudioBackends.Register(new PlainBackend());
		defer AudioBackends.Unregister("plain");
		Test.Assert(MiniaudioAudioBackend.Unregister());
		Test.Assert(AudioBackends.Active.Id == "plain"); // handed on
		MiniaudioAudioBackend.Register();
		Test.Assert(AudioBackends.Active.Id == MiniaudioAudioBackend.Id);
	}

	/// With no backend registered there is no audio: a play is no voice, and the engine stays safe
	/// to call.
	[Test]
	public static void WithNoBackendRegisteredThereIsNoAudio()
	{
		Test.Assert(MiniaudioAudioBackend.Unregister());
		defer MiniaudioAudioBackend.Register();
		Test.Assert(AudioBackends.Active == null);
		let clip = AudioEngineFixture.MakeToneClip(0.5f);
		defer delete clip;
		{
			let engine = scope AudioEngine(AudioEngineFixture.HeadlessSettings!());
			let voice = engine.Play(clip, AudioPlayParams());
			Test.Assert(!voice.IsValid);
			engine.Update(0.1f);
		}
	}

	/// With workers, a stream is filled by jobs: it plays, seeks and ends as it does filled inline,
	/// and a clip destroyed while its voice plays is let go of once its fill is done.
	[Test]
	public static void WithWorkersAStreamIsFilledByJobsAndItsClipGoesSafely()
	{
		InitGlobalJobSystem(2);
		defer ShutdownGlobalJobSystem();
		let clip = MakeStreamClip(0.3f);
		let engine = scope AudioEngine(AudioEngineFixture.HeadlessSettings!());
		var parameters = AudioPlayParams();
		parameters.AllowDedupe = false;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		engine.Update(0.1f);
		Test.Assert(engine.GetVoiceStatus(voice, let status));
		Test.Assert(status.CursorSeconds > 0.05f, scope $"{status.CursorSeconds}");
		engine.SeekVoice(voice, 0.2f); // a fill is scheduled for the new place
		engine.Update(0.01f);
		Test.Assert(engine.IsValidHandle(voice));

		// Destroyed while it plays: its voice goes, and so does any fill still reading it.
		delete clip;
		Test.Assert(!engine.IsValidHandle(voice));

		let second = MakeStreamClip(0.2f);
		defer delete second;
		let other = engine.Play(second, parameters);
		Test.Assert(other.IsValid);
		for (int i = 0; (i < 10) && engine.IsValidHandle(other); i++)
			engine.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(other));
	}

	/// With the reverb but no splitters, the scene's reverb is made and a voice's send is left out.
	[Test]
	public static void OnABackendWithNoSplittersTheSendIsLeftOutButTheReverbIsMade()
	{
		AudioBackends.Register(new NoSplitterBackend());
		defer AudioBackends.Unregister("nosplit");
		Test.Assert(AudioBackends.SetActive("nosplit"));
		SilentOutput.DspStages = 0;
		SilentOutput.Splitters = 0;
		let clip = AudioEngineFixture.MakeToneClip(0.5f);
		defer delete clip;
		let engine = scope AudioEngine(AudioEngineFixture.HeadlessSettings!());
		let scene = engine.CreateSceneGroup();
		var room = AudioReverbParams();
		room.Wet = 0.5f;
		engine.SetSceneReverb(scene, room);
		Test.Assert(SilentOutput.DspStages == 1, "the scene's reverb");
		var parameters = AudioPlayParams();
		parameters.SceneGroup = scene;
		parameters.ReverbSend = 0.5f;
		let voice = engine.Play(clip, parameters);
		Test.Assert(voice.IsValid);
		Test.Assert(engine.GetVoiceStatus(voice, let status));
		Test.Assert(status.ReverbSend == 0.0f); // played dry
		Test.Assert(SilentOutput.Splitters == 0);
		engine.DestroySceneGroup(scene);
	}
}
