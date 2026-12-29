using System;
using Sedulous.Core;
using System.Collections;
using Sedulous.Resource;

namespace Particles.Tests;

/// The effect and its instance: systems, sub emitter routing, and local space.
class ParticleEffectTests
{
	private static bool Near(float a, float b, float epsilon = 0.001f) => Abs(a - b) <= epsilon;

	[Test]
	public static void SystemsCanBeAddedAndRemoved()
	{
		let effect = scope ParticleEffect();
		effect.AddSystem(100);
		effect.AddSystem(100);
		Test.Assert(effect.SystemCount == 2);
		effect.RemoveSystem(0);
		Test.Assert(effect.SystemCount == 1);
		effect.Clear();
		Test.Assert(effect.SystemCount == 0);
	}

	[Test]
	public static void ASystemRemovedTheSubEmittersFollowIt()
	{
		let effect = scope ParticleEffect("shells");
		let first = effect.AddSystem(16);
		effect.AddSystem(16);
		effect.AddSystem(16);
		var intoSecond = SubEmitterLink.Default();
		intoSecond.ChildSystemIndex = 1;
		var intoThird = SubEmitterLink.Default();
		intoThird.ChildSystemIndex = 2;
		first.SubEmitters.Add(intoSecond);
		first.SubEmitters.Add(intoThird);

		effect.RemoveSystem(1);
		Test.Assert(first.SubEmitters.Count == 2);
		Test.Assert(first.SubEmitters[0].ChildSystemIndex == -1, "into the one removed: does nothing");
		Test.Assert(first.SubEmitters[1].ChildSystemIndex == 1, "the third is the second now");
	}

	// A field's attribute of type T, by the field's name.
	private static Result<T> FieldAttribute<T>(Type type, StringView field) where T : Attribute
	{
		if (!(type.GetField(scope String(field)) case .Ok(let info)))
			return .Err;
		return info.GetCustomAttribute<T>();
	}

