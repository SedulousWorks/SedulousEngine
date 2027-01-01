using System;
using System.Collections;
using Sedulous.Audio;
using Sedulous.Audio.Resource;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Audio;
using Sedulous.Resource;
using Sedulous.Runtime;
using Sedulous.VFS;

namespace Sedulous.Engine.Audio.Tests;

/// Audio named by its content path: a clip's path plays the clip, a cue's resolves one of its
/// clips, and a path that names nothing, or content that is neither, plays nothing.
class AudioPathTests
{
	[Test]
	public static void APathPlaysTheClipOrCueItNamesAndNothingElse()
	{
		let root = "scratch_audio_paths";
		RemoveDirectoryRecursive(root);
		CreateDirectory(root);
		defer RemoveDirectoryRecursive(root);
		let serializables = scope SerializableRegistry();
		AudioResources.RegisterAll(serializables);
		let mount = scope NativeFileSystem(root);
		SerializerFactory serializers = new (stream, mode) => new BinarySerializerContext(stream, mode);
		defer delete serializers;
		let database = scope ContentDatabase(mount, serializers, "asset", serializables);

		// A tenth of a second of a tone, as cooked: the record, and the wav beside it.
		let samples = scope List<int16>();
		for (int frame < 800)
			samples.Add((int16)(0.5f * Math.Sin(2.0f * 3.14159265f * 440.0f * (float)frame / 8000.0f) * 32000.0f));
		let wav = scope List<uint8>();
		Test.Assert(AudioCodec.EncodeWav(samples, 1, 8000, wav));
		let jump = database.RootGroup.CreateInstance("jump", "Sedulous.Audio.Resource.AudioClipSource");
		Test.Assert(jump != null);
		{
			let clip = scope AudioClipSource();
			clip.Channels = 1;
			clip.SampleRate = 8000;
			clip.FrameCount = 800;
			clip.DurationSeconds = 0.1f;
			clip.ContainerExtension.Set("wav");
			Test.Assert(jump.WriteObject(clip) case .Ok);
			Test.Assert(jump.WriteData("data", wav) case .Ok);
		}

		let chime = database.RootGroup.CreateInstance("chime", "Sedulous.Audio.Resource.SoundCueSource");
		Test.Assert(chime != null);
		{
			let cue = scope SoundCueSource();
			cue.ClipId.Add(jump.Id);
			cue.Weight.Add(1.0f);
			Test.Assert(chime.WriteObject(cue) case .Ok);
		}

		let mixer = database.RootGroup.CreateInstance("mixer", "Sedulous.Audio.Resource.AudioBusLayoutSource");
		Test.Assert(mixer != null);
		{
			let layout = scope AudioBusLayoutSource();
			Test.Assert(mixer.WriteObject(layout) case .Ok);
		}

		let manager = scope ResourceManager(database, null);
		let clips = scope AudioClipFactory();
		let layouts = scope AudioBusLayoutFactory();
		let cues = scope SoundCueFactory();
		AudioResources.AddFactories(manager, clips, layouts, cues);

		let settings = new AudioEngineSettings();
		settings.Headless = true;
		settings.DedupeWindowSeconds = 0.0f;
		let audio = new AudioSubsystem(settings);
		let context = new SubsystemManager();
		context.RegisterSubsystem<AudioSubsystem>(audio);
		context.Startup();
		// The context drives a registered subsystem but does not own it: it goes first.
		defer { delete context; delete audio; }
		let engine = audio.Engine;

		Test.Assert(engine.IsValidHandle(audio.PlayOneShotByPath(manager, "jump")));
		Test.Assert(engine.IsValidHandle(audio.PlayCueByPath(manager, "chime")));
		Test.Assert(engine.IsValidHandle(audio.PlayOneShotByPath(manager, "chime")));
		Test.Assert(!engine.IsValidHandle(audio.PlayOneShotByPath(manager, "mixer")));
		Test.Assert(!engine.IsValidHandle(audio.PlayOneShotByPath(manager, "missing")));
		context.Shutdown();
	}

