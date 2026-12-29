using Sedulous.Materials;
using Sedulous.RHI;

namespace Particles;

/// A batched ribbon for one system: a borrowed triangle list the manager's scratch owns for
/// the frame.
class ParticleTrailRenderData : ParticleRenderDataBase
{
	public TrailVertex* Vertices = null;
	public uint32 VertexCount = 0;
	public TextureViewHandle Texture = .Invalid;
	public ParticleBlendMode Blend = .Alpha;
	/// How a Distortion blend ribbon moves the picture behind it: its texture as an offset map.
	public Distortion Distortion = .();

	public this()
	{
		ParticleKind = 1;
	}
}
