using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// Replacing GPU resources while frames in flight may use them: the renderer destroys what it
/// replaces at once, and the device keeps it until the GPU is done, so nothing waits for the GPU
/// (a wait inside a frame drops the frame on the web) and no pass keeps a retire list of its own.
/// And a cache keyed on view handles never hands back a group built over a destroyed view.
class ReplaceInFlightTests
{
	static TextureViewHandle MakeView(IDevice device, out TextureHandle texture)
	{
		texture = device.CreateTexture(TextureDesc.RenderTarget(.RGBA8Unorm, 4, 4, 1, "ReplaceInFlightTests.MakeView")).Value;
		return device.CreateTextureView(texture, .() { Label = "ReplaceInFlightTests.MakeView" }).Value;
	}

	/// A group over an empty layout; the layout is left to the device's teardown.
	static BindGroupHandle MakeBindGroup(IDevice device)
	{
		let layout = device.CreateBindGroupLayout(.() { Label = "ReplaceInFlightTests.MakeBindGroup" }).Value;
		return device.CreateBindGroup(.() { Layout = layout, Label = "ReplaceInFlightTests.MakeBindGroup" }).Value;
	}

	[Test]
	public static void AUniformRingGrowsMidFrameWithoutWaitingForTheGpuAndItsOldBufferGoes()
	{
		let device = scope NullDevice();
		let ring = scope DynamicUniformRing(device, 2, 256, .Uniform | .CopyDst, "test.ring");
		Test.Assert(ring.Reserve(4));
		let first = ring.Buffer;
		Test.Assert(first.IsValid);
		let waitsBefore = device.WaitCount;
		Test.Assert(ring.Reserve(64)); // a frame asked for more than the ring held
		Test.Assert(ring.Buffer != first);
		Test.Assert(device.Describe(first) == null, "destroyed, the device keeping it for frames in flight");
		Test.Assert(device.WaitCount == waitsBefore, "and never a wait for the GPU");
	}

	[Test]
	public static void ABindGroupCacheNeverHandsBackAGroupBuiltOverADestroyedView()
	{
		let device = scope NullDevice();
		TextureHandle texture;
		var view = MakeView(device, out texture);
		let cache = scope BindGroupCache<1>();
		var inputs = BindGroupInputs<1>();
		inputs.Set(0, view, 1);
		cache.Store(view, inputs, MakeBindGroup(device));
		Test.Assert(cache.Find(view, inputs, var stale).IsValid);

		// The view goes and a new one is made in its slot, with the same generation as before.
		let old = view;
		device.DestroyTextureView(ref view);
		device.DestroyTexture(ref texture);
		let fresh = MakeView(device, out texture);
		Test.Assert(fresh.Index == old.Index);
		var freshInputs = BindGroupInputs<1>();
		freshInputs.Set(0, fresh, 1);
		Test.Assert(!cache.Find(fresh, freshInputs, out stale).IsValid, "another handle: no group for it");
		Test.Assert(!stale.IsValid);
		cache.Release(scope (group) => { var doomed = group; device.DestroyBindGroup(ref doomed); });
		var freshView = fresh;
		device.DestroyTextureView(ref freshView);
		device.DestroyTexture(ref texture);
	}

	[Test]
	public static void ACacheKeyedOnViewsDropsTheGroupsOfDestroyedViewsAndOnlyThose()
	{
		let device = scope NullDevice();
		TextureHandle keptTexture;
		TextureHandle goneTexture;
		var kept = MakeView(device, out keptTexture);
		var gone = MakeView(device, out goneTexture);
		let groups = scope Dictionary<TextureViewHandle, BindGroupHandle>();
		groups[kept] = MakeBindGroup(device);
		groups[gone] = MakeBindGroup(device);
		let goneGroup = groups[gone];
		let goneKey = gone;
		device.DestroyTextureView(ref gone);

		BindGroups.DropGroupsOfDestroyedViews(device, groups);
		Test.Assert(groups.Count == 1);
		Test.Assert(groups.ContainsKey(kept));
		Test.Assert(!groups.ContainsKey(goneKey));
		Test.Assert(!device.LayoutOf(goneGroup).IsValid, "its group destroyed");
		BindGroups.DropGroupsOfDestroyedViews(device, groups); // nothing more to drop
		Test.Assert(groups.Count == 1);

		for (var group in ref groups.Values)
			device.DestroyBindGroup(ref group);
		device.DestroyTextureView(ref kept);
		device.DestroyTexture(ref keptTexture);
		device.DestroyTexture(ref goneTexture);
	}

	/// A quality level's shadows tier sizes the cascades and the atlas; a frame slot made at
	/// another size remakes its textures when it next prepares, the old ones destroyed (the
	/// device keeps them while frames in flight sample them).
	[Test]
	public static void ANewShadowResolutionRemakesEachSlotsTexturesDestroyingTheOld()
	{
		let device = scope NullDevice();
		let shadows = scope ShadowSystem(device, 2);
		Test.Assert(shadows.Initialize() case .Ok);

		// The sizes before the levels: 1024 cascades, a 2048 atlas of 512 tiles.
		let cascades = shadows.PrepareFrame(0, 1);
		Test.Assert(cascades.IsValid);
		Test.Assert(device.Describe(device.TextureOf(cascades)).Width == 1024);
		let atlas = shadows.PrepareAtlas(0);
		Test.Assert(atlas.IsValid);
		Test.Assert(device.Describe(device.TextureOf(atlas)).Width == 2048);
		Test.Assert(shadows.AtlasTileCapacity == 16);
		let atlasGeneration = shadows.AtlasGeneration;

		// The same sizes again: nothing is remade.
		Test.Assert(shadows.PrepareFrame(0, 1) == cascades);
		Test.Assert(shadows.PrepareAtlas(0) == atlas);

		// Low: 512 cascades, a 1024 atlas of 256 tiles, still 16 of them.
		shadows.SetResolutions(512, 256);
		Test.Assert(shadows.Resolution == 512);
		Test.Assert(shadows.AtlasResolution == 1024);
		let smaller = shadows.PrepareFrame(0, 1);
		Test.Assert(smaller.IsValid);
		Test.Assert(device.Describe(device.TextureOf(smaller)).Width == 512);
		let smallerAtlas = shadows.PrepareAtlas(0);
		Test.Assert(smallerAtlas.IsValid);
		Test.Assert(device.Describe(device.TextureOf(smallerAtlas)).Width == 1024);
		Test.Assert(shadows.AtlasTileCapacity == 16);
		Test.Assert(shadows.AtlasGeneration != atlasGeneration, "the cached static tiles redraw");
		Test.Assert(!device.IsLive(cascades), "each old texture and its views destroyed");
		Test.Assert(!device.IsLive(atlas));

		// Only the cascades change: the atlas, at the same tile, stays.
		let kept = shadows.AtlasGeneration;
		shadows.SetResolutions(768, 256);
		Test.Assert(device.Describe(device.TextureOf(shadows.PrepareFrame(0, 1))).Width == 768);
		Test.Assert(shadows.PrepareAtlas(0) == smallerAtlas);
		Test.Assert(shadows.AtlasGeneration == kept);
	}
}
