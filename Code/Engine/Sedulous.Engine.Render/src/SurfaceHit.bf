using System;
using Sedulous.Core;
using Sedulous.Scene;

namespace Sedulous.Engine.Render;

/// What scene.Render.Pick found under a point: the entity whose drawn surface the view ray met
/// first, how far along the ray, where and facing which way. It travels by value; the entity is
/// a handle, so one kept past its entity's end reads as gone.
[Scriptable(.AllPublic)]
struct SurfaceHit
{
	public bool Hit = false;
	/// The entity the ray met, or Invalid on a miss.
	public EntityHandle Entity = .Invalid;
	/// World units along the ray; -1 on a miss.
	public float Distance = -1.0f;
	public Float3 Position = .(0, 0, 0);
	public Float3 Normal = .(0, 0, 0);

	public this() {}
}
