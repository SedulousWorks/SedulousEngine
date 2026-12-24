using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;

namespace Particles;

/// A system's sub-emitter: on its particles' births or deaths, every so often while they live or
/// every so far they travel, it spawns into another system of the effect (a spark that leaves
/// smoke, a shell that bursts, a bolt that sheds sparks).
[Reflect(.Type | .NonStaticFields | .DefaultConstructor)]
[DisplayName("Sub-emitter")]
struct SubEmitterLink
{
	[Description("When this system's particles spawn it: born, dying, every so long, or every so far")]
	public ParticleEventType Trigger = .OnDeath;
	/// Seconds between spawns for Interval, world units travelled for Distance.
	[Description("Seconds between spawns, or how far a particle travels between them"), Range(0.01f, 100, 0.01f), VisibleWhen("Trigger=2,3")]
	public float Every = 0.1f;
	/// Which system of the effect to spawn into. Minus one is a link that does nothing.
	[DisplayName("Into"), Description("The system it spawns into (with Emits off, that system shows only what is spawned)")]
	public int32 ChildSystemIndex = -1;
	[Range(1, 1000, 1)]
	public int32 SpawnCount = 1;
	/// The chance of firing at all, so a link can be sparse rather than every particle.
	[Description("The chance it spawns at all, for each particle"), Range(0, 1, 0.01f)]
	public float Probability = 1.0f;

	[Description("Where the particle was; off, where the child system emits")]
	public bool InheritPosition = true;
	[VisibleWhen("InheritPosition")]
	public bool InheritVelocity = false;
	/// How much of the parent's velocity is carried over, since a child rarely wants all of
	/// it: smoke off a spark drifts rather than flying.
	[DisplayName("Of Its Velocity"), Range(0, 1, 0.01f), VisibleWhen("InheritVelocity")]
	public float VelocityInheritFactor = 0.5f;
	[VisibleWhen("InheritPosition")]
	public bool InheritColor = false;

	public this() {}

	/// Whether it fires while a particle lives rather than once at a birth or a death.
	public bool IsTimed => (Trigger == .Interval) || (Trigger == .Distance);

	public static SubEmitterLink Default() => .();

	/// In the effect's `layout` (ParticleEffectSerialization.cLayout): Every from 8 (older links
	/// fire only at births and deaths).
	public void Serialize(ISerializer ar, uint32 layout = ParticleEffectSerialization.cLayout) mut
	{
		ar.Key("trigger");
		SerializeEnum(ar, ref Trigger);
		SerializeValue(ar, "childSystemIndex", ref ChildSystemIndex);
		SerializeValue(ar, "spawnCount", ref SpawnCount);
		SerializeValue(ar, "probability", ref Probability);
		SerializeValue(ar, "inheritPosition", ref InheritPosition);
		SerializeValue(ar, "inheritVelocity", ref InheritVelocity);
		SerializeValue(ar, "velocityInheritFactor", ref VelocityInheritFactor);
		SerializeValue(ar, "inheritColor", ref InheritColor);
		if (layout >= 8)
			SerializeValue(ar, "every", ref Every);
	}
}
