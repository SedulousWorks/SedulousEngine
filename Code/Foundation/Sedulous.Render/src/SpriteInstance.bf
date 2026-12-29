using System;
using Sedulous.Core;

namespace Sedulous.Render;

/// One sprite's instance record (144 bytes). The vertex layout reads it as nine float4s at
/// locations nought to eight; sprite.vs.hlsl names each attribute for the fields it carries, so
/// their offsets are the shader's contract.
[CRepr]
struct SpriteInstance
{
	/// The world centre.
	public Float3 Position = .(0, 0, 0);
	public float Width = 1.0f;
	public float Height = 1.0f;
	/// The orientation mode's ordinal, as a float (the shader rounds it).
	public float Orientation = 0.0f;
	/// The quad's centre from Position, along its right and up, in world units.
	public Float2 Offset = .(0, 0);
	public Float4 Tint = .(1, 1, 1, 1);
	/// The atlas sub rectangle, as an origin and an extent.
	public Float4 UvRect = .(0, 0, 1, 1);
	/// The oriented case's own right and up axes.
	public Float3 AxisRight = .(1, 0, 0);
	public float Pad2 = 0.0f;
	public Float3 AxisUp = .(0, 1, 0);
	public float Pad3 = 0.0f;
	/// One when the sheet holds the frame turned a quarter clockwise, else nought.
	public float UvRotated = 0.0f;
	/// The quad's turn about its normal, in radians, counter clockwise as seen from the front.
	public float Roll = 0.0f;
	public float Pad5 = 0.0f;
	public float Pad6 = 0.0f;
	/// A distorting sprite's shape (its ordinal, as a float), its strength in world units, and
	/// how far its offset map has slid, in texture coordinates.
	public float DistortionShape = 0.0f;
	public float DistortionStrength = 0.0f;
	public Float2 DistortionScroll = .(0, 0);
	/// A ring's centre line and width, from the centre (0) to the edge (1).
	public float DistortionRadius = 0.0f;
	public float DistortionWidth = 0.0f;
	public float Pad7 = 0.0f;
	public float Pad8 = 0.0f;

	public this() {}
}
