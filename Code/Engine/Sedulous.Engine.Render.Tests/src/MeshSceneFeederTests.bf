using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.RHI.Null;
using Sedulous.Scene;

namespace Sedulous.Engine.Render.Tests;

/// The mesh scene's feeder against extraction: a scene is changed every way its meshes change (a
/// move, a parent's move, a write, a reflected write, a component added or removed, an entity
/// destroyed, an ancestor hidden, a reparent under a hidden parent, a mesh shown and hidden, a
/// mesh resolved late, a property of its own set and cleared, a fade, a shadow turned off), and after each the mesh scene is compared with a fresh extraction
/// of the same scene: every drawn mesh's object, at the same sphere and world, with the same mesh,
/// material, category, colour and shadow casting, and nothing more visible.
class MeshSceneFeederTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-4f;

	/// Fails the test with the step and what differed.
	private static void Expect(bool condition, StringView step, StringView what)
	{
		if (!condition)
			Test.Assert(false, scope $"{step}: {what}");
	}

	/// A scene with a mesh manager, a mesh scene and the feeder between them, and the meshes and
	/// materials its entities draw with.
	private class World
	{
		public Scene Stage = new .("feeder");
		public MeshComponentManager Meshes;
		public MeshScene Retained = new .();
		public MeshSceneFeeder Feeder;
		public StaticMesh Cube = Primitives.Cube(1.0f);
		public StaticMesh Tall = Primitives.Cube(3.0f);
		public Material Lit;
		public Material Other;
		/// Every entity given a mesh, to find an extracted item's entity by.
		public List<EntityHandle> Entities = new .();

		public this()
		{
			Meshes = Stage.AddSystem<MeshComponentManager>();
			Feeder = new .(Stage, Retained);
			let lit = scope MaterialBuilder("lit");
			Lit = lit..Shader("forward").Build();
			let other = scope MaterialBuilder("other");
			Other = other..Shader("forward").Build();
		}

		public ~this()
		{
			// The feeder first: it lets go of the scene's lists and the manager's marking.
			delete Feeder;
			delete Retained;
			delete Stage;
			delete Cube;
			delete Tall;
			delete Lit;
			delete Other;
			delete Entities;
		}

		public EntityHandle Mesh(Float3 at, StaticMesh mesh) => MeshUnder(at, mesh, .Invalid);

		public EntityHandle MeshUnder(Float3 at, StaticMesh mesh, EntityHandle parent)
		{
			let entity = Stage.CreateEntity();
			Stage.SetLocalPosition(entity, at);
			if (parent.IsAssigned)
				Stage.SetParent(entity, parent);
			let component = Meshes.Add(entity);
			component.Mesh.SetDirect(mesh);
			component.SetMaterial(Lit);
			Entities.Add(entity);
			return entity;
		}

		/// A frame's sync, then the comparison with a fresh extraction.
		public void Check(StringView step)
		{
			Stage.UpdateTransforms();
			Feeder.Sync();
			let snapshot = scope ExtractedScene();
			RenderExtract.ExtractSceneInto(Stage, snapshot);
			let first = scope String();
			Expect(Feeder.Compare(snapshot, first) == 0, step, scope $"the Debug check agrees ({first})");
			uint32 drawn = 0;
			for (let data in snapshot.Items)
			{
				if ((data == null) || (data.Kind != .Mesh))
					continue;
				let item = (MeshRenderData)data;
				if (item.MultiMesh)
					continue;
				drawn++;
				var entity = EntityHandle.Invalid;
				for (let candidate in Entities)
				{
					if (Stage.IsValid(candidate) && (RenderExtract.PackEntity(candidate) == item.EntityId))
						entity = candidate;
				}
				Expect(entity.IsAssigned, step, "an extracted mesh's entity");
				if (!entity.IsAssigned)
					continue;
				let handle = Feeder.ObjectOf(entity);
				Expect(Retained.IsValid(handle), step, "the drawn mesh's object");
				if (!Retained.IsValid(handle))
					continue;
				let sphere = Retained.Spheres[(int)handle.Index];
				Expect(Near(sphere.X, item.WorldCenter.X), step, "sphere x");
				Expect(Near(sphere.Y, item.WorldCenter.Y), step, "sphere y");
				Expect(Near(sphere.Z, item.WorldCenter.Z), step, "sphere z");
				Expect(Near(sphere.W, item.WorldRadius), step, "sphere radius");
				let batch = Retained.Batch(Retained.BatchOf(handle));
				Expect(batch.Mesh === item.Mesh, step, "mesh");
				Expect(!batch.Materials.IsEmpty, step, "materials");
				if (!batch.Materials.IsEmpty)
					Expect(batch.Materials[0] === item.Material, step, "material");
				Expect(batch.Category == item.Category, step, "category");
				let record = Retained.Records[(int)Retained.SlotOf(handle)];
				Expect(Near(record.World.M[3][0], item.World.M[3][0]), step, "world x");
				Expect(Near(record.World.M[3][1], item.World.M[3][1]), step, "world y");
				Expect(Near(record.Tint.R, item.Color.R), step, "tint red");
				Expect(Near(record.Tint.G, item.Color.G), step, "tint green");
				Expect((Retained.Casters[(int)handle.Index] != 0) == item.CastShadows, step, "shadow casting");
			}
			// Nothing more visible than extraction draws.
			uint32 visible = 0;
			for (let sphere in Retained.Spheres)
			{
				if (sphere.W >= 0.0f)
					visible++;
			}
			Expect(visible == drawn, step, "as many visible as drawn");
		}
	}

	[Test]
	public static void TheMeshSceneMatchesAFreshExtractionAfterEveryKindOfChange()
	{
		let w = scope World();
		let parent = w.Mesh(.(0, 0, 0), w.Cube);
		let child = w.MeshUnder(.(2, 0, 0), w.Cube, parent);
		let loose = w.Mesh(.(-4, 1, 0), w.Tall);
		w.Check("the first sync adds every mesh");
		Test.Assert(w.Retained.ObjectCount == 3);
		Test.Assert(w.Retained.BatchCount == 2); // two meshes, one material

		w.Stage.SetLocalPosition(loose, .(-6, 2, 1));
		w.Check("a move");
		w.Stage.SetLocalPosition(parent, .(0, 3, 0));
		w.Check("a parent's move carries its child");

		w.Meshes.Edit(child).Color = .(0.2f, 0.4f, 0.8f, 1.0f);
		w.Check("a write");
		w.Meshes.Edit(loose).SetMaterial(w.Other);
		w.Check("a material write moves batch");
		((MeshComponent*)w.Meshes.EditComponentAddress(parent)).Color = .(1.0f, 0.5f, 0.25f, 1.0f);
		w.Check("a reflected write (the inspector's)");
		w.Meshes.Edit(child).SetMaterialProperty(0, "BaseColor", .(1, 0, 0, 1), sizeof(Float4));
		w.Check("a property of its own");
		{
			let handle = w.Feeder.ObjectOf(child);
			let kept = w.Retained.Description(handle.Index);
			Test.Assert(kept.Overrides.Length == 1);
			Test.Assert(Near(kept.Overrides[0].Value.X, 1.0f));
			Test.Assert(kept.OverrideVersion == w.Meshes.Get(child).MaterialOverrideVersion);
			Test.Assert(kept.Scene == w.Stage.Serial);
			Test.Assert(w.Retained.Batch(w.Retained.BatchOf(handle)).Alone);
		}
		w.Meshes.Edit(child).ClearMaterialProperty(0, "BaseColor");
		w.Check("and back to the material's");
		Test.Assert(!w.Retained.Batch(w.Retained.BatchOf(w.Feeder.ObjectOf(child))).Alone);
		w.Meshes.Edit(parent).Fade = 0.5f;
		w.Check("a fade puts it in the masked category");
		w.Meshes.Edit(loose).CastShadows = false;
		w.Check("a shadow turned off takes it out of the casters");
		w.Meshes.Edit(loose).CastShadows = true;
		w.Check("and back on");
		Test.Assert(w.Retained.Batch(w.Retained.BatchOf(w.Feeder.ObjectOf(parent))).Category == RenderCategories.Masked);

		w.Stage.SetActive(parent, false);
		w.Check("an ancestor hidden hides its subtree");
		w.Stage.SetActive(parent, true);
		w.Check("and shown again");
		w.Meshes.Edit(loose).Visible = false;
		w.Check("a mesh hidden");
		w.Meshes.Edit(loose).Visible = true;
		w.Check("and shown");

		let hider = w.Stage.CreateEntity();
		w.Stage.SetActive(hider, false);
		w.Stage.SetParent(loose, hider);
		w.Check("a reparent under a hidden parent");
		w.Stage.SetParent(loose, .Invalid);
		w.Check("and out from under it");

		w.Meshes.Remove(child);
		w.Check("a component removed");
		let late = w.Stage.CreateEntity();
		w.Entities.Add(late);
		w.Meshes.Add(late); // no mesh yet: extraction draws nothing for it
		w.Check("a mesh not resolved");
		// The resource arriving behind the reference: nothing writes the component, so nothing
		// marks it, and the pending list is what finds it.
		w.Meshes.Get(late).Mesh.SetDirect(w.Cube);
		w.Meshes.Get(late).SetMaterial(w.Lit);
		w.Check("resolved late");
		Test.Assert(w.Retained.IsValid(w.Feeder.ObjectOf(late)));
		w.Stage.DestroyEntity(parent);
		w.Check("an entity destroyed");
		w.Mesh(.(5, 5, 5), w.Tall);
		w.Check("a mesh added after the first sync");
	}

	[Test]
	public static void ASceneAtRestSendsTheMeshSceneNothing()
	{
		let w = scope World();
		for (int32 i < 50)
			w.Mesh(.((float)i, 0, 0), w.Cube);
		w.Check("the first sync");
		w.Retained.BeginFrame();
		w.Check("a frame at rest");
		Test.Assert(w.Retained.ChangedSlots.IsEmpty);
	}

	/// Poses one mesh with fixed palettes, as an animator would, until told to stop.
	private class FeederPose : SceneSystem, ISkinningPaletteSource
	{
		public EntityHandle Mesh = .Invalid;
		public Float4x4[1] Current;
		public Float4x4[1] Previous;
		/// An animator whose player has not evaluated yet (its skeleton still loading): it poses
		/// the mesh, with no matrices.
		public bool Unevaluated = false;

		public this()
		{
			Current[0] = Float4x4.Translation(.(0, 1, 0));
			Previous[0] = Float4x4.Identity();
		}

		public override ISkinningPaletteSource AsSkinningPaletteSource => this;

		/// Which mesh it poses, and whether its palette has arrived.
		public uint64 PosedVersion => ((uint64)Mesh.Index << 33) ^ ((uint64)Mesh.Generation << 1) ^ (Unevaluated ? 1 : 0);

		public bool SkinningPaletteOf(EntityHandle entity, out SkinningPalette outPalette)
		{
			outPalette = .();
			if (entity != Mesh)
				return false;
			if (Unevaluated)
				return true;
			outPalette.Current = &Current[0];
			outPalette.Previous = &Previous[0];
			outPalette.BoneCount = 1;
			return true;
		}
	}

	/// A mesh an animator poses before its player has evaluated (its skeleton still loading) draws
	/// static, as extraction has it; when the matrices arrive the source's version moves, and the
	/// next sync describes it skinned and poses it.
	[Test]
	public static void AMeshPosedBeforeItsAnimatorEvaluatesIsPosedWhenTheMatricesArrive()
	{
		let w = scope World();
		let posing = w.Stage.AddSystem<FeederPose>();
		posing.Unevaluated = true;
		let walker = w.Mesh(.(3, 0, 0), w.Cube);
		posing.Mesh = walker;
		w.Check("posed, not evaluated yet");
		let handle = w.Feeder.ObjectOf(walker);
		Test.Assert(!w.Retained.Batch(w.Retained.BatchOf(handle)).Skinned, "static, as extraction has it");

		posing.Unevaluated = false; // the player evaluates: no mesh starts or stops being posed
		w.Check("the matrices arrive");
		Test.Assert(w.Retained.Batch(w.Retained.BatchOf(handle)).Skinned);
		Test.Assert(w.Retained.Pose(handle.Index).Current == &posing.Current[0]);
	}

	/// A skinned mesh is posed each frame with its animator's palettes, and unposed when the
	/// animator stops or the mesh goes.
	[Test]
	public static void ASkinnedMeshIsPosedEachFrameWithItsAnimatorsPalettesAndUnposedWhenItStops()
	{
		let w = scope World();
		let posing = w.Stage.AddSystem<FeederPose>();
		let still = w.Mesh(.(0, 0, 0), w.Cube);
		let walker = w.Mesh(.(3, 0, 0), w.Cube);
		posing.Mesh = walker;
		w.Stage.UpdateTransforms();
		w.Feeder.Sync();

		let handle = w.Feeder.ObjectOf(walker);
		Test.Assert(w.Retained.IsValid(handle));
		Test.Assert(w.Retained.Batch(w.Retained.BatchOf(handle)).Skinned);
		Test.Assert(w.Retained.Pose(handle.Index).Current == &posing.Current[0]);
		Test.Assert(w.Retained.Pose(handle.Index).Previous == &posing.Previous[0]);
		Test.Assert(w.Retained.Pose(handle.Index).BoneCount == 1);
		Test.Assert(w.Retained.Posed.Length == 1);
		Test.Assert(w.Retained.Posed[0] == handle.Index);
		Test.Assert(w.Retained.Pose(w.Feeder.ObjectOf(still).Index).Current == null);

		// A scene not simulating keeps no previous pose (motion would shimmer under TAA), as
		// extraction does.
		w.Stage.SetSimulationEnabled(false);
		w.Feeder.Sync();
		Test.Assert(w.Retained.Pose(handle.Index).Current == &posing.Current[0]);
		Test.Assert(w.Retained.Pose(handle.Index).Previous == null);
		w.Stage.SetSimulationEnabled(true);
		w.Feeder.Sync();
		Test.Assert(w.Retained.Pose(handle.Index).Previous == &posing.Previous[0]);

		// The animator stops posing it: the next frame's sync takes it off the posed list.
		posing.Mesh = .Invalid;
		w.Feeder.Sync();
		Test.Assert(w.Retained.Posed.IsEmpty);
		Test.Assert(w.Retained.Pose(handle.Index).Current == null);

		// Removed while posed: off the list too.
		posing.Mesh = walker; // posed again: the source's version moved, so it is described again
		w.Feeder.Sync();
		Test.Assert(w.Retained.Posed.Length == 1);
		w.Meshes.Remove(walker);
		w.Feeder.Sync();
		Test.Assert(w.Retained.Posed.IsEmpty);
	}

	/// An animator records the meshes it poses without writing them: the feeder hears of a mesh it
	/// starts posing after the mesh was described from the palette sources' version, not from a
	/// mark, and of one it stops posing too.
	[Test]
	public static void AMeshAnAnimatorStartsPosingAfterItWasDescribedIsPosedAndUnposedAfter()
	{
		let w = scope World();
		let posing = w.Stage.AddSystem<FeederPose>();
		let walker = w.Mesh(.(0, 0, 0), w.Cube);
		w.Stage.UpdateTransforms();
		w.Feeder.Sync();
		var handle = w.Feeder.ObjectOf(walker);
		Test.Assert(w.Retained.IsValid(handle));
		Test.Assert(!w.Retained.Batch(w.Retained.BatchOf(handle)).Skinned);

		posing.Mesh = walker; // an animator added after the mesh
		w.Feeder.Sync();
		handle = w.Feeder.ObjectOf(walker);
		Test.Assert(w.Retained.Batch(w.Retained.BatchOf(handle)).Skinned);
		Test.Assert(w.Retained.Posed.Length == 1);
		Test.Assert(w.Retained.Pose(handle.Index).Current == &posing.Current[0]);

		posing.Mesh = .Invalid; // and taken away
		w.Feeder.Sync();
		handle = w.Feeder.ObjectOf(walker);
		Test.Assert(!w.Retained.Batch(w.Retained.BatchOf(handle)).Skinned);
		Test.Assert(w.Retained.Posed.IsEmpty);
	}

	/// A posed mesh described (a write) and placed (moved, and posed) in one sync is placed once: a
	/// second placement would take its new world as the previous one, and it would draw with no
	/// motion that frame.
	[Test]
	public static void APosedMeshWrittenAndMovedInOneFrameKeepsLastFramesWorldAsItsPrevious()
	{
		let w = scope World();
		let posing = w.Stage.AddSystem<FeederPose>();
		let walker = w.Mesh(.(0, 0, 0), w.Cube);
		posing.Mesh = walker;
		w.Stage.UpdateTransforms();
		w.Feeder.Sync();
		w.Feeder.Sync();

		w.Stage.SetLocalPosition(walker, .(2, 0, 0));
		w.Meshes.Edit(walker).Color = .(0.5f, 0.5f, 0.5f, 1.0f);
		w.Stage.UpdateTransforms();
		w.Feeder.Sync();
		let handle = w.Feeder.ObjectOf(walker);
		let record = w.Retained.Records[(int)w.Retained.SlotOf(handle)];
		Test.Assert(Near(record.World.M[3][0], 2.0f));
		Test.Assert(Near(record.PrevWorld.M[3][0], 0.0f));
	}

	/// A mesh not resolved yet is waited for once, however often it is written meanwhile.
	[Test]
	public static void AMeshNotResolvedYetIsWaitedForOnceHoweverOftenItIsWritten()
	{
		let w = scope World();
		let entity = w.Stage.CreateEntity();
		w.Meshes.Add(entity); // no mesh set
		w.Stage.UpdateTransforms();
		w.Feeder.Sync();
		Test.Assert(w.Feeder.PendingCount == 1);
		for (int32 frame < 5)
		{
			w.Meshes.Edit(entity).Color = .(0.1f * (float)frame, 0.0f, 0.0f, 1.0f); // a script writing it each frame
			w.Feeder.Sync();
		}
		Test.Assert(w.Feeder.PendingCount == 1);

		w.Meshes.Edit(entity).Mesh.SetDirect(w.Cube); // resolved: off the list
		w.Feeder.Sync();
		Test.Assert(w.Feeder.PendingCount == 0);
		Test.Assert(w.Retained.IsValid(w.Feeder.ObjectOf(entity)));
	}

	/// A product change describes every mesh again. Removals go first, and a holder of the index
	/// that was never dropped takes its object with it: else a destroyed entity whose index another
	/// took on the same frame would stay drawn.
	[Test]
	public static void AnEntitysIndexTakenByAnotherOnAFrameAProductChangesLeavesNoMeshBehind()
	{
		let fixture = scope RenderResourceFixture("scratch_feeder_index_reuse");
		Guid productId;
		{
			let cube = Primitives.Cube(1.0f);
			defer delete cube;
			productId = fixture.CookStatic("Cube", cube);
		}
		let product = fixture.Manager.Bind<StaticMesh>(productId);
		Test.Assert(product.Get != null);

		let w = scope World();
		w.Feeder.SetResources(fixture.Manager);
		let first = w.Mesh(.(0, 0, 0), w.Cube);
		w.Check("the first mesh");

		w.Stage.DestroyEntity(first);
		let second = w.Stage.CreateEntity();
		Test.Assert(second.Index == first.Index); // the index taken again
		w.Stage.SetLocalPosition(second, .(5, 0, 0));
		let reused = w.Meshes.Add(second);
		reused.Mesh.SetDirect(w.Tall);
		reused.SetMaterial(w.Lit);
		w.Entities.Add(second);
		let generation = fixture.Manager.ProductGeneration;
		fixture.Manager.Flush(productId); // a product changes on the same frame
		Test.Assert(fixture.Manager.ProductGeneration != generation);
		w.Check("the index taken by another");
		Test.Assert(w.Retained.ObjectCount == 1);
	}

	/// A frame where many meshes moved, a skinned one among them, places them all together: each
	/// matches extraction, the skinned one keeps its pose, and each slot is listed once.
	[Test]
	public static void ManyMovedMeshesAndASkinnedOneArePlacedTogetherEachOnce()
	{
		let w = scope World();
		let posing = w.Stage.AddSystem<FeederPose>();
		let moving = scope List<EntityHandle>();
		for (int32 i < 300) // past the mesh scene's parallel threshold
			moving.Add(w.Mesh(.((float)i, 0, 0), w.Cube));
		let walker = w.Mesh(.(-3, 0, 0), w.Cube);
		posing.Mesh = walker;
		w.Check("the first sync");
		w.Retained.BeginFrame();
		for (int32 i < 300)
			w.Stage.SetLocalPosition(moving[i], .((float)i, 1, 2));
		w.Stage.SetLocalPosition(walker, .(-3, 1, 2)); // moved and skinned: placed once
		w.Check("every mesh moved");
		let handle = w.Feeder.ObjectOf(walker);
		Test.Assert(w.Retained.Pose(handle.Index).Current == &posing.Current[0]);
		Test.Assert(w.Retained.Posed.Length == 1);
		Test.Assert(w.Retained.ChangedSlots.Length == 301);
	}

	/// Meshes with a blended slot are listed for item extraction, and their items are only the
	/// blended ones: the rest the mesh scene draws.
	[Test]
	public static void MeshesWithABlendedSlotAreListedAndTheirItemsAreOnlyTheBlendedOnes()
	{
		let w = scope World();
		let glassBuilder = scope MaterialBuilder("glass");
		let glass = glassBuilder..Shader("forward")..Transparent().Build();
		defer delete glass;
		let solid = w.Mesh(.(0, 0, 0), w.Cube);
		let window = w.Mesh(.(2, 0, 0), w.Cube);
		w.Meshes.Edit(window).SetMaterial(glass);
		let pane = w.Mesh(.(4, 0, 0), w.Cube);
		w.Meshes.Edit(pane).SetMaterials(scope Material[](glass, w.Lit)); // the glass slot first, then a solid one
		w.Stage.UpdateTransforms();
		w.Feeder.Sync();
		let listed = w.Feeder.ItemMeshes;
		Test.Assert(listed.Length == 2);
		var hasWindow = false;
		var hasPane = false;
		for (let entity in listed)
		{
			hasWindow = hasWindow || (entity == window);
			hasPane = hasPane || (entity == pane);
		}
		Test.Assert(hasWindow);
		Test.Assert(hasPane);
		Test.Assert(w.Feeder.ObjectOf(solid).IsAssigned); // drawn by the mesh scene, not listed

		// Their items: only what the mesh scene does not draw, the blended ones.
		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractMeshItemsInto(w.Stage, listed, snapshot);
		int items = 0;
		for (let data in snapshot.Items)
		{
			items++;
			Test.Assert(data.Category == RenderCategories.Transparent);
			Test.Assert(!MeshScene.DrawnFromMeshScene(data));
		}
		Test.Assert(items == 2); // the window, and the pane's glass half

		// Hidden: no item. Back to solid: off the list.
		w.Meshes.Edit(window).Visible = false;
		w.Feeder.Sync();
		let hidden = scope ExtractedScene();
		RenderExtract.ExtractMeshItemsInto(w.Stage, w.Feeder.ItemMeshes, hidden);
		Test.Assert(hidden.Size == 1);
		w.Meshes.Edit(window).SetMaterial(w.Lit);
		w.Feeder.Sync();
		Test.Assert(w.Feeder.ItemMeshes.Length == 1);
		w.Meshes.Remove(pane);
		w.Feeder.Sync();
		Test.Assert(w.Feeder.ItemMeshes.IsEmpty);
	}

	/// The comparison with extraction finds a change the feeder never heard: a colour, a mesh and a
	/// mesh hidden, each written past the manager.
	[Test]
	public static void TheComparisonWithExtractionFindsAChangeTheFeederNeverHeard()
	{
		let w = scope World();
		let a = w.Mesh(.(0, 0, 0), w.Cube);
		let b = w.Mesh(.(3, 0, 0), w.Cube);
		let c = w.Mesh(.(-3, 0, 0), w.Cube);
		w.Check("in step");

		// A material swapped unheard: the same bounds, so the material is what differs.
		w.Meshes.Get(c).SetMaterial(w.Other);
		w.Feeder.Sync();
		let swapped = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(w.Stage, swapped);
		let material = scope String();
		Test.Assert(w.Feeder.Compare(swapped, material) == 1);
		Test.Assert(material.Contains("material"), material);
		w.Meshes.Edit(c).SetMaterial(w.Other); // heard now: in step again
		w.Check("the material heard");

		// Written past the manager (no mark): the mesh scene keeps the old colour and mesh.
		w.Meshes.Get(a).Color = .(0.1f, 0.9f, 0.1f, 1.0f);
		w.Feeder.Sync();
		let stale = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(w.Stage, stale);
		let first = scope String();
		Test.Assert(w.Feeder.Compare(stale, first) == 1);
		Test.Assert(first.Contains("colour"));

		w.Meshes.Get(b).Mesh.SetDirect(w.Tall); // a mesh swapped unheard
		let staler = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(w.Stage, staler);
		Test.Assert(w.Feeder.Compare(staler) == 2);

		w.Meshes.Get(b).Visible = false; // hidden unheard: shows one too many
		let hidden = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(w.Stage, hidden);
		first.Clear();
		Test.Assert(w.Feeder.Compare(hidden, first) == 2);
		Test.Assert(first.Contains("colour"));
	}

	/// The render subsystem keeps a scene's retained meshes while mesh scenes are on, brings them
	/// up to date at each sync, and lets them go with the scene or when turned off.
	[Test]
	public static void TheSubsystemKeepsAScenesMeshesWhileOnAndLetsThemGoWithTheScene()
	{
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let world = scope Scene("retained");
		RenderScene.AddRenderSceneManagers(world);
		let meshes = world.GetSystem<MeshComponentManager>();
		Test.Assert(meshes != null);
		let first = world.CreateEntity();
		meshes.Add(first).Mesh.SetDirect(cube);
		world.UpdateTransforms();

		let device = scope NullDevice();
		let subsystem = scope RenderSubsystem(device, 2, null);
		Test.Assert(subsystem.MeshScenes); // on by default: views draw from mesh scenes
		let kept = subsystem.SyncMeshScene(world);
		Test.Assert(kept != null);
		Test.Assert(kept.ObjectCount == 1);
		Test.Assert(subsystem.MeshSceneOf(world) === kept);
		// A second mesh reaches it at the next sync, through the manager's marks.
		let second = world.CreateEntity();
		meshes.Add(second).Mesh.SetDirect(cube);
		world.UpdateTransforms();
		Test.Assert(subsystem.SyncMeshScene(world) === kept);
		Test.Assert(kept.ObjectCount == 2);

		// The scene going lets go of its meshes (and the feeder of the scene's lists).
		subsystem.OnDestroying(world);
		Test.Assert(subsystem.MeshSceneOf(world) == null);
		// Turned off, nothing is kept.
		Test.Assert(subsystem.SyncMeshScene(world) != null);
		subsystem.MeshScenes = false;
		Test.Assert(subsystem.MeshSceneOf(world) == null);
	}
}
