using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.RHI;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The frame driver over a NULL DEVICE: extraction, the sort, the mesh upload, the pipeline
/// build, and the graph's declaration and execution, end to end.
///
/// These are what the data layer tests cannot reach. A null device answers every call
/// truthfully about SHAPE, which is what the dispatch path is made of, so the whole chain
/// runs without a GPU.
class RenderFrameTests
{
	/// One cube, one material, opaque.
	private static ExtractedScene MakeCubeScene(StaticMesh mesh, Material material)
	{
		let scene = new ExtractedScene();
		let data = scene.Add<MeshRenderData>();
		data.World = Float4x4.Identity();
		data.Mesh = mesh;
		data.Material = material;
		data.Category = RenderCategories.Opaque;
		data.WorldRadius = 1.0f;
		return scene;
	}

	private static Material MakeLitMaterial()
	{
		let builder = scope MaterialBuilder("lit");
		return builder..Shader("forward")..VertexLayout(.Mesh).Build();
	}

	/// The whole path, and then a SECOND frame over the same scene, which must reuse the
	/// cached pipelines and mesh buffers rather than building them again.
	[Test]
	public static void AOneCubeViewDrawsAndTheSecondFrameReusesEverything()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);

		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MakeLitMaterial();
		defer delete material;
		let scene = MakeCubeScene(cube, material);
		defer delete scene;

		let camera = RenderFrameFixture.LookingAtTheOrigin();

		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		Test.Assert(frame.ViewCount == 1);
		frame.End();

		let afterFirst = fixture.PsoCache.Size;
		Test.Assert(afterFirst >= 1);

		frame.Begin(fixture.Encoder, 1);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		frame.End();

		Test.Assert(fixture.PsoCache.Size == afterFirst);
	}

	/// Eight cubes sharing a mesh and a material collapse into ONE instanced draw, so the
	/// pipeline count does not grow with the crowd.
	[Test]
	public static void ARunSharingAMeshAndMaterialBatches()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MakeLitMaterial();
		defer delete material;

		let scene = scope ExtractedScene();
		for (int32 n < 8)
		{
			let data = scene.Add<MeshRenderData>();
			data.World = Float4x4.Identity();
			data.WorldCenter = .((float)n, 0, 0);
			data.WorldRadius = 1.0f;
			data.Color = .((float)n / 8.0f, 0.5f, 0.5f, 1.0f);
			data.Mesh = cube;
			data.Material = material;
			data.Category = RenderCategories.Opaque;
		}

		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(20.0f), .(), fixture.ColorView,
			.BGRA8Unorm, 256, 256);
		frame.End();

		// The instanced permutation is ONE pipeline for all eight.
		Test.Assert(fixture.PsoCache.Size >= 1);
	}

	/// A view with nothing in it still declares its passes and clears; it must not fault, and
	/// it must build no pipeline at all, there being no material to build one from.
	[Test]
	public static void AnEmptyViewStillComposesAndBuildsNothing()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let scene = scope ExtractedScene();

		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, .(), .(), fixture.ColorView, .BGRA8Unorm, 64, 64);
		frame.End();

		Test.Assert(fixture.PsoCache.Size == 0);
	}

	/// Past the threshold the emission FANS OUT across the job system, into one bundle per
	/// chunk from that chunk's own pool. Two frames, so the per frame pool reset is exercised
	/// as well: a worker's bundle has to outlive the submission that executes it.
	[Test]
	public static void ManyDistinctDrawsFanOutAcrossTheJobSystem()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		InitGlobalJobSystem(4);
		defer ShutdownGlobalJobSystem();

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;

		// Three hundred DISTINCT materials over one mesh, so nothing batches and every draw
		// resolves on its own, which is what puts the count over the threshold.
		let materials = scope List<Material>();
		defer { ClearAndDeleteItems!(materials); }

		let scene = scope ExtractedScene();
		for (int32 n < 300)
		{
			let builder = scope:: MaterialBuilder("lit");
			let material = builder..Shader("forward")..VertexLayout(.Mesh).Build();
			materials.Add(material);

			let data = scene.Add<MeshRenderData>();
			data.World = Float4x4.Identity();
			data.WorldCenter = .((float)n, 0, 0);
			data.WorldRadius = 1.0f;
			data.Mesh = cube;
			data.Material = material;
			data.Category = RenderCategories.Opaque;
		}

		let camera = RenderFrameFixture.LookingAtTheOrigin(20.0f);
		for (uint32 f = 0; f < 2; f++)
		{
			frame.Begin(fixture.Encoder, f);
			frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
			// It must neither fault nor deadlock.
			frame.End();
		}

		Test.Assert(fixture.PsoCache.Size >= 1);
	}

	/// An UNLIT material takes a different shader entirely, so this is what catches the
	/// forward path being the only one that compiles.
	[Test]
	public static void AnUnlitMaterialBuildsItsOwnPipeline()
	{
		let fixture = scope RenderFrameFixture(128, 128);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MaterialPresets.CreateUnlit("unlit");
		defer delete material;
		let scene = MakeCubeScene(cube, material);
		defer delete scene;

		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(), .(), fixture.ColorView,
			.BGRA8Unorm, 128, 128);
		frame.End();

		Test.Assert(fixture.PsoCache.Size >= 1);
	}

	/// The graph's resource inventory lists what a frame declared, which is what a debug view
	/// picker reads. The names repeat per view, so the inventory is DEDUPLICATED.
	[Test]
	public static void TheGraphInventoryListsWhatAFrameDeclared()
	{
		let fixture = scope RenderFrameFixture(128, 128);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MakeLitMaterial();
		defer delete material;
		let scene = MakeCubeScene(cube, material);
		defer delete scene;

		let camera = RenderFrameFixture.LookingAtTheOrigin();
		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
		frame.End();

		let inventory = scope List<DebugResourceInfo>();
		defer { ClearAndDeleteItems!(inventory); }
		frame.CollectDebugResources(inventory);

		Test.Assert(!inventory.IsEmpty);

		var sawDepth = false;
		for (let row in inventory)
		{
			Test.Assert(row.Width > 0);
			Test.Assert(row.Height > 0);
			if (row.Name == "forward.depth")
				sawDepth = true;
		}
		Test.Assert(sawDepth);

		// TWO views declared their own depth under the same name, and it is listed ONCE.
		var depthRows = 0;
		for (let row in inventory)
		{
			if (row.Name == "forward.depth")
				depthRows++;
		}
		Test.Assert(depthRows == 1);
	}

	/// A skinned triangle: one joint per vertex, which is all the pool cares about.
	private static SkinnedMesh MakeSkinnedTriangle()
	{
		let mesh = new SkinnedMesh();
		for (uint32 i < 3)
		{
			mesh.Vertices.Add(StaticMeshVertex(.((float)i, 0.0f, 0.0f), .(0.0f, 1.0f, 0.0f),
				.(0.0f, 0.0f), 0xFFFFFFFF, Float3(1.0f, 0.0f, 0.0f)));

			var skin = VertexSkinning();
			skin.Joints = .((uint16)i, 0, 0, 0);
			skin.Weights = .(1.0f, 0.0f, 0.0f, 0.0f);
			mesh.Skinning.Add(skin);
		}
		mesh.Indices.Resize(3);
		mesh.Indices.AddTriangle(0, 1, 2);
		return mesh;
	}

	/// The bone pool starts SMALL and grows the frame that needs more.
	///
	/// It used to reserve its 1M slot cap up front: 128 MB of staging plus a 128 MB device
	/// mirror, in a pool that is empty in any scene without skinning. Growth happens before
	/// the frame's block is allocated, so the frame that grows still skins everything.
	[Test]
	public static void TheBonePoolStartsSmallAndGrowsTheFrameThatNeedsMore()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let skinned = MakeSkinnedTriangle();
		defer delete skinned;
		let material = MakeLitMaterial();
		defer delete material;

		// Casters dedupe by their bone matrix POINTER, so each needs its own palette.
		// Forty of sixty four bones, current and previous slab, is 5120: over the initial 4096.
		const int cBones = 64;
		const int cCasters = 40;
		let palettes = scope List<Float4x4[cBones]>();
		palettes.Resize(cCasters);

		let scene = scope ExtractedScene();
		for (int c < cCasters)
		{
			for (int b < cBones)
				palettes[c][b] = Float4x4.Identity();

			let data = scene.Add<MeshRenderData>();
			data.World = Float4x4.Identity();
			data.Mesh = skinned;
			data.Material = material;
			data.Category = RenderCategories.Opaque;
			data.WorldRadius = 1.0f;
			data.BoneMatrices = &palettes[c][0];
			data.BoneCount = cBones;
		}

		let camera = RenderFrameFixture.LookingAtTheOrigin();

		// Nothing is reserved before the first frame: PrepareFrame is what sizes the rings.
		Test.Assert(meshRenderer.BonePoolSlotsPerFrame == 0, "nothing reserved up front");

		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		frame.End();
		Test.Assert(meshRenderer.BonePoolSlotsPerFrame == 8192,
			scope $"grew to the next power of two, not {meshRenderer.BonePoolSlotsPerFrame}");

		frame.Begin(fixture.Encoder, 1);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		frame.End();
		Test.Assert(meshRenderer.BonePoolSlotsPerFrame == 8192, "and the next frame keeps it");

		// A scene that FITS never grows it.
		let small = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(small.Initialize() case .Ok);

		let smallRegistry = scope RendererRegistry();
		smallRegistry.Register(small);
		let smallFrame = scope RenderFrame(fixture.Device, smallRegistry, 2);

		let one = scope ExtractedScene();
		let data = one.Add<MeshRenderData>();
		data.World = Float4x4.Identity();
		data.Mesh = skinned;
		data.Material = material;
		data.Category = RenderCategories.Opaque;
		data.WorldRadius = 1.0f;
		data.BoneMatrices = &palettes[0][0];
		data.BoneCount = cBones;

		smallFrame.Begin(fixture.Encoder, 0);
		smallFrame.AddView(one, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		smallFrame.End();
		Test.Assert(small.BonePoolSlotsPerFrame == MeshRenderer.InitialBonePoolSlots,
			"a scene that fits left it alone");

		// Two scenes in one frame (editor pages side by side): both skinned, not only the last
		// drawn. Uploaded one scene at a time, each upload lost the one before it, and every page
		// but the last drew its creatures in their bind pose.
		Float4x4[cBones] otherPalette = ?; // a skeleton of its own, in neither of the scenes above
		for (int b < cBones)
			otherPalette[b] = Float4x4.Identity();
		let other = scope ExtractedScene();
		let otherData = other.Add<MeshRenderData>();
		otherData.World = Float4x4.Identity();
		otherData.Mesh = skinned;
		otherData.Material = material;
		otherData.Category = RenderCategories.Opaque;
		otherData.WorldRadius = 1.0f;
		otherData.BoneMatrices = &otherPalette[0];
		otherData.BoneCount = cBones;
		smallFrame.Begin(fixture.Encoder, 1);
		smallFrame.AddView(one, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		smallFrame.AddView(other, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		smallFrame.End();
		Test.Assert(small.IsSkinUploaded(&palettes[0][0]));
		Test.Assert(small.IsSkinUploaded(&otherPalette[0]));
		// Each item carries its slot from the upload, which the passes read in place of the map:
		// its own palette's, the previous palette right after the current one.
		Test.Assert(data.BoneSlotted && otherData.BoneSlotted);
		Test.Assert(data.BoneBase != otherData.BoneBase);
		Test.Assert(data.PrevBoneBase == data.BoneBase + cBones);
		Test.Assert(otherData.PrevBoneBase == otherData.BoneBase + cBones);

		// And when the second scene is the one that makes the pool grow, the first is not lost
		// with the old pool: the pool is sized for both before either is written.
		let grower = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(grower.Initialize() case .Ok);
		let growerRegistry = scope RendererRegistry();
		growerRegistry.Register(grower);
		let growerFrame = scope RenderFrame(fixture.Device, growerRegistry, 2);
		growerFrame.Begin(fixture.Encoder, 0);
		growerFrame.AddView(other, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
		growerFrame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256); // forty casters
		growerFrame.End();
		Test.Assert(grower.BonePoolSlotsPerFrame == 8192);
		Test.Assert(grower.IsSkinUploaded(&otherPalette[0]), "the first scene's, drawn before the growth");
		for (int c < cCasters)
			Test.Assert(grower.IsSkinUploaded(&palettes[c][0]));
	}

	/// The caster list asks the DATA what it is, never the renderer id.
	///
	/// With an external renderer registered FIRST it holds id nought, which is the terrain
	/// probe's shape and any embedding that adds its own renderer before the built in one. The
	/// old id gate then narrowed junk data to mesh data: it counted the two junk items as
	/// animated casters and missed the real skinned one.
	[Test]
	public static void TheCasterListAsksTheDataWhatItIsNotTheRendererId()
	{
		// The stamp: the base is Generic, mesh data and everything derived from it is Mesh.
		let generic = scope RenderData();
		let mesh = scope MeshRenderData();
		let multi = scope MultiMeshRenderData();
		let junkStamp = scope JunkRenderData();
		Test.Assert(generic.Kind == .Generic);
		Test.Assert(mesh.Kind == .Mesh);
		Test.Assert(multi.Kind == .Mesh, "a subclass inherits the stamp");
		Test.Assert(junkStamp.Kind == .Generic, "an external renderer's data is Generic");

		let fixture = scope RenderFrameFixture(128, 128);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);

		// The EXTERNAL one registers first, so it holds nought and the mesh renderer does not.
		let external = scope InertOpaqueRenderer();
		let registry = scope RendererRegistry();
		registry.Register(external);
		registry.Register(meshRenderer);
		Test.Assert(external.RendererId == 0);
		Test.Assert(meshRenderer.RendererId == 1);

		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);

		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);

		let skinned = MakeSkinnedTriangle();
		defer delete skinned;
		let material = MakeLitMaterial();
		defer delete material;
		Float4x4[8] palette = .();
		for (int b < 8)
			palette[b] = Float4x4.Identity();

		// Two junk casters from the external renderer, and one skinned mesh caster.
		let scene = scope ExtractedScene();
		for (int i < 2)
		{
			let junk = scene.Add<JunkRenderData>();
			junk.Category = RenderCategories.Opaque;
			junk.RendererId = external.RendererId;
			junk.WorldCenter = .((float)i, 0.0f, 0.0f);
			junk.WorldRadius = 1.0f;
		}

		let data = scene.Add<MeshRenderData>();
		data.World = Float4x4.Identity();
		data.Mesh = skinned;
		data.Material = material;
		data.Category = RenderCategories.Opaque;
		data.RendererId = meshRenderer.RendererId;
		data.BoneMatrices = &palette[0];
		data.BoneCount = 8;
		data.WorldRadius = 1.0f;

		var shadow = DirectionalShadow();
		shadow.Direction = Normalized(Float3(0.3f, -1.0f, 0.2f));
		shadow.Valid = true;
		scene.SetDirectionalShadow(shadow);

		let camera = RenderFrameFixture.LookingAtTheOrigin();
		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
		frame.End();

		// All three are casters, on the base fields alone; exactly the skinned MESH is animated.
		Test.Assert(frame.ShadowCasterCount(scene) == 3, "every opaque item casts");
		Test.Assert(frame.MovingShadowCasterCount(scene) == 1,
			scope $"one moving caster, not {frame.MovingShadowCasterCount(scene)}");
	}

	/// A caster that moves, appears or goes counts as moving while the scene has cached
	/// shadows, so the cached tiles it touches redraw where it is and where it was: a door
	/// swinging by a torch drops its shut shadow. Only skinned casters
	/// counted before.
	[Test]
	public static void ACasterThatMovesAppearsOrGoesCountsAsMovingForCachedShadows()
	{
		let fixture = scope RenderFrameFixture(128, 128);
		if (!fixture.Ready)
			return;

		let external = scope InertOpaqueRenderer();
		let registry = scope RendererRegistry();
		registry.Register(external);
		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);
		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);

		// A door and a wall (plain casters, no bones) by a torch whose shadow is cached.
		let scene = scope ExtractedScene();
		let door = scene.Add<JunkRenderData>();
		let wall = scene.Add<JunkRenderData>();
		var id = (uint64)7;
		for (let data in RenderData[2](door, wall))
		{
			data.Category = RenderCategories.Opaque;
			data.RendererId = external.RendererId;
			data.WorldRadius = 1.0f;
			data.EntityId = id++;
		}
		wall.WorldCenter = .(3.0f, 1.5f, 0.0f);
		var torch = LocalShadowCaster();
		torch.Type = 1;
		torch.PositionWS = .(1.0f, 1.5f, 1.0f);
		torch.Range = 6.0f;
		torch.IsStatic = true;
		scene.AddLocalShadowCaster(torch);

		let camera = RenderFrameFixture.LookingAtTheOrigin();
		int Render()
		{
			frame.Begin(fixture.Encoder, 0);
			frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
			frame.End();
			return frame.MovingShadowCasterCount(scene);
		}

		Test.Assert(Render() == 2, "both new to the cache");
		Test.Assert(Render() == 0, "still");
		door.WorldCenter = .(0.5f, 1.0f, 0.5f); // the door swings
		Test.Assert(Render() == 1, "the door moved");
		Test.Assert(Render() == 0, "and stopped");
		door.CastShadows = false; // gone from the casters
		Test.Assert(Render() == 1, "the door went");
		Test.Assert(Render() == 0);
	}

	/// A posed caster drawn from a mesh scene redraws the cached shadow tiles under it every
	/// frame. A character animating in place keeps its sphere, so the mesh scene reports no change
	/// of it; its pose still changes, so the cached (static) tiles it touches are drawn again each
	/// frame, as for every skinned caster among the items.
	[Test]
	public static void APosedCasterInAMeshSceneRedrawsTheCachedShadowTilesUnderItEveryFrame()
	{
		let fixture = scope RenderFrameFixture(128, 128);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);
		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);

		let skinned = MakeSkinnedTriangle();
		defer delete skinned;
		skinned.Bounds = AABB.FromCenterExtents(.(1.0f, 0.0f, 0.0f), .(1.0f, 0.5f, 0.5f));
		let material = MakeLitMaterial();
		defer delete material;
		Material[1] slots = .(material);
		Float4x4[8] palette = .();
		for (int b < 8)
			palette[b] = Float4x4.Identity();

		let meshes = scope MeshScene();
		// The renderer keeps the scene's buffer by the scene: let go of it before the scene goes.
		defer meshRenderer.ForgetMeshScene(meshes);
		var description = MeshObjectDescription();
		description.Mesh = skinned;
		description.Materials = .(&slots[0], 1);
		description.Skinned = true;
		let walker = meshes.Add(description, Float4x4.Identity(), skinned.Bounds);
		meshes.SetPose(walker, .(&palette[0], &palette[0], 8));

		let scene = scope ExtractedScene();
		var spot = LocalShadowCaster();
		spot.Type = 2;
		spot.PositionWS = .(1.0f, 4.0f, 0.0f);
		spot.DirectionWS = .(0.0f, -1.0f, 0.0f);
		spot.IsStatic = true; // its tile is cached: only moving casters draw it again
		scene.AddLocalShadowCaster(spot);

		let camera = RenderFrameFixture.LookingAtTheOrigin();
		for (uint32 f < 3)
		{
			meshes.BeginFrame(); // last frame's changes are done with: the walker has not moved
			frame.Begin(fixture.Encoder, f % 2);
			let view = frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
			Test.Assert(view != null);
			view.SetMeshScene(meshes);
			frame.End();
		}
		Test.Assert(frame.MovingShadowCasterCount(scene) == 1,
			scope $"the posed caster moves every frame, not {frame.MovingShadowCasterCount(scene)}");
	}

	/// The shadow passes draw the scene's caster list, which the camera does not cull, so the
	/// rings must be sized for the casters and not only the view's draws. Each view draws its own
	/// cascades from its scene's casters: two views of one scene with three casters is six.
	[Test]
	public static void TheRenderersAreToldEveryViewsShadowCasters()
	{
		let fixture = scope RenderFrameFixture(128, 128);
		if (!fixture.Ready)
			return;

		let capture = scope CapturingRenderer();
		let registry = scope RendererRegistry();
		registry.Register(capture);
		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);
		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);

		let scene = scope ExtractedScene();
		for (int i < 3)
		{
			let junk = scene.Add<JunkRenderData>();
			junk.Category = RenderCategories.Opaque;
			junk.RendererId = capture.RendererId;
			junk.WorldCenter = .((float)i * 4.0f, 0.0f, 0.0f);
			junk.WorldRadius = 1.0f;
		}
		var shadow = DirectionalShadow();
		shadow.Direction = Normalized(Float3(0.3f, -1.0f, 0.2f));
		shadow.Valid = true;
		scene.SetDirectionalShadow(shadow);

		let camera = RenderFrameFixture.LookingAtTheOrigin();
		frame.Begin(fixture.Encoder, 0);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
		frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 128, 128);
		frame.End();

		Test.Assert(frame.ShadowCasterCount(scene) == 3);
		Test.Assert(capture.ShadowCasterDraws == 6, scope $"told {capture.ShadowCasterDraws}");
	}

	/// The rings hold the larger of the views' draws and the casters, in every pass.
	[Test]
	public static void TheInstanceRingsHoldTheLargerOfDrawsAndCasters()
	{
		// 150 draws in view, 330 casters, 4 cascades and 2 local tiles, a probe face and a pick.
		Test.Assert(MeshRenderer.InstanceSlotsPerFrame(150, 330, 6, 2) == 330 * (2 + 6 + 2));
		Test.Assert(MeshRenderer.InstanceSlotsPerFrame(400, 10, 4, 0) == 400 * (2 + 4));
		Test.Assert(MeshRenderer.InstanceSlotsPerFrame(0, 0, 4, 0) == 0);
	}

	/// A view's between frame state follows its history key, not its place in the frame's
	/// list: a render texture drawn on alternate frames before the main view (PaperKid's
	/// minimap) moved the main view between places 0 and 1 every frame, so it read the other
	/// view's camera and TAA history.
	[Test]
	public static void AViewKeepsItsHistorySlotByItsKeyWhereverItFallsInTheFrame()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;

		let registry = scope RendererRegistry();
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		frame.Begin(fixture.Encoder, 0);
		let main = frame.HistorySlotFor(1001, 0, var fresh); // the main view, alone
		Test.Assert(fresh);
		frame.End();

		frame.Begin(fixture.Encoder, 1);
		let side = frame.HistorySlotFor(2002, 0, out fresh); // a render texture, drawn first
		Test.Assert(fresh);
		Test.Assert(side != main);
		Test.Assert(frame.HistorySlotFor(1001, 1, out fresh) == main); // now second: the same slot
		Test.Assert(!fresh);
		frame.End();

		frame.Begin(fixture.Encoder, 0);
		Test.Assert(frame.HistorySlotFor(1001, 0, out fresh) == main); // first again, still the same
		Test.Assert(!fresh);
		frame.End();

		// Every slot taken: a new key takes the one gone stale longest ago (the side view's), never
		// one in use, and is told it is fresh.
		for (uint32 f = 0; f <= RenderFrame.cHistoryStaleFrames; f++)
		{
			frame.Begin(fixture.Encoder, f % 2);
			frame.HistorySlotFor(1001, 0, out fresh);
			for (uint64 k = 0; k < 6; k++)
				frame.HistorySlotFor(5000 + k, (uint32)(k + 1), out fresh);
			frame.End();
		}
		frame.Begin(fixture.Encoder, 0);
		frame.HistorySlotFor(1001, 0, out fresh);
		let newcomer = frame.HistorySlotFor(9009, 1, out fresh);
		Test.Assert(fresh);
		Test.Assert(newcomer == side);
		frame.End();

		// More views in one frame than ever before: each takes a slot of its own, none shared.
		const uint32 cMany = 20;
		frame.Begin(fixture.Encoder, 1);
		uint32[cMany] slots = default;
		for (uint32 v < cMany)
		{
			slots[v] = frame.HistorySlotFor(7000 + v, v, out fresh);
			Test.Assert(fresh);
		}
		frame.End();
		for (uint32 a < cMany)
		{
			for (uint32 b = a + 1; b < cMany; b++)
				Test.Assert(slots[a] != slots[b]);
		}
		frame.Begin(fixture.Encoder, 0);
		for (uint32 v < cMany)
		{
			Test.Assert(frame.HistorySlotFor(7000 + v, v, out fresh) == slots[v]);
			Test.Assert(!fresh);
		}
		frame.End();
	}

	/// A cut: the same view drawn from another camera keeps its slot, but what the slot holds is
	/// the last shot, so the view starts fresh; the next frame from the new camera carries on.
	[Test]
	public static void AViewDrawnFromAnotherCameraStartsItsHistoryFresh()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;

		let registry = scope RendererRegistry();
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		frame.Begin(fixture.Encoder, 0);
		let slot = frame.HistorySlotFor(1001, 0, var fresh, 11);
		Test.Assert(fresh);
		frame.End();

		frame.Begin(fixture.Encoder, 1);
		Test.Assert(frame.HistorySlotFor(1001, 0, out fresh, 11) == slot); // the same camera: carries on
		Test.Assert(!fresh);
		frame.End();

		frame.Begin(fixture.Encoder, 0);
		Test.Assert(frame.HistorySlotFor(1001, 0, out fresh, 22) == slot); // another camera: a cut
		Test.Assert(fresh);
		frame.End();

		frame.Begin(fixture.Encoder, 1);
		Test.Assert(frame.HistorySlotFor(1001, 0, out fresh, 22) == slot); // the new camera carries on
		Test.Assert(!fresh);
		frame.End();

		frame.Begin(fixture.Encoder, 0);
		Test.Assert(frame.HistorySlotFor(1001, 0, out fresh, 0) == slot); // the host's own camera: a cut too
		Test.Assert(fresh);
		frame.End();
	}

	/// Instances whose per slot materials differ beyond the first draw in runs of their own: an
	/// instanced run extended while the mesh and slot 0's material matched, and drew every
	/// instance with its head's slot materials.
	[Test]
	public static void InstancesWhoseSlotMaterialsDifferBeyondTheFirstDrawApart()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let body = MakeLitMaterial();
		defer delete body;
		let red = MakeLitMaterial();
		defer delete red;
		let blue = MakeLitMaterial();
		defer delete blue;
		Material[2] redSlots = .(body, red);
		Material[2] blueSlots = .(body, blue);

		// Draw calls of a frame of eight cubes: one mesh, slot 0 shared, slot 1 red or blue per cube.
		uint64 DrawsOf(bool mixed, uint32 frameIndex)
		{
			let scene = scope ExtractedScene();
			for (int32 n < 8)
			{
				let data = scene.Add<MeshRenderData>();
				data.World = Float4x4.Translation(.((float)n - 4.0f, 0, 0));
				data.WorldCenter = .((float)n - 4.0f, 0, 0);
				data.WorldRadius = 1.0f;
				data.Mesh = cube;
				data.Material = body;
				data.SubmeshMaterials = (mixed && ((n % 2) == 1)) ? &blueSlots[0] : &redSlots[0];
				data.SubmeshMaterialCount = 2;
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(data.Mesh), Internal.UnsafeCastToPtr(data.Material),
					data.SubmeshMaterials, data.SubmeshMaterialCount);
				data.Category = RenderCategories.Opaque;
			}
			let before = fixture.Device.Counters().Draws;
			frame.Begin(fixture.Encoder, frameIndex);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(20.0f), .(), fixture.ColorView,
				.BGRA8Unorm, 256, 256);
			frame.End();
			return fixture.Device.Counters().Draws - before;
		}
		let alike = DrawsOf(false, 0);
		let mixed = DrawsOf(true, 1);
		Test.Assert(alike > 0, "drawn at all");
		Test.Assert(mixed > alike, "the blue slotted cubes draw in a run of their own");
	}

	/// The forward shader with its material's constants in a buffer of the material's own: its
	/// stages' declared variants leave out MATERIAL_TABLE, as a shader that declares its own block
	/// does.
	private const String cBufferShader = "forward_own_buffer";

	private static void RegisterBufferShader(RenderFrameFixture fixture)
	{
		Sedulous.Shaders.ShaderStage[2] stages = .(.Vertex, .Fragment);
		for (let stage in stages)
		{
			let hlsl = scope String();
			let entry = scope String();
			Test.Assert(fixture.Provider.FetchSource("forward", stage, hlsl, entry));
			let declared = fixture.Shaders.DeclaredVariants("forward", stage);
			let own = (Sedulous.Shaders.ShaderFlags)((uint32)declared & ~(uint32)Sedulous.Shaders.ShaderFlags.MaterialTable);
			Test.Assert(own != declared);
			fixture.Shaders.RegisterSource(cBufferShader, stage, hlsl, entry, own);
		}
	}

	/// Eight cubes of one mesh, each with a material of its own that differs by its constants
	/// alone. Every pass draws them as it does eight of one material: the prepass and a shadow
	/// cascade bind no material for a plain opaque mesh, and the forward reads each one's
	/// constants from the material table. Drawn by a shader that does not (its material's buffer
	/// is its own), the forward draws them apart, and so does the prepass, whose ranges it reuses;
	/// the cascades still join them.
	[Test]
	public static void AShadowJoinsCastersWhoseMaterialsDifferButDrawAlikeInDepth()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);
		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		RegisterBufferShader(fixture);
		Material[8] own = .();
		Material[8] bound = .();
		for (int n < 8)
		{
			let color = Float4((float)n / 8.0f, 0.5f, 0.5f, 1.0f);
			own[n] = MaterialPresets.CreatePbr("own", color);
			bound[n] = MaterialPresets.CreatePbr("bound", color, 0.0f, 0.5f, cBufferShader);
		}
		defer { for (int n < 8) { delete own[n]; delete bound[n]; } }

		uint32 frameIndex = 0;
		uint64 DrawsOf(Material[8] from, bool distinct, bool sun)
		{
			let scene = scope ExtractedScene();
			for (int32 n < 8)
			{
				let data = scene.Add<MeshRenderData>();
				data.World = Float4x4.Translation(.((float)n - 4.0f, 0, 0));
				data.WorldCenter = .((float)n - 4.0f, 0, 0);
				data.WorldRadius = 1.0f;
				data.Mesh = cube;
				data.Material = from[distinct ? n : 0];
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(data.Mesh), Internal.UnsafeCastToPtr(data.Material),
					null, 0);
				data.Category = (data.Material.Pipeline.BlendMode == .Masked) ? RenderCategories.Masked : RenderCategories.Opaque;
			}
			if (sun)
				scene.SetDirectionalShadow(.() { Direction = Normalized(Float3(0.3f, -1.0f, 0.2f)), Valid = true });
			let before = fixture.Device.Counters().Draws;
			frame.Begin(fixture.Encoder, frameIndex++ % 2);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(12.0f), .(), fixture.ColorView,
				.BGRA8Unorm, 256, 256);
			frame.End();
			return fixture.Device.Counters().Draws - before;
		}
		let shared = DrawsOf(own, false, false);
		Test.Assert(DrawsOf(own, true, false) == shared, "the forward reads each material's constants from the table");
		Test.Assert(DrawsOf(own, true, true) == DrawsOf(own, false, true));
		Test.Assert(DrawsOf(own, false, true) > shared, "the sun's cascades do draw");

		Test.Assert(DrawsOf(bound, false, false) == shared);
		let extraWithout = DrawsOf(bound, true, false) - DrawsOf(bound, false, false);
		let extraWith = DrawsOf(bound, true, true) - DrawsOf(bound, false, true);
		Test.Assert(extraWithout > 0, "the forward and its prepass draw each material apart");
		Test.Assert(extraWith == extraWithout, scope $"the cascades join them: {extraWith} extra with the sun, {extraWithout} without");

		// Cut-outs, each with a threshold of its own, join in the cascades as well from the table,
		// and draw apart there from their own buffers.
		Material[8] cut = .();
		Material[8] cutBound = .();
		for (int n < 8)
		{
			for (let table in bool[2](true, false))
			{
				let made = MaterialPresets.CreatePbr("cut", .(1, 1, 1, 1), 0.0f, 0.5f, table ? "forward" : cBufferShader);
				made.Pipeline.BlendMode = .Masked;
				made.SetDefaultFloat("AlphaCutoff", 0.1f * (float)(n + 1));
				if (table)
					cut[n] = made;
				else
					cutBound[n] = made;
			}
		}
		defer { for (int n < 8) { delete cut[n]; delete cutBound[n]; } }
		Test.Assert(DrawsOf(cut, false, true) > DrawsOf(cut, false, false), "the cascades draw the cut-outs");
		Test.Assert(DrawsOf(cut, true, false) == DrawsOf(cut, false, false));
		Test.Assert(DrawsOf(cut, true, true) == DrawsOf(cut, false, true), "the cascades join cut-outs from the table");
		let cutWithout = DrawsOf(cutBound, true, false) - DrawsOf(cutBound, false, false);
		let cutWith = DrawsOf(cutBound, true, true) - DrawsOf(cutBound, false, true);
		Test.Assert(cutWith > cutWithout, "from their own buffers the cascades draw them apart");
	}

	/// As for items, from a retained mesh scene: one draw a pass where the shader reads the
	/// material table. Where it binds its material's buffer the cubes draw apart in the forward,
	/// and as one in the prepass and the shadow: the extra a material each costs is the same with
	/// the sun's shadow as without, and less than a draw a cube for each pass. An object's
	/// overrides are constants too: each object with its own still draws with the rest.
	[Test]
	public static void AMeshScenesDepthLikePassesJoinObjectsWhoseMaterialsDifferButDrawAlike()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);
		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		RegisterBufferShader(fixture);
		Material[8] own = .();
		Material[8] bound = .();
		MaterialPropertyOverride[8] overrides = .();
		let roughnessName = scope String("Roughness");
		for (int n < 8)
		{
			let color = Float4((float)n / 8.0f, 0.5f, 0.5f, 1.0f);
			own[n] = MaterialPresets.CreatePbr("own", color);
			bound[n] = MaterialPresets.CreatePbr("bound", color, 0.0f, 0.5f, cBufferShader);
			overrides[n] = MaterialPropertyOverride();
			overrides[n].Name = roughnessName;
			overrides[n].Value.X = 0.125f * (float)n;
		}
		defer { for (int n < 8) { delete own[n]; delete bound[n]; } }

		uint32 frameIndex = 0;
		uint64 DrawsOf(Material[8] from, bool distinct, bool sun, bool overridden = false)
		{
			let meshes = scope MeshScene();
			defer meshRenderer.ForgetMeshScene(meshes);
			Material[8] slots = .();
			for (int n < 8)
			{
				slots[n] = from[distinct ? n : 0];
				var description = MeshObjectDescription();
				description.Mesh = cube;
				description.Materials = .(&slots[n], 1);
				description.EntityId = (uint64)n + 1;
				if (overridden)
				{
					description.Overrides = .(&overrides[n], 1);
					description.OverrideVersion = 1;
				}
				meshes.Add(description, Float4x4.Translation(.((float)n - 4.0f, 0, 0)), cube.Bounds);
			}
			let scene = scope ExtractedScene();
			if (sun)
				scene.SetDirectionalShadow(.() { Direction = Normalized(Float3(0.3f, -1.0f, 0.2f)), Valid = true });
			uint64 draws = 0;
			for (uint32 f < 2) // the first frame uploads the scene; the second is measured
			{
				meshes.BeginFrame();
				let before = fixture.Device.Counters().Draws;
				frame.Begin(fixture.Encoder, frameIndex++ % 2);
				let view = frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(12.0f), .(), fixture.ColorView,
					.BGRA8Unorm, 256, 256);
				Test.Assert(view != null);
				view.SetMeshScene(meshes);
				frame.End();
				draws = fixture.Device.Counters().Draws - before;
			}
			return draws;
		}
		let shared = DrawsOf(own, false, false);
		Test.Assert(shared > 0);
		Test.Assert(DrawsOf(own, true, false) == shared, "the forward reads each material's constants from the table");
		Test.Assert(DrawsOf(own, true, true) == DrawsOf(own, false, true));
		Test.Assert(DrawsOf(own, false, true) > shared, "the sun's cascades do draw");
		Test.Assert(DrawsOf(own, false, false, true) == shared, "each object's own overrides draw with the rest");

		Test.Assert(DrawsOf(bound, false, false) == shared);
		let extraWithout = DrawsOf(bound, true, false) - shared;
		let extraWith = DrawsOf(bound, true, true) - DrawsOf(bound, false, true);
		Test.Assert(extraWithout > 0, "the forward draws each material apart");
		Test.Assert(extraWithout < 2 * 7, scope $"the prepass joins them: a forward's extra alone, not {extraWithout}");
		Test.Assert(extraWith == extraWithout, scope $"the cascades join them: {extraWith} extra with the sun, {extraWithout} without");

		// Cut-outs, each with a threshold of its own, are one draw a pass too.
		Material[8] cut = .();
		for (int n < 8)
		{
			cut[n] = MaterialPresets.CreatePbr("cut", .(1, 1, 1, 1));
			cut[n].Pipeline.BlendMode = .Masked;
			cut[n].SetDefaultFloat("AlphaCutoff", 0.1f * (float)(n + 1));
		}
		defer { for (int n < 8) delete cut[n]; }
		Test.Assert(DrawsOf(cut, false, true) > DrawsOf(cut, false, false), "the cascades draw the cut-outs");
		Test.Assert(DrawsOf(cut, true, true) == DrawsOf(cut, false, true), "the cut-outs are one draw a pass");
	}

	/// A drawn material's constants are in the material table, uploaded once, and its rows go to
	/// the next material drawn once it is let go.
	[Test]
	public static void ADrawnMaterialsConstantsAreInTheMaterialTableAndGoWithTheMaterial()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);
		let cube = Primitives.Cube(1.0f);
		defer delete cube;

		uint32 frameIndex = 0;
		void Draw(Span<Material> drawn)
		{
			let scene = scope ExtractedScene();
			for (let material in drawn)
			{
				let data = scene.Add<MeshRenderData>();
				data.Mesh = cube;
				data.Material = material;
				data.WorldRadius = 1.0f;
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(data.Mesh), Internal.UnsafeCastToPtr(data.Material),
					null, 0);
				data.Category = RenderCategories.Opaque;
			}
			frame.Begin(fixture.Encoder, frameIndex++ % 2);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(12.0f), .(), fixture.ColorView,
				.BGRA8Unorm, 256, 256);
			frame.End();
		}
		let table = meshRenderer.Materials;
		// Roughness is the second scalar after the colour (forward.ps.hlsl): the second row's Y.
		bool Holds(float roughness)
		{
			for (uint32 row < table.RowCount)
			{
				if (table.Row(row).Y == roughness)
					return true;
			}
			return false;
		}
		let first = MaterialPresets.CreatePbr("first", .(1, 1, 1, 1), 0.0f, 0.25f);
		defer delete first;
		var second = MaterialPresets.CreatePbr("second", .(1, 1, 1, 1), 0.0f, 0.75f);
		Material[2] both = .(first, second);
		Draw(both);
		Test.Assert(Holds(0.25f));
		Test.Assert(Holds(0.75f));
		let rows = table.RowCount;
		Test.Assert(rows == 2 * MaterialTable.RowsFor(first.UniformDataSize));
		Test.Assert(fixture.Materials.TextureGroupCount == 1, "neither has textures of its own");

		Draw(both);
		Test.Assert(table.FrameStats.Written == 0, "nothing changed, so nothing goes up again");

		// A material let go gives its rows to the next one drawn: undrawn past the window, its
		// instance is aged out, and then the material may go.
		Material[1] kept = .(first);
		Draw(kept);
		for (uint32 f <= MeshRenderer.cInstanceEvictFrames)
		{
			meshRenderer.PrepareFrame(2, f % 2);
			meshRenderer.FinishFrame();
		}
		delete second;
		second = null;
		let third = MaterialPresets.CreatePbr("third", .(1, 1, 1, 1), 0.0f, 0.5f);
		defer delete third;
		Material[2] next = .(first, third);
		Draw(next);
		Test.Assert(Holds(0.25f));
		Test.Assert(Holds(0.5f));
		Test.Assert(!Holds(0.75f));
		Test.Assert(table.RowCount == rows);
	}

	/// Materials that sway by their own wind draw together in the forward, each one's wind in the
	/// rows before its constants.
	[Test]
	public static void MaterialsThatSwayByTheirOwnWindDrawTogetherItsValuesBeforeTheirConstants()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let wind = fixture.Shaders.EffectForFlag(.Wind);
		Test.Assert(wind != null);
		RegisterBufferShader(fixture);
		Material Card(int n, StringView shader)
		{
			let made = MaterialPresets.CreatePbr("card", .(1, 1, 1, 1), 0.0f, 0.2f * (float)(n + 1), shader);
			made.AddEffectGroup(wind);
			made.SetDefaultFloat("Wind.Strength", 0.5f + (float)n);
			made.SetDefaultFloat("Wind.Speed", 3.0f);
			return made;
		}
		Material[4] cards = .();
		Material[4] bound = .();
		for (int n < 4)
		{
			cards[n] = Card(n, "forward");
			bound[n] = Card(n, cBufferShader);
		}
		defer { for (int n < 4) { delete cards[n]; delete bound[n]; } }

		uint32 frameIndex = 0;
		uint64 DrawsOf(Material[4] from, bool distinct)
		{
			let scene = scope ExtractedScene();
			for (int32 n < 4)
			{
				let data = scene.Add<MeshRenderData>();
				let x = (float)n * 1.5f - 2.0f;
				data.World = Float4x4.Translation(.(x, 0, 0));
				data.WorldCenter = .(x, 0, 0);
				data.WorldRadius = 1.0f;
				data.Mesh = cube;
				data.Material = from[distinct ? n : 0];
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(data.Mesh), Internal.UnsafeCastToPtr(data.Material),
					null, 0);
				data.Category = RenderCategories.Opaque;
			}
			let before = fixture.Device.Counters().Draws;
			frame.Begin(fixture.Encoder, frameIndex++ % 2);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(12.0f), .(), fixture.ColorView,
				.BGRA8Unorm, 256, 256);
			frame.End();
			return fixture.Device.Counters().Draws - before;
		}
		// The depth prepass and the forward read each one's wind from the table, so the four draw
		// as one does; from their own buffers they draw apart in both.
		let alike = DrawsOf(cards, false);
		Test.Assert(alike > 0);
		let apart = DrawsOf(cards, true);
		Test.Assert(apart == alike, scope $"the four join: {apart} draws against {alike}");
		Test.Assert(DrawsOf(bound, true) == DrawsOf(bound, false) + 6, "without the table the forward draws them apart too");

		// Each one's wind is the row before its constants, whose second row holds its roughness.
		let table = meshRenderer.Materials;
		for (int n < 4)
		{
			var found = false;
			for (uint32 row = 0; ((row + 2) < table.RowCount) && !found; row++)
			{
				found = (table.Row(row).X == 0.5f + (float)n) && (table.Row(row).Y == 3.0f)
					&& (table.Row(row + 2).Y == 0.2f * (float)(n + 1));
			}
			Test.Assert(found, scope $"card {n}'s wind and roughness in the table");
		}
	}

	/// Cut-outs join in a shadow skinned, and slot by slot on a mesh of two materials, each slot
	/// material with a threshold of its own over the same textures.
	[Test]
	public static void CutOutsJoinInAShadowSkinnedAndSlotBySlotOnAMeshOfTwoMaterials()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);
		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);

		const int cCount = 6;
		// A mesh of two submeshes, a slot each, and a skinned triangle.
		let pair = Primitives.Cube(1.0f);
		defer delete pair;
		Test.Assert(pair.SubMeshes.Count == 1);
		let half = pair.SubMeshes[0].IndexCount / 2;
		var second = pair.SubMeshes[0];
		pair.SubMeshes[0].IndexCount = half;
		second.StartIndex += half;
		second.IndexCount = half;
		second.MaterialIndex = 1;
		pair.SubMeshes.Add(second);
		let skinned = new SkinnedMesh();
		defer delete skinned;
		for (uint32 i < 3)
		{
			skinned.Vertices.Add(StaticMeshVertex(.((float)i, 0.0f, 0.0f), .(0.0f, 1.0f, 0.0f),
				.(0.0f, 0.0f), 0xFFFFFFFF, Float3(1.0f, 0.0f, 0.0f)));
			var skin = VertexSkinning();
			skin.Weights = .(1.0f, 0.0f, 0.0f, 0.0f);
			skinned.Skinning.Add(skin);
		}
		skinned.Indices.Resize(3);
		skinned.Indices.AddTriangle(0, 1, 2);
		Float4x4[cCount] poses = .(Float4x4.Identity(), Float4x4.Identity(), Float4x4.Identity(),
			Float4x4.Identity(), Float4x4.Identity(), Float4x4.Identity());

		// Slot materials of each object's own: thresholds that differ, over the same textures.
		Material[cCount][2] slots = .();
		for (int n < cCount)
		{
			for (int slot < 2)
			{
				let made = MaterialPresets.CreatePbr("cut", .(1, 1, 1, 1));
				made.Pipeline.BlendMode = .Masked;
				made.SetDefaultFloat("AlphaCutoff", 0.1f * (float)(n + 1) + 0.05f * (float)slot);
				slots[n][slot] = made;
			}
		}
		defer { for (int n < cCount) { delete slots[n][0]; delete slots[n][1]; } }

		uint32 frameIndex = 0;
		uint64 DrawsOf(bool posed, bool distinct, bool sun)
		{
			let scene = scope ExtractedScene();
			for (int n < cCount)
			{
				let own = &slots[distinct ? n : 0][0];
				let data = scene.Add<MeshRenderData>();
				data.World = Float4x4.Translation(.((float)n - 3.0f, 0, 0));
				data.WorldCenter = .((float)n - 3.0f, 0, 0);
				data.WorldRadius = 1.0f;
				data.Mesh = posed ? skinned : pair;
				data.Material = own[0];
				if (posed)
				{
					data.BoneMatrices = &poses[n];
					data.BoneCount = 1;
				}
				else
				{
					data.SubmeshMaterials = own;
					data.SubmeshMaterialCount = 2;
				}
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(data.Mesh), Internal.UnsafeCastToPtr(data.Material),
					data.SubmeshMaterials, data.SubmeshMaterialCount);
				data.Category = RenderCategories.Masked;
			}
			if (sun)
				scene.SetDirectionalShadow(.() { Direction = Normalized(Float3(0.3f, -1.0f, 0.2f)), Valid = true });
			let before = fixture.Device.Counters().Draws;
			frame.Begin(fixture.Encoder, frameIndex++ % 2);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(12.0f), .(), fixture.ColorView,
				.BGRA8Unorm, 256, 256);
			frame.End();
			return fixture.Device.Counters().Draws - before;
		}
		for (let posed in bool[2](false, true))
		{
			let alike = DrawsOf(posed, false, true);
			Test.Assert(alike > DrawsOf(posed, false, false), scope $"posed {posed}: the cascades draw them");
			let apart = DrawsOf(posed, true, true);
			Test.Assert(apart == alike, scope $"posed {posed}: {apart} draws for distinct cut-outs against {alike}");
		}
	}

	/// A mesh scene's member draws at the level of detail it forces. Level nought's submeshes each
	/// cover a range no other does, so each is a draw; level one's all cover one range, so they
	/// join into one. Unforced, the member draws level nought, its coverage never reaching level
	/// one's threshold.
	[Test]
	public static void AMeshScenesMemberDrawsAtTheLevelItForces()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);
		const uint32 cSubmeshes = 6;
		let chain = Primitives.Cube(1.0f);
		defer delete chain;
		chain.SubMeshes.Clear();
		for (uint32 i < cSubmeshes)
		{
			chain.SubMeshes.Add(.((int32)(3 * i), 3, 0, .Triangles));
			chain.LodSubMeshes.Add(.(0, 3, 0, .Triangles));
		}
		chain.LodCount = 2;
		chain.LodCoverage.Add(1.0f);
		chain.LodCoverage.Add(0.0f); // taken below it, which no coverage is: level one only when forced
		let material = MaterialPresets.CreatePbr("lit", .(1, 1, 1, 1));
		defer delete material;
		uint32 frameIndex = 0;
		uint64 DrawsOf(int32 forceLod)
		{
			let meshes = scope MeshScene();
			defer meshRenderer.ForgetMeshScene(meshes);
			var slots = Material[1](material);
			var description = MeshObjectDescription();
			description.Mesh = chain;
			description.Materials = .(&slots[0], 1);
			description.ForceLod = forceLod;
			description.EntityId = 1;
			meshes.Add(description, Float4x4.Identity(), chain.Bounds);
			let scene = scope ExtractedScene();
			uint64 draws = 0;
			for (uint32 f < 2) // the first frame uploads the scene; the second is measured
			{
				meshes.BeginFrame();
				let before = fixture.Device.Counters().Draws;
				frame.Begin(fixture.Encoder, frameIndex++ % 2);
				let view = frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(12.0f), .(), fixture.ColorView,
					.BGRA8Unorm, 256, 256);
				Test.Assert(view != null);
				view.SetMeshScene(meshes);
				frame.End();
				draws = fixture.Device.Counters().Draws - before;
			}
			return draws;
		}
		let none = DrawsOf(-1);
		let fine = DrawsOf(0);
		let coarse = DrawsOf(1);
		Test.Assert(none == fine, scope $"unforced it draws level nought: {none} draws against {fine}");
		Test.Assert(coarse < fine, scope $"forced to level one it draws {coarse} times, level nought {fine}");
	}

	/// Transparent meshes that are neighbours in depth draw together, and no others. Blended draws
	/// are seen in their order, farthest first. Two whose materials differ only by values are one
	/// draw when nothing is sorted between them, and draw apart when something is.
	[Test]
	public static void TransparentMeshesThatAreNeighboursInDepthDrawTogetherAndNoOthers()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		Material Glass(float red, CullModeConfig cull)
		{
			return scope MaterialBuilder("glass")..Shader("forward")..Color("BaseColor", .(red, 1, 1, 0.5f))
				..Transparent()..Cull(cull).Build();
		}
		let a = Glass(0.2f, .Back);
		defer delete a;
		let b = Glass(0.4f, .Back);
		defer delete b;
		let c = Glass(0.6f, .Back);
		defer delete c;
		let twoSided = Glass(0.2f, .None);
		defer delete twoSided;

		var camera = ViewCamera();
		camera.View = Float4x4.LookAtRH(.(0, 0, 5), .(0, 0, 0), .(0, 1, 0));
		camera.Projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		uint32 frameIndex = 0;
		// Nearest first, so the order drawn is the list's reversed.
		uint64 DrawsOf(Span<Material> panes)
		{
			let scene = scope ExtractedScene();
			var z = 0.0f;
			for (let material in panes)
			{
				let pane = scene.Add<MeshRenderData>();
				pane.World = Float4x4.Translation(.(0, 0, z));
				pane.WorldCenter = .(0, 0, z);
				pane.WorldRadius = 1.0f;
				pane.Mesh = cube;
				pane.Material = material;
				pane.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(cube), Internal.UnsafeCastToPtr(material));
				pane.Category = RenderCategories.Transparent;
				z -= 2.0f;
			}
			let before = fixture.Device.Counters().Draws;
			frame.Begin(fixture.Encoder, frameIndex++ % 2);
			Test.Assert(frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256) != null);
			frame.End();
			return fixture.Device.Counters().Draws - before;
		}
		let none = DrawsOf(.());
		Material[1] justA = .(a);
		let one = DrawsOf(justA) - none;
		Test.Assert(one == 1, scope $"one pane is {one} draws");
		Material[3] alike = .(a, b, c);
		let joined = DrawsOf(alike) - none;
		Test.Assert(joined == one, scope $"three neighbours are {joined} draws");
		Material[3] twoSidedLast = .(a, b, twoSided);
		let last = DrawsOf(twoSidedLast) - none;
		Test.Assert(last == 2 * one, scope $"a two-sided one behind them: {last} draws");
		Material[3] twoSidedBetween = .(a, twoSided, b);
		let between = DrawsOf(twoSidedBetween) - none;
		Test.Assert(between == 3 * one, scope $"a two-sided one between them: {between} draws");
	}

	/// A mesh scene's batches share draws only where theirs would be the same. A pass resolves the
	/// first batch of a kind and adds the others' instances to its draws. A mesh of two cut-out
	/// slots casts whole when both are one material and slot by slot when they are not; a
	/// two-sided material, or a swaying one, is another kind again. Each scene of several draws
	/// what its batches draw alone, less the draws they truly share.
	[Test]
	public static void AMeshScenesBatchesShareDrawsOnlyWhereTheirsWouldBeTheSame()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let shadows = scope ShadowSystem(fixture.Device, 2);
		Test.Assert(shadows.Initialize() case .Ok);
		let frame = scope RenderFrame(fixture.Device, registry, 2, null, null, shadows);
		let pair = Primitives.Cube(1.0f);
		defer delete pair;
		var second = pair.SubMeshes[0];
		pair.SubMeshes[0].IndexCount /= 2;
		second.StartIndex += pair.SubMeshes[0].IndexCount;
		second.IndexCount -= pair.SubMeshes[0].IndexCount;
		second.MaterialIndex = 1;
		pair.SubMeshes.Add(second);
		let wind = fixture.Shaders.EffectForFlag(.Wind);
		Test.Assert(wind != null);
		Material Cut(float cutoff, bool sways)
		{
			let made = MaterialPresets.CreatePbr("cut", .(1, 1, 1, 1));
			made.AddEffectGroup(wind);
			made.Pipeline.BlendMode = .Masked;
			made.SetDefaultFloat("AlphaCutoff", cutoff);
			made.SetDefaultFloat("Wind.Strength", sways ? 1.0f : 0.0f);
			return made;
		}
		let a = Cut(0.2f, false);
		defer delete a;
		let b = Cut(0.4f, false);
		defer delete b;
		let c = Cut(0.6f, false);
		defer delete c;
		let d = Cut(0.8f, false);
		defer delete d;
		let sways = Cut(0.2f, true);
		defer delete sways;
		let twoSided = Cut(0.2f, false);
		defer delete twoSided;
		twoSided.Pipeline.CullMode = .None;

		var camera = ViewCamera();
		camera.View = Float4x4.LookAtRH(.(0, 4, 12), .(0, 0, 0), .(0, 1, 0));
		camera.Projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		uint32 frameIndex = 0;
		// Each object's two slot materials, objects one after another.
		uint64 DrawsOf(Span<Material> objects)
		{
			let meshes = scope MeshScene();
			defer meshRenderer.ForgetMeshScene(meshes);
			for (int n < objects.Length / 2)
			{
				var description = MeshObjectDescription();
				description.Mesh = pair;
				description.Materials = .(&objects[n * 2], 2);
				description.Category = RenderCategories.Masked;
				description.EntityId = (uint64)n + 1;
				meshes.Add(description, Float4x4.Translation(.((float)n * 1.5f - 1.0f, 0, 0)), pair.Bounds);
			}
			let scene = scope ExtractedScene();
			scene.SetDirectionalShadow(.() { Direction = Normalized(Float3(0.3f, -1.0f, 0.2f)), Valid = true });
			uint64 draws = 0;
			for (uint32 f < 2) // the first frame uploads the scene; the second is measured
			{
				meshes.BeginFrame();
				let before = fixture.Device.Counters().Draws;
				frame.Begin(fixture.Encoder, frameIndex++ % 2);
				let view = frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
				Test.Assert(view != null);
				view.SetMeshScene(meshes);
				frame.End();
				draws = fixture.Device.Counters().Draws - before;
			}
			return draws;
		}
		let none = DrawsOf(.());
		uint64 Alone(Material first, Material other)
		{
			Material[2] one = .(first, other);
			return DrawsOf(one) - none;
		}
		uint64 Together(Material a0, Material a1, Material b0, Material b1)
		{
			Material[4] two = .(a0, a1, b0, b1);
			return DrawsOf(two) - none;
		}
		let whole = Alone(a, a);
		let split = Alone(a, b);
		Test.Assert(whole > 0);
		Test.Assert(split > whole, scope $"slot by slot in the cascades: {split} draws against {whole}");

		let oneKind = Together(a, b, c, d);
		Test.Assert(oneKind == split, scope $"one kind, the same draws: {oneKind} against {split}");
		let oneKindWhole = Together(a, a, c, c);
		Test.Assert(oneKindWhole == whole, scope $"one kind cast whole: {oneKindWhole} against {whole}");
		// Whichever comes first, one is cast whole and the other by its slots; the forward shares
		// its two.
		uint64 forward = 2;
		let wholeFirst = Together(a, a, c, d);
		Test.Assert(wholeFirst == whole + split - forward, scope $"{wholeFirst} draws, whole first");
		let splitFirst = Together(c, d, a, a);
		Test.Assert(splitFirst == whole + split - forward, scope $"{splitFirst} draws, split first");
		// Other pipelines: nothing is shared.
		let withTwoSided = Together(a, b, twoSided, twoSided);
		Test.Assert(withTwoSided == split + Alone(twoSided, twoSided), scope $"{withTwoSided} draws with a two-sided one");
		let withSwaying = Together(a, b, sways, sways);
		Test.Assert(withSwaying == split + Alone(sways, sways), scope $"{withSwaying} draws with a swaying one");
	}

	/// Every submesh of a detail chain under one material draws. Each submesh of a level is a draw
	/// with records of its own in the forward, each set of them on the storage alignment: the
	/// frame's records must hold them all, or the draws past the end are dropped. One instance, as
	/// a larger batch fits in the room its alignment leaves.
	[Test]
	public static void EverySubmeshOfADetailChainUnderOneMaterialDraws()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);
		const uint32 cSubmeshes = 40;
		StaticMesh Chain(uint32 submeshes)
		{
			let mesh = Primitives.Cube(1.0f);
			mesh.SubMeshes.Clear();
			for (uint32 i < submeshes)
			{
				// A range no other has, or their draws would join.
				mesh.SubMeshes.Add(.((int32)(3 * (i % 6)), (int32)(3 * (1 + i / 6)), 0, .Triangles));
			}
			mesh.LodCount = 2;
			mesh.LodCoverage.Add(1.0f);
			mesh.LodCoverage.Add(0.0f); // never: level nought draws
			for (let sub in mesh.SubMeshes)
				mesh.LodSubMeshes.Add(sub);
			return mesh;
		}
		let one = Chain(1);
		defer delete one;
		let many = Chain(cSubmeshes);
		defer delete many;
		let material = MaterialPresets.CreatePbr("lit", .(1, 1, 1, 1));
		defer delete material;
		var camera = ViewCamera();
		camera.View = Float4x4.LookAtRH(.(0, 0, 20), .(0, 0, 0), .(0, 1, 0));
		camera.Projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		uint32 frameIndex = 0;
		uint64 DrawsOf(StaticMesh mesh)
		{
			let scene = scope ExtractedScene();
			let data = scene.Add<MeshRenderData>();
			data.World = Float4x4.Identity();
			data.WorldRadius = 1.0f;
			data.Mesh = mesh;
			data.Material = material;
			data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(mesh), Internal.UnsafeCastToPtr(material));
			data.Category = RenderCategories.Opaque;
			let before = fixture.Device.Counters().Draws;
			frame.Begin(fixture.Encoder, frameIndex++ % 2);
			frame.AddView(scene, camera, .(), fixture.ColorView, .BGRA8Unorm, 256, 256);
			frame.End();
			return fixture.Device.Counters().Draws - before;
		}
		let single = DrawsOf(one);
		// The prepass and the forward each draw every submesh.
		let drawn = DrawsOf(many);
		Test.Assert(drawn == single + 2 * (cSubmeshes - 1), scope $"{drawn} draws against {single} for one submesh");
	}

	/// A material's row and the fade share a lane without touching.
	[Test]
	public static void AMaterialsRowAndTheFadeShareALaneWithoutTouching()
	{
		let rowMask = MeshTableDrawOffsets.cMaxRows - 1;
		Test.Assert(MeshTableDrawOffsets.Pack(5, 0.0f) == 5, "solid stays exactly nought");
		let last = MeshTableDrawOffsets.Pack(rowMask, 1.0f);
		Test.Assert((last & rowMask) == rowMask);
		Test.Assert((last >> MeshTableDrawOffsets.cRowBits) == MeshTableDrawOffsets.cFadeSteps);
		let half = MeshTableDrawOffsets.Pack(7, 0.5f);
		Test.Assert((half & rowMask) == 7);
		Test.Assert(Math.Abs((float)(half >> MeshTableDrawOffsets.cRowBits) / (float)MeshTableDrawOffsets.cFadeSteps - 0.5f) < 0.001f);
		Test.Assert(sizeof(MeshTableDrawOffsets) == sizeof(MeshDrawOffsets), "both forms share one ring stride");
	}

	/// Skinned and unskinned instances of one mesh draw in runs of their own: a run took its
	/// skinning from its head, so a still instance in a skinned run drew skinned at bone base 0,
	/// and a skinned one in a still run drew unposed.
	[Test]
	public static void SkinnedAndStillInstancesOfOneMeshDrawInRunsOfTheirOwn()
	{
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;

		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MakeLitMaterial();
		defer delete material;
		var pose = Float4x4[1](Float4x4.Identity());

		uint64 DrawsOf(bool mixed, uint32 frameIndex)
		{
			let scene = scope ExtractedScene();
			for (int32 n < 8)
			{
				let data = scene.Add<MeshRenderData>();
				data.World = Float4x4.Translation(.((float)n - 4.0f, 0, 0));
				data.WorldCenter = .((float)n - 4.0f, 0, 0);
				data.WorldRadius = 1.0f;
				data.Mesh = cube;
				data.Material = material;
				let skinned = mixed && (n >= 4);
				data.BoneMatrices = skinned ? &pose[0] : null;
				data.BoneCount = skinned ? 1u : 0u;
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(data.Mesh), Internal.UnsafeCastToPtr(data.Material))
					^ (skinned ? 1u : 0u);
				data.Category = RenderCategories.Opaque;
			}
			let before = fixture.Device.Counters().Draws;
			frame.Begin(fixture.Encoder, frameIndex);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(20.0f), .(), fixture.ColorView,
				.BGRA8Unorm, 256, 256);
			frame.End();
			return fixture.Device.Counters().Draws - before;
		}
		let alike = DrawsOf(false, 0);
		let mixed = DrawsOf(true, 1);
		Test.Assert(alike > 0, "drawn at all");
		Test.Assert(mixed > alike, "the posed half draws in a run of its own");
	}

	/// Every depth like pass takes the material's cull mode: shadow casters and the camera
	/// prepass always culled back faces, so a double sided card cast no shadow seen from behind
	/// and a front culled material cast from the wrong side.
	[Test]
	public static void DepthPassesCullAsTheMaterialDoes()
	{
		let context = RenderRecordContext();
		let cardBuilder = scope MaterialBuilder("card");
		let card = cardBuilder..Shader("forward")..VertexLayout(.Mesh)..DoubleSided().Build();
		defer delete card;
		let insideBuilder = scope MaterialBuilder("inside");
		let inside = insideBuilder..Shader("forward")..VertexLayout(.Mesh)..Cull(.Front).Build();
		defer delete inside;
		let solid = MakeLitMaterial();
		defer delete solid;
		for (let pick in bool[2](false, true))
		{
			Test.Assert(MeshRenderer.DepthLikeFor(context, card, pick).Config.CullMode == .None, "both faces");
			Test.Assert(MeshRenderer.DepthLikeFor(context, inside, pick).Config.CullMode == .Front);
			Test.Assert(MeshRenderer.DepthLikeFor(context, solid, pick).Config.CullMode == .Back);
		}

		// Through a frame: the card's prepass is a pipeline of its own, not the solid one's.
		let fixture = scope RenderFrameFixture(256, 256);
		if (!fixture.Ready)
			return;
		let meshRenderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		Test.Assert(meshRenderer.Initialize() case .Ok);
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		let frame = scope RenderFrame(fixture.Device, registry, 2);
		let cube = Primitives.Cube(1.0f);
		defer delete cube;

		int Render(bool withCard, uint32 frameIndex)
		{
			let scene = scope ExtractedScene();
			for (int32 n < (withCard ? 2 : 1))
			{
				let data = scene.Add<MeshRenderData>();
				data.World = Float4x4.Translation(.((float)n * 2.0f, 0, 0));
				data.WorldCenter = .((float)n * 2.0f, 0, 0);
				data.WorldRadius = 1.0f;
				data.Mesh = cube;
				data.Material = (n == 0) ? solid : card;
				data.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(data.Mesh), Internal.UnsafeCastToPtr(data.Material));
				data.Category = RenderCategories.Opaque;
			}
			frame.Begin(fixture.Encoder, frameIndex);
			frame.AddView(scene, RenderFrameFixture.LookingAtTheOrigin(20.0f), .(), fixture.ColorView,
				.BGRA8Unorm, 256, 256);
			frame.End();
			return fixture.PsoCache.Size;
		}
		let solidOnly = Render(false, 0);
		let withCard = Render(true, 1);
		// The card's forward pipeline and its prepass one: the prepass was the solid one's (culled
		// back) before, so the card added only one.
		Test.Assert(withCard >= solidOnly + 2, scope $"{solidOnly} then {withCard}");
	}
}
