// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// What a billboard particle's vertex stages share: the view, the instance as it arrives, and
// where a corner of its quad lands, shared by the coloured and the distorting billboards.

#ifndef PARTICLE_COMMON_HLSLI
#define PARTICLE_COMMON_HLSLI

#pragma pack_matrix(row_major)
cbuffer ParticleView : register(b0, space0) {
    float4x4 ViewProj;
    float4x4 View;
    // The projection terms that turn a sampled NDC depth back into view depth (soft particles).
    float    ProjZScale;    // Proj[2][2]
    float    ProjZOffset;   // Proj[3][2]
    float    ProjWScale;    // Proj[2][3]: -1 perspective, 0 orthographic
    float    _particleViewPad0;
};
// The instance (ParticleBillboardInstance) arrives as seven float4 attributes, each named for
// the fields it carries; Unpack gives every field its name before anything reads it.
struct VSIn {
    float4 PositionWidth                   : TEXCOORD0;
    float4 HeightRotationModeSoftDistance  : TEXCOORD1;
    float4 Color                           : TEXCOORD2;
    float4 UVRect                          : TEXCOORD3;   // xy uv min, zw uv size
    float4 VelocityStretch                 : TEXCOORD4;
    float4 DepthBiasDistortionShapeScroll  : TEXCOORD5;   // x the depth bias, y the shape, zw how far the map has slid
    float4 DistortionStrengthRadiusWidth   : TEXCOORD6;   // x strength, y radius, z width, w padding
    uint   VertexID                        : SV_VertexID;
};
struct ParticleInstance {
    float3 Position;      // world centre
    float  Width;
    float  Height;
    float  Rotation;      // radians, the camera-facing roll
    float  Mode;          // the orientation mode's ordinal
    float  SoftDistance;  // the soft-particle fade band (0 = off)
    float3 Velocity;      // world velocity
    float  Stretch;       // the stretch scale (0 = plain billboard)
    float  DepthBias;     // how far toward the camera its depth is tested (0 = where it is)
};
ParticleInstance Unpack(VSIn i) {
    ParticleInstance p;
    p.Position     = i.PositionWidth.xyz;
    p.Width        = i.PositionWidth.w;
    p.Height       = i.HeightRotationModeSoftDistance.x;
    p.Rotation     = i.HeightRotationModeSoftDistance.y;
    p.Mode         = i.HeightRotationModeSoftDistance.z;
    p.SoftDistance = i.HeightRotationModeSoftDistance.w;
    p.Velocity     = i.VelocityStretch.xyz;
    p.Stretch      = i.VelocityStretch.w;
    p.DepthBias    = i.DepthBiasDistortionShapeScroll.x;
    return p;
}

static const float2 CORNERS[6] = {
    float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5),
    float2(-0.5,  0.5), float2(0.5, -0.5), float2( 0.5, 0.5)
};
static const float2 UVS[6] = {
    float2(0, 1), float2(1, 1), float2(0, 0),
    float2(0, 0), float2(1, 1), float2(1, 0)
};

// A corner of the quad: where it is, the quad's own right and up (unit length), where the
// corner sits on it (-0.5 to 0.5) and its cell's texture coordinate.
struct ParticleCorner {
    float3 world;
    float3 right;
    float3 up;
    float2 local;
    float2 sheet;
};

ParticleCorner ParticleCornerOf(VSIn i, ParticleInstance p) {
    float2 size = float2(p.Width, p.Height);
    int    mode = (int)(p.Mode + 0.5);
    float  rot  = p.Rotation;

    float3 camRight = float3(View._m00, View._m10, View._m20);
    float3 camUp    = float3(View._m01, View._m11, View._m21);
    float3 camFwd   = float3(View._m02, View._m12, View._m22);

    float3 right, up;
    if (p.Stretch > 0.0 && dot(p.Velocity, p.Velocity) > 1e-8) {
        // Stretched billboard: length axis follows velocity, width axis perpendicular in view.
        float3 v = p.Velocity;
        float speed = length(v);
        up = v / speed;
        right = normalize(cross(up, camFwd));
        size.y *= (1.0 + speed * p.Stretch);
    } else {
        if (mode == 2) {                 // ground-flat (XZ plane, +Y normal) - horizontal billboard
            right = float3(1, 0, 0); up = float3(0, 0, 1);
        } else if (mode == 1) {          // camera-facing about world Y
            right = normalize(float3(camRight.x, 0, camRight.z));
            up    = float3(0, 1, 0);
        } else {                         // full camera-facing
            right = camRight;
            up    = camUp;
        }

        // The particle's roll turns it within its own plane, whichever plane that is, so a
        // ring on the ground or a vertical decal spins as a facing billboard does.
        float s = sin(rot), c = cos(rot);
        float3 baseRight = right;
        right = baseRight * c + up * s;
        up    = up * c - baseRight * s;
    }

    ParticleCorner corner;
    corner.local = CORNERS[i.VertexID];
    corner.world = p.Position + right * (corner.local.x * size.x) + up * (corner.local.y * size.y);
    corner.right = right;
    corner.up    = up;
    corner.sheet = UVS[i.VertexID];
    return corner;
}

// The clip position of a corner whose depth is tested `depthBias` world units nearer along its
// own view ray, and that nearer view depth in `linZ`. Only the depth is rebuilt (from the
// projection's z terms), so x, y and w, where it lands and its size, stay. Never past a hair in
// front of the camera.
float4 ParticleClip(float3 world, float depthBias, out float linZ) {
    float4 clip = mul(float4(world, 1.0), ViewProj);
    linZ = -mul(float4(world, 1.0), View).z;   // positive view-space depth (soft particles)
    if (depthBias > 0.0) {
        float nearer = max(linZ - depthBias, 1e-3);
        float viewZ  = -nearer;
        float clipZ  = viewZ * ProjZScale + ProjZOffset;
        float clipW  = (ProjWScale == 0.0) ? 1.0 : viewZ * ProjWScale;
        clip.z = (clipZ / clipW) * clip.w;
        linZ   = nearer;                       // the soft fade measures from there too
    }
    return clip;
}

#endif
