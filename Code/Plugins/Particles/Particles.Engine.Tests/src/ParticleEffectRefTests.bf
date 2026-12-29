using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Render;
using Sedulous.Scene;
using Sedulous.Scene.Resource;

namespace Particles.Tests;

/// A particle component's effect reference: it round trips by id, resolves through the
/// manager's proxies, and the manager then CLONES the cooked effect into a live instance.
class ParticleEffectRefTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-3f;

	private static ParticleEffectComponent* Sole(Scene scene)
	{
		ParticleEffectComponent* found = null;
		scene.GetSystem<ParticleEffectComponentManager>().ForEach(scope [&] (component, owner) =>
			{
				found = component;
			});
		return found;
	}

	[Test]
	public static void ASceneRoundTripResolvesTheEffectAndTheManagerAttachesIt()
	{
		let fixture = scope ParticleResourceFixture("scratch_engine_pfxref_db");
		let effectId = fixture.CookEffect("Puff", 64);

		// Author a scene referencing the effect BY ID only.
		let blob = scope MemoryStream();
		{
			let scene = scope Scene();
			let manager = scene.AddSystem<ParticleEffectComponentManager>();
			let entity = scene.CreateEntity("Emitter");
			let component = manager.Add(entity);
			component.EffectAsset.SetId(effectId);
			component.LightRange = 7.0f;

			let writer = scope BinarySerializer(blob, .Write);
			SceneSerializer.SerializeScene(writer, scene);
			Test.Assert(writer.IsOk);
		}

		let loaded = scope Scene();
		let manager = loaded.AddSystem<ParticleEffectComponentManager>();
		blob.Seek(0, .Begin);
		{
			let reader = scope BinarySerializer(blob, .Read);
			SceneSerializer.SerializeScene(reader, loaded);
			Test.Assert(reader.IsOk);
		}

		Test.Assert(manager.ComponentCount == 1);
		let component = Sole(loaded);
		Test.Assert(component != null);

		// The identity and the tunable survived, and nothing is bound until the resolve.
		Test.Assert(component.EffectAsset.Id == effectId);
		Test.Assert(component.EffectAsset.Get == null);
		Test.Assert(Near(component.LightRange, 7.0f));

		SceneResolve.ResolveSceneResources(loaded, fixture.Manager);
		let live = component.EffectAsset.Get;
		Test.Assert(live != null);
		Test.Assert(live.Effect.SystemCount == 1);

		// The manager attaches on the NEXT tick, and what it attaches is this component's own
		// CLONE rather than the shared cooked template: two entities running one effect must
		// not share live particle state.
		Test.Assert(component.Instance == null);
		loaded.Update(1.0f / 60.0f);
		Test.Assert(component.Instance != null);
		Test.Assert(component.OwnedEffect != null);
		Test.Assert(component.OwnedEffect !== live.Effect);
		Test.Assert(component.OwnedEffect.SystemCount == 1);
		Test.Assert(component.AttachedResource === live);
	}

	/// Attaching a bound resource by hand takes effect IMMEDIATELY rather than waiting for a
	/// tick, which is the path a sample or a spawn takes.
	[Test]
	public static void AttachingAResourceByHandTakesEffectImmediately()
	{
		let fixture = scope ParticleResourceFixture("scratch_engine_pfxref_db2");
		let effectId = fixture.CookEffect("Spark", 16, false);

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let entity = scene.CreateEntity("Emitter");
		let component = manager.Add(entity);

		var reference = component.EffectAsset;
		reference.SetId(effectId);
		reference.Bind(fixture.Manager);
		component.EffectAsset = reference;

		let resource = component.EffectAsset.Get;
		Test.Assert(resource != null);

		manager.AttachResource(component, resource);
		Test.Assert(component.Instance != null);
		Test.Assert(component.AttachedResource === resource);
	}

	/// An inactive entity never attaches and never emits, and deactivating FREEZES what is
	/// already alive rather than letting it decay.
	[Test]
	public static void AnInactiveEntityNeverAttachesAndFreezesWhatIsAlive()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let entity = scene.CreateEntity("Emitter");
		let component = manager.Add(entity);

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(64);
		system.Emitter.IsEmitting = true;
		system.Emitter.SpawnRate = 100.0f;
		// Long lived, so the alive count is stable across the ticks below.
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);

		component.EffectAsset.SetDirect(resource);

		// Starts inactive: the manager never attaches, and nothing emits.
		scene.SetActive(entity, false);
		scene.Update(0.1f);
		scene.Update(0.1f);
		Test.Assert(component.Instance == null);

		// The activation edge attaches and simulates.
		scene.SetActive(entity, true);
		scene.Update(0.1f);
		Test.Assert(component.Instance != null);
		scene.Update(0.2f);

		let alive = component.Instance.Effect.GetSystem(0).AliveCount;
		Test.Assert(alive > 0);

		// Deactivating FREEZES the live particles: no simulation, no emission and no decay.
		scene.SetActive(entity, false);
		scene.Update(0.5f);
		Test.Assert(component.Instance.Effect.GetSystem(0).AliveCount == alive);
	}

	/// An effect on an entity made and placed this frame, the way a spawned prefab is, fires
	/// its one-shot burst where the entity IS: the simulation runs once the transforms are
	/// final, not before, when a new entity's world position still reads the origin.
	[Test]
	public static void ASpawnedOneShotBurstsWhereItsEntityIs()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(32);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 6;

		scene.Update(0.016f); // a scene already running
		let entity = scene.CreateEntity("Burst");
		scene.SetLocalPosition(entity, .(12, 3, -40));
		let component = manager.Add(entity);
		component.EffectAsset.SetDirect(resource);
		scene.Update(0.016f);

		let live = component.Instance.Effect.GetSystem(0);
		Test.Assert(live.AliveCount == 6, "the one burst, on the first step");
		for (int32 i < 6)
			Test.Assert(Length(live.Streams.Positions[i] - Float3(12, 3, -40)) < 0.1f, scope $"particle {i} at the entity, not the origin");
	}

	/// A system's depth bias rides on each of its billboards to the vertex shader, which tests the
	/// billboard's depth that much nearer the camera.
	[Test]
	public static void ASystemsDepthBiasReachesItsBillboards()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(8);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 2;
		system.DepthBias = 0.75f;

		let component = manager.Add(scene.CreateEntity("Hit"));
		component.EffectAsset.SetDirect(resource);
		scene.Update(0.016f);

		let snapshot = scope ExtractedScene();
		manager.ExtractRenderData(snapshot);
		Test.Assert(snapshot.Size == 1);
		let batch = (ParticleBillboardRenderData)snapshot.Items[0];
		Test.Assert(batch.Count == 2);
		Test.Assert(batch.Instances[0].DepthBias == 0.75f);
		Test.Assert(batch.Instances[1].DepthBias == 0.75f);
	}

	/// A ribbon draws its texture's centre column along its length by default, and stretched over
	/// it, newest to oldest, in Stretch; across it the texture's top to bottom either way.
	[Test]
	public static void ATrailLaysItsTextureAlongItsLengthWhenStretched()
	{
		ParticleResources.RegisterAll();
		for (let mode in TrailTextureMode[2](.Column, .Stretch))
		{
			let scene = scope Scene();
			let manager = scene.AddSystem<ParticleEffectComponentManager>();

			let resource = scope ParticleEffectResource();
			let system = resource.Effect.AddSystem(4);
			system.RenderMode = .Trail;
			system.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);
			system.AddInitializer<VelocityInitializer>().BaseVelocity = .(4.0f, 0.0f, 0.0f);
			system.Emitter.Mode = .Burst;
			system.Emitter.BurstCount = 1;
			system.Trail.Enabled = true;
			system.Trail.TextureMode = mode;

			let entity = scene.CreateEntity("Bolt");
			scene.SetLocalPosition(entity, .(0.0f, 0.0f, -10.0f));
			manager.Add(entity).EffectAsset.SetDirect(resource);
			for (int32 step < 8)
				scene.Update(0.05f);

			let snapshot = scope ExtractedScene();
			manager.ExtractRenderData(snapshot);
			Test.Assert(snapshot.Size == 1);
			let trail = snapshot.Items[0] as ParticleTrailRenderData;
			Test.Assert((trail != null) && (trail.VertexCount > 0));
			float least = 1.0f;
			float most = 0.0f;
			for (uint32 i < trail.VertexCount)
			{
				let uv = trail.Vertices[i].TexCoord;
				least = Math.Min(least, uv.X);
				most = Math.Max(most, uv.X);
				Test.Assert((uv.Y == 0.0f) || (uv.Y == 1.0f));
			}
			if (mode == .Column)
				Test.Assert((least == 0.5f) && (most == 0.5f), scope $"{least} to {most}");
			else
				Test.Assert((least == 0.0f) && (most == 1.0f), scope $"{least} to {most}");
		}
	}

	/// A distorting system's billboards and ribbons draw in the Distortion category, carrying its
	/// distortion settings.
	[Test]
	public static void ADistortingSystemDrawsInTheDistortionCategoryWithItsSettings()
	{
		ParticleResources.RegisterAll();
		for (let mode in ParticleRenderMode[2](.Billboard, .Trail))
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
			system.BlendMode = .Distortion;
			system.DistortionShape = .Swirl;
			system.DistortionStrength = 0.4f;
			system.DistortionScroll = .(0.5f, 0.0f);
			system.DistortionRadius = 0.3f;
			system.DistortionWidth = 0.2f;

			let entity = scene.CreateEntity("Haze");
			scene.SetLocalPosition(entity, .(0.0f, 0.0f, -10.0f));
			manager.Add(entity).EffectAsset.SetDirect(resource);
			for (int32 step < 8)
				scene.Update(0.05f);

			let snapshot = scope ExtractedScene();
			manager.ExtractRenderData(snapshot);
			Test.Assert(snapshot.Size == 1);
			let data = (ParticleRenderDataBase)snapshot.Items[0];
			Test.Assert(data.Category == RenderCategories.Distortion);
			let distortion = (mode == .Trail)
				? ((ParticleTrailRenderData)data).Distortion
				: ((ParticleBillboardRenderData)data).Distortion;
			Test.Assert(distortion.Shape == .Swirl);
			Test.Assert(Near(distortion.Strength, 0.4f));
			Test.Assert(Near(distortion.Scroll.X, 0.5f) && Near(distortion.Scroll.Y, 0.0f));
			Test.Assert(Near(distortion.Radius, 0.3f));
			Test.Assert(Near(distortion.Width, 0.2f));
		}
	}

	/// The entity's rotation reaches its effect: a world space start velocity authored along Z
	/// leaves along X from an entity turned a quarter about Y.
	[Test]
	public static void AnEffectSpawnsInItsEntitysFacing()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(8);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.AddInitializer<VelocityInitializer>().BaseVelocity = .(0.0f, 0.0f, 2.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 1;

		let entity = scene.CreateEntity("Breath");
		var turned = scene.GetLocalTransform(entity);
		turned.Rotation = Quaternion.FromAxisAngle(Float3.UnitY, 1.5707964f);
		scene.SetLocalTransform(entity, turned);
		let component = manager.Add(entity);
		component.EffectAsset.SetDirect(resource);
		scene.Update(0.016f);

		Test.Assert(component.Instance != null);
		let live = component.Instance.Effect.GetSystem(0);
		Test.Assert(live.AliveCount == 1);
		Test.Assert(Math.Abs(live.Streams.StartVelocities[0].X - 2.0f) < 1e-4f);
		Test.Assert(Math.Abs(live.Streams.StartVelocities[0].Z) < 1e-4f);
	}

	/// The manager's playback controls. Stop lets what is alive run out; SetPaused freezes it
	/// where it stands.
	[Test]
	public static void TheManagerDrivesPlaybackPerEntity()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let entity = scene.CreateEntity("Emitter");
		let component = manager.Add(entity);

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(64);
		system.Emitter.IsEmitting = true;
		system.Emitter.SpawnRate = 100.0f;
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);

		// An entity with no effect yet takes every control as a clean no-op.
		Test.Assert(!manager.IsPlaying(entity));
		manager.Play(entity);
		manager.Restart(entity);

		component.EffectAsset.SetDirect(resource);
		scene.Update(0.1f);
		scene.Update(0.2f);
		Test.Assert(manager.IsPlaying(entity));

		let alive = component.Instance.Effect.GetSystem(0).AliveCount;
		Test.Assert(alive > 0);

		// Paused freezes the simulation outright, live particles included.
		manager.SetPaused(entity, true);
		scene.Update(0.5f);
		Test.Assert(component.Instance.Effect.GetSystem(0).AliveCount == alive);

		manager.SetPaused(entity, false);
		scene.Update(0.1f);
		Test.Assert(component.Instance.Effect.GetSystem(0).AliveCount > alive, "resumed emitting");

		// Restart empties it and begins again, so the count drops back toward one tick's worth.
		let beforeRestart = component.Instance.Effect.GetSystem(0).AliveCount;
		manager.Restart(entity);
		Test.Assert(component.Instance.Effect.GetSystem(0).AliveCount == 0);
		scene.Update(0.1f);
		Test.Assert(component.Instance.Effect.GetSystem(0).AliveCount < beforeRestart);

		// Stop ends emission; what is already alive is long lived and stays.
		let atStop = component.Instance.Effect.GetSystem(0).AliveCount;
		manager.Stop(entity);
		scene.Update(0.3f);
		Test.Assert(component.Instance.Effect.GetSystem(0).AliveCount == atStop);
	}

	/// An effect's colours are authored sRGB like every colour: simulated as entered, and
	/// decoded where they leave the simulation for the renderer.
	[Test]
	public static void TheSimulatedColourReachesBillboardsAndLightsDecodedToLinear()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(8);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.AddInitializer<ColorInitializer>().Color = .Constant(.(0.5f, 0.25f, 1.0f, 1.0f));
		system.RenderMode = .Light; // a light per particle, and its glow
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 2;

		let component = manager.Add(scene.CreateEntity("Glow"));
		component.EffectAsset.SetDirect(resource);
		scene.Update(0.016f);
		Test.Assert(component.Instance != null);

		let snapshot = scope ExtractedScene();
		manager.ExtractRenderData(snapshot);
		Test.Assert(snapshot.Lights.Length == 2);
		Test.Assert(Math.Abs(snapshot.Lights[0].Color.X - SrgbToLinear(0.5f)) < 1e-5f);
		Test.Assert(Math.Abs(snapshot.Lights[0].Color.Y - SrgbToLinear(0.25f)) < 1e-5f);
		Test.Assert(Math.Abs(snapshot.Lights[0].Color.Z - 1.0f) < 1e-5f);

		Test.Assert(snapshot.Size == 1, "the billboard batch");
		let batch = (ParticleBillboardRenderData)snapshot.Items[0];
		Test.Assert(batch.Count == 2);
		Test.Assert(Math.Abs(batch.Instances[0].Color.X - SrgbToLinear(0.5f)) < 1e-5f);
		Test.Assert(batch.Instances[0].Color.W == 1.0f, "alpha is not decoded");

		// The helper the four upload points share.
		let linear = ParticleBillboardInstance.ColorToLinear(.(0.5f, 0.0f, 1.0f, 0.25f));
		Test.Assert(Math.Abs(linear.X - SrgbToLinear(0.5f)) < 1e-5f);
		Test.Assert(linear.W == 0.25f);
	}

	/// A sorted alpha system's billboards come farthest first, on two frames running (the second
	/// sorting the order the first left), at more particles than a small sort's threshold.
	[Test]
	public static void ASortedAlphaSystemsBillboardsComeFarthestFirstFrameAfterFrame()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(200);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.BlendMode = .Alpha;
		system.SortParticles = true;
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 150;

		let component = manager.Add(scene.CreateEntity("Smoke"));
		component.EffectAsset.SetDirect(resource);
		scene.Update(0.016f);
		Test.Assert(component.Instance != null);
		let live = component.Instance.Effect.GetSystem(0);
		Test.Assert(live.AliveCount == 150);

		for (int frame < 2)
		{
			// Spread them so their distances from the camera (the origin, there being none) differ.
			uint32 seed = 31 + (uint32)frame;
			for (int32 i < 150)
			{
				seed = seed &* 1664525 &+ 1013904223;
				live.Streams.Positions[i] = .((float)(seed >> 24), 0.0f, (float)(i % 7));
			}
			let snapshot = scope ExtractedScene();
			manager.ExtractRenderData(snapshot);
			Test.Assert(snapshot.Size == 1, "the billboard batch");
			let batch = (ParticleBillboardRenderData)snapshot.Items[0];
			Test.Assert(batch.Count == 150);
			for (int i = 1; i < batch.Count; i++)
			{
				let p = batch.Instances[i].Position;
				let q = batch.Instances[i - 1].Position;
				Test.Assert(p.X * p.X + p.Z * p.Z <= q.X * q.X + q.Z * q.Z, "farthest first");
			}
		}
	}

	/// The alpha sort and the trail ribbons work from the scene's primary camera: it used to
	/// stay at the origin for the life of the scene (read in three places, written in none).
	[Test]
	public static void TheManagerTakesItsCameraPositionFromTheScenesPrimaryCamera()
	{
		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let cameras = scene.AddSystem<Sedulous.Engine.Render.CameraComponentManager>();

		scene.Update(0.1f);
		Test.Assert(Near(manager.CameraPosition.X, 0.0f), "no camera yet: the origin");

		let cameraEntity = scene.CreateEntity("Camera");
		scene.SetLocalPosition(cameraEntity, .(3, 4, 5));
		cameras.Add(cameraEntity).Primary = true;
		scene.Update(0.1f);
		scene.Update(0.1f);
		let at = manager.CameraPosition;
		Test.Assert(Near(at.X, 3.0f) && Near(at.Y, 4.0f) && Near(at.Z, 5.0f));

		// It follows the camera.
		scene.SetLocalPosition(cameraEntity, .(-1, 0, 2));
		scene.Update(0.1f);
		scene.Update(0.1f);
		Test.Assert(Near(manager.CameraPosition.X, -1.0f) && Near(manager.CameraPosition.Z, 2.0f));

		// An inactive primary is skipped: nothing else to pick, so the last known point stands.
		scene.SetActive(cameraEntity, false);
		scene.Update(0.1f);
		scene.Update(0.1f);
		Test.Assert(Near(manager.CameraPosition.X, -1.0f));
	}

	/// The attached effect is held: a reference re-pointed at nothing (an asset still loading)
	/// leaves the component drawing the effect it attached, which stays loaded however long
	/// nothing else names it, and goes once the component does.
	[Test]
	public static void TheAttachedEffectIsHeldUntilTheComponentGoes()
	{
		let fixture = scope ParticleResourceFixture("scratch_engine_particles_hold");
		let effectId = fixture.CookEffect("Sparks", 32);
		fixture.Manager.SetUnusedFrames(2);

		let scene = new Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();
		let entity = scene.CreateEntity("Emitter");
		let component = manager.Add(entity);
		component.EffectAsset.SetId(effectId);
		SceneResolve.ResolveSceneResources(scene, fixture.Manager);
		scene.Update(1.0f / 60.0f);
		let live = component.EffectAsset.Get;
		Test.Assert((live != null) && (component.AttachedResource === live));
		let handle = fixture.Manager.FindHandle(effectId);

		component.EffectAsset.SetId(Guid.Create());
		component.EffectAsset.Rebind(fixture.Manager);
		for (int i < 6)
		{
			scene.Update(1.0f / 60.0f);
			fixture.Manager.CollectGarbage();
		}
		Test.Assert(handle.Product === live, "held while it is attached");
		Test.Assert(component.AttachedResource === live);

		delete scene;
		for (int i < 4)
			fixture.Manager.CollectGarbage();
		Test.Assert(handle.Product == null, "released once the component went");
	}

	/// A mesh system whose component names no mesh or material draws with what the effect's own
	/// system references: its mesh, its whole-mesh material in slot nought, and each submesh's.
	[Test]
	public static void AMeshSystemDrawsWithItsOwnReferencesWhenTheComponentNamesNone()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let mesh = scope Sedulous.Geometry.StaticMesh();
		let whole = scope Sedulous.Materials.Material();
		let second = scope Sedulous.Materials.Material();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(8);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.RenderMode = .Mesh;
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 2;
		system.MeshRef.SetDirect(mesh);
		for (let material in Sedulous.Materials.Material[2](whole, second))
		{
			var reference = Sedulous.Resource.Ref<Sedulous.Materials.Material>(Guid());
			reference.SetDirect(material);
			system.MaterialRefs.Add(reference);
		}

		let component = manager.Add(scene.CreateEntity("Debris"));
		component.EffectAsset.SetDirect(resource);
		scene.Update(0.016f);
		Test.Assert(component.AttachedResource === resource);

		let snapshot = scope ExtractedScene();
		manager.ExtractRenderData(snapshot);
		Test.Assert(snapshot.Size == 1, "the mesh batch");
		let batch = snapshot.Items[0] as MultiMeshRenderData;
		Test.Assert(batch != null);
		Test.Assert(batch.InstanceCount == 2);
		Test.Assert(batch.Mesh === mesh, "the system's own mesh");
		Test.Assert(batch.Material === whole, "slot nought, the whole mesh's");
		Test.Assert((batch.SubmeshMaterialCount == 2) && (batch.SubmeshMaterials[1] === second));
	}

	/// A mesh particle's material decides its category as a mesh's does: a distortion material
	/// draws in the distortion pass.
	[Test]
	public static void AMeshParticleWithADistortionMaterialDrawsInTheDistortionCategory()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(4);
		system.RenderMode = .Mesh;
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 1;

		let cube = Sedulous.Geometry.Primitives.Cube();
		defer delete cube;
		let shimmer = scope Sedulous.Materials.Material();
		shimmer.Pipeline.BlendMode = .Distortion;
		let component = manager.Add(scene.CreateEntity("Shimmer"));
		component.EffectAsset.SetDirect(resource);
		component.Mesh.SetDirect(cube);
		component.Material.SetDirect(shimmer);
		scene.Update(0.016f);

		let snapshot = scope ExtractedScene();
		manager.ExtractRenderData(snapshot);
		Test.Assert(snapshot.Size == 1);
		Test.Assert(snapshot.Items[0].Category == RenderCategories.Distortion);
	}

	/// A mesh particle scales by its size with separate axes: X across and through the mesh, Y up
	/// it, times the mesh scale.
	[Test]
	public static void AMeshParticleTakesItsHeightFromItsSizesY()
	{
		ParticleResources.RegisterAll();

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let mesh = scope Sedulous.Geometry.StaticMesh();
		let resource = scope ParticleEffectResource();
		let system = resource.Effect.AddSystem(4);
		system.RenderMode = .Mesh;
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.AddInitializer<SizeInitializer>();
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 1;

		let component = manager.Add(scene.CreateEntity("Shards"));
		component.EffectAsset.SetDirect(resource);
		component.Mesh.SetDirect(mesh);
		component.MeshScale = 2.0f;
		scene.Update(0.016f);

		Test.Assert(component.Instance != null);
		let live = component.Instance.Effect.GetSystem(0);
		Test.Assert(live.AliveCount == 1);
		live.Streams.Sizes[0] = .(0.25f, 1.0f);
		live.Streams.Positions[0] = .Zero;
		if (let rotations = live.Streams.Rotations)
			rotations[0] = 0.0f;

		let snapshot = scope ExtractedScene();
		manager.ExtractRenderData(snapshot);
		Test.Assert(snapshot.Size == 1);
		let batch = snapshot.Items[0] as MultiMeshRenderData;
		Test.Assert((batch != null) && (batch.InstanceCount == 1));
		let world = batch.Transforms[0];
		for (int r < 3)
		{
			let length = Length(Float3(world.M[r][0], world.M[r][1], world.M[r][2]));
			let expected = (r == 1) ? 2.0f : 0.5f;
			Test.Assert(Math.Abs(length - expected) < 1e-4f, scope $"row {r}: {length}");
		}
	}

	/// A game fires the same burst many times: PlayAt plays it on an entity of the manager's pool,
	/// which goes back, inactive, once the burst has played out, and is used again for the next.
	[Test]
	public static void PlayAtPlaysAnEffectOnAPooledEntityUsedAgainOnceItHasPlayedOut()
	{
		let fixture = scope ParticleResourceFixture("scratch_engine_pfx_play_at");
		Guid sparkId;
		{
			let spark = scope ParticleEffectResource();
			let system = spark.Effect.AddSystem(16);
			system.Emitter.Mode = .Burst;
			system.Emitter.BurstCount = 8;
			system.Emitter.Duration = 0.5f;
			system.Emitter.Looping = false;
			system.AddInitializer<LifetimeInitializer>().Lifetime = .(0.5f, 0.5f);
			let instance = fixture.Database.RootGroup.CreateInstance("spark", "Particles.ParticleEffectResource");
			Test.Assert(instance.WriteObject(spark) case .Ok);
			sparkId = instance.Id;
		}

		let scene = scope Scene();
		let manager = scene.AddSystem<ParticleEffectComponentManager>();

		let first = manager.PlayAt(fixture.Manager, "spark", .(1.0f, 2.0f, 3.0f));
		Test.Assert(first != .Invalid);
		let second = manager.PlayAt(fixture.Manager, sparkId, .(0.0f, 0.0f, 0.0f));
		Test.Assert(second != .Invalid);
		Test.Assert(second != first);
		scene.Update(0.1f);
		Test.Assert(Near(scene.GetWorldPosition(first).Y, 2.0f));
		Test.Assert(manager.IsPlaying(first));
		Test.Assert(manager.PooledIdleCount(sparkId) == 0);

		for (int i < 8)
			scene.Update(0.25f);
		Test.Assert(manager.PooledIdleCount(sparkId) == 2);
		Test.Assert(!scene.IsActive(first));

		let third = manager.PlayAt(fixture.Manager, sparkId, .(0.0f, 5.0f, 0.0f));
		Test.Assert((third == first) || (third == second));
		Test.Assert(scene.IsActive(third));
		Test.Assert(manager.PooledIdleCount(sparkId) == 1);
		scene.Update(0.1f);
		Test.Assert(Near(scene.GetWorldPosition(third).Y, 5.0f));
		Test.Assert(manager.IsPlaying(third));

		Test.Assert(manager.PlayAt(fixture.Manager, "missing", .()) == .Invalid);
	}
}