	[Test]
	public static void EveryAuthoredFieldOfASystemIsReflectedItsModesNamedEachRowWhereItActs()
	{
		// The modes are reflected enums, so a row can offer them.
		int cases = 0;
		for (var (name, value) in Enum.GetEnumerator(typeof(ParticleRenderMode)))
			cases++;
		Test.Assert(cases == 7);
		cases = 0;
		for (var (name, value) in Enum.GetEnumerator(typeof(ParticleBlendMode)))
			cases++;
		Test.Assert(cases == 5);
		// The distortion settings show only for the Distortion blend.
		for (let field in String[]("DistortionShape", "DistortionStrength", "DistortionScroll",
			"DistortionRadius", "DistortionWidth"))
		{
			Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(ParticleSystem), field) case .Ok(let shown), field);
			Test.Assert(shown.Condition == "BlendMode=4", field);
		}

		// The references are typed: each names what it binds, and shows where its render mode uses it.
		Test.Assert(typeof(ParticleSystem).GetField("TextureRef") case .Ok(let texture));
		Test.Assert(ReferenceShape.Target(texture.FieldType) == typeof(Sedulous.Texture.Resource.Texture));
		Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(ParticleSystem), "TextureRef") case .Ok(let textureShown));
		Test.Assert(textureShown.Condition == "RenderMode=0,1,2,3,5");
		Test.Assert(typeof(ParticleSystem).GetField("MeshRef") case .Ok(let mesh));
		Test.Assert(ReferenceShape.Target(mesh.FieldType) == typeof(Sedulous.Geometry.StaticMesh));
		Test.Assert(typeof(ParticleSystem).GetField("MaterialRefs") case .Ok(let materials));
		Test.Assert(materials.FieldType == typeof(List<Ref<Sedulous.Materials.Material>>));
		Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(ParticleSystem), "Trail") case .Ok(let trail));
		Test.Assert(trail.Condition == "RenderMode=5");
		Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(ParticleSystem), "Flipbook") case .Ok(let flipbook));
		Test.Assert(flipbook.Condition == "RenderMode=0,1,2,3");
		Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(ParticleSystem), "StretchScale") case .Ok(let stretch));
		Test.Assert(stretch.Condition == "RenderMode=1", "shown for stretched billboards");
		Test.Assert(FieldAttribute<HiddenAttribute>(typeof(ParticleSystem), "Position") case .Ok, "runtime state, no row");

		// A trail's colour and a colour range are colours; a shape's measures show for its shapes.
		Test.Assert(FieldAttribute<AsColorAttribute>(typeof(TrailSettings), "TrailColor") case .Ok);
		Test.Assert(FieldAttribute<AsColorAttribute>(typeof(RangeColor), "Min") case .Ok);
		Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(EmissionShape), "Extents") case .Ok(let extents));
		Test.Assert(extents.Condition == "Type=3");
		Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(ParticleEmitter), "SpawnRate") case .Ok(let rate));
		Test.Assert(rate.Condition == "Mode=0,2");

		// A sub-emitter link is reflected field by field.
		Test.Assert(FieldAttribute<DisplayNameAttribute>(typeof(SubEmitterLink), "ChildSystemIndex") case .Ok(let into));
		Test.Assert(into.Name == "Into");
		cases = 0;
		for (var (name, value) in Enum.GetEnumerator(typeof(ParticleEventType)))
			cases++;
		Test.Assert(cases == 4, "births, deaths, every so long, every so far");
		Test.Assert(FieldAttribute<VisibleWhenAttribute>(typeof(SubEmitterLink), "Every") case .Ok(let every));
		Test.Assert(every.Condition == "Trigger=2,3", "shown for the timed triggers");
	}

	[Test]
	public static void ParentDeathSpawnsIntoTheChild()
	{
		let effect = scope ParticleEffect("fireworks");

		// Short lived rockets, which die and so produce death events.
		let rockets = effect.AddSystem(100);
		rockets.AddInitializer<LifetimeInitializer>().Lifetime = .(0.05f, 0.05f);
		rockets.Emitter.Mode = .Burst;
		rockets.Emitter.BurstCount = 4;
		rockets.Emitter.BurstInterval = 0.0f;

		// Sparks, which emit nothing of their own.
		let sparks = effect.AddSystem(1000);
		sparks.AddInitializer<LifetimeInitializer>().Lifetime = .(1.0f, 1.0f);
		sparks.Emitter.IsEmitting = false;

		var link = SubEmitterLink.Default();
		link.Trigger = .OnDeath;
		link.ChildSystemIndex = 1;
		link.SpawnCount = 10;
		link.Probability = 1.0f;
		rockets.SubEmitters.Add(link); // the rockets' sub-emitter

		let instance = scope ParticleEffectInstance(effect);
		instance.Update(0.016f);
		Test.Assert(rockets.AliveCount == 4);
		Test.Assert(sparks.AliveCount == 0);

		// The rockets age out, and each death spawns ten sparks.
		instance.Update(0.1f);
		Test.Assert(rockets.AliveCount == 0);
		Test.Assert(sparks.AliveCount == 40);
	}

	[Test]
	public static void SpawnAtAddsVelocityAndModulatesColour()
	{
		let effect = scope ParticleEffect("inherit");
		let child = effect.AddSystem(100);
		child.AddInitializer<VelocityInitializer>().BaseVelocity = .(1, 0, 0);
		child.AddInitializer<ColorInitializer>().Color = .Constant(.(1, 1, 1, 1));
		child.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);

		child.SpawnAt(1, .(0, 0, 0), .(0, 5, 0), .(1, 0, 0, 1));
		Test.Assert(child.AliveCount == 1);

		let velocity = child.Streams.Velocities[0];
		// The base is kept and the inherited part is ADDED to it.
		Test.Assert(Near(velocity.X, 1.0f));
		Test.Assert(Near(velocity.Y, 5.0f));

		let color = child.Streams.Colors[0];
		// White MODULATED by red.
		Test.Assert(Near(color.X, 1.0f));
		Test.Assert(Near(color.Y, 0.0f));
		Test.Assert(Near(color.Z, 0.0f));
	}

	[Test]
	public static void ALocalSpaceSystemSpawnsAtItsOwnOrigin()
	{
		let effect = scope ParticleEffect("local");
		let system = effect.AddSystem(100);
		system.SimulationSpace = .Local;
		system.AddInitializer<PositionInitializer>();
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 8;

		let instance = scope ParticleEffectInstance(effect);
		// A long way from the origin, which a world space system would spawn at.
		instance.Position = .(100, 0, 0);
		instance.Update(0.016f);

		Test.Assert(system.AliveCount == 8);
		Test.Assert(Length(system.Streams.Positions[0]) < 1.0f);
	}

	/// A world space spawn is authored in the emitter's frame: turned a quarter about Y, the shape's
	/// X runs along -Z and a velocity along Z runs along X; a local space system spawns unturned.
	[Test]
	public static void AWorldSpaceSpawnTurnsWithTheEmittersRotation()
	{
		let effect = scope ParticleEffect("turned");
		let system = effect.AddSystem(100);
		system.AddInitializer<PositionInitializer>().Shape = .Edge(2.0f);
		system.AddInitializer<VelocityInitializer>().BaseVelocity = .(0.0f, 0.0f, 3.0f);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 50;

		let instance = scope ParticleEffectInstance(effect);
		instance.Position = .(10.0f, 0.0f, 0.0f);
		instance.Rotation = Quaternion.FromAxisAngle(Float3.UnitY, 1.5707964f);
		instance.Update(0.0f);
		Test.Assert(system.AliveCount == 50);
		float farthest = 0.0f;
		for (int32 i < system.AliveCount)
		{
			let position = system.Streams.Positions[i];
			let velocity = system.Streams.StartVelocities[i];
			Test.Assert(Near(position.X, 10.0f, 1e-4f), "the edge turned off X");
			Test.Assert(Near(velocity.X, 3.0f, 1e-4f) && Near(velocity.Z, 0.0f, 1e-4f), "Z turned to X");
			farthest = Math.Max(farthest, Math.Abs(position.Z));
		}
		Test.Assert(farthest > 0.5f, "the edge runs along Z");

		system.Reset();
		system.SimulationSpace = .Local;
		instance.Update(0.0f);
		Test.Assert(Near(system.Streams.StartVelocities[0].X, 0.0f, 1e-4f));
		Test.Assert(Near(system.Streams.StartVelocities[0].Z, 3.0f, 1e-4f), "local space spawns unturned");
	}

	/// The offset is where a system emits from in its entity's frame: in the world it turns with the
	/// entity; in local space it is the spawn point itself.
	[Test]
	public static void ASystemEmitsFromItsOffsetTurnedWithItsEntity()
	{
		let effect = scope ParticleEffect("offset");
		let system = effect.AddSystem(16);
		system.Offset = .(2.0f, 1.0f, 0.0f);
		system.AddInitializer<PositionInitializer>(); // a point
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 1;

		let instance = scope ParticleEffectInstance(effect);
		instance.Position = .(10.0f, 0.0f, 0.0f);
		instance.Rotation = Quaternion.FromAxisAngle(Float3.UnitY, 1.5707964f); // X turns to -Z
		instance.Update(0.0f);
		Test.Assert(system.AliveCount == 1);
		let world = system.Streams.Positions[0];
		Test.Assert(Near(world.X, 10.0f, 1e-4f) && Near(world.Y, 1.0f, 1e-4f) && Near(world.Z, -2.0f, 1e-4f));

		system.Reset();
		system.SimulationSpace = .Local;
		instance.Update(0.0f);
		Test.Assert(system.AliveCount == 1);
		Test.Assert(Length(system.Streams.Positions[0] - Float3(2.0f, 1.0f, 0.0f)) < 1e-4f);
	}

	/// A world space system with nothing to place its particles bears them at the emitter,
	/// not at the origin or where a dead particle last was.
	[Test]
	public static void WithNoPositionInitializerParticlesAreBornAtTheEmitter()
	{
		let effect = scope ParticleEffect("unplaced");
		let system = effect.AddSystem(16);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 4;

		let instance = scope ParticleEffectInstance(effect);
		instance.Position = .(100, 2, -7);
		instance.Update(0.016f);
		Test.Assert(system.AliveCount == 4);
		for (int32 i < 4)
			Test.Assert(Length(system.Streams.Positions[i] - Float3(100, 2, -7)) < 0.01f, "at the emitter");

		// Reset clears the particles but not their slots: the next burst is born where the
		// emitter is NOW, not where the old ones were.
		instance.Reset();
		instance.Position = .(-50, 0, 3);
		instance.Update(0.016f);
		Test.Assert(system.AliveCount == 4);
		for (int32 i < 4)
			Test.Assert(Length(system.Streams.Positions[i] - Float3(-50, 0, 3)) < 0.01f, "not a dead particle's spot");
	}

	[Test]
	public static void StopDrainsAndPlayResumes()
	{
		let effect = scope ParticleEffect("drain");
		let system = effect.AddSystem(1000);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(0.1f, 0.1f);
		system.Emitter.SpawnRate = 200.0f;

		let instance = scope ParticleEffectInstance(effect);
		instance.Update(0.05f);
		Test.Assert(system.AliveCount > 0);
		Test.Assert(!instance.IsFinished);

		instance.Stop();
		for (int i = 0; i < 30; i++)
			instance.Update(0.02f);
		// Emission stopped AND the live particles finished their lives.
		Test.Assert(instance.IsFinished);

		instance.Play();
		instance.Update(0.05f);
		Test.Assert(system.AliveCount > 0);
	}

	[Test]
	public static void ALinkNeverRoutesASystemIntoItself()
	{
		let effect = scope ParticleEffect("selfloop");
		let system = effect.AddSystem(1000);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(0.05f, 0.05f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 4;
		system.Emitter.BurstInterval = 0.0f;

		var link = SubEmitterLink.Default();
		link.Trigger = .OnDeath;
		// Pointed at the only system there is, which is its own parent.
		link.ChildSystemIndex = 0;
		link.SpawnCount = 10;
		system.SubEmitters.Add(link);

		let instance = scope ParticleEffectInstance(effect);
		instance.Update(0.016f);
		instance.Update(0.1f);
		// The deaths route nowhere, so the system drains instead of feeding itself forever.
		Test.Assert(system.AliveCount == 0);
	}

	/// A sub-emitter spawns from its own system's events alone: two systems die at once (shells and
	/// smoke), one is spawned (sparks), and only the shells burst; a link into itself does nothing.
	[Test]
	public static void ASubEmitterSpawnsFromItsOwnSystemsDeathsOnly()
	{
		let effect = scope ParticleEffect("shells");
		let shells = effect.AddSystem(16);
		let smoke = effect.AddSystem(16);
		for (let dying in ParticleSystem[2](shells, smoke))
		{
			dying.AddInitializer<LifetimeInitializer>().Lifetime = .(0.05f, 0.05f);
			dying.Emitter.Mode = .Burst;
			dying.Emitter.BurstCount = 2;
			dying.Emitter.BurstInterval = 0.0f;
		}
		let sparks = effect.AddSystem(1000);
		sparks.AddInitializer<LifetimeInitializer>().Lifetime = .(1.0f, 1.0f);
		sparks.Emitter.IsEmitting = false;
		var link = SubEmitterLink.Default();
		link.Trigger = .OnDeath;
		link.ChildSystemIndex = 2;
		link.SpawnCount = 5;
		shells.SubEmitters.Add(link);
		var self = SubEmitterLink.Default();
		self.Trigger = .OnDeath;
		self.ChildSystemIndex = 0; // into itself: does nothing
		shells.SubEmitters.Add(self);

		let instance = scope ParticleEffectInstance(effect);
		instance.Update(0.016f);
		instance.Update(0.1f); // both die: only the shells' deaths spawn sparks
		Test.Assert(sparks.AliveCount == 10, scope $"{sparks.AliveCount}");
		Test.Assert(shells.AliveCount == 0);
	}

	/// An interval sub-emitter spawns every so long of each particle's life, and a distance one
	/// every so far it travels, each where the particle was at the crossing: a bolt at eight units
	/// a second shedding a spark every half second, and one every unit. Steps of a sixteenth land
	/// every crossing on a step's end; steps of three sixteenths land them inside a step, so each
	/// spark is placed back along the path. Both are exact in binary, so the sums are exact.
	[Test]
	public static void TimedLinksSpawnAlongAParticlesLifeAndPath()
	{
		for (let step in float[2](0.0625f, 0.1875f))
		for (let trigger in ParticleEventType[2](.Interval, .Distance))
		{
			let effect = scope ParticleEffect("bolt");
			let bolt = effect.AddSystem(4);
			bolt.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);
			bolt.AddInitializer<VelocityInitializer>().BaseVelocity = .(8.0f, 0.0f, 0.0f);
			bolt.Emitter.Mode = .Burst;
			bolt.Emitter.BurstCount = 1;

			let sparks = effect.AddSystem(100);
			sparks.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);
			sparks.Emitter.IsEmitting = false;

			var link = SubEmitterLink.Default();
			link.Trigger = trigger;
			link.Every = (trigger == .Interval) ? 0.5f : 1.0f;
			link.ChildSystemIndex = 1;
			bolt.SubEmitters.Add(link);

			// Sixteen steps: the bolt goes eight units a second, so a spark each half second or
			// each unit.
			let instance = scope ParticleEffectInstance(effect);
			for (int32 n < 16)
				instance.Update(step);
			let seconds = step * 16.0f;
			let expected = (int32)((trigger == .Interval) ? (seconds / 0.5f) : (seconds * 8.0f));
			Test.Assert(sparks.AliveCount == expected, scope $"{trigger} by {step}: {sparks.AliveCount}");

			// Each where the bolt was at its crossing: every four units, or every one.
			let positions = sparks.Streams.Positions;
			for (int32 k = 1; k <= expected; k++)
			{
				let x = (float)k * seconds * 8.0f / (float)expected;
				bool found = false;
				for (int32 i < sparks.AliveCount)
					found = found || (Math.Abs(positions[i].X - x) < 1e-3f);
				Test.Assert(found, scope $"{trigger} by {step}: none at {x}");
			}
		}
	}

	/// A non-looping emitter past its duration stopped spawning but still counted as emitting,
	/// so the effect never finished (a spent one-shot was never cleaned up).
	[Test]
	public static void AOneShotFinishesAndPlayPlaysItAgain()
	{
		let effect = scope ParticleEffect("puff");
		let system = effect.AddSystem(200);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(0.2f, 0.2f);
		system.Emitter.Mode = .Continuous;
		system.Emitter.SpawnRate = 100.0f;
		system.Emitter.Duration = 0.3f;
		system.Emitter.Looping = false;
		let instance = scope ParticleEffectInstance(effect);
		for (int i < 60)
			instance.Update(1.0f / 60.0f);
		Test.Assert(instance.IsFinished, "the spent one-shot finished");

		instance.Play();
		instance.Update(0.1f);
		Test.Assert(system.AliveCount > 0, "a played one-shot runs from its start");
	}
}
