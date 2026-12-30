// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// The colour a pixel shader writes, for the passes that may blend encoded (the post tonemap pass).
// Its own file, so only the shaders that declare the ENCODED_OUTPUT variant see the define.
#ifndef ENCODE_OUTPUT_HLSLI
#define ENCODE_OUTPUT_HLSLI

#include "color.hlsli"

// A pass that blends the values its target stores rather than linear ones (drawn through the
// target's UNORM view, as a browser composites a page) takes its colour encoded: ENCODED_OUTPUT,
// which the post tonemap pass sets when its camera asks for encoded blending. Without it the
// colour goes out linear, as every pass writes it, for the target's sRGB view to encode.
float4 EncodeOutput(float4 c)
{
#ifdef ENCODED_OUTPUT
    return float4(LinearToSrgb(saturate(c.rgb)), c.a);
#else
    return c;
#endif
}

// The same for a premultiplied colour: the colour is encoded, not the colour times its alpha.
float4 EncodeOutputPremultiplied(float4 c)
{
#ifdef ENCODED_OUTPUT
    float3 straight = (c.a > 0.0) ? c.rgb / c.a : float3(0.0, 0.0, 0.0);
    return float4(LinearToSrgb(saturate(straight)) * c.a, c.a);
#else
    return c;
#endif
}

#endif
