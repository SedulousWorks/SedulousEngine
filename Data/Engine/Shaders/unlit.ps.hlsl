// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// variants: GBUFFER NO_MOTION MATERIAL_TABLE
// preserve-interface
// (Keeps every input of forward_vs.hlsli's VSOutput in the interface, read or not: a variant that
// does not read one (the fade without DITHER) would otherwise leave a vertex output unmatched.)
#include "view.hlsli"

#ifdef MATERIAL_TABLE
#include "material_table.hlsli"
// The block below from the material's rows, read at the start of main.
static float4 BaseColor;
void LoadMaterial(uint row) {
    BaseColor = MaterialRows[row];
}
#else
cbuffer Material : register(b0, space2) {
    float4 BaseColor;
};
#endif
Texture2D    AlbedoMap   : register(t0, space2);
SamplerState MainSampler : register(s0, space2);

struct PSInput {
    float4 pos       : SV_Position;
    float3 normalWS  : TEXCOORD0;
    float4 color     : TEXCOORD1;
    float2 uv        : TEXCOORD2;
    float4 tangentWS : TEXCOORD3;   // xyz world tangent, w handedness
    float3 worldPos  : TEXCOORD4;
#ifndef NO_MOTION
    float4 curClip   : TEXCOORD5;
    float4 prevClip  : TEXCOORD6;
#endif
    nointerpolation float fade : TEXCOORD7;   // forward_vs.hlsli's screen-door fade (unlit has no DITHER)
#ifdef MATERIAL_TABLE
    nointerpolation uint materialRow : TEXCOORD8;   // the material's first row
#endif
};

float2 OctEncode(float3 n) {
    n /= (abs(n.x) + abs(n.y) + abs(n.z));
    float2 e = n.xy;
    if (n.z < 0.0) { e = (1.0 - abs(float2(e.y, e.x))) * float2(e.x >= 0.0 ? 1.0 : -1.0, e.y >= 0.0 ? 1.0 : -1.0); }
    return e;
}

#ifdef GBUFFER
struct PSOutput {
    float4 color    : SV_Target0;
    float2 normal   : SV_Target1;
    float2 velocity : SV_Target2;
    float2 material : SV_Target3;
    float4 albedo   : SV_Target4;   // diffuse albedo for SSGI: none (an unlit surface takes no light)
};
PSOutput main(PSInput input) {
#else
float4 main(PSInput input) : SV_Target0 {
#endif
#ifdef MATERIAL_TABLE
    LoadMaterial(input.materialRow);
#endif
    float4 albedoTex = AlbedoMap.Sample(MainSampler, input.uv);
    float4 c = input.color * BaseColor * albedoTex;
#ifdef GBUFFER
    PSOutput o;
    o.color    = c;
    o.normal   = OctEncode(normalize(mul(float4(normalize(input.normalWS), 0.0), View).xyz));
#ifdef NO_MOTION
    o.velocity = float2(0.0, 0.0); // nothing in the view reads it
#else
    float2 curNDC  = input.curClip.xy  / input.curClip.w  + Jitter;
    float2 prevNDC = input.prevClip.xy / input.prevClip.w + PrevJitter;
    o.velocity = (curNDC - prevNDC) * float2(0.5, -0.5);
#endif
    o.material = float2(1.0, 0.0);   // fully rough, non-metallic: SSR/IBL-adjacent passes skip it
    o.albedo   = float4(0.0, 0.0, 0.0, 1.0);
    return o;
#else
    return c;
#endif
}
