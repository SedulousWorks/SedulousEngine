using System;
using Sedulous.Core;
using Sedulous.PropertyAnimation;
using Sedulous.Scene;
using Sedulous.Sequence;

namespace Sedulous.Sequence.Tests;

/// A scene's settings block that can take its values from a profile, as the environment's does.
[Reflect(.All)]
struct SeqSky
{
	public float Light = 1.0f;
	public float Sky = 1.0f;

	public this() {}

	public this(float light, float sky)
	{
		Light = light;
		Sky = sky;
	}
}

class SeqSkySystem : SceneSystem
{
	public SeqSky Own = .();
	/// The profile's values.
	public SeqSky Shared = .();
	public Guid Profile = .();
	public int ProfilesGiven = 0;

	public override Type SettingsType => typeof(SeqSky);
	public override void* SettingsInstance => &Own;
	public override StringView SettingsId => "seqsky";
	public override void* EffectiveSettingsInstance => Profile.IsNil ? &Own : &Shared;
	public override Guid SettingsProfile => Profile;
	public override void UseSettingsProfile(Guid profile)
	{
		Profile = profile;
		ProfilesGiven++;
	}
	public override void CopySettingsProfileIntoScene()
	{
		Own = *(SeqSky*)EffectiveSettingsInstance;
		Profile = .();
	}

	public SeqSky Effective => Profile.IsNil ? Own : Shared;
}

/// A sequence keys a scene's settings with a track bound to no one, and each finish does what it
/// does for a component's property.
class SettingsTrackTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-3f;

	/// A scene's setting keyed from `from` to `to` over one second, bound to no one.
	private static PropertySequenceTrack SkySetting(StringView field, float from, float to)
	{
		let track = new PropertySequenceTrack();
		track.Property.Source.Set(PropertyTargetSources.cSettings);
		track.Property.Target.Set("seqsky");
		track.Property.PropertyPath.Set(field);
		track.Property.Kind = .Float;
		track.Property.Channels[0].AddKey(.(0.0f, from));
		track.Property.Channels[0].AddKey(.(1.0f, to));
		return track;
	}

	private static Sequence Dimming()
	{
		let sequence = new Sequence();
		sequence.Tracks.Add(SkySetting("Light", 1.0f, 0.25f));
		sequence.Duration = sequence.ComputeDuration();
		return sequence;
	}

	[Test]
	public static void ReleaseKeepsTheLightWhereThePlayTookIt()
	{
		let sequence = Dimming();
		defer delete sequence;
		Test.Assert(!sequence.Tracks[0].NeedsBinding);
		let world = scope Sedulous.Scene.Scene("sky");
		let sky = world.AddSystem<SeqSkySystem>();
		let play = scope SequencePlay(world, sequence);
		play.Play();
		play.Advance(0.5f);
		Test.Assert(Near(sky.Own.Light, 0.625f));
		play.Advance(1.0f);
		Test.Assert(Near(sky.Own.Light, 0.25f));
	}

	[Test]
	public static void RestorePutsTheLightBack()
	{
		let sequence = Dimming();
		defer delete sequence;
		let world = scope Sedulous.Scene.Scene("sky");
		let sky = world.AddSystem<SeqSkySystem>();
		sky.Own.Light = 0.8f;
		let play = scope SequencePlay(world, sequence);
		play.Finish = .Restore;
		play.Play();
		play.Advance(2.0f);
		Test.Assert(Near(sky.Own.Light, 0.8f));
	}

	[Test]
	public static void HoldKeepsTheLightUntilStopped()
	{
		let sequence = Dimming();
		defer delete sequence;
		let world = scope Sedulous.Scene.Scene("sky");
		let sky = world.AddSystem<SeqSkySystem>();
		let play = scope SequencePlay(world, sequence);
		play.Finish = .Hold;
		play.Play();
		play.Advance(2.0f);
		play.Stop();
		Test.Assert(Near(sky.Own.Light, 0.25f));
	}

	private static Sequence TwoSettings()
	{
		let sequence = new Sequence();
		sequence.Tracks.Add(SkySetting("Light", 1.0f, 0.0f));
		sequence.Tracks.Add(SkySetting("Sky", 1.0f, 0.5f));
		sequence.Duration = sequence.ComputeDuration();
		return sequence;
	}

	/// A scene on a profile takes its values for the play; a release leaves it on its own values,
	/// as the play left them.
	[Test]
	public static void ASceneOnAProfileReleasedStaysOnItsOwnValues()
	{
		let sequence = TwoSettings();
		defer delete sequence;
		let world = scope Sedulous.Scene.Scene("sky");
		let sky = world.AddSystem<SeqSkySystem>();
		sky.Shared = .(0.6f, 0.9f);
		sky.Profile = Guid.Create();
		let play = scope SequencePlay(world, sequence);
		play.Play();
		play.Advance(2.0f);
		Test.Assert(sky.Profile.IsNil);
		Test.Assert(Near(sky.Effective.Light, 0.0f));
		Test.Assert(Near(sky.Effective.Sky, 0.5f));
		Test.Assert(sky.ProfilesGiven == 0);
	}

	/// A restore gives the profile back once, however many tracks wrote the scene's settings, and
	/// leaves the scene's own block as it was.
	[Test]
	public static void ASceneOnAProfileRestoredGetsTheProfileBackOnce()
	{
		let sequence = TwoSettings();
		defer delete sequence;
		let world = scope Sedulous.Scene.Scene("sky");
		let sky = world.AddSystem<SeqSkySystem>();
		sky.Own = .(0.1f, 0.2f); // stale: not in effect while on the profile
		sky.Shared = .(0.6f, 0.9f);
		let profile = Guid.Create();
		sky.Profile = profile;
		let play = scope SequencePlay(world, sequence);
		play.Finish = .Restore;
		play.Play();
		play.Advance(0.5f);
		Test.Assert(sky.Profile.IsNil);
		Test.Assert(Near(sky.Effective.Light, 0.5f));
		play.Advance(2.0f);
		Test.Assert(sky.Profile == profile);
		Test.Assert(sky.ProfilesGiven == 1);
		Test.Assert(Near(sky.Effective.Light, 0.6f));
		Test.Assert(Near(sky.Own.Light, 0.1f), "the scene's own block as it was");
	}
}
