using Sedulous.Core;
using Sedulous.Core.Serialization;

namespace Particles;

/// Scales a particle's start colour by a gradient sampled at its normalised lifetime: a white
/// gradient keeps the colour it was born with, and its random start tint lasts its life.
[DisplayName("Color over Lifetime")]
[Serializable]
[Scriptable(.AllPublic)]
class ColorOverLifetimeBehavior : ParticleBehavior
{
	public ParticleCurveColor Curve = .();

	public override BehaviorSupport Support => .Both;

	public override void DeclareStreams(ParticleStreamContainer streams)
	{
		streams.EnsureStream(.Color, .Float4);
		streams.EnsureStream(.StartColor, .Float4);
	}

	public override void Update(ParticleStreamContainer streams, ref ParticleUpdateContext context)
	{
		// An empty curve leaves the particle whatever colour it was initialised with, rather
		// than driving everything to the curve's nothing.
		if (!Curve.IsActive)
			return;

		let colors = streams.Colors;
		if (colors == null)
			return;

		// Multiplied into what the system set back to the start colour this step, so it does not
		// compound and an alpha curve beside it multiplies as well, in either order.
		for (int32 i = 0; i < streams.AliveCount; i++)
		{
			let scale = Curve.Evaluate(streams.GetLifeRatio(i));
			let own = colors[i];
			colors[i] = .(own.X * scale.X, own.Y * scale.Y, own.Z * scale.Z, own.W * scale.W);
		}
	}
}
