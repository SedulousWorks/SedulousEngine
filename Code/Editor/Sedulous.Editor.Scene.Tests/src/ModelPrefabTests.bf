using System;
using System.IO;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.VFS;
using Sedulous.Content;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Scene.Pipeline;
using Sedulous.ModelImporter;
using Sedulous.Engine.Render;
using Sedulous.Engine.Animation;
using Sedulous.Materials;
using Sedulous.Model.Resource;
using Sedulous.Resource;
using Sedulous.Animation.Pipeline;
using Sedulous.Engine.Physics;
using Sedulous.Physics.Pipeline;

namespace Sedulous.Editor.Scene.Tests;

/// A model manifest becoming a spawnable prefab or a standalone scene beside it, and a
/// regeneration refreshing the same instance.
class ModelPrefabTests
{
	private class Fixture
	{
		public NativeFileSystem Mount ~ delete _;
		public SerializerFactory Factory ~ delete _;
		public SerializableRegistry Serializables = new .() ~ delete _;
		public ContentDatabase Database ~ delete _;
		private String mRoot = new .() ~ delete _;

		public this(StringView name)
		{
			PathJoin(Directory.GetCurrentDirectory(.. scope .()), name, mRoot);
			RemoveDirectoryRecursive(mRoot);
			CreateDirectory(mRoot);
			SceneResources.RegisterAll(Serializables);
			ModelImporterPipeline.RegisterAll(Serializables);
			Mount = new NativeFileSystem(mRoot);
			Factory = new (stream, mode) => new BinarySerializerContext(stream, mode);
			Database = new ContentDatabase(Mount, Factory, "asset", Serializables);
		}

		public ~this()
		{
			RemoveDirectoryRecursive(mRoot);
		}
	}

	private static Guid G(uint8 a, uint8 b) => .(a, 0, 0, 0, 0, 0, 0, 0, 0, 0, b);

	private static void AddNode(ModelManifestAsset asset, StringView name, int32 parent, int32 mesh, Float3 position)
	{
		let m = asset.Manifest;
		m.NodeName.Add(new String(name));
		m.NodeParent.Add(parent);
		m.NodeTranslation.Add(position);
		m.NodeRotation.Add(.Identity);
		m.NodeScale.Add(.(1, 1, 1));
		m.NodeMesh.Add(mesh);
	}

	[Test]
	public static void AManifestBecomesASpawnablePrefabAndRegenerationReusesTheInstance()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_prefab_test_db");
		let meshStatic = G(0x51, 1);
		let meshSkinned = G(0x52, 2);
		let matA = G(0x61, 1);
		let matB = G(0x62, 2);
		let skeleton = G(0x71, 1);
		let clip = G(0x72, 1);

		let asset = scope ModelManifestAsset();
		asset.Manifest.MeshGuid.Add(meshStatic);
		asset.Manifest.MeshGuid.Add(meshSkinned);
		asset.Manifest.MeshSkinned.Add(false);
		asset.Manifest.MeshSkinned.Add(true);
		asset.Manifest.MeshMaterial.Add(1);
		asset.Manifest.MeshMaterial.Add(0);
		asset.Manifest.MaterialGuid.Add(matA);
		asset.Manifest.MaterialGuid.Add(matB);
		asset.Manifest.SkeletonGuid = skeleton;
		asset.Manifest.AnimationGuid.Add(clip);
		AddNode(asset, "Armature", -1, -1, .(0, 0, 0));
		AddNode(asset, "Body", 0, 0, .(1, 2, 3));
		AddNode(asset, "Skin", 0, 1, .(0, 0, 0));

