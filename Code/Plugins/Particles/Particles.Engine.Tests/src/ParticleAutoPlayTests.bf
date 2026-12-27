using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Sequence;

namespace Particles.Tests;

/// An effect can start idle, and play or stop asked before it attaches still holds when it does,
/// and across a re-attach.
class ParticleAutoPlayTests
{
	/// An effect that emits steadily, its particles long lived so alive counts only grow.
	private static ParticleEffectResource SteadyEffect()
	{
		let resource = new ParticleEffectResource();
		let system = resource.Effect.AddSystem(64);
		system.Emitter.IsEmitting = true;
		system.Emitter.SpawnRate = 100.0f;
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);
		return resource;
	}

	private static int32 Alive(ParticleEffectComponent* component) => component.Instance.Effect.GetSystem(0).AliveCount;

	[Test]
	public static void AnEffectThatDoesNotAutoPlayWaitsForPlay()
	{
		ParticleResources.RegisterAll();
		let scene = scope Scene();
		defer Sedulous.Script.SceneFacades.Release(scene);
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let entity = scene.CreateEntity("Charge");
		let component = manager.Add(entity);
		component.AutoPlay = false;
		let resource = SteadyEffect();
		defer delete resource;
		component.EffectAsset.SetDirect(resource);

		scene.Update(0.1f);
		scene.Update(0.1f);
		Test.Assert(component.Instance != null);
		Test.Assert(Alive(component) == 0, "idle until played");

		let particles = Sedulous.Script.SceneFacades.Resolve<ParticlesFacade>(scene);
		Test.Assert(!particles.IsPlaying(entity));
		particles.Play(entity);
		scene.Update(0.1f);
		Test.Assert(Alive(component) > 0, "played");
	}

	[Test]
	public static void PlayAndStopBeforeTheEffectAttachesHoldWhenItDoesAndAgain()
	{
		ParticleResources.RegisterAll();
		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let stopped = scene.CreateEntity("Stopped");
		let played = scene.CreateEntity("Played");
		let first = SteadyEffect();
		defer delete first;
		let second = SteadyEffect();
		defer delete second;
		let reloaded = SteadyEffect();
		defer delete reloaded;
		manager.Add(stopped).EffectAsset.SetDirect(first);
		let idle = manager.Add(played);
		idle.AutoPlay = false;
		idle.EffectAsset.SetDirect(second);

		// Asked before either effect has attached.
		manager.Stop(stopped);
		manager.Play(played);
		scene.Update(0.1f);
		Test.Assert(Alive(manager.Get(stopped)) == 0, "the stop held");
		Test.Assert(Alive(manager.Get(played)) > 0, "the play held");

		// A reload swaps the effect: the stopped one stays stopped.
		manager.Edit(stopped).EffectAsset.SetDirect(reloaded);
		scene.Update(0.1f);
		Test.Assert(manager.Get(stopped).AttachedResource === reloaded, "it re-attached");
		Test.Assert(Alive(manager.Get(stopped)) == 0, "still stopped");
	}

	/// A version 1 record has no autoPlay: it loads through the manager as playing and consumes
	/// nothing past its fields.
	[Test]
	public static void AVersionOneEffectRecordReadsAsPlaying()
	{
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("particle_effect"), 1);
			var nil = Guid();
			SerializeValue(writer, "effect", ref nil);
			SerializeValue(writer, "mesh", ref nil);
			SerializeValue(writer, "material", ref nil);
			var meshScale = 1.0f;
			SerializeValue(writer, "meshScale", ref meshScale);
			var lightIntensity = 4.0f;
			SerializeValue(writer, "lightIntensity", ref lightIntensity);
			var lightRange = 7.0f;
			SerializeValue(writer, "lightRange", ref lightRange);
			var visible = true;
			SerializeValue(writer, "visible", ref visible);
			EndVersionedPayload(writer);
			uint32 trailing = 77;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let entity = scene.CreateEntity("Old");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		manager.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "a version 1 record loads");
		let component = manager.Get(entity);
		Test.Assert(component.LightRange == 7.0f);
		Test.Assert(component.AutoPlay);
		Test.Assert(trailing == 77, "nothing past the version 1 fields was consumed");
	}

	[Test]
	public static void AOneShotKeepsItsTransientEntityUntilItsLastParticleDies()
	{
		ParticleResources.RegisterAll();
		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let transients = scene.AddSystem<TransientComponentManager>();
		let root = scene.CreateEntity("Hit");
		let sparks = scene.CreateEntity("Sparks");
		scene.SetParent(sparks, root);
		transients.Add(root);

		let resource = new ParticleEffectResource();
		defer delete resource;
		let system = resource.Effect.AddSystem(64);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(0.5f, 0.5f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 8;
		system.Emitter.Duration = 0.5f;
		system.Emitter.Looping = false;
		manager.Add(sparks).EffectAsset.SetDirect(resource);

		let playback = manager.AsPlayback;
		Test.Assert(playback != null);
		Test.Assert(playback.IsPlaying(sparks), "set to play, not attached yet");

		scene.Update(0.25f);
		Test.Assert(scene.IsValid(root));
		scene.Update(0.25f);
		Test.Assert(scene.IsValid(root), "the sparks still live");
		for (int i = 0; (i < 8) && scene.IsValid(root); i++)
			scene.Update(0.25f);
		Test.Assert(!scene.IsValid(root));

		let held = scene.CreateEntity("Held");
		let quiet = manager.Add(held);
		quiet.AutoPlay = false;
		quiet.EffectAsset.SetDirect(resource);
		Test.Assert(!playback.IsPlaying(held));
	}

	/// A sequence's particle track restarts its part's effect as a section begins and stops it as
	/// the section ends; what is alive then finishes out.
	[Test]
	public static void AParticleTrackStartsItsPartsEffectAsASectionBeginsAndStopsItAsItEnds()
	{
		ParticleResources.RegisterAll();
		let scene = scope Scene();
		defer Sedulous.Script.SceneFacades.Release(scene);
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let chimney = scene.CreateEntity("Chimney");
		let component = manager.Add(chimney);
		component.AutoPlay = false;
		let smoke = SteadyEffect();
		defer delete smoke;
		component.EffectAsset.SetDirect(smoke);
		scene.Update(0.1f);
		Test.Assert(manager.Get(chimney).Instance != null);
		Test.Assert(Alive(manager.Get(chimney)) == 0);

		let sequence = scope Sequence();
		sequence.Bindings.Add(new .("Chimney"));
		let track = new ParticleSequenceTrack();
		track.Binding = 0;
		Test.Assert(track.AddSection(0.5f) == 0);
		sequence.Tracks.Add(track);
		sequence.Duration = 3.0f;

		let play = scope SequencePlay(scene, sequence);
		Test.Assert(play.Bind("Chimney", chimney));
		play.Play();
		play.Advance(0.25f);
		scene.Update(0.1f);
		Test.Assert(Alive(manager.Get(chimney)) == 0, "before the section");

		play.Advance(0.5f);
		scene.Update(0.1f);
		Test.Assert(Alive(manager.Get(chimney)) > 0, "in the section");

		// Past the section's end it stops emitting; what is alive finishes out.
		play.Advance(1.0f);
		scene.Update(0.1f);
		let left = Alive(manager.Get(chimney));
		scene.Update(0.1f);
		scene.Update(0.1f);
		Test.Assert(Alive(manager.Get(chimney)) == left, "no more emitted");
		Test.Assert(left > 0, "what was alive lives on");
	}
}
