using Sedulous.Core;
using Sedulous.Materials;
using Sedulous.RHI;

namespace Sedulous.Render;

/// One textured billboard quad.
///
/// Drawn by the sprite renderer, which SHARES the blended forward pass with transparent
/// meshes so the two interleave by depth rather than one being drawn wholly over the other.
/// Its world position is the base's centre, and the texture is borrowed.
class SpriteRenderData : RenderData
{
	/// In world units.
	public Float2 Size = .(1.0f, 1.0f);
	/// The quad's centre from the world centre, along its right and up.
	public Float2 Offset = .(0.0f, 0.0f);
	/// The sub rectangle of an atlas, as an origin and an extent.
	public Float4 UvRect = .(0.0f, 0.0f, 1.0f, 1.0f);
	/// The sheet holds the picture turned a quarter clockwise.
	public bool UvRotated = false;
	public Color Tint = .(1.0f, 1.0f, 1.0f, 1.0f);

	/// Nought faces the camera, one turns about the world's up axis, two lies in the world's
	/// horizontal plane, and three takes the axes below.
	public uint32 Orientation = 0;
	/// A turn about the quad's normal, in radians, counter clockwise as seen from the front,
	/// applied after the orientation sets the quad's right and up.
	public float Roll = 0.0f;
	/// False composites over, true adds.
	public bool Additive = false;
	/// How a sprite in the Distortion category moves the picture behind it; that category draws
	/// offsets into the view's distortion image and no colour.
	public Distortion Distortion = .();
	/// For the world space UI category: drawn after tone mapping, colours intact.
	public bool PostTonemap = false;

	/// The oriented case's own axes.
	public Float3 AxisRight = .(1.0f, 0.0f, 0.0f);
	public Float3 AxisUp = .(0.0f, 1.0f, 0.0f);

	public TextureViewHandle Texture = .Invalid;
	/// The texture's own sampler, as its asset sets it up (nearest for pixel art). Invalid, for a
	/// raw view with none, samples with the renderer's linear one.
	public SamplerHandle Sampler = .Invalid;
}
