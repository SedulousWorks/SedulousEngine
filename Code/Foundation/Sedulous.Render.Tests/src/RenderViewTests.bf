using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.Render;
using Sedulous.Scene;

namespace Sedulous.Render.Tests;

/// A view over a snapshot: what it draws, in what order, and what it culls.
class RenderViewTests
{
	private static Float4x4 Projection() => Float4x4.PerspectiveFovRH(1.0f, 1.0f, 0.1f, 100.0f);

	/// Looking down negative Z from the origin, which is where a right handed camera looks.
	private static ViewCamera LookingForward()
	{
		var camera = ViewCamera();
		camera.View = Float4x4.LookAtRH(.(0, 0, 0), .(0, 0, -1), .(0, 1, 0));
		camera.Projection = Projection();
		camera.FarZ = 100.0f;
		return camera;
	}

	/// A mesh at a distance ahead of the camera.
	private static MeshRenderData AddMeshAt(ExtractedScene scene, float distance, uint16 category)
	{
		let mesh = scene.Add<MeshRenderData>();
		mesh.Category = category;
		mesh.WorldCenter = .(0, 0, -distance);
		mesh.WorldRadius = 1.0f;
		return mesh;
	}

	/// Opaque work sorts FRONT TO BACK, so the nearest draws first and rejects what is behind
	/// it.
	/// A scene size of its own runs the chain at it and remembers the output rectangle; the
	/// same size as the viewport is no scaling at all.
	[Test]
	public static void ASceneSizeSplitsTheSceneFromTheOutput()
	{
		let view = scope RenderView();
		var settings = ViewSettings();
		settings.ViewportX = 160;
		settings.ViewportWidth = 960;
		settings.ViewportHeight = 540;
		settings.Scene = .(1280, 720);
		view.Bind(null, .(), settings, .Invalid, .RGBA8Unorm, 1280, 540);
		Test.Assert(view.IsScaled);
		Test.Assert((view.Width == 1280) && (view.Height == 720), "the chain runs at the scene size");
		Test.Assert((view.ViewportX == 0) && (view.ViewportWidth == 1280) && (view.ViewportHeight == 720));
		Test.Assert((view.OutputWidth == 1280) && (view.OutputHeight == 540));
		Test.Assert((view.OutputViewportX == 160) && (view.OutputViewportWidth == 960) && (view.OutputViewportHeight == 540));

		settings.Scene = .(960, 540);
		view.Bind(null, .(), settings, .Invalid, .RGBA8Unorm, 1280, 540);
		Test.Assert(!view.IsScaled, "the viewport's own size is not a scale");
		Test.Assert((view.Width == 1280) && (view.ViewportX == 160));
	}

	/// A fit's scene size: Letterbox shows the whole image, Crop the centred slice that fills.
	[Test]
	public static void AFitGivesTheSceneSizeAndItsShownSlice()
	{
		let letterbox = SceneSize.FromFit(ContentFit(.(0, 0, 1920, 1080), .(1280, 960), .Letterbox));
		Test.Assert((letterbox.Width == 1280) && (letterbox.Height == 960));
		Test.Assert((letterbox.SourceX == 0.0f) && (letterbox.SourceWidth == 1.0f) && (letterbox.SourceHeight == 1.0f));
		// 4:3 cropped to fill 16:9: the full width, the middle three quarters of the height.
		let crop = SceneSize.FromFit(ContentFit(.(0, 0, 1920, 1080), .(1280, 960), .Crop));
		Test.Assert((crop.SourceX == 0.0f) && (crop.SourceWidth == 1.0f));
		Test.Assert((Math.Abs(crop.SourceHeight - 0.75f) < 1e-4f) && (Math.Abs(crop.SourceY - 0.125f) < 1e-4f));
	}

