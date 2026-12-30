// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// VG layer colour filter fragment shader: a layer's colour matrix (VGColorMatrix, CSS's colour
// functions) over its target, into another target the composite then samples. Runs over the
// layer's content region with vg_blur.vs, reading the texel under each pixel, so the target's
// larger size does not matter. The target holds premultiplied colour in the canvas's blend
// space; the matrix is CSS's, on unpremultiplied sRGB-encoded colour as browsers apply it, so a
// Linear canvas's colour is encoded first and decoded after. Clamped to 0..1 once, at the end of
// the whole chain. Resolved via ShaderSystem::GetVariant("vg_color", Fragment).
#include "color.hlsli"
cbuffer VGColor : register(b0) {
    float4 Red;   // the output channel's weights on r, g, b, and its offset
    float4 Green;
    float4 Blue;
    float BlendSpace; // 1: the target holds encoded values (an Encoded canvas), 0: linear
    float Pad;        // a float3 here would break WGSL's 16 byte alignment for it
    float2 Unused;
};
struct PSInput { float4 Position : SV_Position; float2 TexCoord : TEXCOORD0; };
Texture2D Source : register(t0);
SamplerState SourceSampler : register(s0);
float4 main(PSInput input) : SV_Target {
    const float4 texel = Source.Load(int3(int2(input.Position.xy), 0));
    if (texel.a <= 0.0) {
        return float4(0.0, 0.0, 0.0, 0.0);
    }
    float3 c = texel.rgb / texel.a;
    if (BlendSpace < 0.5) {
        c = LinearToSrgb(saturate(c));
    }
    const float4 rgb1 = float4(c, 1.0);
    c = saturate(float3(dot(Red, rgb1), dot(Green, rgb1), dot(Blue, rgb1)));
    if (BlendSpace < 0.5) {
        c = SrgbToLinear(c);
    }
    return float4(c * texel.a, texel.a);
}
