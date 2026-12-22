using System;
using Sedulous.Core;

namespace Sedulous.Core;

/// An origin and a direction.
[CRepr]
[Scriptable(.AllPublic)]
struct Ray
{
	public Float3 Origin;
	public Float3 Direction;

	[Inline]
	public this() { Origin = default; Direction = default; }
	[Inline]
	public this(Float3 origin, Float3 direction)
	{
		this.Origin = origin; this.Direction = direction;
	}

	/// The point `distance` along the ray (a world distance when `Direction` is unit length).
	[Scriptable]
	public Float3 PointAt(float distance) => Origin + Direction * distance;

	public Ray Interpolate(Ray target, float t) =>
		.(Lerp(Origin, target.Origin, t), Lerp(Direction, target.Direction, t));
}
