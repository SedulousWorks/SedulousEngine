// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

#include "view.hlsli"
#ifdef WIND
#include "wind.hlsli"
#endif
#ifdef SKINNED
// GPU skinning: per-bone skinning matrices (= inverseBind * worldPose), v * skin (row-vector).
// A per-frame pool shared by all skinned draws; BoneBase (Object cbuffer) selects this draw's run.
// Stored as 4 explicit float4 ROWS (Sedulous-faithful) so the major-ness is unambiguous - DXC's
// row_major modifier is unreliable on a StructuredBuffer matrix element.
struct BoneMatrix { float4 Row0, Row1, Row2, Row3; };
StructuredBuffer<BoneMatrix> BoneMatrices : register(t4, space0);
float4x4 BlendBones(uint4 j, float4 w, uint base) {
    BoneMatrix b0 = BoneMatrices[base + j.x];
    BoneMatrix b1 = BoneMatrices[base + j.y];
    BoneMatrix b2 = BoneMatrices[base + j.z];
    BoneMatrix b3 = BoneMatrices[base + j.w];
    return float4x4(b0.Row0 * w.x + b1.Row0 * w.y + b2.Row0 * w.z + b3.Row0 * w.w,
                    b0.Row1 * w.x + b1.Row1 * w.y + b2.Row1 * w.z + b3.Row1 * w.w,
                    b0.Row2 * w.x + b1.Row2 * w.y + b2.Row2 * w.z + b3.Row2 * w.w,
                    b0.Row3 * w.x + b1.Row3 * w.y + b2.Row3 * w.z + b3.Row3 * w.w);
}
#endif
#ifdef INSTANCED
struct InstanceData { row_major float4x4 World; row_major float4x4 PrevWorld; float4 Tint; };
StructuredBuffer<InstanceData> Instances : register(t0, space1);
// The draw's per-instance offsets, one entry an instance (MeshDrawOffsets: x = index into
// Instances[], y = the bone base, z = last frame's bone base, w = the draw's fade, a float by its
// bits), bound at the draw's own range (a dynamic offset): SV_InstanceID, which counts from 0 in
// every draw on every backend, indexes it.
StructuredBuffer<uint4> DrawOffsets : register(t2, space1);
#include "instance_fade.hlsli"
#include "material_table.hlsli"
#else
#include "object_block.hlsli"
#endif
// Every input pins its location (SPIR-V; the semantics give DXIL the same): without them DXC numbers
// them in order, and the skin stream's locations would follow whatever is declared before it.
struct VSInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(1)]] float3 normal   : TEXCOORD1;
    [[vk::location(2)]] float2 uv       : TEXCOORD2;
    [[vk::location(3)]] float4 color    : TEXCOORD3;
    [[vk::location(4)]] float4 tangent  : TEXCOORD4;   // xyz = tangent, w = TBN handedness (+-1)
#ifdef INSTANCED
    uint instanceId : SV_InstanceID; // indexes DrawOffsets
#endif
#ifdef SKINNED
    [[vk::location(6)]] uint2  jointsPacked : TEXCOORD6;  // 4x u16 bone indices packed into 2x u32
    [[vk::location(7)]] float4 weights      : TEXCOORD7;  // bone weights (sum 1)
