using System;

namespace Particles;

[Reflect(.StaticFields)] // its cases, by name, for a row to offer
enum ParticleBlendMode : uint8
{
	case Alpha;
	case Additive;
	case Premultiplied;
	case Multiply;
	/// Draws no colour: it moves the picture behind it, as the system's distortion settings say,
	/// faded by each particle's alpha.
	case Distortion;
}
