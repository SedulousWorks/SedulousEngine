using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.PropertyAnimation;

namespace Sedulous.PropertyAnimation.Tests;

/// A scene's settings block, for the settings source.
[Reflect(.All)]
struct TestLighting
{
	public float AmbientIntensity = 1.0f;
	public Color SkyTint = .(1, 1, 1, 1);

	public this() {}
}

/// A scene system with a settings block that can take its values from a profile: the shape of the
/// environment's and the post-process's.
class TestLightingSystem : SceneSystem
{
	public TestLighting Own = .();
	/// The profile's values, and the one in use (nil: the block's own).
	public TestLighting ProfileValues = .() { AmbientIntensity = 3.0f };
	public Guid Profile = .();

	public override Type SettingsType => typeof(TestLighting);
	public override void* SettingsInstance => &Own;
	public override StringView SettingsId => "lighting";
	public override Guid SettingsProfile => Profile;
	public override void UseSettingsProfile(Guid profile) => Profile = profile;
	public override void CopySettingsProfileIntoScene()
	{
		if (!Profile.IsNil)
			Own = ProfileValues;
		Profile = .();
	}
}

/// A source a domain registers for what it owns: here, a value of its own.
class WeatherTargetSource : PropertyTargetSource
{
	public float Rain = 0.0f;

	public override StringView Id => "weather";
	public override bool NeedsEntity => false;
	public override bool Resolve(Sedulous.Scene.Scene scene, StringView target, TrackTarget outTarget)
	{
		if (target != "sky")
			return false;
		outTarget.Type = typeof(TestLighting);
		return true;
	}
	public override PropertyValue Read(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity) => .FromFloat(Rain);
	public override bool Write(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyValue value)
	{
		Rain = value.Scalar;
		return true;
	}
	public override void Targets(Sedulous.Scene.Scene scene, EntityHandle entity, List<PropertyTargetInfo> outTargets) {}
}

/// A source whose properties are not fields: it binds a path as a key and knows each one's type,
/// "Gust" a float and "Haze" of any kind (its type left to each write).
class KeyedTargetSource : PropertyTargetSource
{
	public float Gust = 0.0f;

	public override StringView Id => "keyed";
	public override bool NeedsEntity => false;
	public override bool Resolve(Sedulous.Scene.Scene scene, StringView target, TrackTarget outTarget) => target == "wind";
	public override void Bind(TrackTarget target, StringView propertyPath)
	{
		target.Binding.Clear();
		if (propertyPath == "Gust")
		{
			target.Binding.Key.Set(propertyPath);
			target.Binding.KeyType = typeof(float);
		}
		else if (propertyPath == "Haze")
		{
			target.Binding.Key.Set(propertyPath);
		}
	}
	public override PropertyValue Read(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity) => .FromFloat(Gust);
	public override bool Write(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyValue value)
	{
		if ((target.Binding.Key != "Gust") || (value.Kind != .Float))
			return false;
		Gust = value.Scalar;
		return true;
	}
	public override void Targets(Sedulous.Scene.Scene scene, EntityHandle entity, List<PropertyTargetInfo> outTargets)
	{
		let info = new PropertyTargetInfo();
		info.Name.Set("wind");
		let gust = new PropertyTargetProperty();
		gust.Path.Set("Gust");
		gust.Kind = .Float;
		info.Properties.Add(gust);
		outTargets.Add(info);
	}
}

/// A track's target found by a registered source: an entity's component (or its transform), a
/// scene's settings, or what a domain registers.
class TargetSourceTests
{
	/// Kept for the process, as a domain keeps a static source: registered borrowed.
	private static KeyedTargetSource sKeyed = new .() ~ delete _;

	[Test]
	public static void ASourceBindsAPropertyByKeyWhereItHasNoFieldsAndAStaticOneRegistersBorrowed()
	{
		PropertyTargetSources.RegisterBorrowed(sKeyed);
		Test.Assert(PropertyTargetSources.Find("keyed") === sKeyed);
		let world = scope Sedulous.Scene.Scene("keyed");

		let gust = scope PropertyTrack();
		gust.Source.Set("keyed");
		gust.Target.Set("wind");
		gust.PropertyPath.Set("Gust");
		gust.Kind = .Float;
		let target = scope TrackTarget();
		TrackTargets.Resolve(world, gust, target);
		Test.Assert(target.IsResolved);
		Test.Assert(target.Name == "wind");
		Test.Assert(target.Binding.Chain.IsEmpty);
		Test.Assert(TrackTargets.Write(world, target, .Invalid, .FromFloat(0.5f)));
		Test.Assert(Near(sKeyed.Gust, 0.5f));

		gust.Kind = .Color;
		TrackTargets.Resolve(world, gust, target);
		Test.Assert(target.Status == .KindMismatch);

		gust.PropertyPath.Set("Haze");
		TrackTargets.Resolve(world, gust, target);
		Test.Assert(target.IsResolved, "a key of no fixed type leaves the kind to the source");

		TrackTargets.Resolve(world, "keyed", "wind", "Calm", target);
		Test.Assert(target.Status == .UnknownProperty);
		TrackTargets.Resolve(world, "keyed", "rain", "Gust", target);
		Test.Assert(target.Status == .UnknownTarget);

		let targets = scope List<PropertyTargetInfo>();
		defer { ClearAndDeleteItems!(targets); }
		sKeyed.Targets(world, .Invalid, targets);
		Test.Assert((targets.Count == 1) && (targets[0].Properties.Count == 1));
		Test.Assert(targets[0].Properties[0].Path == "Gust");

		// Taken back, not deleted: the domain still holds it.
		PropertyTargetSources.Unregister("keyed");
		Test.Assert(PropertyTargetSources.Find("keyed") == null);
		Test.Assert(sKeyed.Id == "keyed");
	}

