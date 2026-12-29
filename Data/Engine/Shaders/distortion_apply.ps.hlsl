// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// Bends the lit image by the view's offset image: each pixel shows the picture at its own
// position plus its offset, in the image's texture coordinates. A pixel whose offset lands on
// something in front of the distorting surface keeps its own colour, so an object in front of a
// distortion is not smeared into it. The surface is the one the offset image's alpha holds where
// the offset lands, or, where no distortion covers that point, the one at the pixel itself.
// Measured against the surface rather than against what the pixel shows, so a ring lying on a
// floor that slopes toward the camera still bends the floor nearer than the pixel's own.
#include "push_constant.hlsli"
Texture2D<float4> SceneTex   : register(t0, space0);
Texture2D<float4> OffsetTex  : register(t1, space0);
Texture2D         DepthTex   : register(t2, space0);
SamplerState      LinearSamp : register(s0, space0);
SamplerState      PointSamp  : register(s1, space0);
// The view's rectangle of the images, in texture coordinates, which a bent sample stays inside.
struct DistortionApplyPush { float2 ViewportMin; float2 ViewportMax; };
PUSH_CONSTANT(DistortionApplyPush, pc, space1);
float4 main(float4 pos : SV_Position, float2 uv : TEXCOORD0) : SV_Target {
    float4 here = OffsetTex.SampleLevel(PointSamp, uv, 0);
    float2 bent = clamp(uv + here.xy, pc.ViewportMin, pc.ViewportMax);
    // Reverse Z: a larger depth is nearer the camera, and nought is no surface at all.
    float surface = OffsetTex.SampleLevel(PointSamp, bent, 0).a;
    surface = (surface > 0.0) ? surface : here.a;
    float there = DepthTex.SampleLevel(PointSamp, bent, 0).r;
    // The surface's depth is a half float, good to about one part in two thousand: the scene
    // must be nearer by more than that to count as in front.
    float2 from = (there > surface * (1.0 + (1.0 / 1024.0))) ? uv : bent;
    return SceneTex.SampleLevel(LinearSamp, from, 0);
}
