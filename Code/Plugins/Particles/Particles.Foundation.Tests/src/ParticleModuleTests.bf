using System;
using Sedulous.Core;

namespace Particles.Tests;

/// The behaviours, run directly against a container so the effect around them is not part of
/// what is being tested.
class ParticleModuleTests
{
	private static bool Near(float a, float b, float epsilon = 0.001f) => Abs(a - b) <= epsilon;

	/// One live particle, halfway through its life, with velocity and colour allocated.
	private static ParticleStreamContainer OneMidLifeParticle()
	{
		let streams = new ParticleStreamContainer(8);
		streams.EnsureStream(.Velocity, .Float3);
		streams.EnsureStream(.Color, .Float4);
		streams.AliveCount = 1;
		streams.Velocities[0] = .(0, 0, 0);
		streams.Colors[0] = .(1, 1, 1, 1);
		streams.Ages[0] = 0.5f;
		streams.Lifetimes[0] = 1.0f;
		return streams;
	}

	private static ParticleUpdateContext Context(ref Sedulous.Core.Random rng, float deltaTime)
	{
		var context = ParticleUpdateContext();
		context.DeltaTime = deltaTime;
		context.Rng = &rng;
		return context;
	}

	[Test]
	public static void GravityPullsVelocityDown()
	{
		let streams = scope:: ParticleStreamContainer(8);
		streams.EnsureStream(.Velocity, .Float3);
		streams.AliveCount = 1;
		streams.Velocities[0] = .(0, 0, 0);

		var rng = Sedulous.Core.Random(1);
		var context = Context(ref rng, 0.5f);
		let gravity = scope GravityBehavior();
		gravity.Update(streams, ref context);
		Test.Assert(streams.Velocities[0].Y < 0.0f);
	}

	[Test]
	public static void DragCannotReverseAParticle()
	{
		let streams = scope ParticleStreamContainer(8);
		streams.EnsureStream(.Velocity, .Float3);
		streams.AliveCount = 1;
		streams.Velocities[0] = .(10, 0, 0);

		var rng = Sedulous.Core.Random(1);
		// A drag and a step whose product is far past one: the factor floors at nothing
		// rather than going negative.
		var context = Context(ref rng, 1.0f);
		let drag = scope DragBehavior();
		drag.Drag = 5.0f;
		drag.Update(streams, ref context);
		Test.Assert(Near(streams.Velocities[0].X, 0.0f));
	}

	/// The alpha curve scales the alpha it is given, at the particle's life ratio, and leaves the
	/// hue. (The system gives it the start colour each step: the case after this.)
	[Test]
	public static void AlphaOverLifetimeScalesTheAlphaItIsGiven()
	{
		let streams = OneMidLifeParticle();
		defer delete streams;
		streams.Colors[0] = .(0.2f, 0.4f, 0.6f, 0.8f);

		var rng = Sedulous.Core.Random(1);
		var context = Context(ref rng, 0.016f);
		let alpha = scope AlphaOverLifetimeBehavior();
		alpha.Curve = ParticleCurveFloat.Linear(1.0f, 0.0f); // a half at mid life

		alpha.Update(streams, ref context);
		Test.Assert(Near(streams.Colors[0].W, 0.4f));
		Test.Assert(Near(streams.Colors[0].X, 0.2f));
	}

	/// With RandomStart each particle draws its own start at birth, in [0, 1); without it the
	/// system keeps no start stream at all.
	[Test]
	public static void WithARandomStartEachParticleIsBornWithAStartOfItsOwn()
	{
		let system = scope ParticleSystem(64);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(5.0f, 5.0f);
		system.Flipbook.Enabled = true;
		system.Flipbook.Columns = 4;
		system.Flipbook.Rows = 4;
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 32;
		system.Update(0.0f);
		Test.Assert(system.Streams.FlipbookStarts == null);

		system.Reset();
		system.Flipbook.RandomStart = true;
		system.Update(0.0f);
		Test.Assert(system.AliveCount == 32);
		let starts = system.Streams.FlipbookStarts;
		Test.Assert(starts != null);
		float lowest = 1.0f;
		float highest = 0.0f;
		for (int32 i < 32)
		{
			Test.Assert((starts[i] >= 0.0f) && (starts[i] < 1.0f));
			lowest = Math.Min(lowest, starts[i]);
			highest = Math.Max(highest, starts[i]);
		}
		Test.Assert(highest - lowest > 0.25f, "spread, not one value");
	}

