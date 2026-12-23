using System;
using Sedulous.Core;

namespace Particles.Tests;

/// The per frame loop: emission, integration, ageing, the budget, level of detail and
/// determinism.
class ParticleSystemTests
{
	private static bool Near(float a, float b, float epsilon = 0.001f) => Abs(a - b) <= epsilon;

	/// An upward fountain: continuous emission, a two second life, and gravity.
	private static void BuildFountain(ParticleSystem system, float rate = 100.0f)
	{
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(2.0f, 2.0f);
		system.AddInitializer<VelocityInitializer>().BaseVelocity = .(0, 5, 0);
		system.AddInitializer<SizeInitializer>();
		system.AddInitializer<ColorInitializer>();
		system.AddBehavior<GravityBehavior>();
		system.Emitter.Mode = .Continuous;
		system.Emitter.SpawnRate = rate;
	}

	[Test]
	public static void ContinuousEmissionSpawnsIntegratesAndAgesOut()
	{
		let system = scope ParticleSystem(10000);
		BuildFountain(system, 100.0f);

		// A tenth of a second at a hundred a second.
		system.Update(0.1f);
		Test.Assert((system.AliveCount >= 9) && (system.AliveCount <= 11));
		// The velocity carried them up, so position was integrated.
		Test.Assert(system.Streams.Positions[0].Y > 0.0f);

		system.Emitter.IsEmitting = false;
		for (int i = 0; i < 300; i++)
			system.Update(0.016f);
		Test.Assert(system.AliveCount == 0);
	}

	/// A moving emitter passes its velocity on: the displacement over one step divided by that
	/// step's time, however long the system has run.
	[Test]
	public static void TheEmittersVelocityIsItsDisplacementOverTheStep()
	{
		let system = scope ParticleSystem(100);
		let velocity = system.AddInitializer<VelocityInitializer>();
		velocity.BaseVelocity = .(0, 0, 0);
		velocity.VelocityInheritance = 1.0f;
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Continuous;
		system.Emitter.SpawnRate = 0.0f;

		// Run a while standing still, so the total time is far from one step's.
		for (int i < 50)
			system.Update(0.1f);
		Test.Assert(system.AliveCount == 0);

		// Move one unit along x during one tenth of a second that spawns: ten units a second.
		system.Emitter.SpawnRate = 100.0f;
		system.Position = .(1, 0, 0);
		system.Update(0.1f);
		Test.Assert(system.AliveCount > 0);
		let v = system.Streams.StartVelocities[0];
		Test.Assert(Math.Abs(v.X - 10.0f) < 1e-3f, scope $"{v.X}");
		Test.Assert(Math.Abs(v.Y) < 1e-3f);
	}

	[Test]
	public static void TheBudgetIsAHardCap()
	{
		let system = scope ParticleSystem(50);
		BuildFountain(system, 100000.0f);
		for (int i = 0; i < 10; i++)
			system.Update(0.1f);
		Test.Assert(system.AliveCount <= 50);
	}

	[Test]
	public static void ModulesCanBeAddedAndRemoved()
	{
		let system = scope ParticleSystem(100);
		BuildFountain(system);
		Test.Assert(system.InitializerCount == 4);
		Test.Assert(system.BehaviorCount == 1);

		system.RemoveInitializer(0);
		Test.Assert(system.InitializerCount == 3);
		system.RemoveBehavior(0);
		Test.Assert(system.BehaviorCount == 0);
		// Out of range is a no-op, not a crash.
		system.RemoveInitializer(99);
		Test.Assert(system.InitializerCount == 3);
	}

	[Test]
	public static void ReorderingPreservesIdentityAndRespectsBounds()
	{
		let system = scope ParticleSystem(100);
		let gravity = system.AddBehavior<GravityBehavior>();
		let drag = system.AddBehavior<DragBehavior>();
		let wind = system.AddBehavior<WindBehavior>();
		Test.Assert(system.GetBehavior(0) == gravity);
		Test.Assert(system.GetBehavior(2) == wind);

		system.MoveBehavior(2, 0);
		Test.Assert(system.GetBehavior(0) == wind);
		Test.Assert(system.GetBehavior(1) == gravity);
		Test.Assert(system.GetBehavior(2) == drag);

		system.MoveBehavior(0, 2);
		Test.Assert(system.GetBehavior(2) == wind);
		Test.Assert(system.GetBehavior(0) == gravity);

		system.MoveBehavior(0, 5);
		Test.Assert(system.GetBehavior(0) == gravity);
		Test.Assert(system.BehaviorCount == 3);
	}

