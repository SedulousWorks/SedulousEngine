using System;
using Sedulous.Core;

namespace Sedulous.Materials;

/// How a distorting draw moves the picture behind it: shared by every kind of draw that can
/// distort, which carries it into its instance data.
struct Distortion
{
	public DistortionShape Shape = .Texture;
	/// How far the picture behind appears to move, in world units measured on the surface, at the
	/// shape's strongest. A game animates it; negative pulls the other way.
	public float Strength = 0.1f;
	/// Texture coordinates per second the offset map slides by, so a flow map flows.
	public Float2 Scroll = .(0.0f, 0.0f);
	/// The ring's centre line, from the centre (0) to the edge (1) of the surface.
	public float Radius = 0.5f;
	/// The ring's width either side of its centre line, in the same units.
	public float Width = 0.25f;

	public this() {}

	/// How far the offset map has slid after `seconds`, kept within one repeat so the precision
	/// does not wear away as time grows.
	public Float2 SlidAt(float seconds)
	{
		let x = Scroll.X * seconds;
		let y = Scroll.Y * seconds;
		return .(x - Math.Floor(x), y - Math.Floor(y));
	}
}
