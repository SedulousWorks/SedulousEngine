using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.VFS;
using Sedulous.Content;
using Sedulous.Resource;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Settings;
using Sedulous.Engine.Render;
using Sedulous.Engine.Composition;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Geometry;
using Sedulous.Materials;

namespace Sedulous.Editor.Scene.Tests;

/// The scene thumbnail generators' registration and staging protocol, against a resource
/// manager with nothing to give: what a missing asset looks like to a generator.
class SceneThumbnailTests
{
	private static void Scratch(String outPath)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_scene_thumb_tests", outPath);
	}

	[Test]
	public static void RegistrationAddsEveryGenerator()
	{
		let service = scope ThumbnailService();
		let context = scope EditorContext();
		SceneThumbnailGenerators.Register(service, context);
		Test.Assert(service.SceneGeneratorCount == 6); // the particle effect's comes with its plugin
	}

	[Test]
	public static void AMeshThatCannotBeBoundFailsAndUnstageParksTheDisplayEntity()
	{
		let dir = Scratch(.. scope .());
		RemoveDirectoryRecursive(dir);
		CreateDirectory(dir);
		defer RemoveDirectoryRecursive(dir);
		let mount = scope NativeFileSystem(dir);
		SerializerFactory factory = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let database = scope ContentDatabase(mount, factory, "asset");
		let resources = scope ResourceManager(database);

		let stage = scope Scene("stage");
		stage.AddSystem<MeshComponentManager>();
		stage.AddSystem<LightComponentManager>();

		let generator = scope MeshThumbnailGenerator();
		let names = scope List<StringView>();
		generator.AssetTypeNames(names);
		Test.Assert((names.Count == 2) && (names[0] == "StaticMeshAsset"));
		Test.Assert(!generator.NeedsPrivateScene);

		var framing = ThumbnailFraming();
		let missing = Guid(7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7);
		Test.Assert(generator.Stage(missing, stage, resources, ref framing) == .Failed);
		Test.Assert(stage.EntityCount == 2); // the display entity and its sun were made
		generator.Unstage(stage);
		stage.ForEachEntity(scope (e) => { Test.Assert(!stage.IsActive(e)); }); // parked, not destroyed

		// A stage without the managers cannot show anything.
		let bare = scope Scene("bare");
		Test.Assert(generator.Stage(missing, bare, resources, ref framing) == .Failed);
	}

	/// A scene's thumbnail is taken as its page last showed it: the view the page saved is part
	/// of the hash naming the picture, and the stage is handed that view; with none saved, a
	/// perspective shot from above that holds the scene's bounds.
	[Test]
	public static void ASceneIsShownAsItsPageLastShowedItTheViewNamingItsThumbnail()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_scene_thumb_view", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		SceneResources.RegisterAll();
		SceneEditorSerializables.RegisterAll();
		let store = scope Settings();
		let context = scope EditorContext();
		context.SetProject(project);
		context.ProjectEditorSettings = store;
		defer
		{
			context.ProjectEditorSettings = null;
			context.SetProject(null);
		}

		let level = project.SourceDb.RootGroup.CreateInstance("Level", typeof(SceneDocument).GetFullName(.. scope .()));
		Test.Assert(level != null);
		{
			let authored = scope Sedulous.Scene.Scene("authored");
			EngineSceneComposition.AddAllSceneManagers(authored);
			authored.CreateEntity("Crate");
			Test.Assert(SceneStorage.SaveScene(authored, level) case .Ok);
		}
		let resourceDir = PathJoin(dir, "resources", .. scope .());
		CreateDirectory(resourceDir);
		let mount = scope NativeFileSystem(resourceDir);
		SerializerFactory factory = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let database = scope ContentDatabase(mount, factory, "asset");
		let resources = scope ResourceManager(database);

		let generator = scope SceneThumbnailGenerator(context);
		let unviewed = generator.ContentHash(level);
		Test.Assert(unviewed != 0);
		Test.Assert(generator.ContentHash(level) == unviewed, "the same content, the same name");
		{
			let stage = scope Sedulous.Scene.Scene("stage");
			EngineSceneComposition.AddAllSceneManagers(stage);
			stage.AddSystem<FarBox>(); // the crate measured far from the origin
			var framing = ThumbnailFraming();
			Test.Assert(generator.Stage(level.Id, stage, resources, ref framing) == .Ready);
			// Never viewed: in perspective from above the middle, just far enough back to hold it.
			Test.Assert(framing.HasView);
			let center = FarBox.Box.Center();
			let radius = Length(FarBox.Box.Extents());
			Test.Assert(Math.Abs(Length(framing.Eye - center) - radius / Sin(0.5f * 1.0472f)) < 0.01f);
			Test.Assert(framing.Eye.Y > center.Y, "from above");
			generator.Unstage(stage);
		}

		// Its page closes having looked from somewhere: a new view, a new thumbnail, rendered
		// through that view.
		var camera = SceneViewCamera(.(40.0f, 12.0f, -8.0f), 1.2f, -0.3f, 12.0f);
		Test.Assert(SceneViewPrefs.SaveView(store, level.Id, camera, Span<Guid>()));
		let viewed = generator.ContentHash(level);
		Test.Assert(viewed != unviewed);
		{
			let stage = scope Sedulous.Scene.Scene("stage");
			EngineSceneComposition.AddAllSceneManagers(stage);
			var framing = ThumbnailFraming();
			Test.Assert(generator.Stage(level.Id, stage, resources, ref framing) == .Ready);
			Test.Assert(framing.HasView);
			// Perspective: the eye is the camera's own position.
			Test.Assert((Math.Abs(framing.Eye.X - 40.0f) < 0.001f) && (Math.Abs(framing.Eye.Z + 8.0f) < 0.001f));
			generator.Unstage(stage);
		}
		camera.Yaw = 0.4f;
		Test.Assert(SceneViewPrefs.SaveView(store, level.Id, camera, Span<Guid>()));
		Test.Assert(generator.ContentHash(level) != viewed, "turned: a new thumbnail");
	}

	/// An uncooked project's first open (a downloaded sample): a scene's thumbnail drawn now would
	/// miss the meshes the cook has not made, and stay so. It asks the cook for them and waits
	/// instead; once they are cooked it stages. The thumbnail's file name follows them too (the
	/// service's tests).
	[Test]
	public static void WhatItShowsThatTheCookHasNotMadeIsAskedForAndTheThumbnailWaitsForIt()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_scene_thumb_wait", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		SceneResources.RegisterAll();
		SceneEditorSerializables.RegisterAll();

		let level = project.SourceDb.RootGroup.CreateInstance("Level", typeof(SceneDocument).GetFullName(.. scope .()));
		Test.Assert(level != null);
		{
			let authored = scope Sedulous.Scene.Scene("authored");
			EngineSceneComposition.AddAllSceneManagers(authored);
			authored.CreateEntity("Crate");
			Test.Assert(SceneStorage.SaveScene(authored, level) case .Ok);
		}

		// What the scene shows (as the export's scan would find it) and the cook's state of it.
		let mesh = Guid(0xABCD, 0, 0, 0, 0, 0, 0, 0, 0, 0x12, 0x34);
		int scans = 0;
		bool cooked = false;
		let asked = scope List<Guid>();
		let store = scope Settings();
		let context = scope EditorContext();
		context.SetProject(project);
		context.ProjectEditorSettings = store;
		defer
		{
			context.ProjectEditorSettings = null;
			context.SetProject(null);
		}
		context.SceneRefScanner = new [=mesh, &scans](instance, db, outResources, outPrefabs) =>
			{
				scans++;
				outResources.Add(mesh);
				return true;
			};
		context.AwaitsCook = new [=mesh, &cooked](id) => (id == mesh) && !cooked;
		context.OnCookRequestedFor = new [=asked](roots) => { asked.AddRange(roots); };

		let service = scope ThumbnailService();
		SceneThumbnailGenerators.Register(service, context);
		service.Configure(PathJoin(dir, "thumbs", .. scope .()),
			new [=level](id) => (id == level.Id) ? level : null,
			context.Tasks, context.LightLane, new (id) => 0, project.SourcesRoot(.. scope .()));
		Test.Assert(service.Get(level.Id) == null);
		let job = service.TakeSceneJob();
		Test.Assert(job.Id == level.Id);
		Test.Assert(job.Generator != null);

		let shown = scope List<Guid>();
		job.Generator.Dependencies(level, shown);
		Test.Assert((shown.Count == 1) && (shown[0] == mesh));

		let resources = scope ResourceManager(project.SourceDb);
		{
			let stage = scope Sedulous.Scene.Scene("stage");
			EngineSceneComposition.AddAllSceneManagers(stage);
			var framing = ThumbnailFraming();
			Test.Assert(job.Generator.Stage(job.Id, stage, resources, ref framing) == .WaitingForCook);
			Test.Assert((asked.Count == 1) && (asked[0] == mesh), "the cook was asked for the mesh");
			job.Generator.Unstage(stage);
		}

		cooked = true; // the cook made it
		asked.Clear();
		{
			// It stages now (whether this scene's crate draws is not the point): no wait, no new ask.
			let stage = scope Sedulous.Scene.Scene("stage");
			EngineSceneComposition.AddAllSceneManagers(stage);
			var framing = ThumbnailFraming();
			Test.Assert(job.Generator.Stage(job.Id, stage, resources, ref framing) != .WaitingForCook);
			Test.Assert(asked.IsEmpty);
			job.Generator.Unstage(stage);
		}
		Test.Assert(scans == 1, "the document is scanned once per version");
		service.Reset();
	}

	[Test]
	public static void APrefabWithNoProjectFails()
	{
		let dir = Scratch(.. scope .());
		RemoveDirectoryRecursive(dir);
		CreateDirectory(dir);
		defer RemoveDirectoryRecursive(dir);
		let mount = scope NativeFileSystem(dir);
		SerializerFactory factory = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let database = scope ContentDatabase(mount, factory, "asset");
		let resources = scope ResourceManager(database);

		let context = scope EditorContext();
		let generator = scope PrefabThumbnailGenerator(context);
		Test.Assert(generator.NeedsPrivateScene);
		let stage = scope Scene("stage");
		var framing = ThumbnailFraming();
		Test.Assert(generator.Stage(Guid(1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1), stage, resources, ref framing) == .Failed);
	}

	/// A product built for the test: a stage draws it whatever the record holds.
	private class StubFactory<T> : IResourceFactory where T : class
	{
		public delegate T() Make ~ delete _;
		public this(delegate T() make) { Make = make; }
		public uint64 ProductTypeId => ResourceManager.ProductTypeIdOf<T>();
		public Type CookedType => typeof(Object);
		public Object Create(ResourceManager manager, Instance instance) => Make();
	}

	/// What a mesh or material thumbnail draws is the product itself, which no reference names:
	/// it is held while it is staged, however long nothing else holds it, and released once
	/// unstaged.
	[Test]
	public static void WhatAThumbnailDrawsIsHeldWhileItIsStaged()
	{
		let dir = Scratch(.. scope .());
		RemoveDirectoryRecursive(dir);
		CreateDirectory(dir);
		defer RemoveDirectoryRecursive(dir);
		let mount = scope NativeFileSystem(dir);
		SerializerFactory factory = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let database = scope ContentDatabase(mount, factory, "asset");
		let resources = scope ResourceManager(database);
		let meshes = scope StubFactory<StaticMesh>(new () => new StaticMesh());
		let materials = scope StubFactory<Material>(new () => MaterialPresets.CreatePbr("StubMaterial"));
		resources.AddFactory(meshes);
		resources.AddFactory(materials);
		resources.SetUnusedFrames(2);
		let meshId = database.RootGroup.CreateInstance("Mesh", "StubMesh").Id;
		let materialId = database.RootGroup.CreateInstance("Material", "StubMaterial").Id;

		void Check(ISceneThumbnailGenerator generator, Guid id)
		{
			let stage = scope Scene("stage");
			stage.AddSystem<MeshComponentManager>();
			stage.AddSystem<LightComponentManager>();
			var framing = ThumbnailFraming();
			Test.Assert(generator.Stage(id, stage, resources, ref framing) == .Ready);
			let handle = resources.FindHandle(id);
			let product = handle.Product;
			Test.Assert(product != null);
			// Staged again, as a page does while the picture is taken: still the one hold.
			Test.Assert(generator.Stage(id, stage, resources, ref framing) == .Ready);
			for (int i < 5)
				resources.CollectGarbage();
			Test.Assert(handle.Product === product, "held while it is staged");
			generator.Unstage(stage);
			for (int i < 3)
				resources.CollectGarbage();
			Test.Assert(handle.Product == null, "released once unstaged");
		}
		Check(scope MeshThumbnailGenerator(), meshId);
		Check(scope MaterialThumbnailGenerator(), materialId);
	}

	/// A shown asset's product (a terrain's): building it binds the child its product names.
	private class RevealingProduct
	{
	}

	/// Builds a RevealingProduct and binds the child, as a terrain's build binds its splat
	/// weights, which the cook has not made.
	private class RevealingFactory : IResourceFactory
	{
		private Guid mChild;
		public this(Guid child) { mChild = child; }
		public uint64 ProductTypeId => ResourceManager.ProductTypeIdOf<RevealingProduct>();
		public Type CookedType => typeof(Object);
		public Object Create(ResourceManager manager, Instance instance)
		{
			manager.Bind<RevealingProduct>(mChild);
			return new RevealingProduct();
		}
	}

	/// A reference only a product names is found by no scan of the document: it appears once the
	/// stage has bound the shown asset. The thumbnail asks the cook for it and waits, as for what it
	/// shows.
	[Test]
	public static void WhatAShownAssetsProductNamesThatTheCookHasNotMadeIsAskedForAndItWaits()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_scene_thumb_revealed", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		SceneResources.RegisterAll();
		SceneEditorSerializables.RegisterAll();

		let documentType = typeof(SceneDocument).GetFullName(.. scope .());
		let level = project.SourceDb.RootGroup.CreateInstance("Level", documentType);
		Test.Assert(level != null);
		{
			let authored = scope Sedulous.Scene.Scene("authored");
			EngineSceneComposition.AddAllSceneManagers(authored);
			authored.CreateEntity("Crate");
			Test.Assert(SceneStorage.SaveScene(authored, level) case .Ok);
		}
		let terrain = Guid(0xAB01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1);
		let splat = Guid(0xAB01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2);
		Test.Assert(project.SourceDb.RootGroup.CreateInstanceWithId(terrain, "Terrain", documentType) != null);

		bool cooked = false;
		let asked = scope List<Guid>();
		let store = scope Settings();
		let context = scope EditorContext();
		context.SetProject(project);
		context.ProjectEditorSettings = store;
		defer
		{
			context.ProjectEditorSettings = null;
			context.SetProject(null);
		}
		context.SceneRefScanner = new [=terrain](instance, db, outResources, outPrefabs) =>
			{
				outResources.Add(terrain);
				return true;
			};
		context.AwaitsCook = new [=splat, &cooked](id) => (id == splat) && !cooked;
		context.OnCookRequestedFor = new [=asked](roots) => { asked.AddRange(roots); };

		let service = scope ThumbnailService();
		SceneThumbnailGenerators.Register(service, context);
		service.Configure(PathJoin(dir, "thumbs", .. scope .()),
			new [=level](id) => (id == level.Id) ? level : null,
			context.Tasks, context.LightLane, new (id) => 0, project.SourcesRoot(.. scope .()));
		Test.Assert(service.Get(level.Id) == null);
		let job = service.TakeSceneJob();
		Test.Assert(job.Id == level.Id);

		let resources = scope ResourceManager(project.SourceDb);
		let factory = scope RevealingFactory(splat);
		resources.AddFactory(factory);
		// The terrain bound, as a scene holding it binds it when the stage resolves its resources.
		let bound = resources.Bind<RevealingProduct>(terrain);
		Test.Assert(bound.Get != null);

		{
			let stage = scope Sedulous.Scene.Scene("stage");
			EngineSceneComposition.AddAllSceneManagers(stage);
			var framing = ThumbnailFraming();
			Test.Assert(job.Generator.Stage(job.Id, stage, resources, ref framing) == .WaitingForCook);
			Test.Assert((asked.Count == 1) && (asked[0] == splat), "the cook was asked for the splat, which no scan finds");
			job.Generator.Unstage(stage);
		}

		cooked = true; // the cook made it
		asked.Clear();
		{
			let stage = scope Sedulous.Scene.Scene("stage");
			EngineSceneComposition.AddAllSceneManagers(stage);
			var framing = ThumbnailFraming();
			Test.Assert(job.Generator.Stage(job.Id, stage, resources, ref framing) != .WaitingForCook);
			Test.Assert(asked.IsEmpty);
			job.Generator.Unstage(stage);
		}
		service.Reset();
	}
}
