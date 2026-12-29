// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

#include "sprite_common.hlsli"

struct VSOut { float4 pos : SV_Position; float2 uv : TEXCOORD0; float4 col : COLOR0; };

VSOut main(VSIn i) {
    VSOut o;
    SpriteCorner c = SpriteCornerOf(i);
    o.pos = mul(float4(c.world, 1.0), ViewProj);
    o.uv  = i.UVRect.xy + c.sheet * i.UVRect.zw;
    o.col = i.Tint;
    return o;
}
