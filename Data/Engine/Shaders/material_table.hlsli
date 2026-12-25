// SPDX-License-Identifier: MIT
// Copyright (c) 2026-Present Robert Campbell

// The material table (the MATERIAL_TABLE variant; MaterialTable): every material's constants
// in one buffer of 16-byte rows, packed as a constant buffer packs them. An instance's draw offsets
// carry its material's first row and its fade in one value (MeshTableDrawOffsets): the row in
// the low 22 bits, the fade above it in 1023 steps. An instanced set's row is in its InstanceSet
// block instead (SetMaterialRow, instance_fade.hlsli).
#ifndef MATERIAL_TABLE_HLSLI
#define MATERIAL_TABLE_HLSLI
#ifdef MATERIAL_TABLE
StructuredBuffer<float4> MaterialRows : register(t3, space1);
uint  MaterialRowOf(uint packed)  { return packed & 0x3FFFFFu; }
float MaterialFadeOf(uint packed) { return float(packed >> 22) / 1023.0; }
#endif
#endif