		let group = fx.Database.RootGroup.CreateGroup("Fox");
		Test.Assert(group != null);
		let manifest = group.CreateInstance("Fox", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		Test.Assert(manifest != null);
		Test.Assert(manifest.WriteObject(asset) case .Ok);

		let generated = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert(generated.Instance != null);
		Test.Assert(!generated.Regenerated);
		Test.Assert(generated.Instance.Name == "Prefab");
		Test.Assert(generated.Instance.TypeName.EndsWith(".PrefabDocument"));
		let prefabId = generated.Instance.Id;

		// The payload spawns: the root named after the model, the node tree under it.
		let payload = generated.Instance.ReadData("scene");
		Test.Assert(payload != null);
		defer delete payload;
		let level = scope Scene("level");
		let meshes = level.AddSystem<MeshComponentManager>();
		let anims = level.AddSystem<SkeletalAnimationComponentManager>();
		let root = PrefabSpawn.Spawn(level, payload, prefabId);
		Test.Assert(root.IsAssigned);
		Test.Assert(level.GetEntityName(root) == "Fox");
		let armature = level.GetFirstChild(root);
		Test.Assert(armature.IsAssigned);
		Test.Assert(level.GetEntityName(armature) == "Armature");

		var meshCount = 0;
		var sawStatic = false, sawSkinned = false;
		meshes.ForEach(scope [&](c, e) =>
		{
			meshCount++;
			if (c.Mesh.Id == meshStatic)
			{
				sawStatic = true;
				Test.Assert(c.Materials.Count == 2); // the unified material list
				Test.Assert(c.Materials[0].Id == matA);
				Test.Assert(c.Materials[1].Id == matB);
				Test.Assert(level.GetLocalTransform(e).Position.X == 1.0f);
			}
			if (c.Mesh.Id == meshSkinned)
			{
				sawSkinned = true;
				Test.Assert(c.Materials.Count == 2);
			}
		});
		Test.Assert((meshCount == 2) && sawStatic && sawSkinned);

		// One animator for the whole model, on the root, feeding the skinned mesh only.
		var animCount = 0;
		anims.ForEach(scope [&](c, e) =>
		{
			animCount++;
			Test.Assert(c.Skeleton.Id == skeleton);
			Test.Assert(c.Clip.Id == clip);
			Test.Assert(e == root);
			Test.Assert(c.MeshEntities.Count == 1);
			let fed = level.FindEntity(c.MeshEntities[0].Id);
			Test.Assert(fed.IsAssigned);
			let fedMesh = meshes.Get(fed);
			Test.Assert((fedMesh != null) && (fedMesh.Mesh.Id == meshSkinned));
		});
		Test.Assert(animCount == 1);

		let again = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert(again.Instance != null);
		Test.Assert(again.Regenerated);
		Test.Assert(again.Instance.Id == prefabId);
	}

	/// A model of Root over two same named Leaf nodes and a Body mesh node, Body named `body`.
	private static void WriteKeptIdsModel(Instance manifest, StringView body)
	{
		let asset = scope ModelManifestAsset();
		asset.Manifest.MeshGuid.Add(G(0x51, 1));
		asset.Manifest.MeshSkinned.Add(false);
		asset.Manifest.MeshMaterial.Add(0);
		asset.Manifest.MaterialGuid.Add(G(0x61, 1));
		AddNode(asset, "Root", -1, -1, .(0, 0, 0));
		AddNode(asset, "Leaf", 0, -1, .(1, 0, 0));
		AddNode(asset, "Leaf", 0, -1, .(2, 0, 0));
		AddNode(asset, body, 0, 0, .(0, 1, 0));
		Test.Assert(manifest.WriteObject(asset) case .Ok);
	}

	/// The guid at `key`, empty when there is none.
	private static Guid IdAt(Dictionary<String, Guid> ids, StringView key)
	{
		if (ids.TryGetValueAlt(key, let id))
			return id;
		return .Empty;
	}

	/// The guid of every entity in a generated prefab or scene, by where it sits.
	private static void DocumentIds(Instance document, bool prefab, Dictionary<String, Guid> outIds)
	{
		let scratch = scope Scene("ids");
		scratch.AddSystem<MeshComponentManager>();
		if (prefab)
			ModelPrefab.PrefabEntityIds(document, scratch, outIds);
		else
			ModelPrefab.SceneEntityIds(document, scratch, .Invalid, outIds);
	}