	private static bool Near(float a, float b, float epsilon = 0.001f) => Abs(a - b) <= epsilon;

	[Test]
	public static void ASettingsTrackReadsAndWritesTheScenesOwnBlockByItsSettingsId()
	{
		let scene = scope Sedulous.Scene.Scene("settings");
		let lighting = scene.AddSystem<TestLightingSystem>();
		Test.Assert(scene.FindSystemBySettingsId("lighting") === lighting);
		Test.Assert(scene.FindSystemBySettingsId("nothing") == null);

		let track = scope PropertyTrack();
		track.Source.Set(PropertyTargetSources.cSettings);
		track.Target.Set("lighting");
		track.PropertyPath.Set("AmbientIntensity");
		track.Kind = .Float;
		let target = scope TrackTarget();
		TrackTargets.Resolve(scene, track, target);
		Test.Assert(target.IsResolved);
		Test.Assert(!target.Source.NeedsEntity, "a scene's settings play on no entity");
		Test.Assert(Near(TrackTargets.Read(scene, target, .Invalid).Scalar, 1.0f));
		Test.Assert(TrackTargets.Write(scene, target, .Invalid, .FromFloat(0.25f)));
		Test.Assert(Near(lighting.Own.AmbientIntensity, 0.25f));

		// Why one does not resolve: the scene has no such settings, or no such source is registered.
		track.Target.Set("fog");
		TrackTargets.Resolve(scene, track, target);
		Test.Assert(target.Status == .UnknownTarget);
		track.Source.Set("nobody");
		TrackTargets.Resolve(scene, track, target);
		Test.Assert(target.Status == .UnknownSource);
	}

	/// A settings track never writes a shared profile: before the first write the profile's values
	/// become the scene's own, and a restoring finish gives the profile back.
	[Test]
	public static void ASystemOnAProfileIsGivenItsValuesBeforeTheFirstWriteAndTheProfileBackOnRestore()
	{
		let scene = scope Sedulous.Scene.Scene("settings");
		let lighting = scene.AddSystem<TestLightingSystem>();
		let profile = Guid.Create();
		lighting.Profile = profile;

		let target = scope TrackTarget();
		TrackTargets.Resolve(scene, PropertyTargetSources.cSettings, "lighting", "AmbientIntensity", target);
		Test.Assert(target.IsResolved);
		let writes = target.Source.BeginWrites(scene, target);
		defer delete writes;
		Test.Assert(writes != null);
		Test.Assert(lighting.Profile.IsNil, "the scene's own values now");
		Test.Assert(Near(lighting.Own.AmbientIntensity, 3.0f), "the profile's values, so it looks the same");
		TrackTargets.Write(scene, target, .Invalid, .FromFloat(0.5f));
		writes.Restored();
		Test.Assert(lighting.Profile == profile, "the profile back");

		// A system on its own values has nothing to give back.
		lighting.Profile = .();
		Test.Assert(target.Source.BeginWrites(scene, target) == null);
	}

	[Test]
	public static void ADomainRegistersASourceAndTakesItBack()
	{
		Test.Assert(PropertyTargetSources.Find("weather") == null);
		PropertyTargetSources.Register(new WeatherTargetSource());
		let weather = (WeatherTargetSource)PropertyTargetSources.Find("weather");
		Test.Assert(weather != null);
		let all = scope List<PropertyTargetSource>();
		PropertyTargetSources.All(all);
		Test.Assert((all.Count >= 3) && (all[0].Id == PropertyTargetSources.cComponent)
			&& (all[1].Id == PropertyTargetSources.cSettings), "the two built in first");

		let scene = scope Sedulous.Scene.Scene("weather");
		let target = scope TrackTarget();
		TrackTargets.Resolve(scene, "weather", "sky", "AmbientIntensity", target);
		Test.Assert(target.IsResolved);
		Test.Assert(TrackTargets.Write(scene, target, .Invalid, .FromFloat(0.75f)));
		Test.Assert(Near(weather.Rain, 0.75f));

		// A source under a built in id is refused; the built in stay.
		PropertyTargetSources.Register(new ComponentTargetSource());
		Test.Assert(PropertyTargetSources.Find(PropertyTargetSources.cComponent) != null);
		PropertyTargetSources.Unregister(PropertyTargetSources.cComponent);
		Test.Assert(PropertyTargetSources.Find(PropertyTargetSources.cComponent) != null);

		PropertyTargetSources.Unregister("weather");
		Test.Assert(PropertyTargetSources.Find("weather") == null);
		TrackTargets.Resolve(scene, "weather", "sky", "AmbientIntensity", target);
		Test.Assert(target.Status == .UnknownSource, "a plugin's source, not loaded");
	}

	/// A track carries its source and target through a write and a read.
	[Test]
	public static void ATrackKeepsItsSourceAndTargetThroughAWriteAndARead()
	{
		let settings = scope PropertyTrack();
		settings.Source.Set(PropertyTargetSources.cSettings);
		settings.Target.Set("lighting");
		settings.PropertyPath.Set("AmbientIntensity");
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			PropertyTrackSerialization.Serialize(writer, settings);
		}
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		let read = scope PropertyTrack();
		PropertyTrackSerialization.Serialize(reader, read);
		Test.Assert((read.Source == PropertyTargetSources.cSettings) && (read.Target == "lighting"));
		Test.Assert(read.PropertyPath == "AmbientIntensity");
	}
}