	[Test]
	public static void ResizingTheBudgetRedeclaresTheStreams()
	{
		let system = scope ParticleSystem(50);
		BuildFountain(system, 500.0f);
		Test.Assert(system.MaxParticles == 50);
		for (int32 i = 0; i < 30; i++)
			system.Step(1.0f / 60.0f);
		Test.Assert(system.AliveCount == 50);

		system.SetMaxParticles(2000);
		Test.Assert(system.MaxParticles == 2000);
		// The resize restarts the alive set: the old streams are gone.
		Test.Assert(system.AliveCount == 0);

		for (int32 i = 0; i < 60; i++)
			system.Step(1.0f / 60.0f);
		Test.Assert(system.AliveCount > 50);

		// The same value changes nothing and does not restart it.
		system.SetMaxParticles(2000);
		Test.Assert(system.MaxParticles == 2000);
		Test.Assert(system.AliveCount > 50);
	}

	[Test]
	public static void ABurstWithNoIntervalFiresOnce()
	{
		let system = scope ParticleSystem(1000);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 20;
		system.Emitter.BurstInterval = 0.0f;

		system.Update(0.016f);
		Test.Assert(system.AliveCount == 20);
		system.Update(0.016f);
		Test.Assert(system.AliveCount == 20);
	}

	[Test]
	public static void AOneShotDurationStopsAndALoopingOneRearms()
	{
		let oneShot = scope ParticleEmitter();
		oneShot.Mode = .Continuous;
		oneShot.SpawnRate = 100.0f;
		oneShot.Duration = 0.1f;
		oneShot.Looping = false;
		Test.Assert(oneShot.CalculateSpawnCount(0.05f) == 5); // inside the window
		Test.Assert(oneShot.CalculateSpawnCount(0.10f) == 5); // its part inside the window, then it closes
		Test.Assert(oneShot.CycleDone);
		Test.Assert(oneShot.CalculateSpawnCount(0.05f) == 0);

		let looping = scope ParticleEmitter();
		looping.Mode = .Continuous;
		looping.SpawnRate = 100.0f;
		looping.Duration = 0.1f;
		looping.Looping = true;
		Test.Assert(looping.CalculateSpawnCount(0.05f) == 5);
		Test.Assert(looping.CalculateSpawnCount(0.10f) > 0);
	}

	/// A looping window's interval bursts fall at the same times in every cycle: a one second window
	/// bursting every quarter three times bursts at 0.25, 0.5, 0.75 and again at 1.25, 1.5, 1.75,
	/// not early in the second cycle. A step longer than two windows covers each cycle's bursts.
	[Test]
	public static void ALoopingWindowsBurstsKeepTheirTimesEveryCycle()
	{
		ParticleEmitter Make()
		{
			let emitter = new ParticleEmitter();
			emitter.Mode = .Burst;
			emitter.BurstCount = 1;
			emitter.BurstInterval = 0.25f;
			emitter.BurstCycles = 3;
			emitter.Duration = 1.0f;
			emitter.Looping = true;
			return emitter;
		}

		let emitter = Make();
		defer delete emitter;
		let times = scope System.Collections.List<float>();
		let step = 1.0f / 16.0f;
		for (int32 i = 1; i <= 32; i++)
		{
			if (emitter.CalculateSpawnCount(step) > 0)
				times.Add((float)i * step);
		}
		float[6] expected = .(0.25f, 0.5f, 0.75f, 1.25f, 1.5f, 1.75f);
		Test.Assert(times.Count == 6, scope $"{times.Count} bursts");
		for (int i < 6)
			Test.Assert(Near(times[i], expected[i]), scope $"burst {i} at {times[i]}");

		let hitch = Make();
		defer delete hitch;
		Test.Assert(hitch.CalculateSpawnCount(2.0f) == 6);
	}

	/// A step longer than a one-shot's whole window (a frame hitch) still fires its burst and its
	/// rate's share, then the one-shot is done.
	[Test]
	public static void AStepLongerThanAOneShotsWindowStillFiresItsBurst()
	{
		let flash = scope ParticleEmitter();
		flash.Mode = .ContinuousAndBurst;
		flash.SpawnRate = 40.0f;
		flash.BurstCount = 6;
		flash.Duration = 0.1f;
		flash.Looping = false;
		Test.Assert(flash.CalculateSpawnCount(0.15f) == 10); // the burst, and the rate over the 0.1 s inside
		Test.Assert(flash.CycleDone);
		Test.Assert(!flash.IsEmitting);
		Test.Assert(flash.CalculateSpawnCount(0.15f) == 0);
	}

