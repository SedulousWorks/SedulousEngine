using System;
using Sedulous.Core;

namespace Particles;

/// A distorting ribbon's settings, one per draw, read through the draw's second vertex stream at
/// the instance rate of its single instance: what particletrail_distortion.vs.hlsl takes at
/// TEXCOORD3.
[CRepr]
struct TrailDistortion
{
	public float Strength = 0.0f;
	/// How far the offset map has slid, kept within one repeat.
	public Float2 Slid = .(0.0f, 0.0f);
	public float Pad0 = 0.0f;

	public this() {}
}
