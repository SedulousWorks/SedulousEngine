// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// A distortion surface's forward program, after its text: the engine's vertex stage (with the
// author's Vertex() in it) as VSMain, and a pixel stage, PSMain, that runs Surface() and writes
// how far to move the picture behind it into the view's offset image, as a distorting sprite or
// particle does. No lighting runs. The offset is Surface()'s distortion, in world units along the
// surface's tangent and bitangent, times the material's DistortionStrength and the surface's alpha,
// carried to the screen through the surface's own perspective.
#ifndef SURFACE_FORWARD_DISTORTION_HLSLI
#define SURFACE_FORWARD_DISTORTION_HLSLI

#define FORWARD_VS_ENTRY VSMain
#include "forward_vs.hlsli"
#include "forward_ps.hlsli"
#include "distortion_common.hlsli"

float4 PSMain(VSOutput input) : SV_Target0 {
    LOAD_MATERIAL(input.materialRow);
    SurfaceOutput s = SurfaceEvaluate(input.worldPos, input.normalWS, input.tangentWS, input.uv,
                                      input.color, ViewEyeFor(input.worldPos), input.clip,
                                      SceneTime);

    // The surface's tangent frame; a degenerate tangent moves nothing.
    float3 N = normalize(input.normalWS);
    float3 T = input.tangentWS.xyz - N * dot(input.tangentWS.xyz, N);
    float  tLen = length(T);
    if (tLen <= 1e-4) {
        return DistortionOutput(float2(0.0, 0.0), input.clip.z);
    }
    T /= tLen;
    float3 B = cross(N, T) * input.tangentWS.w;

    float4 clip = mul(float4(input.worldPos, 1.0), ViewProj);
    float2 along = s.distortion * SurfaceDistortionStrength() * s.alpha;
    float2 ndc = (along.x * DistortionNdcPerWorld(ViewProj, clip, T))
               + (along.y * DistortionNdcPerWorld(ViewProj, clip, B));
    return DistortionOutput(ndc, input.clip.z);
}

#endif
