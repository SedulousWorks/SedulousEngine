using System;
using Sedulous.Core;

namespace Sedulous.Render;

/// What the distortion apply pushes, mirroring distortion_apply.ps.hlsl's DistortionApplyPush:
/// the view's rectangle of the images, in texture coordinates, which a bent sample is kept
/// inside so a split screen view never reads its neighbour's picture.
[CRepr]
struct DistortionApplyPush
{
	public Float2 ViewportMin = .(0, 0);
	public Float2 ViewportMax = .(1, 1);

	public this() {}
}
