using System;
using Sedulous.Core;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.Shaders;

namespace Sedulous.Materials.PipelineCache.Tests;

/// Building, caching, and rebuilding a pipeline when its shader is reloaded.
class PipelineStateCacheTests
{
	[Test]
	public static void APipelineIsBuiltOnceAndServedThereafter()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");
		let config = PipelineConfig.ForOpaqueMesh("forward");

		let first = fixture.Cache.GetPipeline(config, fixture.Layout);
		Test.Assert(first.IsValid);
		Test.Assert(fixture.Cache.Size == 1);

		let second = fixture.Cache.GetPipeline(config, fixture.Layout);
		Test.Assert(second == first, "a cache hit, not a rebuild");
		Test.Assert(fixture.Cache.Size == 1);
	}

	/// The reload path: invalidating bumps the shader's version, and the next request
	/// notices on a single integer compare.
	[Test]
	public static void AReloadedShaderRebuildsAndDestroysTheStalePipeline()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");
		let config = PipelineConfig.ForOpaqueMesh("forward");

		let original = fixture.Cache.GetPipeline(config, fixture.Layout);
		Test.Assert(original.IsValid);
		let live = ((NullDevice)fixture.Device).LiveRenderPipelineCount;

		fixture.Shaders.InvalidateShader("forward");

		let rebuilt = fixture.Cache.GetPipeline(config, fixture.Layout);
		Test.Assert(rebuilt.IsValid);
		Test.Assert(rebuilt != original, "built against the new shader");
		Test.Assert(fixture.Cache.Size == 1, "the same key, replaced in place");
		// The stale one left the device's table; the device keeps it while a frame in flight
		// draws with it.
		Test.Assert(((NullDevice)fixture.Device).LiveRenderPipelineCount == live);
	}

	/// And once rebuilt it settles: a second request at the same version is a hit again,
	/// so polling does not rebuild every frame after a reload.
	[Test]
	public static void TheRebuiltPipelineIsThenCachedAgain()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");
		let config = PipelineConfig.ForOpaqueMesh("forward");

		fixture.Cache.GetPipeline(config, fixture.Layout);
		fixture.Shaders.InvalidateShader("forward");

		let rebuilt = fixture.Cache.GetPipeline(config, fixture.Layout);
		let builds = fixture.Cache.BuildAttempts;
		Test.Assert(fixture.Cache.GetPipeline(config, fixture.Layout) == rebuilt);
		Test.Assert(fixture.Cache.BuildAttempts == builds, "one rebuild, not two");
	}

	/// Invalidating a DIFFERENT shader leaves this one alone: the version is per shader,
	/// which is what keeps one reload from rebuilding the whole cache.
	[Test]
	public static void InvalidatingAnotherShaderDoesNotRebuildThisOne()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");
		fixture.CookBothStages("unlit");

		let config = PipelineConfig.ForOpaqueMesh("forward");
		let original = fixture.Cache.GetPipeline(config, fixture.Layout);

		fixture.Shaders.InvalidateShader("unlit");
		Test.Assert(fixture.Cache.GetPipeline(config, fixture.Layout) == original);
	}

	/// Distinct render state is a distinct entry, which is the reason the config hashes by
	/// content.
	[Test]
	public static void DifferentRenderStateIsADifferentEntry()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");

		let opaque = fixture.Cache.GetPipeline(PipelineConfig.ForOpaqueMesh("forward"),
			fixture.Layout);
		let transparent = fixture.Cache.GetPipeline(PipelineConfig.ForTransparentMesh("forward"),
			fixture.Layout);

		Test.Assert(opaque.IsValid);
		Test.Assert(transparent.IsValid);
		Test.Assert(opaque != transparent);
		Test.Assert(fixture.Cache.Size == 2);
	}

	/// The target format is part of the key too: the same material drawn into an HDR target
	/// and an LDR one needs two pipelines.
	[Test]
	public static void TheColourOverrideIsPartOfTheKey()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");
		let config = PipelineConfig.ForOpaqueMesh("forward");

		let plain = fixture.Cache.GetPipeline(config, fixture.Layout);
		let hdr = fixture.Cache.GetPipeline(config, fixture.Layout, .RGBA16Float);

		Test.Assert(plain != hdr);
		Test.Assert(fixture.Cache.Size == 2);
	}

	/// A depth only config needs no fragment stage at all, so it builds against a shader
	/// that has only a vertex variant cooked.
	[Test]
	public static void ADepthOnlyConfigBuildsWithoutAFragmentShader()
	{
		let fixture = scope PipelineCacheFixture();
		// Deliberately no fragment variant.
		fixture.Cook("shadow", .Vertex);

		var config = PipelineConfig.ForOpaqueMesh("shadow");
		config.DepthOnly = true;
		config.VertexLayout = .PositionOnly;

		Test.Assert(fixture.Cache.GetPipeline(config, fixture.Layout).IsValid);
	}

	/// A shader with no vertex variant cannot produce a pipeline, and the failure is null
	/// rather than a half built one.
	[Test]
	public static void AMissingVertexVariantFailsTheBuild()
	{
		let fixture = scope PipelineCacheFixture();
		let config = PipelineConfig.ForOpaqueMesh("absent");

		Test.Assert(!fixture.Cache.GetPipeline(config, fixture.Layout).IsValid);
		// The entry is still recorded, so a later request after the shader arrives finds
		// it and rebuilds rather than retrying from nothing every draw.
		Test.Assert(fixture.Cache.Size == 1);
	}

	/// And a config that DOES want a fragment stage fails when only the vertex one exists,
	/// rather than quietly building a pipeline that writes nothing.
	[Test]
	public static void AMissingFragmentVariantFailsAColourBuild()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.Cook("half", .Vertex);

		Test.Assert(!fixture.Cache.GetPipeline(PipelineConfig.ForOpaqueMesh("half"),
			fixture.Layout).IsValid);
	}

	/// A failed entry rebuilds once its shader turns up, without needing the cache cleared.
	[Test]
	public static void AFailedEntryRecoversWhenTheShaderArrives()
	{
		let fixture = scope PipelineCacheFixture();
		let config = PipelineConfig.ForOpaqueMesh("late");

		Test.Assert(!fixture.Cache.GetPipeline(config, fixture.Layout).IsValid);

		fixture.CookBothStages("late");
		// The version poll is what notices: cooking alone does not bump it, so the
		// invalidation is what a reload would do.
		fixture.Shaders.InvalidateShader("late");

		Test.Assert(fixture.Cache.GetPipeline(config, fixture.Layout).IsValid);
		Test.Assert(fixture.Cache.Size == 1);
	}

	/// Clearing destroys everything live, which is what shutdown wants.
	[Test]
	public static void ClearingEmptiesTheCache()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");

		fixture.Cache.GetPipeline(PipelineConfig.ForOpaqueMesh("forward"), fixture.Layout);
		fixture.Cache.GetPipeline(PipelineConfig.ForSkybox("forward"), fixture.Layout);
		Test.Assert(fixture.Cache.Size == 2);

		let live = ((NullDevice)fixture.Device).LiveRenderPipelineCount;
		fixture.Cache.Clear();
		Test.Assert(fixture.Cache.Size == 0);
		Test.Assert(((NullDevice)fixture.Device).LiveRenderPipelineCount == live - 2);
	}

	/// Every vertex layout and every state preset has to reach a built pipeline, because a
	/// combination that silently fails is a draw that renders nothing.
	[Test]
	public static void EveryPresetBuilds()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("s");

		for (let config in scope PipelineConfig[](
			PipelineConfig.ForOpaqueMesh("s"),
			PipelineConfig.ForTransparentMesh("s"),
			PipelineConfig.ForSkybox("s"),
			PipelineConfig.ForSprites("s"),
			PipelineConfig.ForFullscreen("s")))
		{
			Test.Assert(fixture.Cache.GetPipeline(config, fixture.Layout).IsValid);
		}
		Test.Assert(fixture.Cache.Size == 5);
	}

	/// A skinned draw binds two vertex buffers, and an instanced one only the mesh's (its offsets
	/// are a storage buffer), so the buffer assembly has to hold for each shape.
	[Test]
	public static void TheVertexStreamShapesAllBuild()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("s");

		var skinned = PipelineConfig.ForOpaqueMesh("s");
		skinned.VertexLayout = .SkinnedMesh;
		skinned.Instanced = true;
		Test.Assert(fixture.Cache.GetPipeline(skinned, fixture.Layout).IsValid,
			"mesh and skinning streams");

		var instanced = PipelineConfig.ForOpaqueMesh("s");
		instanced.Instanced = true;
		Test.Assert(fixture.Cache.GetPipeline(instanced, fixture.Layout).IsValid);

		// No vertex input at all, so no buffers to assemble.
		Test.Assert(fixture.Cache.GetPipeline(PipelineConfig.ForFullscreen("s"), fixture.Layout).IsValid);
	}

	/// A fragment stage writing NO colour is a real configuration: a masked shadow pass
	/// discards on alpha and writes only depth. Zero targets must be honoured exactly
	/// rather than falling back to one.
	[Test]
	public static void AZeroTargetFragmentStageIsHonoured()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("masked_shadow");

		var config = PipelineConfig.ForOpaqueMesh("masked_shadow");
		config.ColorTargetCount = 0;

		Test.Assert(fixture.Cache.GetPipeline(config, fixture.Layout).IsValid);
	}

	/// Multiple render targets: the G buffer shape builds, and the aux write flag is part
	/// of the key so a transparent draw over it gets its own pipeline.
	[Test]
	public static void TheMultiTargetShapeBuildsAndTheAuxFlagKeysIt()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("gbuffer");

		var opaque = PipelineConfig.ForOpaqueMesh("gbuffer");
		opaque.ColorTargetCount = 3;
		opaque.ColorFormats[1] = .RGBA16Float;
		opaque.ColorFormats[2] = .RG16Float;

		var blended = opaque;
		blended.BlendMode = .AlphaBlend;
		blended.WriteAuxTargets = false;

		Test.Assert(fixture.Cache.GetPipeline(opaque, fixture.Layout).IsValid);
		Test.Assert(fixture.Cache.GetPipeline(blended, fixture.Layout).IsValid);
		Test.Assert(fixture.Cache.Size == 2, "the aux flag separates them");
	}

	/// A depth-clamp config clamps where the device can, and clips where it cannot: asking for it
	/// without the feature is invalid.
	/// An additive material adds its colour weighted by its alpha, the blend additive particles
	/// draw with: a mesh particle under one fades with its tint's alpha rather than only darkening.
	[Test]
	public static void AnAdditiveMaterialAddsItsColourWeightedByItsAlpha()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("forward");

		var additive = PipelineConfig.ForOpaqueMesh("forward");
		additive.BlendMode = .Additive;
		let pso = ((NullDevice)fixture.Device).RenderPipelineOf(fixture.Cache.GetPipeline(additive, fixture.Layout));
		Test.Assert(pso != null);
		Test.Assert(pso.FirstBlend.HasValue);
		let blend = pso.FirstBlend.Value;
		let expected = BlendState.AlphaAdditive;
		Test.Assert(blend.Color.SrcFactor == .SrcAlpha);
		Test.Assert(blend.Color.DstFactor == .One);
		Test.Assert(blend.Color.Operation == expected.Color.Operation);
		Test.Assert(blend.Alpha.SrcFactor == expected.Alpha.SrcFactor);
		Test.Assert(blend.Alpha.DstFactor == expected.Alpha.DstFactor);
	}

	[Test]
	public static void ADepthClampConfigClampsWhereTheDeviceCanAndClipsWhereItCannot()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("shadow");
		let device = fixture.Device as NullDevice;

		var clipped = PipelineConfig.ForOpaqueMesh("shadow");
		clipped.DepthOnly = true;
		clipped.VertexLayout = .PositionOnly;
		var clamped = clipped;
		clamped.DepthClamp = true;
		Test.Assert(clamped != clipped, "a config of its own");
		Test.Assert(clamped.HashCode != clipped.HashCode);

		var features = device.Features;
		features.DepthClamp = true;
		device.Features = features;
		let clampedPso = ((NullDevice)fixture.Device).RenderPipelineOf(fixture.Cache.GetPipeline(clamped, fixture.Layout));
		Test.Assert(clampedPso != null);
		Test.Assert(!clampedPso.Primitive.DepthClipEnabled);
		let clippedPso = ((NullDevice)fixture.Device).RenderPipelineOf(fixture.Cache.GetPipeline(clipped, fixture.Layout));
		Test.Assert(clippedPso != null);
		Test.Assert(clippedPso.Primitive.DepthClipEnabled);

		// Without the feature: a fresh cache builds the clamped config clipping.
		features.DepthClamp = false;
		device.Features = features;
		let unsupported = scope PipelineStateCache(fixture.Shaders, fixture.Device);
		let fallback = ((NullDevice)fixture.Device).RenderPipelineOf(unsupported.GetPipeline(clamped, fixture.Layout));
		Test.Assert(fallback != null);
		Test.Assert(fallback.Primitive.DepthClipEnabled);
		unsupported.Clear();
	}

	/// Configs apart in any field are apart (the hash left out the slope bias, so a shadow
	/// caster and the camera prepass shared one pipeline); a failed build waits for its shader
	/// to change rather than running again every draw; a pipeline a reload superseded is
	/// destroyed as its replacement is made (nothing freed it before shutdown).
	[Test]
	public static void ConfigsApartInAnyFieldAreApartAndAFailureWaitsForTheShader()
	{
		let fixture = scope PipelineCacheFixture();
		fixture.CookBothStages("shadow");
		let cache = fixture.Cache;

		var caster = PipelineConfig.ForOpaqueMesh("shadow");
		caster.DepthBiasSlopeScale = 1.5f;
		var prepass = caster;
		prepass.DepthBiasSlopeScale = 0.0f;
		let a = cache.GetPipeline(caster, fixture.Layout);
		let b = cache.GetPipeline(prepass, fixture.Layout);
		Test.Assert((a.IsValid) && (b.IsValid));
		Test.Assert(a != b, "two pipelines");
		Test.Assert(cache.Size == 2);

		// A name held elsewhere (a view into other storage) finds the same entry: the name is
		// matched, not where it lives.
		let sameName = scope String("shadow");
		var again = caster;
		again.ShaderName = sameName;
		Test.Assert(cache.GetPipeline(again, fixture.Layout) == a);

		// A shader with no variants fails once, and is not built again on every draw after.
		let broken = PipelineConfig.ForOpaqueMesh("missing");
		Test.Assert(!cache.GetPipeline(broken, fixture.Layout).IsValid);
		let tried = cache.BuildAttempts;
		for (int draw < 10)
			Test.Assert(!cache.GetPipeline(broken, fixture.Layout).IsValid);
		Test.Assert(cache.BuildAttempts == tried);
		fixture.Shaders.InvalidateShader("missing"); // an edit: worth trying again
		cache.GetPipeline(broken, fixture.Layout);
		Test.Assert(cache.BuildAttempts == tried + 1);

		// A pipeline a reload superseded is destroyed as its replacement is made.
		let before = ((NullDevice)fixture.Device).LiveRenderPipelineCount;
		fixture.Shaders.InvalidateShader("shadow");
		Test.Assert(cache.GetPipeline(caster, fixture.Layout) != a);
		Test.Assert(((NullDevice)fixture.Device).LiveRenderPipelineCount == before);
	}
}
