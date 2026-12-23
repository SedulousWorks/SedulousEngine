using Sedulous.Core;
using Sedulous.Core.Serialization;

namespace Particles;

/// Drives ONLY alpha from a curve, leaving the hue to whatever set it.
[DisplayName("Alpha over Lifetime")]
[Serializable]
[Scriptable(.AllPublic)]
class AlphaOverLifetimeBehavior : ParticleBehavior
{
	public ParticleCurveFloat Curve = .();

	public override BehaviorSupport Support => .Both;

	public override void DeclareStreams(ParticleStreamContainer streams)
	{
		streams.EnsureStream(.Color, .Float4);
		streams.EnsureStream(.StartColor, .Float4);
	}

	public override void Update(ParticleStreamContainer streams, ref ParticleUpdateContext context)
	{
		if (!Curve.IsActive)
			return;

		let colors = streams.Colors;
		if (colors == null)
			return;

		// Multiplied into what the system set back to the start colour this step, which is what
		// keeps it from compounding frame on frame.
		for (int32 i = 0; i < streams.AliveCount; i++)
			colors[i].W *= Curve.Evaluate(streams.GetLifeRatio(i));
	}
}