	/// A start delay holds every emission off, the bursts too; the part of a step past its end
	/// emits; the window counts from its end; a loop does not wait again; a reset waits again.
	/// Step lengths are powers of two, so the sums are exact.
	[Test]
	public static void AStartDelayHoldsEmissionAndTheWindowStartsAfterIt()
	{
		let @burst = scope ParticleEmitter();
		@burst.Mode = .Burst;
		@burst.BurstCount = 10;
		@burst.StartDelay = 0.5f;
		Test.Assert(@burst.Waiting);
		Test.Assert(@burst.CalculateSpawnCount(0.25f) == 0);
		Test.Assert(@burst.CalculateSpawnCount(0.5f) == 10);
		Test.Assert(!@burst.Waiting);

		// A rate of 8 a second: the half second past the delay's end emits 4, not the step's 8.
		let oneShot = scope ParticleEmitter();
		oneShot.Mode = .Continuous;
		oneShot.SpawnRate = 8.0f;
		oneShot.StartDelay = 0.5f;
		oneShot.Duration = 1.0f;
		oneShot.Looping = false;
		Test.Assert(oneShot.CalculateSpawnCount(1.0f) == 4);
		// The window runs a whole second from the delay's end: a second and a quarter in, a
		// quarter second of it is left.
		Test.Assert(oneShot.CalculateSpawnCount(0.25f) == 2);
		Test.Assert(!oneShot.CycleDone);
		Test.Assert(oneShot.CalculateSpawnCount(0.5f) == 2);
		Test.Assert(oneShot.CycleDone);
		Test.Assert(oneShot.CalculateSpawnCount(0.5f) == 0);

		let loop = scope ParticleEmitter();
		loop.Mode = .Continuous;
		loop.SpawnRate = 8.0f;
		loop.StartDelay = 0.5f;
		loop.Duration = 1.0f;
		loop.Looping = true;
		Test.Assert(loop.CalculateSpawnCount(0.5f) == 0);
		Test.Assert(loop.CalculateSpawnCount(1.0f) == 8);
		Test.Assert(loop.CalculateSpawnCount(0.5f) == 4, "into the second cycle with no second wait");

		loop.Reset();
		Test.Assert(loop.Waiting);
		Test.Assert(loop.CalculateSpawnCount(0.25f) == 0);
	}

	/// A system with a start delay has nothing alive until it ends, and a restart waits again. A
	/// prewarm runs as the system's first seconds would, so it spends the delay before anything
	/// else.
	[Test]
	public static void ASystemStaysEmptyUntilItsStartDelayEndsAndPrewarmSpendsIt()
	{
		let system = scope ParticleSystem(1000, 7);
		BuildFountain(system);
		system.Emitter.StartDelay = 0.5f;
		system.Update(0.25f);
		Test.Assert(system.AliveCount == 0);
		system.Update(0.5f);
		Test.Assert(system.AliveCount > 0);

		system.Reset();
		system.Update(0.25f);
		Test.Assert(system.AliveCount == 0);

		let prewarmed = scope ParticleSystem(1000, 7);
		BuildFountain(prewarmed);
		prewarmed.Emitter.StartDelay = 0.5f;
		prewarmed.PrewarmTime = 1.0f;
		prewarmed.Update(0.0f);
		Test.Assert(prewarmed.AliveCount > 0);
		Test.Assert(!prewarmed.Emitter.Waiting);
	}

	[Test]
	public static void TheSameSeedGivesTheSameParticles()
	{
		let a = scope ParticleSystem(1000, 42);
		let b = scope ParticleSystem(1000, 42);
		BuildFountain(a, 200.0f);
		BuildFountain(b, 200.0f);
		for (int i = 0; i < 20; i++)
		{
			a.Update(0.02f);
			b.Update(0.02f);
		}

		Test.Assert(a.AliveCount == b.AliveCount);
		Test.Assert(a.AliveCount > 0);
		for (int32 i = 0; i < a.AliveCount; i++)
		{
			Test.Assert(Near(a.Streams.Positions[i].X, b.Streams.Positions[i].X));
			Test.Assert(Near(a.Streams.Positions[i].Y, b.Streams.Positions[i].Y));
		}
	}

