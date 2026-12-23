using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Render;
using Sedulous.Scene;

namespace Particles.Tests;

/// A placement's SizeScale draws its effect's particles larger or smaller, so one effect serves a
/// small target and a large one; it persists from data version 3.
class ParticleSizeScaleTests
{
	/// A record at `version` with every field it carries, `sizeScale` among them from version 3,
	/// followed by a value the read must leave.
	private static void WriteRecord(MemoryStream stream, uint32 version, float sizeScale)
	{
		let writer = scope BinarySerializer(stream, .Write);
		BeginVersionedPayload(writer, TypeIdOf("particle_effect"), version);
		var nil = Guid();
		SerializeValue(writer, "effect", ref nil);
		SerializeValue(writer, "mesh", ref nil);
		SerializeValue(writer, "material", ref nil);
		var meshScale = 1.0f;
		SerializeValue(writer, "meshScale", ref meshScale);
		var lightIntensity = 4.0f;
		SerializeValue(writer, "lightIntensity", ref lightIntensity);
		var lightRange = 4.0f;
		SerializeValue(writer, "lightRange", ref lightRange);
		var visible = true;
		SerializeValue(writer, "visible", ref visible);
		var autoPlay = true;
		SerializeValue(writer, "autoPlay", ref autoPlay);
		if (version >= 3)
		{
			var scale = sizeScale;
			SerializeValue(writer, "sizeScale", ref scale);
		}
		EndVersionedPayload(writer);
		uint32 trailing = 77;
		SerializeValue(writer, "trailing", ref trailing);
		Test.Assert(writer.IsOk);
	}

	private static float ReadSizeScale(MemoryStream stream)
	{
		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let entity = scene.CreateEntity("Read");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		manager.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "the record loads");
		Test.Assert(trailing == 77, "nothing past the record's fields was consumed");
		return manager.Get(entity).SizeScale;
	}

	/// A version 2 record has no sizeScale: it draws the effect's own sizes.
	[Test]
	public static void AVersionTwoEffectRecordDrawsTheEffectsOwnSizes()
	{
		let stream = scope MemoryStream();
		WriteRecord(stream, 2, 0.0f);
		Test.Assert(ReadSizeScale(stream) == 1.0f);
	}

	[Test]
	public static void APlacementsSizeScaleIsReadFromItsRecord()
	{
		let stream = scope MemoryStream();
		WriteRecord(stream, 3, 2.5f);
		Test.Assert(ReadSizeScale(stream) == 2.5f);
	}

	/// One effect on two placements: the one scaled up draws its billboards that much larger,
	/// where the particles are unchanged, and its bounds grow with them.
	[Test]
	public static void APlacementsSizeScaleScalesItsBillboards()
	{
		ParticleResources.RegisterAll();
		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(8);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.AddInitializer<SizeInitializer>();
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 1;

		let small = scene.CreateEntity("Slime");
		manager.Add(small).EffectAsset.SetDirect(resource);
		let large = scene.CreateEntity("Golem");
		let largeComponent = manager.Add(large);
		largeComponent.EffectAsset.SetDirect(resource);
		largeComponent.SizeScale = 3.0f;
		scene.Update(0.016f);

		for (let entity in EntityHandle[2](small, large))
		{
			let component = manager.Get(entity);
			Test.Assert((component != null) && (component.Instance != null));
			let live = component.Instance.Effect.GetSystem(0);
			Test.Assert(live.AliveCount == 1);
			live.Streams.Sizes[0] = .(0.5f, 0.25f);
			live.Streams.Positions[0] = .(0.0f, 0.0f, 0.0f);
		}

		let snapshot = scope ExtractedScene();
		manager.ExtractRenderData(snapshot);
		Test.Assert(snapshot.Size == 2);
		let first = (ParticleBillboardRenderData)snapshot.Items[0];
		let second = (ParticleBillboardRenderData)snapshot.Items[1];
		Test.Assert(first.Instances[0].Width == 0.5f);
		Test.Assert(first.Instances[0].Height == 0.25f);
		Test.Assert(second.Instances[0].Width == 1.5f);
		Test.Assert(second.Instances[0].Height == 0.75f);
		Test.Assert(second.WorldRadius > first.WorldRadius);
	}
}
