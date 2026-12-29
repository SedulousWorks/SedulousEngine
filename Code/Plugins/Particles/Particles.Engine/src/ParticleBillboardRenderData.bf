using Sedulous.Materials;
using Sedulous.RHI;

namespace Particles;

/// A BATCH: one item per system, texture and blend, carrying a borrowed run of packed
/// instances.
///
/// This is the difference from the sprite path, which emits one item per sprite. A particle
/// count would flood the draw list's sort otherwise, so the renderer takes the batch and emits
/// one instanced draw from it.
///
/// The instances are BORROWED and valid for the frame; the component manager's scratch owns
/// them. It rides the Transparent category, or the Distortion one when it distorts.
class ParticleBillboardRenderData : ParticleRenderDataBase
{
	public ParticleBillboardInstance* Instances = null;
	public uint32 Count = 0;
	public TextureViewHandle Texture = .Invalid;
	/// Selects the renderer's blend pipeline.
	public ParticleBlendMode Blend = .Alpha;
	/// How a Distortion blend system moves the picture behind it.
	public Distortion Distortion = .();
}