	/// A game keeping a sound on its own timeline reads a clip's length by its id before it
	/// plays, and moves a voice's playhead and reads it back, through the Audio facade.
	[Test]
	public static void TheFacadeReadsAClipsLengthAndSeeksAVoicesPlayhead()
	{
		let root = "scratch_audio_timeline";
		RemoveDirectoryRecursive(root);
		CreateDirectory(root);
		defer RemoveDirectoryRecursive(root);
		let serializables = scope SerializableRegistry();
		AudioResources.RegisterAll(serializables);
		let mount = scope NativeFileSystem(root);
		SerializerFactory serializers = new (stream, mode) => new BinarySerializerContext(stream, mode);
		defer delete serializers;
		let database = scope ContentDatabase(mount, serializers, "asset", serializables);

		// Half a second of a tone, as cooked.
		let samples = scope List<int16>();
		for (int frame < 4000)
			samples.Add((int16)(0.5f * Math.Sin(2.0f * 3.14159265f * 440.0f * (float)frame / 8000.0f) * 32000.0f));
		let wav = scope List<uint8>();
		Test.Assert(AudioCodec.EncodeWav(samples, 1, 8000, wav));
		let beep = database.RootGroup.CreateInstance("beep", "Sedulous.Audio.Resource.AudioClipSource");
		Test.Assert(beep != null);
		{
			let clip = scope AudioClipSource();
			clip.Channels = 1;
			clip.SampleRate = 8000;
			clip.FrameCount = 4000;
			clip.DurationSeconds = 0.5f;
			clip.ContainerExtension.Set("wav");
			Test.Assert(beep.WriteObject(clip) case .Ok);
			Test.Assert(beep.WriteData("data", wav) case .Ok);
		}
		let steps = database.RootGroup.CreateInstance("steps", "Sedulous.Audio.Resource.SoundCueSource");
		Test.Assert(steps != null);
		{
			let cue = scope SoundCueSource();
			cue.ClipId.Add(beep.Id);
			cue.Weight.Add(1.0f);
			Test.Assert(steps.WriteObject(cue) case .Ok);
		}

		let manager = scope ResourceManager(database, null);
		let clips = scope AudioClipFactory();
		let layouts = scope AudioBusLayoutFactory();
		let cues = scope SoundCueFactory();
		AudioResources.AddFactories(manager, clips, layouts, cues);

		let settings = new AudioEngineSettings();
		settings.Headless = true;
		settings.DedupeWindowSeconds = 0.0f;
		let audio = new AudioSubsystem(settings);
		let context = new SubsystemManager();
		context.RegisterSubsystem<AudioSubsystem>(audio);
		context.Startup();
		// The context drives a registered subsystem but does not own it: it goes first.
		defer { delete context; delete audio; }
		let facade = scope AudioFacade(audio, new () => manager);

		// A clip's length by its id; a cue's id names no clip.
		Test.Assert(Math.Abs(facade.ClipDuration(beep.Id) - 0.5f) < 0.005f, scope $"{facade.ClipDuration(beep.Id)} s");
		Test.Assert(facade.ClipDuration(steps.Id) == 0.0f);
		Test.Assert(facade.ClipDuration(Guid()) == 0.0f);

		// A voice's playhead moved and read back, held still so it stays there.
		let held = facade.PlayOneShot(beep.Id);
		Test.Assert(facade.IsVoicePlaying(held));
		facade.SetVoicePaused(held, true);
		facade.SeekVoice(held, 0.25f);
		Test.Assert(Math.Abs(facade.VoicePosition(held) - 0.25f) < 0.01f, scope $"at {facade.VoicePosition(held)} s");
		facade.StopVoice(held);
		for (int i < 4)
			audio.Update(0.1f);
		Test.Assert(facade.VoicePosition(held) == 0.0f, "a voice that is gone");
		context.Shutdown();
	}
}