	/// The lifetime curves scale each particle's start colour, its random tint included, and do
	/// not compound however many steps run: a start of (0.5, 1, 1, 0.8) under a colour curve of
	/// (1, 0.5, 1, 1) and an alpha curve of a half reads (0.5, 0.5, 1, 0.4) step after step.
	[Test]
	public static void LifetimeColourCurvesScaleTheStartColourWithoutCompounding()
	{
		let system = scope ParticleSystem(8);
		system.AddInitializer<LifetimeInitializer>().Lifetime = .(100.0f, 100.0f);
		system.AddInitializer<ColorInitializer>().Color = .Constant(.(0.5f, 1.0f, 1.0f, 0.8f));
		system.AddBehavior<AlphaOverLifetimeBehavior>().Curve = .Constant(0.5f);
		system.AddBehavior<ColorOverLifetimeBehavior>().Curve = .Constant(.(1.0f, 0.5f, 1.0f, 1.0f));
		system.Emitter.Mode = .Burst;
		system.Emitter.BurstCount = 1;

		for (int32 step < 5)
		{
			system.Update(0.0625f);
			Test.Assert(system.AliveCount == 1);
			let c = system.Streams.Colors[0];
			Test.Assert(Near(c.X, 0.5f) && Near(c.Y, 0.5f) && Near(c.Z, 1.0f) && Near(c.W, 0.4f),
				scope $"step {step}: {c.X} {c.Y} {c.Z} {c.W}");
		}
	}

	[Test]
	public static void AnInactiveCurveLeavesTheStreamAlone()
	{
		let streams = OneMidLifeParticle();
		defer delete streams;

		var rng = Sedulous.Core.Random(1);
		var context = Context(ref rng, 0.016f);
		let color = scope ColorOverLifetimeBehavior();
		color.Update(streams, ref context);
		Test.Assert(Near(streams.Colors[0].X, 1.0f));
		Test.Assert(Near(streams.Colors[0].W, 1.0f));
	}

	[Test]
	public static void RotationStillTurnsWithoutACurve()
	{
		let streams = scope ParticleStreamContainer(8);
		streams.EnsureStream(.Rotation, .Float);
		streams.EnsureStream(.RotationSpeed, .Float);
		streams.AliveCount = 1;
		streams.Rotations[0] = 0.0f;
		streams.RotationSpeeds[0] = 2.0f;
		streams.Ages[0] = 0.0f;
		streams.Lifetimes[0] = 1.0f;

		var rng = Sedulous.Core.Random(1);
		var context = Context(ref rng, 0.5f);
		let rotation = scope RotationOverLifetimeBehavior();
		// No curve: the rate applies unscaled, because this behaviour is what integrates
		// rotation at all.
		rotation.Update(streams, ref context);
		Test.Assert(Near(streams.Rotations[0], 1.0f));
	}

	[Test]
	public static void SpeedOverLifetimeMeasuresAgainstTheStartVelocity()
	{
		let streams = scope ParticleStreamContainer(8);
		streams.EnsureStream(.Velocity, .Float3);
		streams.EnsureStream(.StartVelocity, .Float3);
		streams.AliveCount = 1;
		streams.Velocities[0] = .(4, 0, 0);
		streams.StartVelocities[0] = .(10, 0, 0);
		streams.Ages[0] = 1.0f;
		streams.Lifetimes[0] = 1.0f;

		var rng = Sedulous.Core.Random(1);
		var context = Context(ref rng, 0.016f);
		let speed = scope SpeedOverLifetimeBehavior();
		speed.Curve = ParticleCurveFloat.Constant(0.5f);
		speed.Update(streams, ref context);
		// Half of TEN, the start speed, not half of four.
		Test.Assert(Near(streams.Velocities[0].X, 5.0f));
	}

	[Test]
	public static void AnAttractorIgnoresAParticleSittingOnIt()
	{
		let streams = scope ParticleStreamContainer(8);
		streams.EnsureStream(.Velocity, .Float3);
		streams.AliveCount = 1;
		streams.Positions[0] = .(0, 0, 0);
		streams.Velocities[0] = .(0, 0, 0);

		var rng = Sedulous.Core.Random(1);
		var context = Context(ref rng, 0.5f);
		let attractor = scope AttractorBehavior();
		attractor.Position = .(0, 0, 0);
		attractor.Update(streams, ref context);
		// No direction to pull along, so nothing happens rather than a division by nothing.
		Test.Assert(Near(Length(streams.Velocities[0]), 0.0f));
	}
}
