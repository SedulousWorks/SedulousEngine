using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.Scene;

namespace Sedulous.Engine.Render.Tests;

/// The scene to renderer bridge: entities with meshes and a camera go in, an ExtractedScene
/// the scene agnostic renderer can consume comes out.
class ExtractSceneTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-3f;

	/// Builds a scene of `count` quads at world x of nought through count minus one. The mesh
	/// and material are the caller's to delete.
	private static void BuildBigScene(Scene scene, int32 count, out StaticMesh mesh,
		out Material material)
	{
		let meshes = scene.AddSystem<MeshComponentManager>();
		mesh = Primitives.Quad();
		let builder = scope MaterialBuilder("lit");
		material = builder..Shader("forward").Build();

		for (int32 i < count)
		{
			let entity = scene.CreateEntity();
			scene.SetLocalPosition(entity, .((float)i, 0, 0));
			let component = meshes.Add(entity);
			component.Mesh.SetDirect(mesh);
			component.SetMaterial(material);
		}
		scene.UpdateTransforms();
	}

	/// The world x sum is a drop and duplicate proof invariant: every entity contributes its
	/// index exactly once.
	private static double SumWorldX(ExtractedScene snapshot)
	{
		double sum = 0;
		for (let item in snapshot.Items)
			sum += ((MeshRenderData)item).World.M[3][0];
		return sum;
	}

	[Test]
	public static void ExtractBuildsTheDrawListAndReadsTheCamera()
	{
		let scene = scope Scene("world");
		let meshes = scene.AddSystem<MeshComponentManager>();
		let cameras = scene.AddSystem<CameraComponentManager>();

		let camEntity = scene.CreateEntity("camera");
		scene.SetLocalPosition(camEntity, .(0, 0, 5));
		let camera = cameras.Add(camEntity);
		camera.Aspect = 1.0f;

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let builder = scope MaterialBuilder("lit");
		let material = builder..Shader("forward").Build();
		defer delete material;

		let a = scene.CreateEntity("a");
		scene.SetLocalPosition(a, .(-2, 0, 0));
		{
			let component = meshes.Add(a);
			component.Mesh.SetDirect(cube);
			component.SetMaterial(material);
			component.Color = .(0.2f, 0.4f, 0.8f, 1.0f);
		}

		let b = scene.CreateEntity("b");
		scene.SetLocalPosition(b, .(3, 0, 0));
		{
			let component = meshes.Add(b);
			component.Mesh.SetDirect(cube);
			component.SetMaterial(material);
		}

		scene.UpdateTransforms();

		var view = ViewCamera();
		Test.Assert(RenderExtract.ExtractPrimaryCamera(scene, ref view));
		// The view is the INVERSE of the camera's world matrix.
		Test.Assert(Near(view.View.M[3][2], -5.0f));
		// A real perspective projection.
		Test.Assert(!Near(view.Projection.M[2][3], 0.0f));
		// The projection takes the shape the view draws into when given one, the authored
		// aspect otherwise: x scale = y scale / aspect.
		let authored = view.Projection.M[1][1] / view.Projection.M[0][0];
		var wide = ViewCamera();
		Test.Assert(RenderExtract.ExtractPrimaryCamera(scene, ref wide, null, 3.0f));
		Test.Assert(Near(wide.Projection.M[1][1] / wide.Projection.M[0][0], 3.0f), "the view's aspect");
		Test.Assert(!Near(authored, 3.0f), "not the authored one");

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot);
		Test.Assert(snapshot.Size == 2);

		float sumX = 0.0f;
		bool sawBlue = false;
		for (let item in snapshot.Items)
		{
			let data = (MeshRenderData)item;
			// An opaque material lands in the opaque category.
			Test.Assert(data.Category == RenderCategories.Opaque);
			Test.Assert(data.Mesh == cube);
			Test.Assert(data.Material == material);
			// Tagged with a packed entity handle.
			Test.Assert(data.EntityId != 0);
			sumX += data.World.M[3][0];
			// The per instance tint carries through, decoded to linear.
			if (Near(data.Color.B, SrgbToLinear(0.8f)))
				sawBlue = true;
		}
		Test.Assert(Near(sumX, 1.0f));
		Test.Assert(sawBlue);
	}

	[Test]
	public static void ExtractSkipsInvisibleAndMeshlessComponents()
	{
		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();
		let cameras = scene.AddSystem<CameraComponentManager>();

		let mesh = Primitives.Quad();
		defer delete mesh;

		let visible = scene.CreateEntity();
		meshes.Add(visible).Mesh.SetDirect(mesh);

		let hidden = scene.CreateEntity();
		{
			let component = meshes.Add(hidden);
			component.Mesh.SetDirect(mesh);
			component.Visible = false;
		}

		// No mesh assigned at all.
		meshes.Add(scene.CreateEntity());

		let secondary = scene.CreateEntity();
		cameras.Add(secondary).Primary = false;

		scene.UpdateTransforms();

		var view = ViewCamera();
		// No primary camera.
		Test.Assert(!RenderExtract.ExtractPrimaryCamera(scene, ref view));

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot);
		// Only the visible, meshed one.
		Test.Assert(snapshot.Size == 1);
	}

	/// Poses one mesh with fixed palettes, as an animator would.
	private class FixedPose : SceneSystem, ISkinningPaletteSource
	{
		public EntityHandle Mesh = .Invalid;
		public Float4x4* Current = null;
		public Float4x4* Previous = null;

		public override ISkinningPaletteSource AsSkinningPaletteSource => this;

		public uint64 PosedVersion => ((uint64)Mesh.Index << 33) ^ ((uint64)Mesh.Generation << 1)
			^ ((Current != null) ? 1UL : 0UL);

		public bool SkinningPaletteOf(EntityHandle entity, out SkinningPalette outPalette)
		{
			outPalette = .();
			if (entity != Mesh)
				return false;
			outPalette.Current = Current;
			outPalette.Previous = Previous;
			outPalette.BoneCount = 1;
			return true;
		}
	}

	/// A skinned mesh culls by its pose, not its bind pose: a character walked fifty metres
	/// from its bind pose by its root joint vanished whenever the bind pose box left the view,
	/// and drew when it was out of it.
	[Test]
	public static void ASkinnedMeshCullsByItsPose()
	{
		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();
		let quad = Primitives.Quad();
		defer delete quad;
		let mesh = scope SkinnedMesh();
		for (let vertex in quad.Vertices)
		{
			mesh.Vertices.Add(vertex);
			// Every vertex on joint 0.
			mesh.Skinning.Add(VertexSkinning());
		}
		mesh.CalculateBounds();
		mesh.CalculateJointBounds();
		var pose = Float4x4[1](Float4x4.Translation(.(50.0f, 0.0f, 0.0f)));
		let entity = scene.CreateEntity();
		let component = meshes.Add(entity);
		component.Mesh.SetDirect(mesh);
		let poser = scene.AddSystem<FixedPose>();
		poser.Mesh = entity;
		poser.Current = &pose[0];
		scene.UpdateTransforms();

		let posed = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, posed);
		Test.Assert(posed.Size == 1);
		let data = (MeshRenderData)posed.Items[0];
		Test.Assert(Near(data.WorldCenter.X, 50.0f));
		Test.Assert(Near(data.WorldRadius, Length(mesh.Bounds.Extents())));

		// Without a pose it draws, and culls, as bound.
		poser.Mesh = .Invalid;
		let still = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, still);
		Test.Assert(still.Size == 1);
		Test.Assert(Near(((MeshRenderData)still.Items[0]).WorldCenter.X, mesh.Bounds.Center().X));
	}

	/// A skinned mesh in a scene that is not simulating reports no motion. The animator's last
	/// two poses stay a step apart while nothing advances them; drawn as motion, TAA kept
	/// dropping its history on a paused character.
	[Test]
	public static void ASkinnedMeshInASceneThatIsNotSimulatingReportsNoMotion()
	{
		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();
		let mesh = Primitives.Quad();
		defer delete mesh;
		var pose = Float4x4[1](Float4x4.Translation(.(0.1f, 0.0f, 0.0f)));
		var lastPose = Float4x4[1](Float4x4.Identity());
		{
			let entity = scene.CreateEntity();
			let component = meshes.Add(entity);
			component.Mesh.SetDirect(mesh);
			let posing = scene.AddSystem<FixedPose>();
			posing.Mesh = entity;
			posing.Current = &pose[0];
			posing.Previous = &lastPose[0];
		}
		scene.UpdateTransforms();

		let running = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, running);
		Test.Assert(running.Size == 1);
		for (let item in running.Items)
			Test.Assert(((MeshRenderData)item).PreviousBoneMatrices == &lastPose[0]);

		scene.SetSimulationEnabled(false);
		let paused = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, paused);
		Test.Assert(paused.Size == 1);
		for (let item in paused.Items)
		{
			let data = (MeshRenderData)item;
			Test.Assert(data.BoneMatrices == &pose[0], "still drawn in its pose");
			Test.Assert(data.PreviousBoneMatrices == null, "and that pose as last frame's: no motion");
		}
	}

	[Test]
	public static void ExtractOnASceneWithoutRenderManagersIsEmpty()
	{
		let scene = scope Scene();
		scene.CreateEntity();
		scene.UpdateTransforms();

		var view = ViewCamera();
		Test.Assert(!RenderExtract.ExtractPrimaryCamera(scene, ref view));

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot);
		Test.Assert(snapshot.Size == 0);
	}

	/// Past the threshold the extraction fans out. Every renderable has to land exactly once.
	[Test]
	public static void ParallelExtractionTakesEveryRenderableExactlyOnce()
	{
		InitGlobalJobSystem(4);
		defer ShutdownGlobalJobSystem();

		const int32 cCount = 2000;
		let scene = scope Scene();
		BuildBigScene(scene, cCount, var mesh, var material);
		defer delete mesh;
		defer delete material;

		let context = scope RenderContext();
		context.BeginFrame((uint32)GlobalJobs().SlotCount);

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot, context);

		// No drops and no duplicates.
		Test.Assert(snapshot.Size == cCount);
		Test.Assert(SumWorldX(snapshot) == (double)cCount * (cCount - 1) / 2.0);
	}

	[Test]
	public static void ContextExtractionFallsBackToSerialWithoutAJobSystem()
	{
		// None started in this test binary.
		Test.Assert(!HasGlobalJobSystem());

		let scene = scope Scene();
		BuildBigScene(scene, 50, var mesh, var material);
		defer delete mesh;
		defer delete material;

		let context = scope RenderContext();
		context.BeginFrame(1);

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot, context);

		Test.Assert(snapshot.Size == 50);
		Test.Assert(SumWorldX(snapshot) == (double)50 * 49 / 2.0);
	}

	[Test]
	public static void ATransparentMaterialLandsInTheTransparentCategory()
	{
		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();

		let mesh = Primitives.Quad();
		defer delete mesh;
		let builder = scope MaterialBuilder("glass");
		let glass = builder..Shader("forward")..Transparent().Build();
		defer delete glass;

		let entity = scene.CreateEntity();
		{
			let component = meshes.Add(entity);
			component.Mesh.SetDirect(mesh);
			component.SetMaterial(glass);
		}
		scene.UpdateTransforms();

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot);
		Test.Assert(snapshot.Size == 1);
		Test.Assert(snapshot.Items[0].Category == RenderCategories.Transparent);
	}

	/// A storefront pane, its frame opaque in slot zero and its glass blended in slot one, comes
	/// as one item per category, on both extraction paths: one item would draw the glass in the
	/// opaque pass (and its depth in the prepass), hiding the store behind it. A mesh whose slots
	/// are all opaque stays one item.
	[Test]
	public static void AMeshWhoseSlotsDrawInDifferentCategoriesSplitsOneItemPerCategory()
	{
		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();
		let mesh = Primitives.Quad();
		defer delete mesh;
		let frameBuilder = scope MaterialBuilder("frame");
		let frame = frameBuilder..Shader("forward").Build();
		defer delete frame;
		let trimBuilder = scope MaterialBuilder("trim");
		let trim = trimBuilder..Shader("forward").Build();
		defer delete trim;
		let glassBuilder = scope MaterialBuilder("glass");
		let glass = glassBuilder..Shader("forward")..Transparent().Build();
		defer delete glass;

		let pane = scene.CreateEntity();
		{
			let component = meshes.Add(pane);
			component.Mesh.SetDirect(mesh);
			component.SetMaterials(scope Material[](frame, glass, trim));
		}
		let wall = scene.CreateEntity();
		{
			let component = meshes.Add(wall);
			component.Mesh.SetDirect(mesh);
			component.SetMaterials(scope Material[](frame, trim));
		}
		scene.UpdateTransforms();

		for (int pass < 2)
		{
			let snapshot = scope ExtractedScene();
			let context = scope RenderContext();
			if (pass == 0)
				RenderExtract.ExtractSceneInto(scene, snapshot);
			else
			{
				context.BeginFrame(1);
				RenderExtract.ExtractSceneInto(scene, snapshot, context); // the context's path splits alike
			}
			Test.Assert(snapshot.Size == 3, "the pane twice (opaque, transparent), the wall once");
			int paneOpaque = 0;
			int paneGlass = 0;
			int walls = 0;
			for (let item in snapshot.Items)
			{
				let data = (MeshRenderData)item;
				if (data.SubmeshMaterialCount == 3)
				{
					Test.Assert(data.CategorySlots);
					Test.Assert(data.Material === frame);
					paneOpaque += (data.Category == RenderCategories.Opaque) ? 1 : 0;
					paneGlass += (data.Category == RenderCategories.Transparent) ? 1 : 0;
				}
				else
				{
					Test.Assert(!data.CategorySlots, "every slot opaque: one item, as before");
					Test.Assert(data.Category == RenderCategories.Opaque);
					walls++;
				}
			}
			Test.Assert((paneOpaque == 1) && (paneGlass == 1) && (walls == 1));
		}
	}

	/// A mesh's fade is carried clamped, and a faded opaque mesh draws Masked: out of the depth
	/// prepass, whose depth would hide what shows through it. A faded transparent one stays
	/// Transparent.
	[Test]
	public static void AMeshsFadeIsClampedAndAFadedOpaqueMeshDrawsMasked()
	{
		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();

		let mesh = Primitives.Quad();
		defer delete mesh;
		let plasterBuilder = scope MaterialBuilder("plaster");
		let plaster = plasterBuilder..Shader("forward").Build();
		defer delete plaster;
		let glassBuilder = scope MaterialBuilder("glass");
		let glass = glassBuilder..Shader("forward")..Transparent().Build();
		defer delete glass;

		// Solid, half faded, over faded (clamps to one), and a faded transparent one.
		float[4] fades = .(0.0f, 0.5f, 3.0f, 0.5f);
		for (int i < 4)
		{
			let component = meshes.Add(scene.CreateEntity());
			component.Mesh.SetDirect(mesh);
			component.SetMaterial((i == 3) ? glass : plaster);
			component.Fade = fades[i];
		}
		scene.UpdateTransforms();

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot);
		Test.Assert(snapshot.Size == 4);
		int solid = 0;
		int half = 0;
		int gone = 0;
		int glassy = 0;
		for (let item in snapshot.Items)
		{
			let data = (MeshRenderData)item;
			if (data.Category == RenderCategories.Transparent)
				glassy += Near(data.Fade, 0.5f) ? 1 : 0;
			else if (data.Fade == 0.0f)
				solid += (data.Category == RenderCategories.Opaque) ? 1 : 0;
			else if (Near(data.Fade, 0.5f))
				half += (data.Category == RenderCategories.Masked) ? 1 : 0;
			else if (Near(data.Fade, 1.0f))
				gone += (data.Category == RenderCategories.Masked) ? 1 : 0;
		}
		Test.Assert(solid == 1, "a solid mesh stays opaque, for the prepass");
		Test.Assert(half == 1, "a half faded one draws masked");
		Test.Assert(gone == 1, "an over faded one is clamped to one, masked");
		Test.Assert(glassy == 1, "a faded transparent one stays transparent");
	}

	/// A mesh's own material properties reach its draw, with a version that changes with them;
	/// a mesh without any lends none.
	[Test]
	public static void AMeshsOwnMaterialPropertiesReachItsDrawWithTheirVersion()
	{
		let scene = scope Scene("overrides");
		let meshes = scene.AddSystem<MeshComponentManager>();
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let builder = scope MaterialBuilder("lit");
		let material = builder..Shader("forward").Build();
		defer delete material;

		let plain = scene.CreateEntity("plain");
		{
			let component = meshes.Add(plain);
			component.Mesh.SetDirect(cube);
			component.SetMaterial(material);
		}
		let glowing = scene.CreateEntity("glowing");
		let mc = meshes.Add(glowing);
		mc.Mesh.SetDirect(cube);
		mc.SetMaterial(material);
		mc.SetMaterialProperty(0, "EmissiveColor", .(0.3f, 0.4f, 0.5f, 2.0f), sizeof(Float4));
		mc.SetMaterialProperty(0, "Roughness", .(0.2f, 0, 0, 0), sizeof(float));
		scene.UpdateTransforms();

		MeshRenderData DrawOf(ExtractedScene snapshot, EntityHandle entity)
		{
			for (let item in snapshot.Items)
			{
				if ((item != null) && (item.EntityId == RenderExtract.PackEntity(entity)))
					return (MeshRenderData)item;
			}
			return null;
		}

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot);
		let a = DrawOf(snapshot, plain);
		let b = DrawOf(snapshot, glowing);
		Test.Assert((a != null) && (b != null));
		Test.Assert((a.OverrideCount == 0) && (a.Overrides == null));
		Test.Assert(b.OverrideCount == 2);
		Test.Assert((b.Overrides[0].Name == "EmissiveColor") && (b.Overrides[0].Value.W == 2.0f));
		Test.Assert(b.Overrides[1].Size == sizeof(float));
		let version = b.OverrideVersion;

		// A change (here a clear) bumps the version the renderer compares.
		Test.Assert(mc.ClearMaterialProperty(0, "Roughness"));
		Test.Assert(!mc.ClearMaterialProperty(0, "Roughness"));
		let later = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, later);
		let c = DrawOf(later, glowing);
		Test.Assert(c != null);
		Test.Assert(c.OverrideCount == 1);
		Test.Assert(c.OverrideVersion != version);
	}
}