	/// A scene's placed instance of the prefab refers to its members by their guids: fresh ones
	/// on every re-import left each placed model referring to nothing.
	[Test]
	public static void RegenerationKeepsEachEntitysGuidWhereItsNodeStillSits()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_kept_ids_test_db");
		let group = fx.Database.RootGroup.CreateGroup("Lamp");
		Test.Assert(group != null);
		let manifest = group.CreateInstance("Lamp", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		Test.Assert(manifest != null);
		WriteKeptIdsModel(manifest, "Body");

		let first = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert(first.Instance != null);
		let firstScene = ModelPrefab.GenerateModelScene(manifest);
		Test.Assert(firstScene.Instance != null);
		let before = scope Dictionary<String, Guid>();
		defer { for (let entry in before) delete entry.key; }
		DocumentIds(first.Instance, true, before);
		let sceneBefore = scope Dictionary<String, Guid>();
		defer { for (let entry in sceneBefore) delete entry.key; }
		DocumentIds(firstScene.Instance, false, sceneBefore);
		Test.Assert(before.Count == 5); // the root, Root, both Leafs and Body
		Test.Assert(sceneBefore.Count == 5);
		Test.Assert(before.ContainsKeyAlt("/Root/Leaf") && before.ContainsKeyAlt("/Root/Leaf#1"));
		Test.Assert(IdAt(before, "/Root/Leaf") != IdAt(before, "/Root/Leaf#1"));

		// Re-import unchanged: every entity keeps its guid, in the prefab and the scene.
		let again = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert((again.Instance != null) && again.Regenerated);
		let sceneAgain = ModelPrefab.GenerateModelScene(manifest);
		Test.Assert((sceneAgain.Instance != null) && sceneAgain.Regenerated);
		let after = scope Dictionary<String, Guid>();
		defer { for (let entry in after) delete entry.key; }
		DocumentIds(again.Instance, true, after);
		let sceneAfter = scope Dictionary<String, Guid>();
		defer { for (let entry in sceneAfter) delete entry.key; }
		DocumentIds(sceneAgain.Instance, false, sceneAfter);
		Test.Assert(after.Count == before.Count);
		for (let entry in before)
			Test.Assert(after.TryGetValue(entry.key, let kept) && (kept == entry.value));
		Test.Assert(sceneAfter.Count == sceneBefore.Count);
		for (let entry in sceneBefore)
			Test.Assert(sceneAfter.TryGetValue(entry.key, let kept) && (kept == entry.value));

		// A renamed node is a new place: it gets a fresh guid, and the rest keep theirs.
		WriteKeptIdsModel(manifest, "Torso");
		let renamed = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert(renamed.Instance != null);
		let moved = scope Dictionary<String, Guid>();
		defer { for (let entry in moved) delete entry.key; }
		DocumentIds(renamed.Instance, true, moved);
		Test.Assert(moved.ContainsKeyAlt("/Root/Torso") && !moved.ContainsKeyAlt("/Root/Body"));
		Test.Assert(IdAt(moved, "/Root/Torso") != IdAt(before, "/Root/Body"));
		Test.Assert(IdAt(moved, "") == IdAt(before, ""));
		Test.Assert(IdAt(moved, "/Root") == IdAt(before, "/Root"));
		Test.Assert(IdAt(moved, "/Root/Leaf#1") == IdAt(before, "/Root/Leaf#1"));
	}

	/// The animator starts on the model's idle, found among the manifest's sibling clips by
	/// name, not on whichever clip sorts first (a kit's "Death" or "Bite_Front").
	[Test]
	public static void TheAnimatorStartsOnTheModelsIdle()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_resting_clip_db");
		let group = fx.Database.RootGroup.CreateGroup("Hero");
		let manifest = group.CreateInstance("Hero", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		let asset = scope ModelManifestAsset();
		let clipType = "Sedulous.Animation.Pipeline.AnimationClipAsset";
		Guid Clip(uint8 tag, StringView name)
		{
			let id = G(tag, 1);
			group.CreateInstanceWithId(id, name, clipType);
			asset.Manifest.AnimationGuid.Add(id);
			return id;
		}
		Clip(0x81, "Death");
		Clip(0x82, "Idle_Gun");
		Clip(0x83, "Idle");
		Test.Assert(ModelPrefab.RestingClip(manifest, asset.Manifest) == 2, "the exact name");
		asset.Manifest.AnimationGuid.RemoveAt(2);
		Test.Assert(ModelPrefab.RestingClip(manifest, asset.Manifest) == 1, "else one containing it");
		asset.Manifest.AnimationGuid.RemoveAt(1);
		Test.Assert(ModelPrefab.RestingClip(manifest, asset.Manifest) == 0, "else the first");
	}

	/// A rigged model without clips still gets its animator, with no clip: a skinned mesh fed
	/// nothing draws its raw vertices, which an FBX file keeps lying in its authoring tool's axes,
	/// so the animator feeds it the rig's rest pose. A model without a skeleton gets none.
	[Test]
	public static void ARiggedModelWithoutClipsGetsAnAnimatorWithNoClip()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_prefab_rest_pose_db");
		let meshSkinned = G(0x52, 1);
		let skeleton = G(0x71, 3);
		let asset = scope ModelManifestAsset();
		asset.Manifest.MeshGuid.Add(meshSkinned);
		asset.Manifest.MeshSkinned.Add(true);
		asset.Manifest.MeshMaterial.Add(-1);
		asset.Manifest.SkeletonGuid = skeleton;
		AddNode(asset, "Armature", -1, -1, .(0, 0, 0));
		AddNode(asset, "Skin", 0, 0, .(0, 0, 0));

