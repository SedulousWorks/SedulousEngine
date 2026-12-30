using System;
using Sedulous.Core;

namespace Sedulous.VG;

/// A colour filter on a layer: each colour channel becomes a weighted sum of the three plus an
/// offset, `Rows[c] = (r, g, b, offset)`, on the colour before premultiplication. Every colour
/// function of CSS's `filter` is one (Filter Effects 1 defines them as feColorMatrix and
/// feComponentTransfer); opacity() is not, being the layer's opacity. A chain is one matrix, the
/// product of its steps: the value a step pushes past 0 or 1 is clamped only at the end, where a
/// browser clamps after each step.
struct VGColorMatrix : IEquatable<VGColorMatrix>
{
	public float[3][4] Rows = .(.(1.0f, 0.0f, 0.0f, 0.0f), .(0.0f, 1.0f, 0.0f, 0.0f), .(0.0f, 0.0f, 1.0f, 0.0f));

	/// The identity: the colour unchanged.
	public this() {}

	public static readonly VGColorMatrix Identity = .();

	public bool Equals(VGColorMatrix other)
	{
		for (int r < 3)
			for (int c < 4)
				if (Rows[r][c] != other.Rows[r][c])
					return false;
		return true;
	}

	public static bool operator==(VGColorMatrix a, VGColorMatrix b) => a.Equals(b);

	public bool IsIdentity => Equals(VGColorMatrix());

	/// `color` through the matrix, clamped, as vg_color.ps does to an unpremultiplied pixel.
	public Color Apply(Color color)
	{
		float Row(int r) => Clamp(Rows[r][0] * color.R + Rows[r][1] * color.G + Rows[r][2] * color.B + Rows[r][3], 0.0f, 1.0f);
		return .(Row(0), Row(1), Row(2), color.A);
	}

	/// This step, then `next`: next's matrix times this one.
	public VGColorMatrix Then(VGColorMatrix next)
	{
		var result = VGColorMatrix();
		for (int r < 3)
		{
			for (int c < 3)
				result.Rows[r][c] = next.Rows[r][0] * Rows[0][c] + next.Rows[r][1] * Rows[1][c] + next.Rows[r][2] * Rows[2][c];
			result.Rows[r][3] = next.Rows[r][0] * Rows[0][3] + next.Rows[r][1] * Rows[1][3] + next.Rows[r][2] * Rows[2][3] + next.Rows[r][3];
		}
		return result;
	}

	/// The matrix with these channel weights, one row an output channel, and the same offset on each.
	public static VGColorMatrix FromRows(float[3][3] weights, float offset = 0.0f)
	{
		var result = VGColorMatrix();
		for (int r < 3)
		{
			for (int c < 3)
				result.Rows[r][c] = weights[r][c];
			result.Rows[r][3] = offset;
		}
		return result;
	}

	/// The same slope and offset on every channel (feComponentTransfer's linear function).
	public static VGColorMatrix Linear(float slope, float offset)
	{
		var result = VGColorMatrix();
		for (int r < 3)
		{
			result.Rows[r][r] = slope;
			result.Rows[r][3] = offset;
		}
		return result;
	}

	/// saturate(): 0 grey, 1 unchanged, above 1 more vivid.
	public static VGColorMatrix Saturate(float s)
	{
		float[3][3] weights = .(
			.(0.213f + 0.787f * s, 0.715f - 0.715f * s, 0.072f - 0.072f * s),
			.(0.213f - 0.213f * s, 0.715f + 0.285f * s, 0.072f - 0.072f * s),
			.(0.213f - 0.213f * s, 0.715f - 0.715f * s, 0.072f + 0.928f * s));
		return FromRows(weights);
	}

	/// grayscale(): 0 unchanged, 1 grey.
	public static VGColorMatrix Grayscale(float amount)
	{
		let a = 1.0f - Clamp(amount, 0.0f, 1.0f);
		float[3][3] weights = .(
			.(0.2126f + 0.7874f * a, 0.7152f - 0.7152f * a, 0.0722f - 0.0722f * a),
			.(0.2126f - 0.2126f * a, 0.7152f + 0.2848f * a, 0.0722f - 0.0722f * a),
			.(0.2126f - 0.2126f * a, 0.7152f - 0.7152f * a, 0.0722f + 0.9278f * a));
		return FromRows(weights);
	}

	/// sepia(): 0 unchanged, 1 sepia.
	public static VGColorMatrix Sepia(float amount)
	{
		let a = 1.0f - Clamp(amount, 0.0f, 1.0f);
		float[3][3] weights = .(
			.(0.393f + 0.607f * a, 0.769f - 0.769f * a, 0.189f - 0.189f * a),
			.(0.349f - 0.349f * a, 0.686f + 0.314f * a, 0.168f - 0.168f * a),
			.(0.272f - 0.272f * a, 0.534f - 0.534f * a, 0.131f + 0.869f * a));
		return FromRows(weights);
	}

	/// hue-rotate(), in degrees.
	public static VGColorMatrix HueRotate(float degrees)
	{
		let radians = degrees * DegToRad;
		let c = Cos(radians);
		let s = Sin(radians);
		float[3][3] weights = .(
			.(0.213f + c * 0.787f - s * 0.213f, 0.715f - c * 0.715f - s * 0.715f, 0.072f - c * 0.072f + s * 0.928f),
			.(0.213f - c * 0.213f + s * 0.143f, 0.715f + c * 0.285f + s * 0.140f, 0.072f - c * 0.072f - s * 0.283f),
			.(0.213f - c * 0.213f - s * 0.787f, 0.715f - c * 0.715f + s * 0.715f, 0.072f + c * 0.928f + s * 0.072f));
		return FromRows(weights);
	}

	/// invert(): 0 unchanged, 1 inverted.
	public static VGColorMatrix Invert(float amount)
	{
		let a = Clamp(amount, 0.0f, 1.0f);
		return Linear(1.0f - 2.0f * a, a);
	}

	/// brightness(): a factor on the colour.
	public static VGColorMatrix Brightness(float amount) => Linear(Max(0.0f, amount), 0.0f);

	/// contrast(): 0 mid grey, 1 unchanged.
	public static VGColorMatrix Contrast(float amount)
	{
		let c = Max(0.0f, amount);
		return Linear(c, 0.5f - 0.5f * c);
	}
}
