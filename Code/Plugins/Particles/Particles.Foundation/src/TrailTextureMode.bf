using System;

namespace Particles;

/// How a trail ribbon lays its texture along its length (across it, the texture's top to bottom
/// either way).
[Reflect(.StaticFields)] // its cases, by name, for a row to offer
enum TrailTextureMode : uint8
{
	/// The texture's centre column along the whole ribbon: a soft dot's opaque middle.
	case Column;
	/// The texture's width laid along the ribbon, newest end to oldest: a streak.
	case Stretch;
}