		let group = fx.Database.RootGroup.CreateGroup("Statue");
		let manifest = group.CreateInstance("Statue", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		Test.Assert((manifest != null) && (manifest.WriteObject(asset) case .Ok));
		int Animators()
		{
			let generated = ModelPrefab.GenerateModelPrefab(manifest);
			Test.Assert(generated.Instance != null);
			let payload = generated.Instance.ReadData("scene");
			Test.Assert(payload != null);
			defer delete payload;
			let level = scope Scene("level");
			let meshes = level.AddSystem<MeshComponentManager>();
			let anims = level.AddSystem<SkeletalAnimationComponentManager>();
			let root = PrefabSpawn.Spawn(level, payload, generated.Instance.Id);
			Test.Assert(root.IsAssigned);
			var count = 0;
			anims.ForEach(scope [&](c, e) =>
			{
				count++;
				Test.Assert(e == root);
				Test.Assert(c.Skeleton.Id == skeleton);
				Test.Assert(c.Clip.Id.IsNil, "no clip: the rest pose");
				Test.Assert(c.MeshEntities.Count == 1);
				let fed = meshes.Get(level.FindEntity(c.MeshEntities[0].Id));
				Test.Assert((fed != null) && (fed.Mesh.Id == meshSkinned));
			});
			return count;
		}
		Test.Assert(Animators() == 1);

		asset.Manifest.SkeletonGuid = .();
		Test.Assert(manifest.WriteObject(asset) case .Ok);
		Test.Assert(Animators() == 0, "no skeleton, no animator");
	}

	/// A weapon hung under a hand bone stands where the file put it unless something moves it: the
	/// prefab puts one bone attachment on the nearest bone node above each unskinned mesh. Nodes:
	/// Root; Armature; Hips and Hand (bones); Grip (a plain node under the hand); Sword (a static
	/// mesh under the grip); Body (the skinned mesh); Prop (a static mesh under no bone).
	[Test]
	public static void AnUnskinnedMeshUnderABoneGetsAnAttachmentOnThatBonesNode()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_prefab_bone_attachment_db");
		AnimationPipeline.RegisterAll(fx.Serializables);
		let group = fx.Database.RootGroup.CreateGroup("Knight");
		Test.Assert(group != null);

		let skeleton = scope SkeletonAsset();
		skeleton.Source.BoneName.Add(new String("Hips"));
		skeleton.Source.BoneName.Add(new String("Hand"));
		skeleton.Source.ParentIndex.Add(-1);
		skeleton.Source.ParentIndex.Add(0);
		let skeletonInstance = group.CreateInstance("skeleton", typeof(SkeletonAsset).GetFullName(.. scope .()));
		Test.Assert((skeletonInstance != null) && (skeletonInstance.WriteObject(skeleton) case .Ok));

		let asset = scope ModelManifestAsset();
		asset.Manifest.MeshGuid.Add(G(0x81, 1)); // the sword
		asset.Manifest.MeshGuid.Add(G(0x81, 2)); // the body
		asset.Manifest.MeshGuid.Add(G(0x81, 3)); // the prop
		asset.Manifest.MeshSkinned.Add(false);
		asset.Manifest.MeshSkinned.Add(true);
		asset.Manifest.MeshSkinned.Add(false);
		for (int i < 3)
			asset.Manifest.MeshMaterial.Add(-1);
		asset.Manifest.SkeletonGuid = skeletonInstance.Id;
		asset.Manifest.SkeletonParentNode = 1;
		AddNode(asset, "Root", -1, -1, .(0, 0, 0));
		AddNode(asset, "Armature", 0, -1, .(0, 0, 0));
		AddNode(asset, "Hips", 1, -1, .(0, 0, 0));
		AddNode(asset, "Hand", 2, -1, .(0, 0, 0));
		AddNode(asset, "Grip", 3, -1, .(0, 0, 0));
		AddNode(asset, "Sword", 4, 0, .(0, 0, 0));
		AddNode(asset, "Body", 0, 1, .(0, 0, 0));
		AddNode(asset, "Prop", 0, 2, .(0, 0, 0));
		let manifest = group.CreateInstance("Knight", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		Test.Assert((manifest != null) && (manifest.WriteObject(asset) case .Ok));

		let generated = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert(generated.Instance != null);
		let payload = generated.Instance.ReadData("scene");
		Test.Assert(payload != null);
		defer delete payload;
		let level = scope Scene("level");
		level.AddSystem<MeshComponentManager>();
		AnimationScene.AddAnimationSceneManagers(level);
		Test.Assert(PrefabSpawn.Spawn(level, payload, generated.Instance.Id).IsAssigned);

		let attachments = level.GetSystem<BoneAttachmentComponentManager>();
		Test.Assert(attachments != null);
		let hand = attachments.Get(level.FindEntityByName("Hand"));
		Test.Assert(hand != null, "the nearest bone above the sword (the grip is no bone)");
		Test.Assert(hand.Bone == "Hand");
		Test.Assert(attachments.Get(level.FindEntityByName("Grip")) == null);
		Test.Assert(attachments.Get(level.FindEntityByName("Hips")) == null);
		Test.Assert(attachments.Get(level.FindEntityByName("Prop")) == null, "under no bone: it stays put");
		Test.Assert(attachments.Get(level.FindEntityByName("Body")) == null, "skinned: the palette moves it");
	}

