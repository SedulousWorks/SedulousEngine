// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A distorting sprite writes how far to move the picture behind it, in the offset image's
// texture coordinates, which add up with every other distortion's. The direction comes from the
// shape on the quad, its length from the strength in world units on the quad, carried to the
// screen through the quad's own perspective.
#include "distortion_common.hlsli"

Texture2D    SpriteTexture : register(t0, space1);
SamplerState SpriteSampler : register(s0, space1);

struct PSIn {
    float4 pos        : SV_Position;
    float2 sheet      : TEXCOORD0;
    float4 col        : COLOR0;
    float2 local      : TEXCOORD1;
    float4 uvRect     : TEXCOORD2;
    float4 shape      : TEXCOORD3;
    float2 ring       : TEXCOORD4;
    float4 screenPerWorld : TEXCOORD5;
};

float4 main(PSIn i) : SV_Target {
    int   shape    = (int)(i.shape.x + 0.5);
    float strength = i.shape.y;
    float mask     = i.col.a;

    // Both samples are taken before the shape is chosen: a sample with derivatives must be in
    // control flow every pixel shares, which the web's shader language enforces. The picture as
    // an offset map is slid by its scroll and kept inside its own rectangle; its gradient is the
    // unwrapped one, so the wrap leaves no seam.
    float2 slid    = frac(i.sheet + i.shape.zw);
    float4 map     = SpriteTexture.SampleGrad(SpriteSampler, i.uvRect.xy + slid * i.uvRect.zw,
                                              ddx(i.sheet) * i.uvRect.zw, ddy(i.sheet) * i.uvRect.zw);
    float  picture = SpriteTexture.Sample(SpriteSampler, i.uvRect.xy + i.sheet * i.uvRect.zw).a;

    float2 along = DistortionAlong(shape, map, picture, i.local, i.ring, mask);

    float2 ndc = strength * mask * ((along.x * i.screenPerWorld.xy) + (along.y * i.screenPerWorld.zw));
    return DistortionOutput(ndc, i.pos.z);
}
