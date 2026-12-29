// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

#include "particle_common.hlsli"

struct VSOut { float4 pos : SV_Position; float2 uv : TEXCOORD0; float4 col : COLOR0; float linZ : TEXCOORD1; float softDist : TEXCOORD2; };

VSOut main(VSIn i) {
    VSOut o;
    ParticleInstance p = Unpack(i);
    ParticleCorner c = ParticleCornerOf(i, p);
    o.pos = ParticleClip(c.world, p.DepthBias, o.linZ);
    o.uv  = i.UVRect.xy + c.sheet * i.UVRect.zw;
    o.col = i.Color;
    o.softDist = p.SoftDistance;                     // per-system soft-particle fade band (0 = off)
    return o;
}