	[Test]
	public static void ResetReplaysFromTheSeed()
	{
		let system = scope ParticleSystem(100, 12345);
		system.AddInitializer<PositionInitializer>().Shape = .Sphere(3.0f);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 16;

		system.Update(0.016f);
		Test.Assert(system.AliveCount == 16);
		let first = system.Streams.Positions[3];

		system.Reset();
		system.Update(0.016f);
		Test.Assert(Near(Length(system.Streams.Positions[3] - first), 0.0f));
	}

	[Test]
	public static void BeyondTheCullDistanceNothingSpawns()
	{
		let system = scope ParticleSystem(1000);
		BuildFountain(system, 100.0f);
		system.LodStartDistance = 10.0f;
		system.LodCullDistance = 20.0f;
		system.Position = .(0, 0, 0);

		system.Update(0.1f, .(100, 0, 0));
		Test.Assert(Near(system.LodRateMultiplier, 0.0f));
		Test.Assert(system.AliveCount == 0);
		Test.Assert(system.IsLodCulled);
	}

	[Test]
	public static void PrewarmPopulatesTheFirstFrame()
	{
		let system = scope ParticleSystem(500);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(10.0f, 10.0f);
		system.Emitter.SpawnRate = 100.0f;
		// A second of simulation before the first visible frame.
		system.PrewarmTime = 1.0f;

		system.Update(0.016f);
		Test.Assert(system.AliveCount > 50);
	}

	[Test]
	public static void ACpuOnlyBehaviourKeepsTheSystemOnTheCpu()
	{
		let system = scope ParticleSystem(4096);
		system.DesiredMode = .Auto;
		system.AddBehavior<GravityBehavior>();
		system.ResolveSimulationMode();
		Test.Assert(system.ResolvedMode == .GPU);

		system.AddBehavior<TurbulenceBehavior>();
		system.ResolveSimulationMode();
		Test.Assert(system.ResolvedMode == .CPU);
	}

	[Test]
	public static void ASmallSystemStaysOnTheCpuWhateverItSupports()
	{
		let system = scope ParticleSystem(64);
		system.DesiredMode = .Auto;
		system.AddBehavior<GravityBehavior>();
		system.ResolveSimulationMode();
		// The dispatch would cost more than the work.
		Test.Assert(system.ResolvedMode == .CPU);
	}

	/// The detail level scaled each step's whole spawn count: 30 a second at 60 steps a second
	/// is 0 or 1 a step, and half of 1 truncated to 0, so a thinned slow emitter spawned nothing.
	[Test]
	public static void ASlowEmitterAtHalfDetailStillSpawnsAtHalfItsRate()
	{
		let system = scope ParticleSystem(1000);
		BuildFountain(system, 30.0f);
		system.LodStartDistance = 10.0f;
		system.LodCullDistance = 30.0f;
		for (int i < 60) // one second, the camera halfway through the fade
			system.Update(1.0f / 60.0f, .(20.0f, 0.0f, 0.0f));
		// Halfway through the fade (with the minimum rate's floor, a little over a half).
		let scale = system.LodRateMultiplier;
		Test.Assert((scale > 0.4f) && (scale < 0.7f), scope $"scale {scale}");
		let expected = 30.0f * scale; // a second at the thinned rate
		let alive = (float)system.AliveCount;
		Test.Assert((alive >= expected - 2.0f) && (alive <= expected + 2.0f), scope $"{alive} alive, {expected} expected");
	}

	/// The last position started at the origin: an emitter placed far away read the whole
	/// distance as one step's motion, and its first particles flew off at it.
	[Test]
	public static void TheFirstStepInheritsNoVelocityFromTheEmittersPlace()
	{
		let system = scope ParticleSystem(100);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(1.0f, 1.0f);
		let velocity = system.AddInitializer<VelocityInitializer>();
		velocity.BaseVelocity = .(0, 0, 0);
		velocity.VelocityInheritance = 1.0f;
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 4;
		system.Position = .(500.0f, 0.0f, 0.0f);
		system.Update(1.0f / 60.0f);
		Test.Assert(system.AliveCount == 4);
		let speed = Length(system.Streams.Velocities[0]);
		Test.Assert(speed < 0.01f, scope $"first particle at {speed} m/s");
	}
}
