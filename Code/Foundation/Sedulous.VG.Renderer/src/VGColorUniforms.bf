using System;

namespace Sedulous.VG.Renderer;

/// A layer's colour filter pass's uniforms (vg_color.ps's VGColor), in a VGUniforms sized slot:
/// VGColorMatrix's rows, then the canvas's blend space.
[CRepr]
struct VGColorUniforms
{
	/// Each output channel's weights on r, g, b, then its offset.
	public float[4] Red = .(0.0f, 0.0f, 0.0f, 0.0f);
	public float[4] Green = .(0.0f, 0.0f, 0.0f, 0.0f);
	public float[4] Blue = .(0.0f, 0.0f, 0.0f, 0.0f);
	/// 1: the target holds encoded values.
	public float BlendSpace = 0.0f;
	/// Its own field: WGSL would not place a float3 here.
	public float Pad = 0.0f;
	public float[2] Unused = .(0.0f, 0.0f);

	public this() {}
}
