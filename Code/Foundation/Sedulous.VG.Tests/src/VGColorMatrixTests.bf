using System;
using Sedulous.Core;
using Sedulous.VG;

namespace Sedulous.VG.Tests;

/// The CSS Filter Effects matrices: each function at its identity amount changes nothing, at its
/// full amount gives the spec's colour, and a chain is the product of its steps in order.
class VGColorMatrixTests
{
	private static bool Near(float a, float b, float epsilon = 0.0001f) => Abs(a - b) <= epsilon;

	private static void Same(VGColorMatrix a, VGColorMatrix b)
	{
		for (int r < 3)
			for (int c < 4)
				Test.Assert(Near(a.Rows[r][c], b.Rows[r][c], 1e-5f), scope $"row {r} column {c}: {a.Rows[r][c]} against {b.Rows[r][c]}");
	}

	/// A colour through a matrix, as vg_color.ps applies it before its clamp.
	private static Color Apply(VGColorMatrix m, Color c)
	{
		float Row(int r) => m.Rows[r][0] * c.R + m.Rows[r][1] * c.G + m.Rows[r][2] * c.B + m.Rows[r][3];
		return .(Row(0), Row(1), Row(2), c.A);
	}

	[Test]
	public static void EachFunctionAtItsIdentityAmountChangesNothing()
	{
		Same(VGColorMatrix.Saturate(1.0f), .());
		Same(VGColorMatrix.Grayscale(0.0f), .());
		Same(VGColorMatrix.Sepia(0.0f), .());
		Same(VGColorMatrix.HueRotate(0.0f), .());
		Same(VGColorMatrix.HueRotate(360.0f), .());
		Same(VGColorMatrix.Invert(0.0f), .());
		Same(VGColorMatrix.Brightness(1.0f), .());
		Same(VGColorMatrix.Contrast(1.0f), .());
		Test.Assert(VGColorMatrix().IsIdentity);
		Test.Assert(!VGColorMatrix.Grayscale(1.0f).IsIdentity);
	}

	[Test]
	public static void EachFunctionAtItsFullAmountGivesTheSpecsColour()
	{
		let red = Color(1.0f, 0.0f, 0.0f, 1.0f);
		let grey = Apply(VGColorMatrix.Grayscale(1.0f), red);
		Test.Assert(Near(grey.R, 0.2126f) && Near(grey.G, 0.2126f) && Near(grey.B, 0.2126f));
		let sepia = Apply(VGColorMatrix.Sepia(1.0f), red);
		Test.Assert(Near(sepia.R, 0.393f) && Near(sepia.G, 0.349f) && Near(sepia.B, 0.272f));
		let inverted = Apply(VGColorMatrix.Invert(1.0f), red);
		Test.Assert(Near(inverted.R, 0.0f) && Near(inverted.G, 1.0f));
		let flat = Apply(VGColorMatrix.Contrast(0.0f), red);
		Test.Assert(Near(flat.R, 0.5f) && Near(flat.B, 0.5f));
		// Over 100% amounts are clamped, as CSS clamps them.
		Same(VGColorMatrix.Grayscale(3.0f), VGColorMatrix.Grayscale(1.0f));
	}

	/// brightness(0.5) then invert: half, then flipped; the other order is not the same.
	[Test]
	public static void AChainIsTheProductOfItsStepsInOrder()
	{
		let white = Color(1.0f, 1.0f, 1.0f, 1.0f);
		let chain = VGColorMatrix.Brightness(0.5f).Then(VGColorMatrix.Invert(1.0f));
		Test.Assert(Near(Apply(chain, white).R, 0.5f));
		Test.Assert(Near(Apply(VGColorMatrix.Invert(1.0f).Then(VGColorMatrix.Brightness(0.5f)), white).R, 0.0f));
	}
}
