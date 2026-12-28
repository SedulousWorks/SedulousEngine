// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

#pragma pack_matrix(row_major)
cbuffer SpriteView : register(b0, space0) {
    float4x4 ViewProj;
    float4x4 View;
};
// The instance (SpriteInstance) arrives as seven float4 attributes, each named for the fields it
// carries (padding lanes are never read).
struct VSIn {
    float4 PositionWidth      : TEXCOORD0;   // xyz = world centre, w = width
    float4 HeightOrientation  : TEXCOORD1;   // x = height, y = orientation mode, zw = quad offset
    float4 Tint               : TEXCOORD2;
    float4 UVRect             : TEXCOORD3;   // xy = uv min, zw = uv size
    float4 AxisRight          : TEXCOORD4;   // xyz entity right (mode 3), w = padding
    float4 AxisUp             : TEXCOORD5;   // xyz entity up (mode 3), w = padding
    float4 Turns              : TEXCOORD6;   // x = 1 when the sheet holds it turned, y = roll, zw = padding
    uint   VertexID           : SV_VertexID;
};
struct VSOut { float4 pos : SV_Position; float2 uv : TEXCOORD0; float4 col : COLOR0; };

static const float2 CORNERS[6] = {
    float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5),
    float2(-0.5,  0.5), float2(0.5, -0.5), float2( 0.5, 0.5)
};

VSOut main(VSIn i) {
    VSOut o;
    float3 worldPos = i.PositionWidth.xyz;
    float  width    = i.PositionWidth.w;
    float  height   = i.HeightOrientation.x;
    float2 size     = float2(width, height);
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
    float3 rolledRight = (right * rollCos) + (up * rollSin);
    float3 rolledUp    = (up * rollCos) - (right * rollSin);
    right = rolledRight;
    up    = rolledUp;

    float2 local  = CORNERS[i.VertexID];
    float2 offset = i.HeightOrientation.zw;
    float3 cornerWS = worldPos + right * (local.x * size.x + offset.x)
                    + up * (local.y * size.y + offset.y);
    o.pos = mul(float4(cornerWS, 1.0), ViewProj);

    // The corner across and up the quad, nought to one. The sheet runs v down; a frame stored
    // turned a quarter clockwise has the quad's up along the sheet's u and its across along v.
    float2 q = local + 0.5;
    float2 sheet = (i.Turns.x > 0.5) ? float2(q.y, q.x) : float2(q.x, 1.0 - q.y);
    o.uv  = i.UVRect.xy + sheet * i.UVRect.zw;
    o.col = i.Tint;
    return o;
}
