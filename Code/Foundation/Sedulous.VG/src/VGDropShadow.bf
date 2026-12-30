using System;
using Sedulous.Core;

namespace Sedulous.VG;

/// A layer's drop shadow (CSS's `drop-shadow()`): a copy of what the layer drew, blurred by a
/// Gaussian of `Blur` (a sigma, device pixels), every pixel `Color` at the layer's alpha, and drawn
/// `Offset` away (device pixels) under the layer. None when the colour is transparent.
struct VGDropShadow : IEquatable<VGDropShadow>
{
	public Float2 Offset = .Zero;
	public float Blur = 0.0f;
	public Color Color = .(0.0f, 0.0f, 0.0f, 0.0f);

	public this() {}

	public this(Float2 offset, float blur, Color color)
	{
		Offset = offset;
		Blur = blur;
		Color = color;
	}

	public bool IsNone => Color.A <= 0.0f;

	public bool Equals(VGDropShadow other) => this == other;

	[Commutable]
	public static bool operator==(VGDropShadow a, VGDropShadow b) =>
		(a.Offset == b.Offset) && (a.Blur == b.Blur) && (a.Color == b.Color);
}
