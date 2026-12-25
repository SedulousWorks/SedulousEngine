using System;
using Sedulous.Core;

namespace Sedulous.Render;

/// The per view constants the mesh shaders read.
///
/// These five structs are the GPU LAYOUT CONTRACT: each mirrors a block the shader declares,
/// so a field reordered here and not there silently reads the wrong bytes. The tests pin
/// their sizes for that reason.
[CRepr]
struct MeshViewData
{
	public Float4x4 ViewProj = .Identity();
	/// View space depth, which the clustering and the cascade select both read.
	public Float4x4 View = .Identity();
	/// World into each cascade's light clip space.
	public Float4x4[ShadowCascades.Count] CascadeViewProj = .(.Identity(), .Identity(),
		.Identity(), .Identity());

	public Float3 CameraPos = .(0, 0, 0);
	/// As a float, mirroring the shader's own declaration.
	public float LightCount = 0.0f;

	public uint32 LightOffset = 0;
	public int32 ClusterViewportX = 0;
	public int32 ClusterViewportY = 0;
	/// Below nought means there is no environment, and the shading falls back to flat ambient.
	public float IblMaxLod = -1.0f;

	public uint32 ClusterGridX = 0;
	public uint32 ClusterGridY = 0;
	public uint32 ClusterSliceCount = 0;
	public uint32 ClusterTileSize = 0;

	public float ClusterNear = 0.0f;
	public float ClusterFar = 0.0f;
	public float ClusterLogScale = 0.0f;
	public float ClusterLogBias = 0.0f;

	public Float3 Ambient = .(0, 0, 0);
	public float ShadowCascadeCount = 0.0f;

	public Float4 CascadeSplitFar = .(0, 0, 0, 0);
	public Float4 CascadeTexelSize = .(0, 0, 0, 0);

	public float ShadowNormalBias = 0.0f;
	public float ShadowDepthBias = 0.0f;
	public float CascadeLayerBase = 0.0f;
	public uint32 LocalShadowBase = 0;

	/// Last frame's world into clip, for the motion vectors.
	public Float4x4 PrevViewProj = .Identity();
	/// This frame's NDC jitter (TAA).
	public Float2 Jitter = .(0, 0);
	/// Last frame's, which unjitters the motion vectors.
	public Float2 PrevJitter = .(0, 0);

	/// This view's scene's first record in the probe records (scenes' records are
	/// concatenated per frame).
	public uint32 ProbeBase = 0;
	/// Its reflection probes, the shader's loop bound; nought is none, the global IBL alone.
	public uint32 ProbeCount = 0;
	public uint32 ProbePad0 = 0;
	public uint32 ProbePad1 = 0;

	/// The cascades' far fade width, in world units.
	public float ShadowFarFade = 40.0f;
	/// The shadow map's uv Y sign, which the backend decides.
	public float ShadowUvYSign = 0.0f;
	public float ShadowPad0 = 0.0f;
	public float ShadowPad1 = 0.0f;
	/// The semantic debug view; nought is off.
	public uint32 DebugMode = 0;
	public uint32 DebugPad0 = 0;
	public uint32 DebugPad1 = 0;
	public uint32 DebugPad2 = 0;
	/// The sky lighting dimmer (diffuse image lighting).
	public float IblDiffuse = 1.0f;
	/// The sky reflection dimmer (specular image lighting).
	public float IblSpecular = 1.0f;
	/// The view's scene clock in seconds: the WIND sway, a surface's Time().
	public float SceneTime = 0.0f;
	/// Last frame's, so the previous position sways with it for the motion vectors.
	public float PrevSceneTime = 0.0f;

	public this() {}
}

/// One element of the per instance structured buffer.
[CRepr]
struct MeshInstanceData
{
	public Float4x4 World = .Identity();
	public Float4x4 PrevWorld = .Identity();
	public Color Tint = .(1, 1, 1, 1);

	public this() {}

	public this(Float4x4 world, Float4x4 prevWorld, Color tint)
	{
		World = world;
		PrevWorld = prevWorld;
		Tint = tint;
	}
}

/// An instanced draw's set, cbuffer InstanceSet (instance_fade.hlsli), bound in set one beside
/// the instances in the forward, shadow and pick passes: its distance fade's window (an end at
/// or below nought is none), its instance count (each instance's rank in the fade is (index +
/// 0.5) over it), and the entity an instanced set picks as (index plus one and generation;
/// nought is each instance's own id). An instanced set's instances share their draw offsets with
/// every other set, so its material's row in the material table is here (the row plus one;
/// nought is each instance's own).
[CRepr]
struct MeshInstanceSetData
{
	public float FadeStart = 0.0f;
	public float FadeEnd = 0.0f;
	public uint32 InstanceCount = 1;
	public uint32 MaterialRow = 0;
	public uint32 PickIndex = 0;
	public uint32 PickGeneration = 0;
	public uint32 Pad1 = 0;
	public uint32 Pad2 = 0;

	public this() {}
}

/// The uint4 an instanced draw reads per instance from its DrawOffsets storage buffer (set one,
/// binding two, at SV_InstanceID), one entry per instance, in two layouts by pass. This is the
/// forward's and the shadow depth's (forward_vs and shadow_depth_vs.hlsli): written by their
/// instanced fills, the shared MultiMesh ramp and a skinned set's per instance offsets. The fade
/// is a float whose bits travel in the uint4's w; the shader reads it with asfloat. A depth fill
/// writes nought (a faded run is never prepassed, so the forward reuses only solid ranges).
///
/// Each draw's run is bound at its own dynamic offset and every instanced draw starts at
/// instance nought, where SV_InstanceID counts from nought on every backend.
[CRepr]
struct MeshDrawOffsets
{
	/// Into the draw's Instances[].
	public uint32 InstanceIndex = 0;
	/// The instance's first bone matrix (skinned); nought otherwise.
	public uint32 BoneBase = 0;
	/// Last frame's bone base, for the motion vectors.
	public uint32 PrevBoneBase = 0;
	/// The screen door fade, nought being solid (the forward pass's DITHER variant).
	public float Fade = 0.0f;

