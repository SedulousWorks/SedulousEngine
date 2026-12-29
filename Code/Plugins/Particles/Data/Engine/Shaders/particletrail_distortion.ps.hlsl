// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A distorting ribbon reads its texture as an offset map along the ribbon (a ribbon has no
// centre for a ring or a swirl to turn about). Its frame on the screen, and how a world unit on
// it measures there, come from how its texture coordinate, its world position and its device
// position change from pixel to pixel.
#include "distortion_common.hlsli"

Texture2D    ParticleTexture : register(t0, space1);
SamplerState ParticleSampler : register(s0, space1);

struct PSIn {
    float4 pos        : SV_Position;
    float2 uv         : TEXCOORD0;
    float4 col        : COLOR0;
    float3 world      : TEXCOORD1;
    float4 clip       : TEXCOORD2;
    float4 distortion : TEXCOORD3;
};

// How far the screen moves, in device coordinates, per world unit along a direction on the
// ribbon given as the pixel step that goes one unit along it in texture coordinates.
float2 NdcPerWorldAlong(float2 step, float2 ndcX, float2 ndcY, float3 worldX, float3 worldY) {
    float3 world = (worldX * step.x) + (worldY * step.y);
    float  units = length(world);
    return (units > 1e-6) ? (((ndcX * step.x) + (ndcY * step.y)) / units) : float2(0.0, 0.0);
}

float4 main(PSIn i) : SV_Target {
    float2 uvX    = ddx(i.uv);
    float2 uvY    = ddy(i.uv);
    float2 ndc    = i.clip.xy / i.clip.w;
    float2 ndcX   = ddx(ndc);
    float2 ndcY   = ddy(ndc);
    float3 worldX = ddx(i.world);
    float3 worldY = ddy(i.world);

    // The map slides along the ribbon; its gradient is the unwrapped one.
    float4 map = ParticleTexture.SampleGrad(ParticleSampler, frac(i.uv + i.distortion.yz), uvX, uvY);

    // The pixel steps that move one unit along u and along v: the inverse of how u and v change
    // per pixel. A ribbon seen edge on has none.
    float det = (uvX.x * uvY.y) - (uvY.x * uvX.y);
    if (abs(det) < 1e-12) {
        return float4(0.0, 0.0, 0.0, 0.0);
    }
    float2 stepU = float2(uvY.y, -uvX.y) / det;
    float2 stepV = float2(-uvY.x, uvX.x) / det;
    float2 right = NdcPerWorldAlong(stepU, ndcX, ndcY, worldX, worldY);
    float2 up    = -NdcPerWorldAlong(stepV, ndcX, ndcY, worldX, worldY);

    float mask = i.col.a;
    float2 along = DistortionAlong(0, map, 1.0, float2(0.0, 0.0), float2(0.0, 0.0), mask);
    float2 offset = i.distortion.x * mask * ((along.x * right) + (along.y * up));
    return DistortionOutput(offset, i.pos.z);
}
