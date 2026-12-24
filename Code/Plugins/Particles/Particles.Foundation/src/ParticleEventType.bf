using System;

namespace Particles;

/// When a sub emitter fires.
[Reflect(.StaticFields)] // its cases, by name, for a row to offer
enum ParticleEventType : uint8
{
	case OnBirth;
	case OnDeath;
	/// Every so many seconds of each particle's life (SubEmitterLink.Every).
	case Interval;
	/// Every so far each particle travels (SubEmitterLink.Every): sparks along a path.
	case Distance;
}
