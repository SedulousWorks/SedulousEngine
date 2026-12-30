using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Render;
using Sedulous.Scene;

namespace Particles.Tests;

/// A placement drawn after tonemap puts its billboards and ribbons among the Post Tonemap sprites
/// (the WorldUI category); a distorting system keeps its own pass; the switch persists from data
/// version 4, and an older record draws before tonemap.
class ParticlePostTonemapTests
{
	[Test]
	public static void APostTonemapPlacementDrawsItsBillboardsAndRibbonsInTheWorldUICategory()
	{
		ParticleResources.RegisterAll();
		for (let mode in ParticleRenderMode[2](.Billboard, .Trail))
		{
			for (let blend in ParticleBlendMode[2](.Alpha, .Distortion))
			{
				for (let postTonemap in bool[2](false, true))
				{
					let scene = scope Scene();
					let manager = scene.AddSystem<ParticleEffectComponentManager>();
					let resource = scope ParticleEffectResource();
					let system = resource.Effect.AddSystem(4);
					system.RenderMode = mode;
					system.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);
					system.AddInitializer<VelocityInitializer>().BaseVelocity = .(4.0f, 0.0f, 0.0f);
					system.Emitter.Mode = .Burst;
					system.Emitter.BurstCount = 1;
					system.Trail.Enabled = true;
					system.BlendMode = blend;

					let entity = scene.CreateEntity("Spark");
					scene.SetLocalPosition(entity, .(0.0f, 0.0f, -10.0f));
					let component = manager.Add(entity);
					component.EffectAsset.SetDirect(resource);
					component.PostTonemap = postTonemap;
					for (int32 step < 8)
						scene.Update(0.05f);

					let snapshot = scope ExtractedScene();
					manager.ExtractRenderData(snapshot);
					Test.Assert(snapshot.Size == 1);
					let expected = (blend == .Distortion) ? RenderCategories.Distortion
						: postTonemap ? RenderCategories.WorldUI : RenderCategories.Transparent;
					Test.Assert(snapshot.Items[0].Category == expected,
						scope $"{mode} {blend} postTonemap={postTonemap}: {snapshot.Items[0].Category}");
				}
			}
		}
	}

	/// A record at `version` with every field it carries, `postTonemap` among them from version
	/// 4, followed by a value the read must leave.
	private static void WriteRecord(MemoryStream stream, uint32 version, bool postTonemap)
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
		var sizeScale = 1.0f;
		SerializeValue(writer, "sizeScale", ref sizeScale);
		if (version >= 4)
		{
			var after = postTonemap;
			SerializeValue(writer, "postTonemap", ref after);
		}
		EndVersionedPayload(writer);
		uint32 trailing = 77;
		SerializeValue(writer, "trailing", ref trailing);
		Test.Assert(writer.IsOk);
	}

	private static bool ReadPostTonemap(MemoryStream stream)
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
		return manager.Get(entity).PostTonemap;
	}

	[Test]
	public static void APlacementsPostTonemapSwitchIsReadFromItsRecord()
	{
		let stream = scope MemoryStream();
		WriteRecord(stream, 4, true);
		Test.Assert(ReadPostTonemap(stream));
	}

	/// A version 3 record has no postTonemap: it draws before tonemap.
	[Test]
	public static void AVersionThreeEffectRecordDrawsBeforeTonemap()
	{
		let stream = scope MemoryStream();
		WriteRecord(stream, 3, true);
		Test.Assert(!ReadPostTonemap(stream));
	}
}