	public this() {}

	public this(uint32 instanceIndex, uint32 boneBase, uint32 prevBoneBase, float fade)
	{
		InstanceIndex = instanceIndex;
		BoneBase = boneBase;
		PrevBoneBase = prevBoneBase;
		Fade = fade;
	}
}

/// The forward's per instance entry under MATERIAL_TABLE (material_table.hlsli): the fade's lane
/// holds the material's first row in the material table too. The same sixteen bytes as
/// MeshDrawOffsets: both forms share one ring's stride.
[CRepr]
struct MeshTableDrawOffsets
{
	public const uint32 cRowBits = 22;
	public const uint32 cMaxRows = 1 << cRowBits;
	public const uint32 cFadeSteps = (1 << (32 - cRowBits)) - 1;

	public uint32 InstanceIndex = 0;
	public uint32 BoneBase = 0;
	public uint32 PrevBoneBase = 0;
	/// The row in the low bits, the fade above it in cFadeSteps steps.
	public uint32 Material = 0;

	public this() {}

	public this(uint32 instanceIndex, uint32 boneBase, uint32 prevBoneBase, uint32 material)
	{
		InstanceIndex = instanceIndex;
		BoneBase = boneBase;
		PrevBoneBase = prevBoneBase;
		Material = material;
	}

	/// A row and a fade in one value.
	public static uint32 Pack(uint32 row, float fade)
	{
		let steps = Math.Clamp(fade, 0.0f, 1.0f) * (float)cFadeSteps;
		return row | ((uint32)(steps + 0.5f) << cRowBits);
	}
}

/// The depth prepass's and the shadows' draw offsets under MATERIAL_TABLE
/// (shadow_depth_vs.hlsli), which read neither the previous bones nor the fade: the instance, its
/// bone base, the threshold the built in program tests a cut-out's albedo alpha against, and the
/// material's row in the material table. The same sixteen bytes as MeshDrawOffsets: both forms
/// share one ring's stride.
[CRepr]
struct MeshDepthTableDrawOffsets
{
	public uint32 InstanceIndex = 0;
	public uint32 BoneBase = 0;
	public float Cutoff = 0.0f;
	public uint32 MaterialRow = 0;

	public this() {}

	public this(uint32 instanceIndex, uint32 boneBase, float cutoff, uint32 materialRow)
	{
		InstanceIndex = instanceIndex;
		BoneBase = boneBase;
		Cutoff = cutoff;
		MaterialRow = materialRow;
	}
}

/// The pick pass's per instance entry (DrawOffsets in pick_ids_vs.hlsli): the instance and bone
/// base, then the entity's id. Its instanced fill writes them per draw; a MultiMesh set's pick
/// draw binds the pick part of the ramp or of the set's offsets, whose ids are nought (the set
/// picks as its InstanceSet's entity). The same sixteen bytes as MeshDrawOffsets: both passes'
/// entries share one ring's stride, and one buffer holds a set's two parts.
[CRepr]
struct MeshPickDrawOffsets
{
	/// Into the draw's Instances[].
	public uint32 InstanceIndex = 0;
	/// The instance's first bone matrix (skinned); nought otherwise.
	public uint32 BoneBase = 0;
	/// The entity's generation.
	public uint32 PickGeneration = 0;
	/// The entity's index plus one, nought being nothing.
	public uint32 PickIndex = 0;

	public this() {}

	public this(uint32 instanceIndex, uint32 boneBase, uint32 pickGeneration, uint32 pickIndex)
	{
		InstanceIndex = instanceIndex;
		BoneBase = boneBase;
		PickGeneration = pickGeneration;
		PickIndex = pickIndex;
	}
}

/// The depth only pass's constants: the light's matrix, the camera a faded set fades from, and
/// the scene clock.
[CRepr]
struct MeshShadowViewData
{
	public Float4x4 LightViewProj = .Identity();
	/// The CAMERA's position: an instance fade is by camera distance, not the light's.
	public Float3 Camera = .(0, 0, 0);
	/// One when the pass couples to a camera, so a faded set fades; a pass with none draws every
	/// instance.
	public uint32 FadeFromCamera = 0;
	/// The scene clock in seconds: the WIND sway, a surface's Time().
	public float SceneTime = 0.0f;
	public float Pad0 = 0.0f;
	public float Pad1 = 0.0f;
	public float Pad2 = 0.0f;

	public this() {}

	public this(Float4x4 lightViewProj)
	{
		LightViewProj = lightViewProj;
	}
}

/// The pick pass's set nought view, the PickView block of pick_ids.vs: the cropped world to
/// clip, the scene clock and the camera the instance fade measures from. An instanced set's own
/// id is its InstanceSet's. Shares the shadow view ring's slots.
[CRepr]
struct MeshPickViewData
{
	public Float4x4 ViewProj = .Identity();
	/// The scene clock in seconds: the WIND sway (the pick follows the swayed card), a
	/// surface's Time().
	public float SceneTime = 0.0f;
	public float Pad0 = 0.0f;
	public float Pad1 = 0.0f;
	public float Pad2 = 0.0f;
	/// The camera's position, the instance fade's distance.
	public Float3 Camera = .(0, 0, 0);
	public float Pad3 = 0.0f;

	public this() {}
}
