using System;

namespace Particles.Tests;

/// The billboard instance's layout is particle_common.hlsli's contract: the vertex layout reads
/// it as seven float4s, and the shader unpacks each into the fields named here, so every offset is
/// fixed. The view block is checked against the compiled shader in Integration.ShaderBlocks.
class ParticleBillboardLayoutTests
{
	[Test]
	public static void TheBillboardInstanceKeepsTheShadersOffsets()
	{
		Test.Assert(sizeof(ParticleBillboardInstance) == 112);
		Test.Assert(offsetof(ParticleBillboardInstance, Position) == 0);
		Test.Assert(offsetof(ParticleBillboardInstance, Width) == 12);
		Test.Assert(offsetof(ParticleBillboardInstance, Height) == 16);
		Test.Assert(offsetof(ParticleBillboardInstance, Rotation) == 20);
		Test.Assert(offsetof(ParticleBillboardInstance, Mode) == 24);
		Test.Assert(offsetof(ParticleBillboardInstance, SoftDistance) == 28);
		Test.Assert(offsetof(ParticleBillboardInstance, Color) == 32);
		Test.Assert(offsetof(ParticleBillboardInstance, UvRect) == 48);
		Test.Assert(offsetof(ParticleBillboardInstance, Velocity) == 64);
		Test.Assert(offsetof(ParticleBillboardInstance, Stretch) == 76);
		Test.Assert(offsetof(ParticleBillboardInstance, DepthBias) == 80);
		Test.Assert(offsetof(ParticleBillboardInstance, DistortionShape) == 84);
		Test.Assert(offsetof(ParticleBillboardInstance, DistortionScroll) == 88);
		Test.Assert(offsetof(ParticleBillboardInstance, DistortionStrength) == 96);
		Test.Assert(offsetof(ParticleBillboardInstance, DistortionRadius) == 100);
		Test.Assert(offsetof(ParticleBillboardInstance, DistortionWidth) == 104);
	}

	/// A distorting ribbon's settings are what particletrail_distortion.vs.hlsl reads at its
	/// second stream: a strength and then the slide, in one float4.
	[Test]
	public static void TheTrailDistortionIsOneVector()
	{
		Test.Assert(sizeof(TrailDistortion) == 16);
		Test.Assert(offsetof(TrailDistortion, Slid) == 4);
	}
}
