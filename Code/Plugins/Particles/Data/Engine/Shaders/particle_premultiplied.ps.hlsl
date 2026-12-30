// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A premultiplied effect's billboards: the plain shade, encoded as a premultiplied colour when the
// pass blends encoded.
// variants: ENCODED_OUTPUT
#include "encode_output.hlsli"
#include "particle_ps.hlsli"

float4 main(float4 pos : SV_Position, float2 uv : TEXCOORD0, float4 col : COLOR0, float linZ : TEXCOORD1, float softDist : TEXCOORD2) : SV_Target {
    return EncodeOutputPremultiplied(ParticleShade(pos, uv, col, linZ, softDist));
}
