// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A distorting billboard writes how far to move the picture behind it, in the offset image's
// texture coordinates, as a distorting sprite does. Its colour's alpha scales it, so a fade over
// its life fades the distortion, and so does the soft fade against the scene behind it.
#include "particle_ps.hlsli"
#include "distortion_common.hlsli"

struct PSIn {
    float4 pos      : SV_Position;
    float2 sheet    : TEXCOORD0;
    float4 col      : COLOR0;
    float2 local    : TEXCOORD1;
    float4 uvRect   : TEXCOORD2;
    float4 shape    : TEXCOORD3;
    float2 ring     : TEXCOORD4;
    float4 screenPerWorld : TEXCOORD5;
    float2 soft     : TEXCOORD6;
};

float4 main(PSIn i) : SV_Target {
    // Both samples come first, in control flow every pixel shares. The map slides within its
    // cell; its gradient is the unwrapped one, so the wrap leaves no seam.
    float2 slid    = frac(i.sheet + i.shape.zw);
    float2 grad    = i.uvRect.zw;
    float4 map     = ParticleTexture.SampleGrad(ParticleSampler, i.uvRect.xy + slid * grad,
                                                ddx(i.sheet) * grad, ddy(i.sheet) * grad);
    float  picture = ParticleTexture.Sample(ParticleSampler, i.uvRect.xy + i.sheet * grad).a;

    int   shape = (int)(i.shape.x + 0.5);
    float mask  = i.col.a * ParticleSoftFade(i.pos, i.soft.x, i.soft.y);
    float2 along = DistortionAlong(shape, map, picture, i.local, i.ring, mask);

    float2 ndc = i.shape.y * mask * ((along.x * i.screenPerWorld.xy) + (along.y * i.screenPerWorld.zw));
    return DistortionOutput(ndc, i.pos.z);
}
