// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

Texture2D    ParticleTexture : register(t0, space1);
SamplerState ParticleSampler : register(s0, space1);
// A multiply trail: lerp(1, rgb, a), so its clear texels leave the scene alone (see
// particle_multiply.ps.hlsl).
float4 main(float4 pos : SV_Position, float2 uv : TEXCOORD0, float4 col : COLOR0) : SV_Target {
    float4 c = ParticleTexture.Sample(ParticleSampler, uv) * col;
    return float4(lerp(float3(1.0, 1.0, 1.0), c.rgb, saturate(c.a)), 1.0);
}
