// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

#include "particle_ps.hlsli"

float4 main(float4 pos : SV_Position, float2 uv : TEXCOORD0, float4 col : COLOR0, float linZ : TEXCOORD1, float softDist : TEXCOORD2) : SV_Target {
    return ParticleShade(pos, uv, col, linZ, softDist);
}
