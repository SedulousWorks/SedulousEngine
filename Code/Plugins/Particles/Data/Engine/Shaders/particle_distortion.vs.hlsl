// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A distorting billboard's vertex stage: the quad as any billboard's, and what its pixel shader
// needs to turn an offset measured on the quad, in world units, into one on the screen.
#include "particle_common.hlsli"
#include "distortion_common.hlsli"

struct VSOut {
    float4 pos      : SV_Position;
    float2 sheet    : TEXCOORD0;   // nought to one across the cell, before the flipbook rectangle
    float4 col      : COLOR0;
    float2 local    : TEXCOORD1;   // -1 to 1 across the quad, from its centre
    float4 uvRect   : TEXCOORD2;
    float4 shape    : TEXCOORD3;   // x = shape, y = strength, zw = how far the map has slid
    float2 ring     : TEXCOORD4;   // x = radius, y = width
    float4 screenPerWorld : TEXCOORD5; // xy = the screen offset per world unit along the quad's right, zw along its up
    float2 soft     : TEXCOORD6;   // x = view depth, y = the soft fade band
};

VSOut main(VSIn i) {
    VSOut o;
    ParticleInstance p = Unpack(i);
    ParticleCorner c = ParticleCornerOf(i, p);
    float linZ;
    o.pos    = ParticleClip(c.world, p.DepthBias, linZ);
    o.sheet  = c.sheet;
    o.col    = i.Color;
    o.local  = c.local * 2.0;
    o.uvRect = i.UVRect;
    o.shape  = float4(i.DepthBiasDistortionShapeScroll.y, i.DistortionStrengthRadiusWidth.x,
                      i.DepthBiasDistortionShapeScroll.zw);
    o.ring   = i.DistortionStrengthRadiusWidth.yz;
    // Measured where the quad is, not where its depth is tested.
    float4 clip = mul(float4(c.world, 1.0), ViewProj);
    o.screenPerWorld = float4(DistortionNdcPerWorld(ViewProj, clip, c.right),
                              DistortionNdcPerWorld(ViewProj, clip, c.up));
    o.soft   = float2(linZ, p.SoftDistance);
    return o;
}