#endif
};
struct VSOutput {
    float4 clip      : SV_Position;
    float3 normalWS  : TEXCOORD0;
    float4 color     : TEXCOORD1;
    float2 uv        : TEXCOORD2;
    float4 tangentWS : TEXCOORD3;   // xyz world tangent, w handedness
    float3 worldPos  : TEXCOORD4;
#ifndef NO_MOTION
    // Under NO_MOTION nothing reads motion vectors, and each value a vertex passes on costs every
    // triangle's setup: a scene of small triangles pays for these two whether they are read or not.
    float4 curClip   : TEXCOORD5;   // unjittered current clip pos (motion vectors)
    float4 prevClip  : TEXCOORD6;   // unjittered previous clip pos (motion vectors)
#endif
    nointerpolation float fade : TEXCOORD7;   // screen-door fade, 0 = solid (forward.ps DITHER)
#ifdef MATERIAL_TABLE
    nointerpolation uint materialRow : TEXCOORD8; // the material's first row in MaterialRows
#endif
};
// The vertex function's name: `main` for the engine's own file per stage; a one file shader that
// includes this library beside its own pixel function names it (#define FORWARD_VS_ENTRY VSMain).
#ifndef FORWARD_VS_ENTRY
#define FORWARD_VS_ENTRY main
#endif
VSOutput FORWARD_VS_ENTRY(VSInput input) {
    VSOutput o;
#ifdef INSTANCED
    const uint4 drawOffsets = DrawOffsets[input.instanceId];
  #ifdef MATERIAL_TABLE
    // Its material's row: the set's, for an instanced set, whose offsets every set shares.
    const uint materialRow = SetMaterialRow != 0u ? SetMaterialRow - 1u : MaterialRowOf(drawOffsets.w);
  #endif
#endif
#ifdef INSTANCED
    float4x4 world     = Instances[drawOffsets.x].World;
    float4x4 prevWorld = Instances[drawOffsets.x].PrevWorld;
    float4   tint      = Instances[drawOffsets.x].Tint;
    float    fadeKeep  = InstanceFadeKeep(world[3].xyz, CameraPos, drawOffsets.x, true);
#else
    float4x4 world     = World;
    float4x4 prevWorld = PrevWorld;
    float4   tint      = Tint;
#endif
    float3 lp = input.position;
    float3 ln = input.normal;
    float3 lt = input.tangent.xyz;
    float3 lpPrev = input.position;   // previous-frame local position (differs from lp only when skinned)
#ifdef SKINNED
    // Blend the four influencing bones (joint indices packed 4x u16 -> 2x u32) into a skin matrix. The
    // bone base is per-instance (drawOffsets.y) for the instanced path; the device pool holds [cur][prev]
    // per skeleton (drawOffsets.z = prev base, for motion vectors).
  #ifdef INSTANCED
    uint boneBase     = drawOffsets.y;
    uint prevBoneBase = drawOffsets.z;
  #else
    uint boneBase     = BoneBase;
    uint prevBoneBase = PrevBoneBase;
  #endif
    uint4 j = uint4(input.jointsPacked.x & 0xFFFFu, input.jointsPacked.x >> 16,
                    input.jointsPacked.y & 0xFFFFu, input.jointsPacked.y >> 16);
    float4x4 skin     = BlendBones(j, input.weights, boneBase);
    float4x4 skinPrev = BlendBones(j, input.weights, prevBoneBase);
    lpPrev = mul(float4(input.position, 1.0), skinPrev).xyz;   // deform with LAST frame's pose
    lp = mul(float4(lp, 1.0), skin).xyz;
    ln = mul(float4(ln, 0.0), skin).xyz;
    lt = mul(float4(lt, 0.0), skin).xyz;
#endif
#ifdef INSTANCED
    // A faded out instance collapses to its origin: zero area, so nothing is rasterised. Kept
    // under INSTANCED because a multiply by a literal one still emits an op, and a draw that
    // can never fade should not pay for one per vertex.
    lp *= fadeKeep;
    lpPrev *= fadeKeep;
#endif
    float4 worldPos     = mul(float4(lp, 1.0), world);
    float4 prevWorldPos = mul(float4(lpPrev, 1.0), prevWorld);
#ifdef WIND
  #ifdef INSTANCED
    LoadWindEffect(materialRow);
  #endif
    // The previous position sways at last frame's time, so motion vectors follow the sway.
    worldPos.xyz     += WindSway(worldPos.xyz, lp.y, SceneTime);
    prevWorldPos.xyz += WindSway(prevWorldPos.xyz, lpPrev.y, PrevSceneTime);
#endif
#ifdef SURFACE_PROGRAM
    // A surface shader's Vertex(): this frame's position at this frame's time, and last frame's at
    // last frame's (so a moving surface reprojects); the normal and tangent are this frame's.
  #ifdef INSTANCED
    LOAD_MATERIAL(materialRow); // what Vertex() reads of the material
  #endif
    float3 nWS = mul(float4(ln, 0.0), world).xyz;
    float3 tWS = mul(float4(lt, 0.0), world).xyz;
    float4 color = input.color * tint;
    {
        float3 nPrev = nWS;
        float3 tPrev = tWS;
        SurfaceVertexApply(prevWorldPos.xyz, nPrev, tPrev, lpPrev, input.uv, color, PrevSceneTime);
    }
    SurfaceVertexApply(worldPos.xyz, nWS, tWS, lp, input.uv, color, SceneTime);
#endif
    o.clip      = mul(worldPos, ViewProj);
#ifdef SURFACE_PROGRAM
    o.normalWS  = normalize(nWS);
    o.color     = color;
    o.uv        = input.uv;
    o.tangentWS = float4(tWS, input.tangent.w);
#else
    o.normalWS  = normalize(mul(float4(ln, 0.0), world).xyz);
    o.color     = input.color * tint;                           // vertex color * per-instance tint
    o.uv        = input.uv;                                     // consume the full vertex layout
    o.tangentWS = float4(mul(float4(lt, 0.0), world).xyz, input.tangent.w);
#endif
    o.worldPos  = worldPos.xyz;
#ifndef NO_MOTION
    o.curClip   = o.clip;                                        // (jitter is baked into ViewProj; PS unjitters)
    o.prevClip  = mul(prevWorldPos, PrevViewProj);
#endif
#if defined(INSTANCED) && defined(MATERIAL_TABLE)
    o.fade        = MaterialFadeOf(drawOffsets.w);               // the instance's fade
    o.materialRow = materialRow;                                 // and its material
#elif defined(INSTANCED)
    o.fade      = asfloat(drawOffsets.w);                        // the instance's fade
#else
    o.fade      = Fade;                                          // the object's fade
  #ifdef MATERIAL_TABLE
    o.materialRow = 0u;                                          // an object alone has no table
  #endif
#endif
    return o;
}
