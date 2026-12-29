// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A distorting ribbon's vertex stage: the ribbon as any ribbon's, its world position for the
// pixel stage to measure the ribbon by, and its distortion from the draw's second stream.
#pragma pack_matrix(row_major)
cbuffer ParticleView : register(b0, space0) {
    float4x4 ViewProj;
    float4x4 View;
    float    ProjZScale;
    float    ProjZOffset;
    float    ProjWScale;
    float    _particleViewPad0;
};
struct VSIn {
    float3 Position   : TEXCOORD0;
    float2 UV         : TEXCOORD1;
    float4 Color      : TEXCOORD2;
    float4 Distortion : TEXCOORD3;   // the draw's: x = strength, yz = how far the map has slid
};
struct VSOut {
    float4 pos        : SV_Position;
    float2 uv         : TEXCOORD0;
    float4 col        : COLOR0;
    float3 world      : TEXCOORD1;
    float4 clip       : TEXCOORD2;
    float4 distortion : TEXCOORD3;
};
VSOut main(VSIn i) {
    VSOut o;
    o.pos        = mul(float4(i.Position, 1.0), ViewProj);
    o.uv         = i.UV;
    o.col        = i.Color;
    o.world      = i.Position;
    o.clip       = o.pos;
    o.distortion = i.Distortion;
    return o;
}
