using System;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Engine.Render;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Pipeline.Core;
using Sedulous.Scene.Pipeline;

namespace Sedulous.Editor.Scene.Tests;

/// The scene and prefab creators (Scene.Pipeline) over a real project.
class SceneAssetCreatorTests
{
	private static void Scratch(StringView name, String outPath)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), name, outPath);
		RemoveDirectoryRecursive(outPath);
	}

	[Test]
	public static void CreateSceneInstanceMakesUniquelyNamedSceneDocuments()
	{
		SceneResources.RegisterAll();
		let dir = Scratch("scratch_editor_scene_test_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let ctx = scope EditorContext();
		ctx.SetProject(project);

		// No group: nothing.
		Test.Assert(SceneCreators.CreateScene(null) == null);
		let creation = AssetCreationContext(null, project.SourceDb.RootGroup, null);

		let first = SceneCreators.CreateScene(creation.TargetOr("Scenes"));
		Test.Assert(first != null);
		Test.Assert(first.Name == "Scene");
		Test.Assert(first.GetPath(.. scope .()) == "Scenes/Scene");
		Test.Assert(AssetTypeNames.Matches(first.TypeName, "SceneDocument"));

		// The primary object materialised and round trips.
		let doc = first.ReadObject();
		Test.Assert(doc != null);
		defer delete doc;
		let sceneDoc = doc as SceneDocument;
		Test.Assert((sceneDoc != null) && (sceneDoc.Name == "Scene"));

		// A second create picks a unique name in the same group.
		let second = SceneCreators.CreateScene(creation.TargetOr("Scenes"));
		Test.Assert(second != null);
		Test.Assert(second.Name == "Scene.2");
		Test.Assert(second.Id != first.Id);

		// A prefab lands under Prefabs/ with one root entity in its payload.
		let prefab = SceneCreators.CreatePrefab(creation.TargetOr("Prefabs"));
		Test.Assert(prefab != null);
		Test.Assert(prefab.GetPath(.. scope .()) == "Prefabs/Prefab");
		let payload = prefab.ReadData("scene");
		Test.Assert(payload != null);
		defer delete payload;
		let level = scope Scene("level");
		let root = PrefabSpawn.Spawn(level, payload, prefab.Id);
		Test.Assert(root.IsAssigned && (level.GetEntityName(root) == "Prefab") && (level.EntityCount == 1));
	}

	[Test]
	public static void ANewSceneInstanceIsSeededWithADirectionalSun()
	{
		SceneResources.RegisterAll();
		let dir = Scratch("scratch_newscene_seed_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let ctx = scope EditorContext();
		ctx.SetProject(project);

		let instance = SceneCreators.CreateScene(AssetCreationContext(null, project.SourceDb.RootGroup, null).TargetOr("Scenes"));
		Test.Assert(instance != null);

		let loaded = scope Scene();
		loaded.AddSystem<LightComponentManager>();
		Test.Assert(SceneStorage.LoadScene(instance, loaded) case .Ok);

		let sun = loaded.FindEntityByName("Sun");
		Test.Assert(sun.IsAssigned);
		let light = loaded.GetSystem<LightComponentManager>().Get(sun);
		Test.Assert(light != null);
		Test.Assert(light.Type == .Directional);
		Test.Assert(light.CastsShadows);
		// 40 degrees down, travelling toward +X and +Z, and strong enough that a first mesh's
		// shadow reads (the sky fills a weak sun's shadow in).
		let forward = RotateVector(loaded.GetLocalTransform(sun).Rotation, Float3(0, 0, -1));
		Test.Assert(Math.Abs(forward.Y - (-0.6428f)) < 0.01f, "sin 40 degrees");
		Test.Assert(forward.X > 0.5f);
		Test.Assert(forward.Z > 0.5f);
		Test.Assert(Math.Abs(light.Intensity - 4.0f) < 0.0001f);
	}
}
