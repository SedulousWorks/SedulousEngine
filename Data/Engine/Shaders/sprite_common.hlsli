// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// What every sprite vertex stage shares: the view's constants, the instance record, and where a
// corner of the quad lands in the world.
#ifndef SPRITE_COMMON_HLSLI
#define SPRITE_COMMON_HLSLI

#pragma pack_matrix(row_major)
cbuffer SpriteView : register(b0, space0) {
    float4x4 ViewProj;
    float4x4 View;
};
// The instance (SpriteInstance) arrives as nine float4 attributes, each named for the fields it
// carries (padding lanes are never read).
struct VSIn {
    float4 PositionWidth      : TEXCOORD0;   // xyz = world centre, w = width
    float4 HeightOrientation  : TEXCOORD1;   // x = height, y = orientation mode, zw = quad offset
    float4 Tint               : TEXCOORD2;
    float4 UVRect             : TEXCOORD3;   // xy = uv min, zw = uv size
    float4 AxisRight          : TEXCOORD4;   // xyz entity right (mode 3), w = padding
    float4 AxisUp             : TEXCOORD5;   // xyz entity up (mode 3), w = padding
    float4 Turns              : TEXCOORD6;   // x = 1 when the sheet holds it turned, y = roll, zw = padding
    float4 DistortionA        : TEXCOORD7;   // x = shape, y = strength, zw = how far the map has slid
    float4 DistortionB        : TEXCOORD8;   // x = ring radius, y = ring width, zw = padding
    uint   VertexID           : SV_VertexID;
};

static const float2 CORNERS[6] = {
    float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5),
    float2(-0.5,  0.5), float2(0.5, -0.5), float2( 0.5, 0.5)
};

// One corner of the quad: its place in the world, the quad's right and up there (unit length,
// rolled), the corner's own coordinates across the quad (-0.5 to 0.5) and where it samples the
// sheet (nought to one, before the atlas rectangle).
struct SpriteCorner {
    float3 world;
    float3 right;
    float3 up;
    float2 local;
    float2 sheet;
};

SpriteCorner SpriteCornerOf(VSIn i) {
    SpriteCorner c;
    float3 worldPos = i.PositionWidth.xyz;
    float2 size     = float2(i.PositionWidth.w, i.HeightOrientation.x);
    int    mode     = (int)(i.HeightOrientation.y + 0.5);

    // Billboard basis in world space.
    float3 right, up;
    if (mode == 3) {                     // entity-oriented (world panels: the entity's plane)
        right = i.AxisRight.xyz; up = i.AxisUp.xyz;
    } else if (mode == 2) {              // world-aligned (XY plane)
        right = float3(1, 0, 0); up = float3(0, 1, 0);
    } else if (mode == 1) {              // camera-facing about world Y (right in XZ, up = world Y)
        float3 camRight = float3(View._m00, View._m10, View._m20);
        right = normalize(float3(camRight.x, 0, camRight.z));
        up    = float3(0, 1, 0);
    } else {                             // full camera-facing
        right = float3(View._m00, View._m10, View._m20);
        up    = float3(View._m01, View._m11, View._m21);
    }

    // The roll turns the quad about its normal, counter clockwise as seen from the front.
    float rollSin, rollCos;
    sincos(i.Turns.y, rollSin, rollCos);
    c.right = (right * rollCos) + (up * rollSin);
    c.up    = (up * rollCos) - (right * rollSin);

    float2 local  = CORNERS[i.VertexID];
    float2 offset = i.HeightOrientation.zw;
    c.world = worldPos + c.right * (local.x * size.x + offset.x)
            + c.up * (local.y * size.y + offset.y);
    c.local = local;

    // The corner across and up the quad, nought to one. The sheet runs v down; a frame stored
    // turned a quarter clockwise has the quad's up along the sheet's u and its across along v.
    float2 q = local + 0.5;
    c.sheet = (i.Turns.x > 0.5) ? float2(q.y, q.x) : float2(q.x, 1.0 - q.y);
    return c;
}

#endif