	/// A skin draws in its skeleton's parent's space and glTF ignores a skinned mesh node's own
	/// transform: the prefab puts the mesh entity under that parent at identity, so its world is
	/// the skeleton's model space. Nodes: Root; Armature (moved and
	/// turned, the skeleton's parent); Hips (a joint); Skin (the skinned mesh, a sibling of the
	/// armature carrying an offset the file says to ignore); Rig (a node under the mesh).
	[Test]
	public static void ASkinnedMeshSitsAtIdentityUnderTheSkeletonsParentNode()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_prefab_skeleton_space_db");
		var generation = 0;
		// Generates and spawns the model with `skeletonParentNode`; answers the skinned mesh.
		EntityHandle Spawn(Scene level, int32 skeletonParentNode)
		{
			let asset = scope ModelManifestAsset();
			let m = asset.Manifest;
			m.MeshGuid.Add(G(0x52, 7));
			m.MeshSkinned.Add(true);
			m.MeshMaterial.Add(-1);
			m.AddMeshMaterialSlots(.());
			m.SkeletonGuid = G(0x71, 7);
			m.AnimationGuid.Add(G(0x72, 7));
			m.SkeletonParentNode = skeletonParentNode;
			AddNode(asset, "Root", -1, -1, .(0, 0, 0));
			AddNode(asset, "Armature", 0, -1, .(2, 0, 1));
			m.NodeRotation[1] = Quaternion.FromAxisAngle(.(0, 1, 0), 1.5707964f);
			AddNode(asset, "Hips", 1, -1, .(0, 0, 0));
			AddNode(asset, "Skin", 0, 0, .(5, 5, 5));
			AddNode(asset, "Rig", 3, -1, .(0, 0, 0));

			let name = scope $"Rider{generation++}";
			let group = fx.Database.RootGroup.CreateGroup(name);
			Test.Assert(group != null);
			let manifest = group.CreateInstance(name, typeof(ModelManifestAsset).GetFullName(.. scope .()));
			Test.Assert(manifest != null);
			Test.Assert(manifest.WriteObject(asset) case .Ok);
			let generated = ModelPrefab.GenerateModelPrefab(manifest);
			Test.Assert(generated.Instance != null);
			let payload = generated.Instance.ReadData("scene");
			Test.Assert(payload != null);
			defer delete payload;
			level.AddSystem<MeshComponentManager>();
			level.AddSystem<SkeletalAnimationComponentManager>();
			Test.Assert(PrefabSpawn.Spawn(level, payload, generated.Instance.Id).IsAssigned);
			level.UpdateTransforms();
			let skin = level.FindEntityByName("Skin");
			Test.Assert(skin.IsAssigned);
			return skin;
		}
		bool SameMatrix(Float4x4 a, Float4x4 b)
		{
			for (int r < 4)
			{
				for (int c < 4)
				{
					if (Math.Abs(a.M[r][c] - b.M[r][c]) > 1e-5f)
						return false;
				}
			}
			return true;
		}