	/// Far faded vegetation drew as flat grey silhouettes: the depth prepass left the camera
	/// position at the origin, so a set dissolved by its distance from there in depth but from
	/// the camera in colour. Every camera pass builds its context through ForCamera, which
	/// carries the camera whole.
	[Test]
	public static void ACameraPassContextCarriesTheCamerasPositionMatrixAndSceneClock()
	{
		let scene = scope ExtractedScene();
		var camera = ViewCamera();
		camera.Position = .(1200.0f, 80.0f, -640.0f);
		camera.View = Float4x4.LookAtRH(camera.Position, .(1200.0f, 0.0f, -400.0f), .(0, 1, 0));
		camera.Projection = Projection();
		let view = scope RenderView();
		view.Bind(scene, camera, .(), .Invalid, .RGBA8Unorm, 64, 64);

		var context = RenderRecordContext.ForCamera(view, 3.0f, 2.5f);
		Test.Assert(context.View == view);
		Test.Assert((context.CameraPos.X == 1200.0f) && (context.CameraPos.Y == 80.0f) && (context.CameraPos.Z == -640.0f));
		Test.Assert((context.ViewMatrix.M[3][0] == camera.View.M[3][0]) && (context.ViewMatrix.M[3][2] == camera.View.M[3][2]));
		Test.Assert((context.TimeSeconds == 3.0f) && (context.PrevTimeSeconds == 2.5f), "no scene clock: the frame's");

		scene.SetTime(10.0f, 9.5f);
		context = RenderRecordContext.ForCamera(view, 3.0f, 2.5f);
		Test.Assert((context.TimeSeconds == 10.0f) && (context.PrevTimeSeconds == 9.5f), "a scene clock wins");
	}

	[Test]
	public static void OpaqueDrawsSortNearestFirst()
	{
		let scene = scope ExtractedScene();
		let near = AddMeshAt(scene, 5.0f, RenderCategories.Opaque);
		let far = AddMeshAt(scene, 50.0f, RenderCategories.Opaque);

		let view = scope RenderView();
		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);

		let scratch = scope List<DrawItem>();
		view.BuildDrawList(scratch);

