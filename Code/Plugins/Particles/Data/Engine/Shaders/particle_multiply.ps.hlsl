// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A multiply particle: the scene behind is multiplied by the particle's colour where it is opaque
// and left alone where it is clear, lerp(1, rgb, a), so its transparent texels do not darken and it
// fades by its alpha. Drawn with the Multiply blend (destination times source).
// variants: ENCODED_OUTPUT
#include "encode_output.hlsli"
#include "particle_ps.hlsli"

float4 main(float4 pos : SV_Position, float2 uv : TEXCOORD0, float4 col : COLOR0, float linZ : TEXCOORD1, float softDist : TEXCOORD2) : SV_Target {
    float4 c = ParticleShade(pos, uv, col, linZ, softDist);
    return EncodeOutput(float4(lerp(float3(1.0, 1.0, 1.0), c.rgb, saturate(c.a)), 1.0));
}