		// Under the armature: the mesh's world is the armature's.
		{
			let level = scope Scene("level");
			let skin = Spawn(level, 1);
			let armature = level.FindEntityByName("Armature");
			Test.Assert(level.GetParent(skin) == armature);
			Test.Assert(level.GetLocalTransform(skin).Position == Float3(0, 0, 0));
			Test.Assert(SameMatrix(level.GetWorldMatrix(skin), level.GetWorldMatrix(armature)));
			// The armature itself keeps the file's placement.
			Test.Assert(level.GetLocalTransform(armature).Position.X == 2.0f);
		}
		// A skeleton with no parent: the mesh sits on the prefab root.
		{
			let level = scope Scene("level");
			let skin = Spawn(level, -1);
			let root = level.GetParent(level.FindEntityByName("Root"));
			Test.Assert(level.GetParent(skin) == root);
			Test.Assert(level.GetLocalTransform(skin).Position.Y == 0.0f);
		}
		// A manifest from before the parent was recorded keeps the file's placement.
		{
			let level = scope Scene("level");
			let skin = Spawn(level, -2);
			Test.Assert(level.GetParent(skin) == level.FindEntityByName("Root"));
			Test.Assert(level.GetLocalTransform(skin).Position.Y == 5.0f);
		}
		// A parent under the mesh itself is left alone: no cycle.
		{
			let level = scope Scene("level");
			let skin = Spawn(level, 4);
			Test.Assert(level.GetParent(skin) == level.FindEntityByName("Root"));
			Test.Assert(level.GetParent(level.FindEntityByName("Rig")) == skin);
		}
	}

	/// A manifest that records slots binds only what each mesh draws, and a mesh whose parts
	/// name no material (an empty entry) binds none: the default material draws it, not the
	/// model's first.
	[Test]
	public static void ASlottedMeshBindsOnlyItsOwnMaterials()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_prefab_slot_db");
		let meshNarrow = G(0x53, 1);
		let meshWhole = G(0x54, 2);
		let matA = G(0x61, 1);
		let matB = G(0x62, 2);
		let matC = G(0x63, 3);

		let asset = scope ModelManifestAsset();
		let m = asset.Manifest;
		m.MeshGuid.Add(meshNarrow);
		m.MeshGuid.Add(meshWhole);
		m.MeshSkinned.Add(false);
		m.MeshSkinned.Add(false);
		m.MaterialGuid.Add(matA);
		m.MaterialGuid.Add(matB);
		m.MaterialGuid.Add(matC);
		int32[2] narrow = .(2, 0); // the third material, then the first
		m.AddMeshMaterialSlots(.(&narrow[0], narrow.Count));
		m.AddMeshMaterialSlots(.()); // the second's parts name no material
		AddNode(asset, "Root", -1, -1, .(0, 0, 0));
		AddNode(asset, "Narrow", 0, 0, .(0, 0, 0));
		AddNode(asset, "Whole", 0, 1, .(0, 0, 0));

		let group = fx.Database.RootGroup.CreateGroup("Slots");
		Test.Assert(group != null);
		let manifest = group.CreateInstance("Slots", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		Test.Assert(manifest != null);
		Test.Assert(manifest.WriteObject(asset) case .Ok);

		let generated = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert(generated.Instance != null);
		let payload = generated.Instance.ReadData("scene");
		Test.Assert(payload != null);
		defer delete payload;
		let level = scope Scene("level");
		let meshes = level.AddSystem<MeshComponentManager>();
		Test.Assert(PrefabSpawn.Spawn(level, payload, generated.Instance.Id).IsAssigned);

		var sawNarrow = false, sawWhole = false;
		meshes.ForEach(scope [&](c, e) =>
		{
			if (c.Mesh.Id == meshNarrow)
			{
				sawNarrow = true;
				// The slots in their own order, which is what its submeshes index.
				Test.Assert(c.Materials.Count == 2);
				Test.Assert(c.Materials[0].Id == matC);
				Test.Assert(c.Materials[1].Id == matA);
			}
			if (c.Mesh.Id == meshWhole)
			{
				sawWhole = true;
				Test.Assert(c.Materials.IsEmpty, "no material named: none bound");
			}
		});
		Test.Assert(sawNarrow && sawWhole);
	}

	[Test]
	public static void AManifestBecomesAStandaloneSceneAndRegenerationReusesTheInstance()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_scene_test_db");
		let meshStatic = G(0x51, 1);
		let matA = G(0x61, 1);
		let asset = scope ModelManifestAsset();
		asset.Manifest.MeshGuid.Add(meshStatic);
		asset.Manifest.MeshSkinned.Add(false);
		asset.Manifest.MaterialGuid.Add(matA);
		AddNode(asset, "Root", -1, -1, .(0, 0, 0));
		AddNode(asset, "Body", 0, 0, .(4, 5, 6));

		let group = fx.Database.RootGroup.CreateGroup("Crate");
		Test.Assert(group != null);
		let manifest = group.CreateInstance("Crate", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		Test.Assert(manifest != null);
		Test.Assert(manifest.WriteObject(asset) case .Ok);

		let generated = ModelPrefab.GenerateModelScene(manifest);
		Test.Assert(generated.Instance != null);
		Test.Assert(!generated.Regenerated);
		Test.Assert(generated.Instance.Name == "Scene");
		Test.Assert(generated.Instance.TypeName.EndsWith(".SceneDocument"));
		let sceneId = generated.Instance.Id;

		let doc = generated.Instance.ReadObject();
		defer delete doc;
		let sd = doc as SceneDocument;
		Test.Assert(sd != null);
		Test.Assert(sd.Name == "Crate");

		let loaded = scope Scene();
		let meshes = loaded.AddSystem<MeshComponentManager>();
		loaded.AddSystem<SkeletalAnimationComponentManager>();
		Test.Assert(SceneStorage.LoadScene(generated.Instance, loaded) case .Ok);
		Test.Assert(loaded.EntityCount == 3); // the Crate root, Root, Body; nothing auto added

		Test.Assert(loaded.FindEntityByName("Crate").IsAssigned);
		let body = loaded.FindEntityByName("Body");
		Test.Assert(body.IsAssigned);
		Test.Assert(loaded.GetLocalTransform(body).Position.X == 4.0f);

		var meshCount = 0;
		meshes.ForEach(scope [&](c, e) =>
		{
			meshCount++;
			Test.Assert(c.Mesh.Id == meshStatic);
			Test.Assert(c.Materials.Count == 1);
			Test.Assert(c.Materials[0].Id == matA);
		});
		Test.Assert(meshCount == 1);

		let regen = ModelPrefab.GenerateModelScene(manifest);
		Test.Assert(regen.Instance != null);
		Test.Assert(regen.Regenerated);
		Test.Assert(regen.Instance.Id == sceneId);
	}

	/// A mesh binds its own material slots, the whole list only in a manifest recording none: the
	/// rule the prefab and the editor's model thumbnail share (ModelPrefab.BindMeshMaterials).
	[Test]
	public static void AMeshBindsItsOwnMaterialSlotsTheWholeListOnlyWhenTheManifestRecordsNone()
	{
		PhysicsAsLoaded.Enable();
		let manifest = scope ModelManifestSource();
		let a = Guid(1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0);
		let b = Guid(2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0);
		let c = Guid(3, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0);
		manifest.MaterialGuid.Add(a);
		manifest.MaterialGuid.Add(b);
		manifest.MaterialGuid.Add(c);
		int32[3] slots = .(2, 0, 7); // 7 is out of range: nil, never another mesh's material
		manifest.AddMeshMaterialSlots(.(&slots[0], slots.Count));
		manifest.AddMeshMaterialSlots(.());

		let ids = scope List<Ref<Material>>();
		ModelPrefab.BindMeshMaterials(manifest, 0, ids);
		Test.Assert(ids.Count == 3);
		Test.Assert(ids[0].Id == c, "submesh 0 draws slot 0, the model's third material");
		Test.Assert(ids[1].Id == a);
		Test.Assert(ids[2].Id == Guid.Empty);

		// A mesh whose parts name no material (an FBX shadow plane) binds none: the default
		// material draws it, not the model's first (the plane drew the character's texture).
		ids.Clear();
		ModelPrefab.BindMeshMaterials(manifest, 1, ids);
		Test.Assert(ids.IsEmpty);
		ids.Clear();
		ModelPrefab.BindMeshMaterials(manifest, 5, ids);
		Test.Assert(ids.IsEmpty);

		// A manifest recording no slot lists at all cooked model wide submesh indices: the whole list.
		manifest.MeshSlotStart.Clear();
		manifest.MeshSlotCount.Clear();
		manifest.MeshMaterialSlot.Clear();
		ids.Clear();
		ModelPrefab.BindMeshMaterials(manifest, 1, ids);
		Test.Assert((ids.Count == 3) && (ids[0].Id == a));
	}

	// The prefab's colliders and bodies, spawned into a level: how many, the one collider's shape
	// and node, and whether the body is the root's and static.
	private static void SpawnPhysics(Instance manifest, out int colliderCount, out int bodyCount, out Guid colliderShape,
		String outColliderNode, out bool bodyOnRoot)
	{
		colliderCount = 0;
		bodyCount = 0;
		colliderShape = .();
		bodyOnRoot = false;
		let generated = ModelPrefab.GenerateModelPrefab(manifest);
		Test.Assert(generated.Instance != null);
		let payload = generated.Instance.ReadData("scene");
		Test.Assert(payload != null);
		defer delete payload;
		let level = scope Scene("level");
		level.AddSystem<MeshComponentManager>();
		let colliders = level.AddSystem<ColliderComponentManager>();
		let bodies = level.AddSystem<RigidBodyComponentManager>();
		let root = PrefabSpawn.Spawn(level, payload, generated.Instance.Id);
		Test.Assert(root.IsAssigned);
		int colliderSeen = 0;
		Guid shapeSeen = .();
		colliders.ForEach(scope [&] (c, e) =>
			{
				colliderSeen++;
				shapeSeen = c.CollisionShape.Id;
				outColliderNode.Set(level.GetEntityName(e));
			});
		int bodySeen = 0;
		bool staticRoot = false;
		bodies.ForEach(scope [&] (b, e) =>
			{
				bodySeen++;
				staticRoot = (e == root) && (b.Motion == .Static);
			});
		colliderCount = colliderSeen;
		colliderShape = shapeSeen;
		bodyCount = bodySeen;
		bodyOnRoot = staticRoot;
	}

	/// What a contributor recorded becomes what it builds; a record of one not registered (a
	/// plugin turned off) is left out of the prefab and kept in the manifest.
	[Test]
	public static void AContributorsRecordsBecomeWhatItBuildsOneNotRegisteredIsLeftOutAndKept()
	{
		PhysicsAsLoaded.Enable();
		let fx = scope Fixture("scratch_model_prefab_contributors_db");
		let group = fx.Database.RootGroup.CreateGroup("Crate");
		Test.Assert(group != null);
		// Three static meshes: the first and the third with a collision shape, the second with a
		// record of a contributor that is not registered.
		let shapeA = G(0x91, 1);
		let shapeC = G(0x93, 3);
		let asset = scope ModelManifestAsset();
		for (int i < 3)
		{
			asset.Manifest.MeshGuid.Add(G(0x51, (uint8)(i + 1)));
			asset.Manifest.MeshSkinned.Add(false);
			asset.Manifest.MeshMaterial.Add(-1);
		}
		asset.Manifest.AddExtra(PhysicsModelContributors.cId, 0, shapeA);
		asset.Manifest.AddExtra("test.absent", 1, G(0x92, 2));
		asset.Manifest.AddExtra(PhysicsModelContributors.cId, 2, shapeC);
		AddNode(asset, "Root", -1, -1, .(0, 0, 0));
		AddNode(asset, "A", 0, 0, .(0, 0, 0));
		AddNode(asset, "B", 0, 1, .(0, 0, 0));
		AddNode(asset, "C", 0, 2, .(0, 0, 0));
		let manifest = group.CreateInstance("Crate", typeof(ModelManifestAsset).GetFullName(.. scope .()));
		Test.Assert((manifest != null) && (manifest.WriteObject(asset) case .Ok));

		let node = scope String();
		// Without physics (whatever ran before registered it): nothing of it in the prefab, and the
		// manifest keeps its records.
		PhysicsModelContributors.Unregister();
		SpawnPhysics(manifest, var colliderCount, var bodyCount, var colliderShape, node, var bodyOnRoot);
		Test.Assert(colliderCount == 0);
		Test.Assert(bodyCount == 0);
		{
			let object = manifest.ReadObject();
			defer delete object;
			let kept = object as ModelManifestAsset;
			Test.Assert((kept != null) && (kept.Manifest.ExtraCount == 3));
		}

		// With physics: each node drawing a shape's mesh gets a collider of it, built once, and the
		// root one static body; the other contributor's record is still left alone.
		PhysicsModelContributors.Register();
		SpawnPhysics(manifest, out colliderCount, out bodyCount, out colliderShape, node..Clear(), out bodyOnRoot);
		PhysicsModelContributors.Unregister();
		Test.Assert(colliderCount == 2);
		Test.Assert(colliderShape == shapeC, "the last collider seen: C's");
		Test.Assert(node == "C");
		Test.Assert(bodyCount == 1);
		Test.Assert(bodyOnRoot);
	}
}
