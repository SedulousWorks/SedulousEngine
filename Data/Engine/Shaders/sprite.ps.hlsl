// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// variants: ENCODED_OUTPUT
#include "encode_output.hlsli"

Texture2D    SpriteTexture : register(t0, space1);
SamplerState SpriteSampler : register(s0, space1);
float4 main(float4 pos : SV_Position, float2 uv : TEXCOORD0, float4 col : COLOR0) : SV_Target {
    return EncodeOutput(SpriteTexture.Sample(SpriteSampler, uv) * col);
}