		Test.Assert(view.DrawList.Length == 2);
		Test.Assert(view.DrawList[0].Data == near);
		Test.Assert(view.DrawList[1].Data == far);
	}

	/// Blended work sorts BACK TO FRONT, because the order is the result.
	[Test]
	public static void BlendedDrawsSortFurthestFirst()
	{
		let scene = scope ExtractedScene();
		let near = AddMeshAt(scene, 5.0f, RenderCategories.Transparent);
		let far = AddMeshAt(scene, 50.0f, RenderCategories.Transparent);

		let view = scope RenderView();
		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);

		let scratch = scope List<DrawItem>();
		view.BuildDrawList(scratch);

		Test.Assert(view.DrawList[0].Data == far);
		Test.Assert(view.DrawList[1].Data == near);
	}

	/// The CATEGORY outranks depth, so every opaque draw precedes every blended one whatever
	/// their distances.
	[Test]
	public static void EveryOpaqueDrawPrecedesTheBlendedOnes()
	{
		let scene = scope ExtractedScene();
		let blendedNear = AddMeshAt(scene, 1.0f, RenderCategories.Transparent);
		let opaqueFar = AddMeshAt(scene, 90.0f, RenderCategories.Opaque);

		let view = scope RenderView();
		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);

		let scratch = scope List<DrawItem>();
		view.BuildDrawList(scratch);

		Test.Assert(view.DrawList[0].Data == opaqueFar);
		Test.Assert(view.DrawList[1].Data == blendedNear);
	}

	/// Culling rejects what the frustum misses, and counts what it looked at.
	[Test]
	public static void CullingRejectsWhatIsOutsideTheFrustum()
	{
		let scene = scope ExtractedScene();
		AddMeshAt(scene, 10.0f, RenderCategories.Opaque);

		let behind = scene.Add<MeshRenderData>();
		behind.WorldCenter = .(0, 0, 500);
		behind.WorldRadius = 1.0f;

		let view = scope RenderView();
		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);

		let scratch = scope List<DrawItem>();
		view.BuildDrawList(scratch, true);

		Test.Assert(view.SceneItemCount == 2);
		Test.Assert(view.CulledCount == 1);
		Test.Assert(view.DrawList.Length == 1);
	}

	/// With culling OFF nothing is tested, and the counts say so.
	[Test]
	public static void WithoutCullingNothingIsTested()
	{
		let scene = scope ExtractedScene();
		AddMeshAt(scene, 10.0f, RenderCategories.Opaque);

		let behind = scene.Add<MeshRenderData>();
		behind.WorldCenter = .(0, 0, 500);

		let view = scope RenderView();
		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);

		let scratch = scope List<DrawItem>();
		view.BuildDrawList(scratch, false);

		Test.Assert(view.CulledCount == 0);
		Test.Assert(view.DrawList.Length == 2);
	}

	/// A view with no snapshot draws nothing rather than faulting.
	[Test]
	public static void AnUnboundViewDrawsNothing()
	{
		let view = scope RenderView();
		let scratch = scope List<DrawItem>();

		view.BuildDrawList(scratch);
		Test.Assert(view.DrawList.IsEmpty);
		Test.Assert(view.SceneItemCount == 0);
	}

	/// A stated viewport is a SUB RECTANGLE of the target; without one the view covers all of
	/// it.
	[Test]
	public static void TheViewportDefaultsToTheWholeTarget()
	{
		let scene = scope ExtractedScene();
		let view = scope RenderView();

		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);
		Test.Assert((view.ViewportX == 0) && (view.ViewportY == 0));
		Test.Assert((view.ViewportWidth == 800) && (view.ViewportHeight == 600));

		var settings = ViewSettings();
		settings.ViewportX = 400;
		settings.ViewportWidth = 400;
		settings.ViewportHeight = 300;
		view.Bind(scene, LookingForward(), settings, .Invalid, .BGRA8Unorm, 800, 600);

		Test.Assert(view.ViewportX == 400);
		Test.Assert((view.ViewportWidth == 400) && (view.ViewportHeight == 300));
		Test.Assert((view.Width == 800) && (view.Height == 600), "the target is still the target");
	}

	/// The jitter shifts clip space by a constant number of pixels, which is what temporal
	/// antialiasing samples between.
	[Test]
	public static void TheProjectionJitterShiftsClipSpace()
	{
		let scene = scope ExtractedScene();
		let view = scope RenderView();
		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);

		let before = view.Camera.Projection;
		view.ApplyProjectionJitter(0.01f, -0.02f);
		let after = view.Camera.Projection;

		Test.Assert(after[2, 0] == before[2, 0] + 0.01f);
		Test.Assert(after[2, 1] == before[2, 1] - 0.02f);
		Test.Assert(after[0, 0] == before[0, 0], "and nothing else moved");
	}

	/// Binding a view again CLEARS its draw list, so a pooled view does not draw the last
	/// frame's scene.
	[Test]
	public static void BindingAgainClearsTheDrawList()
	{
		let scene = scope ExtractedScene();
		AddMeshAt(scene, 10.0f, RenderCategories.Opaque);

		let view = scope RenderView();
		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);

		let scratch = scope List<DrawItem>();
		view.BuildDrawList(scratch);
		Test.Assert(view.DrawList.Length == 1);

		view.Bind(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);
		Test.Assert(view.DrawList.IsEmpty);
	}

	/// The pool hands out views whose addresses are STABLE, so growing it never moves one
	/// somebody already acquired.
	[Test]
	public static void ThePoolHandsOutStableViews()
	{
		let pool = scope RenderViewPool();
		pool.Begin();

		let first = pool.Acquire();
		let second = pool.Acquire();

		Test.Assert(first != second);
		Test.Assert(pool.ActiveCount == 2);
		Test.Assert(pool.At(0) == first);

		// Growing the pool past its capacity leaves the earlier views where they were.
		for (int i < 16)
			pool.Acquire();
		Test.Assert(pool.At(0) == first);
		Test.Assert(pool.At(1) == second);
	}

	/// Beginning REWINDS the pool, keeping the views and their draw list storage.
	[Test]
	public static void BeginningRewindsThePool()
	{
		let pool = scope RenderViewPool();

		pool.Begin();
		let first = pool.Acquire();
		pool.Acquire();
		Test.Assert(pool.ActiveCount == 2);

		pool.Begin();
		Test.Assert(pool.ActiveCount == 0);
		Test.Assert(pool.Acquire() == first, "the same storage comes back");
	}

	/// The opaque debug and identity slots are carried per view, which is what lets an editor
	/// viewport draw a grid that appears only in it.
	[Test]
	public static void TheOpaqueSlotsAreCarriedPerView()
	{
		let view = scope RenderView();
		var sceneDebug = 1;
		var viewDebug = 2;

		view.SetDebugScene(&sceneDebug);
		view.SetDebugView(&viewDebug);
		view.SetSceneKey(SceneKey(3));

		Test.Assert(view.DebugScene == &sceneDebug);
		Test.Assert(view.DebugViewList == &viewDebug);
		Test.Assert(view.SceneKey == SceneKey(3));
	}

	/// The frame gates the cull by BOTH its own switch, on by default, and the view's
	/// setting, which a "draw everything" override clears for an A/B.
	[Test]
	public static void TheFrameGatesCullingByItsSwitchAndTheViewsSetting()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;

		let scene = scope ExtractedScene();
		AddMeshAt(scene, 10.0f, RenderCategories.Opaque);
		let behind = scene.Add<MeshRenderData>();
		behind.WorldCenter = .(0, 0, 500);
		behind.WorldRadius = 1.0f;

		let registry = scope RendererRegistry(); // AddView only builds the draw list
		let frame = scope RenderFrame(device, registry, 2);
		Test.Assert(frame.ViewCulling); // on by default, for every host

		let culled = frame.AddView(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);
		Test.Assert(culled.DrawList.Length == 1);
		Test.Assert(culled.CulledCount == 1);

		// The view opting out draws everything even with the frame's switch on.
		var optOut = ViewSettings();
		optOut.FrustumCull = false;
		let all = frame.AddView(scene, LookingForward(), optOut, .Invalid, .BGRA8Unorm, 800, 600);
		Test.Assert(all.DrawList.Length == 2);
		Test.Assert(all.CulledCount == 0);

		// And the frame's switch off overrides a view that would have culled.
		frame.SetViewCulling(false);
		let none = frame.AddView(scene, LookingForward(), .(), .Invalid, .BGRA8Unorm, 800, 600);
		Test.Assert(none.DrawList.Length == 2);
		Test.Assert(none.CulledCount == 0);
	}

	/// The draw list as it was built before the snapshot's index (each item reached through its
	/// reference for its sphere, category and batch key): the reference the indexed build must
	/// match.
	private static void DrawListByItem(ExtractedScene scene, ViewCamera camera, bool cull, List<DrawItem> list)
	{
		let frustum = BoundingFrustum(camera.ViewProjection);
		let inverseFar = (camera.FarZ > 0.0f) ? (1.0f / camera.FarZ) : 1.0f;
		for (let data in scene.Items)
		{
			if ((data == null) || (cull && (Contains(frustum, BoundingSphere(data.WorldCenter, data.WorldRadius)) == .Disjoint)))
				continue;
			let viewCenter = TransformPoint(data.WorldCenter, camera.View);
			let backToFront = CategoryRegistry.Instance.Sort(data.Category) == .BackToFront;
			let key = SortKeys.MakeSortKey(data.Category, backToFront ? 0 : data.SortBatchKey,
				SortKeys.QuantizeDepth((-viewCenter.Z) * inverseFar, backToFront));
			list.Add(.(key, data));
		}
		DrawItemSorter.RadixSortDrawItems(list, scope List<DrawItem>());
	}

	[Test]
	public static void TheDrawListOverTheSnapshotsIndexListsTheSameItemsInTheSameOrderAsThroughEachItem()
	{
		let scene = scope ExtractedScene();
		var random = Sedulous.Core.Random(7);
		uint16[3] categories = .(RenderCategories.Opaque, RenderCategories.Masked, RenderCategories.Transparent);
		for (uint32 i < 500)
		{
			let mesh = scene.Add<MeshRenderData>();
			float Unit(ref Sedulous.Core.Random r) => (float)(r.NextU32() % 2001) / 1000.0f - 1.0f;
			mesh.WorldCenter = .(Unit(ref random) * 60.0f, Unit(ref random) * 60.0f, Unit(ref random) * 60.0f);
			mesh.WorldRadius = 0.5f + (float)(random.NextU32() % 300) / 100.0f;
			mesh.Category = categories[random.NextU32() % 3];
			mesh.SortBatchKey = random.NextU32() % 16;
		}
		var camera = ViewCamera();
		camera.Projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		camera.FarZ = 100.0f;
		let scratch = scope List<DrawItem>();
		for (let cull in bool[2](true, false))
		{
			let view = scope RenderView();
			view.Bind(scene, camera, .(), .Invalid, .BGRA8Unorm, 64, 64);
			view.BuildDrawList(scratch, cull);
			let expected = DrawListByItem(scene, camera, cull, .. scope .());
			Test.Assert(!cull || (expected.Count < 500), "the frustum culls some of them");
			Test.Assert(view.DrawList.Length == expected.Count);
			for (int i < expected.Count)
				Test.Assert((view.DrawList[i].Data == expected[i].Data) && (view.DrawList[i].Key == expected[i].Key));
		}
	}

	[Test]
	public static void TheSnapshotsIndexHoldsBoundsSortInputsAndKindListsAndIsBuiltAgainAfterTheItemsChange()
	{
		let scene = scope ExtractedScene();
		let plain = scene.Add<MeshRenderData>();
		plain.WorldCenter = .(1, 2, 3);
		plain.WorldRadius = 4.0f;
		plain.Category = RenderCategories.Masked;
		plain.SortBatchKey = 9;
		Float4x4[2] palette = .(Float4x4.Identity(), Float4x4.Identity());
		let skinned = scene.Add<MeshRenderData>();
		skinned.BoneMatrices = &palette[0];
		skinned.BoneCount = 2;
		let set = scene.Add<MultiMeshRenderData>();
		set.MultiMesh = true; // its producer marks it
		set.BoneMatrices = &palette[0]; // a palette does not make an instanced set a skinned mesh
		set.BoneCount = 2;

		Test.Assert(scene.ItemBounds.Length == 3);
		Test.Assert((scene.ItemBounds[0].X == 1.0f) && (scene.ItemBounds[0].W == 4.0f));
		Test.Assert(scene.ItemSortInputs[0].Category == RenderCategories.Masked);
		Test.Assert(scene.ItemSortInputs[0].BatchKey == 9);
		Test.Assert((scene.SkinnedMeshItems.Length == 1) && (scene.SkinnedMeshItems[0] == 1));
		Test.Assert((scene.MultiMeshItems.Length == 1) && (scene.MultiMeshItems[0] == 2), "an instanced set is not a skinned mesh, palette or not");

		scene.Add<MeshRenderData>(); // a new item: the index is built again on the next ask
		Test.Assert(scene.ItemBounds.Length == 4);
		scene.Reset();
		Test.Assert(scene.ItemBounds.IsEmpty);
		Test.Assert(scene.SkinnedMeshItems.IsEmpty);
	}
}
