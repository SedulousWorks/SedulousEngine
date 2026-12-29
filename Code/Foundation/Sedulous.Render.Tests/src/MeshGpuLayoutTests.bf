using System;
using Sedulous.Core;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The mesh shaders' layout contract.
///
/// Each of these mirrors a block the shader declares. A field reordered or resized on one
/// side and not the other reads the wrong bytes and shows up as geometry in the wrong place,
/// which is a long way from the cause. These pin the sizes so the drift is caught here.
class MeshGpuLayoutTests
{
	[Test]
	public static void TheInstanceElementIsWhatTheShaderDeclares()
	{
		Test.Assert(sizeof(MeshInstanceData) == 144);
	}

	[Test]
	public static void TheShadowViewBlockCarriesTheWindAndFadeLanes()
	{
		Test.Assert(sizeof(MeshShadowViewData) == 96);
		Test.Assert(sizeof(MeshPickViewData) == 96); // cbuffer PickView in pick_ids.vs
		Test.Assert(sizeof(MeshInstanceSetData) == 32); // cbuffer InstanceSet in instance_fade.hlsli
	}

	/// The per instance entry is one uint4, which is what the shaders' StructuredBuffer<uint4>
	/// DrawOffsets reads, in either pass's layout: the forward and depth's
	/// (instance, bone base, last frame's bone base, the fade's bits) and the pick's (instance,
	/// bone base, generation, index plus one), one ring's stride for both.
	[Test]
	public static void TheOffsetsAttributeIsFourWordsInEitherLayout()
	{
		Test.Assert(sizeof(MeshDrawOffsets) == 16);
		Test.Assert(offsetof(MeshDrawOffsets, InstanceIndex) == 0);
		Test.Assert(offsetof(MeshDrawOffsets, BoneBase) == 4);
		Test.Assert(offsetof(MeshDrawOffsets, PrevBoneBase) == 8);
		Test.Assert(offsetof(MeshDrawOffsets, Fade) == 12);
		Test.Assert(sizeof(MeshPickDrawOffsets) == 16);
		Test.Assert(offsetof(MeshPickDrawOffsets, InstanceIndex) == 0);
		Test.Assert(offsetof(MeshPickDrawOffsets, BoneBase) == 4);
		Test.Assert(offsetof(MeshPickDrawOffsets, PickGeneration) == 8);
		Test.Assert(offsetof(MeshPickDrawOffsets, PickIndex) == 12);
	}

	/// Every block has to sit on a sixteen byte boundary, since that is what a constant
	/// buffer's own packing rules assume throughout.
	[Test]
	public static void EveryBlockIsSixteenByteAligned()
	{
		Test.Assert((sizeof(MeshViewData) % 16) == 0);
		Test.Assert((sizeof(MeshInstanceData) % 16) == 0);
		Test.Assert((sizeof(MeshShadowViewData) % 16) == 0);
		Test.Assert((sizeof(MeshPickViewData) % 16) == 0);
		Test.Assert((sizeof(MeshDrawOffsets) % 16) == 0);
	}

	/// The view block is handed out of a ring whose slot is a fixed size, so it must fit.
	[Test]
	public static void TheViewBlockFitsItsRingSlot()
	{
		Test.Assert(sizeof(MeshViewData) == 656, "view.hlsli's View");
		Test.Assert(sizeof(MeshViewData) <= 1024);
	}

	/// The mirrors the passes push or upload, each the size its shader's block is
	/// (Integration.ShaderBlocks checks them member by member).
	[Test]
	public static void EachPassMirrorIsItsBlocksSize()
	{
		Test.Assert(sizeof(GpuLight) == GpuLight.SizeInBytes);
		Test.Assert(sizeof(GpuLocalShadow) == GpuLocalShadow.SizeInBytes);
		Test.Assert(sizeof(TonemapPush) == 96); // twenty floats and the fade
		Test.Assert(sizeof(FxaaPush) == 40);
		Test.Assert(sizeof(ExposurePush) == 32);
		Test.Assert(sizeof(DebugGeomPush) == 64);
		Test.Assert(sizeof(DebugScreenPush) == 16);
		Test.Assert(sizeof(GpuSpriteView) == 128);
	}

	/// A shadow or pick view block is handed out at a dynamic offset, whose alignment is the slot
	/// size.
	[Test]
	public static void AViewBlockFitsItsDynamicSlot()
	{
		Test.Assert(sizeof(MeshShadowViewData) <= 256);
		Test.Assert(sizeof(MeshPickViewData) <= 256);
	}

	/// The probe record is four vectors of four, which the probe system's own buffer stride
	/// and the shading's declaration both assume.
	[Test]
	public static void TheProbeRecordIsFourVectors()
	{
		Test.Assert(sizeof(GpuProbe) == 64);
	}

	/// The push blocks stay within the portable limit, which is the smallest any backend
	/// guarantees.
	[Test]
	public static void ThePushBlocksStayWithinThePortableLimit()
	{
		Test.Assert(sizeof(SsgiPush) <= 128);
		Test.Assert(sizeof(SsgiDownPush) <= 128);
		Test.Assert(sizeof(SsgiBlurPush) <= 128);
		Test.Assert(sizeof(SsgiResolvePush) <= 128);
		// HLSL starts the resolve's float4 block on a 16 byte boundary; the C side must too.
		Test.Assert(offsetof(SsgiResolvePush, ViewToWorld) == 64);
		Test.Assert(sizeof(SsrPush) <= 128);
		Test.Assert(sizeof(SsrResolvePush) <= 128);
		Test.Assert(sizeof(DebugBlitPush) <= 128);
		Test.Assert(sizeof(IblPush) <= 128);
		Test.Assert(sizeof(ProbePrefilterPush) <= 128);
	}

	/// The decal's constants are read as a uniform block rather than a push, being far too
	/// large for one, so only their alignment matters here.
	[Test]
	public static void TheDecalBlockIsSixMatricesAndVectors()
	{
		Test.Assert(sizeof(DecalUniforms) == 240);
	}

	/// A sprite's instance record is nine vectors of four, which the vertex layout's nine
	/// attributes step over, each field at the offset sprite_common.hlsli reads it from.
	[Test]
	public static void TheSpriteInstanceIsNineVectors()
	{
		Test.Assert(sizeof(SpriteInstance) == 144);
		Test.Assert(offsetof(SpriteInstance, Position) == 0);
		Test.Assert(offsetof(SpriteInstance, Width) == 12);
		Test.Assert(offsetof(SpriteInstance, Height) == 16);
		Test.Assert(offsetof(SpriteInstance, Orientation) == 20);
		Test.Assert(offsetof(SpriteInstance, Offset) == 24);
		Test.Assert(offsetof(SpriteInstance, Tint) == 32);
		Test.Assert(offsetof(SpriteInstance, UvRect) == 48);
		Test.Assert(offsetof(SpriteInstance, AxisRight) == 64);
		Test.Assert(offsetof(SpriteInstance, AxisUp) == 80);
		Test.Assert(offsetof(SpriteInstance, UvRotated) == 96);
		Test.Assert(offsetof(SpriteInstance, Roll) == 100);
		Test.Assert(offsetof(SpriteInstance, DistortionShape) == 112);
		Test.Assert(offsetof(SpriteInstance, DistortionStrength) == 116);
		Test.Assert(offsetof(SpriteInstance, DistortionScroll) == 120);
		Test.Assert(offsetof(SpriteInstance, DistortionRadius) == 128);
		Test.Assert(offsetof(SpriteInstance, DistortionWidth) == 132);
	}
}
