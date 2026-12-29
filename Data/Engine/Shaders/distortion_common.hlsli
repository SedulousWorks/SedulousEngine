// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// What every distorting draw shares: the offset a shape gives on its surface, how a world unit
// on that surface measures on the screen, and the form the offset image stores.

#ifndef DISTORTION_COMMON_HLSLI
#define DISTORTION_COMMON_HLSLI

static const float DISTORTION_PI = 3.14159265;

// How far a point at clip position `clip` moves on the screen, in normalized device
// coordinates, per world unit along `direction`: the derivative of the perspective divide.
float2 DistortionNdcPerWorld(float4x4 viewProj, float4 clip, float3 direction) {
    float4 along = mul(float4(direction, 0.0), viewProj);
    return ((along.xy * clip.w) - (clip.xy * along.w)) / (clip.w * clip.w);
}

// The offset along the surface's right and up, at most one in length, with `mask` scaled by
// what the shape masks with. `map` is the picture read as an offset map, `picture` the picture's
// alpha where it is not slid, `local` -1 to 1 across the surface from its centre and `ring` the
// ring's radius and width. Both reads are the caller's, made before this is called: a sample
// with derivatives must be in control flow every pixel shares.
float2 DistortionAlong(int shape, float4 map, float picture, float2 local, float2 ring,
                       inout float mask) {
    float2 along;
    if (shape == 0) {
        along = (map.rg * 2.0) - 1.0;
        // A texture's v runs down the surface, so the map's green, up in a normal map, is
        // turned back to the surface's up.
        along.y = -along.y;
        mask *= map.a;
    } else {
        float  r       = length(local);
        float2 outward = (r > 1e-4) ? (local / r) : float2(0.0, 0.0);
        float  profile;
        if (shape == 1) {
            float width = max(ring.y, 1e-4);
            profile = 1.0 - smoothstep(0.0, width, abs(r - ring.x));
            along = outward;
        } else {
            profile = sin(DISTORTION_PI * saturate(r));
            along = float2(-outward.y, outward.x);
        }
        along *= profile * step(r, 1.0);
        // The picture's alpha masks the shape, so a frame can cut it; without one it is white.
        mask *= picture;
    }
    return along;
}

// An offset in normalized device coordinates as the offset image stores it: in its own texture
// coordinates, which run down where device coordinates run up. `depth` is the drawing surface's
// own, its SV_Position.z, which the image's alpha keeps the nearest of.
float4 DistortionOutput(float2 ndc, float depth) {
    return float4(0.5 * ndc.x, -0.5 * ndc.y, 0.0, depth);
}

#endif
