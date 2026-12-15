using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.Resource;
using Sedulous.Materials;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Model.Resource;
using Sedulous.ModelImporter;
using Sedulous.Animation.Pipeline;
using Sedulous.Pipeline.Importer;
using Sedulous.Engine.Render;
using Sedulous.Engine.Animation;

namespace Sedulous.Scene.Pipeline;

/// A model manifest as a prefab or a scene: its node tree under one root, a mesh component
/// per meshed node with the manifest's materials, what its contributors add (physics' colliders
/// and the root's static body where the import made collision shapes), and, when the model brought a skeleton, one skeletal animator on the root feeding every
/// skinned mesh: its resting clip when the model has clips, else none, the rig's rest pose (a
/// skinned mesh fed nothing draws its raw vertices). An unskinned mesh under a bone (a weapon in a
/// hand) gets a bone attachment on the nearest bone node above it (ModelPlacement.RigidMeshBone),
/// so it moves with the animation.
///
/// Re-import regenerates: the "Prefab" and "Scene" beside the manifest are reused (same guid), and
/// each entity keeps the guid it had wherever its node still sits in the same place
/// (KeptEntityIds). A scene's instance of the prefab refers to its members by those guids, and a
/// fresh set would leave every placed instance referring to nothing: a character's animator
/// driving no meshes.
static class ModelPrefab
{
	/// The skeleton's bone names, read from the skeleton asset beside the manifest, into
	/// `outNames` (none when the model has no skeleton or it does not read back).
	public static void SkeletonBoneNames(Instance manifestInstance, ModelManifestSource manifest, List<String> outNames)
	{
		if (manifest.SkeletonGuid.IsNil)
			return;
		for (let sibling in manifestInstance.OwningGroup.Instances)
		{
			if (sibling.Id != manifest.SkeletonGuid)
				continue;
			let object = sibling.ReadObject();
			defer delete object;
			if (let skeleton = object as SkeletonAsset)
			{
				for (let name in skeleton.Source.BoneName)
					outNames.Add(new String(name));
			}
			break;
		}
	}

	/// The skinned mesh entity under the skeleton's parent node at identity, or left where the
	/// file put it (ModelPlacement.SkinnedMeshParent says which).
	private static void PlaceInSkeletonSpace(Sedulous.Scene.Scene scene, ModelManifestSource manifest,
		List<ModelNode> nodes, List<EntityHandle> entities, EntityHandle root, int meshNode)
	{
		let parent = ModelPlacement.SkinnedMeshParent(nodes, manifest.SkeletonParentNode, meshNode);
		if ((parent == ModelPlacement.cSkinnedMeshKeepsPlace) || (parent >= entities.Count))
			return;
		scene.SetParent(entities[meshNode], (parent >= 0) ? entities[parent] : root);
		scene.SetLocalTransform(entities[meshNode], .());
	}

	/// Builds the model's entities into `scene`, answering the root; false when the manifest
	/// does not read back. `ids` gives the entities their guids (KeptEntityIds; null or an empty
	/// guid is a fresh one), and `outNodes` receives the entity made for each manifest node.
	public static bool BuildModelScene(Instance manifestInstance, Sedulous.Scene.Scene scene,
		out EntityHandle outRoot, ModelEntityIds ids = null, List<EntityHandle> outNodes = null)
	{
		outRoot = .Invalid;
		let object = manifestInstance.ReadObject();
		defer delete object;
		let asset = object as ModelManifestAsset;
		if (asset == null)
		{
			GlobalLog(.Error, "Editor: model prefab/scene: manifest '{}' failed to read back", manifestInstance.Name);
			return false;
		}
		let manifest = asset.Manifest;
		let nodes = scope List<ModelNode>();
		defer { ClearAndDeleteItems(nodes); }
		manifest.FillNodes(nodes);

		let meshes = scene.AddSystem<MeshComponentManager>();
		let anims = scene.AddSystem<SkeletalAnimationComponentManager>();

		let root = Create(scene, (ids != null) ? ids.Root : Guid.Empty, manifestInstance.Name);
		let entities = scope List<EntityHandle>();
		for (int i < nodes.Count)
		{
			let node = nodes[i];
			let e = Create(scene, ((ids != null) && (i < ids.Nodes.Count)) ? ids.Nodes[i] : Guid.Empty, node.Name);
			scene.SetLocalTransform(e, node.LocalTransform);
			entities.Add(e);
		}
		let rigged = !manifest.SkeletonGuid.IsNil;
		let skinnedEntities = scope List<EntityHandle>();
		for (int i < nodes.Count)
		{
			let node = nodes[i];
			if ((node.ParentIndex >= 0) && (node.ParentIndex < entities.Count))
				scene.SetParent(entities[i], entities[node.ParentIndex]);
			else
				scene.SetParent(entities[i], root); // a top level node hangs off the prefab root
			if ((node.MeshIndex < 0) || (node.MeshIndex >= manifest.MeshGuid.Count))
				continue;
			let meshIndex = node.MeshIndex;
			if (manifest.MeshGuid[meshIndex].IsNil)
				continue;
			let mc = meshes.Add(entities[i]);
			mc.Mesh.SetId(manifest.MeshGuid[meshIndex]);
			BindMeshMaterials(manifest, meshIndex, mc.Materials);

			let skinned = (meshIndex < manifest.MeshSkinned.Count) && manifest.MeshSkinned[meshIndex];
			if (skinned && rigged)
			{
				skinnedEntities.Add(entities[i]);
				PlaceInSkeletonSpace(scene, manifest, nodes, entities, root, i);
			}
		}

		// An unskinned mesh under a bone follows it: one attachment on the nearest bone node above.
		if (rigged)
		{
			let bones = scope List<String>();
			defer { ClearAndDeleteItems(bones); }
			SkeletonBoneNames(manifestInstance, manifest, bones);
			let attachments = scene.AddSystem<BoneAttachmentComponentManager>();
			delegate bool(StringView name) isBone = scope [&] (name) =>
				{
					for (let b in bones)
					{
						if (b == name)
							return true;
					}
					return false;
				};
			for (int i < nodes.Count)
			{
				let meshIndex = nodes[i].MeshIndex;
				if ((meshIndex < 0) || (meshIndex >= manifest.MeshGuid.Count) || manifest.MeshGuid[meshIndex].IsNil
					|| ((meshIndex < manifest.MeshSkinned.Count) && manifest.MeshSkinned[meshIndex]))
					continue;
				let bone = ModelPlacement.RigidMeshBone(nodes, i, isBone);
				if ((bone >= 0) && (attachments.Get(entities[bone]) == null))
					attachments.Add(entities[bone]).Bone.Set(nodes[bone].Name);
			}
		}

		if (!skinnedEntities.IsEmpty)
		{
			let ac = anims.Add(root);
			ac.Skeleton.SetId(manifest.SkeletonGuid);
			if (!manifest.AnimationGuid.IsEmpty)
				ac.Clip.SetId(manifest.AnimationGuid[RestingClip(manifestInstance, manifest)]);
			for (let e in skinnedEntities)
				ac.MeshEntities.Add(EntityRef(scene.GetEntityId(e)));
		}

		let build = scope ModelSceneBuild();
		build.Scene = scene;
		build.Manifest = manifest;
		build.Nodes = entities;
		build.Root = root;
		ModelSceneContributors.BuildAll(build);

		outRoot = root;
		if (outNodes != null)
			outNodes.AddRange(entities);
		return true;
	}

	/// An entity under the guid `id`, or a fresh one when it is empty.
	private static EntityHandle Create(Sedulous.Scene.Scene scene, Guid id, StringView name)
		=> id.IsNil ? scene.CreateEntity(name) : scene.CreateEntity(id, name);

	/// Every entity of the hierarchy under `entity` (itself included) keyed by where it sits: its
	/// parent's key, a slash and its name, a later sibling of the same name with "#n" after (the
	/// nth, in sibling order). The root's key is `key`, empty for a whole hierarchy. Keys are
	/// allocated into `outKeys`, which the caller frees.
	public static void HierarchyKeys(Sedulous.Scene.Scene scene, EntityHandle entity, StringView key,
		Dictionary<String, EntityHandle> outKeys)
	{
		outKeys.Add(new String(key), entity);
		let seen = scope Dictionary<StringView, int>();
		for (var child = scene.GetFirstChild(entity); child.IsAssigned; child = scene.GetNextSibling(child))
		{
			let name = scene.GetEntityName(child);
			let childKey = scope String()..Append(key)..Append('/')..Append(name);
			if (seen.TryAdd(name, ?, let count))
				*count = 1;
			else
			{
				childKey.AppendF("#{}", *count);
				(*count)++;
			}
			HierarchyKeys(scene, child, childKey, outKeys);
		}
	}

	/// The guids a regeneration keeps from `previous`, the prefab or scene document it replaces:
	/// the model is built once into a probe scene to find each node's key (HierarchyKeys, where it
	/// really sits once skinned meshes move under their skeleton's parent), and the old document is
	/// read into the same scene, which has the managers its records need. A node whose place is
	/// new, or that a rename moved, gets a fresh guid; a null `previous`, or one that does not
	/// read, leaves every guid fresh. False when the manifest does not build.
	public static bool KeptEntityIds(Instance manifestInstance, Instance previous, ModelEntityIds outIds)
	{
		outIds.Root = Guid.Empty;
		outIds.Nodes.Clear();
		if (previous == null)
			return true;
		let probe = scope Sedulous.Scene.Scene(manifestInstance.Name);
		let nodes = scope List<EntityHandle>();
		EntityHandle root = ?;
		if (!BuildModelScene(manifestInstance, probe, out root, null, nodes))
			return false;
		let keys = scope Dictionary<String, EntityHandle>();
		defer { for (let entry in keys) delete entry.key; }
		HierarchyKeys(probe, root, "", keys);

		let old = scope Dictionary<String, Guid>();
		defer { for (let entry in old) delete entry.key; }
		if (previous.TypeName == typeof(PrefabDocument).GetFullName(.. scope .()))
			PrefabEntityIds(previous, probe, old);
		else if (previous.TypeName == typeof(SceneDocument).GetFullName(.. scope .()))
			SceneEntityIds(previous, probe, root, old);

		let kept = scope Dictionary<Guid, Guid>(); // the probe's guid -> the one to keep
		for (let entry in keys)
		{
			if (old.TryGetValue(entry.key, let id))
				kept[probe.GetEntityId(entry.value)] = id;
		}
		if (kept.TryGetValue(probe.GetEntityId(root), let rootId))
			outIds.Root = rootId;
		for (let node in nodes)
		{
			var id = Guid.Empty;
			if (kept.TryGetValue(probe.GetEntityId(node), let found))
				id = found;
			outIds.Nodes.Add(id);
		}
		return true;
	}

	/// The guid of every entity in the model prefab `prefab`, keyed as HierarchyKeys keys them:
	/// the payload's own guids (its instance's source ids), which a scene's placed instances refer
	/// to. It is spawned into `scene` as a root of its own.
	public static void PrefabEntityIds(Instance prefab, Sedulous.Scene.Scene scene, Dictionary<String, Guid> outIds)
	{
		let payload = prefab.ReadData("scene");
		if (payload == null)
			return;
		defer delete payload;
		let root = PrefabSpawn.Spawn(scene, payload, prefab.Id);
		if (!root.IsAssigned)
			return;
		let state = scene.FindPrefabInstanceByRoot(scene.GetEntityId(root));
		if (state == null)
			return;
		let keys = scope Dictionary<String, EntityHandle>();
		defer { for (let entry in keys) delete entry.key; }
		HierarchyKeys(scene, root, "", keys);
		for (let entry in keys)
		{
			let index = state.LiveIds.IndexOf(scene.GetEntityId(entry.value));
			if ((index >= 0) && (index < state.SourceIds.Count))
				outIds.Add(new String(entry.key), state.SourceIds[index]);
		}
	}

	/// The guid of every entity in a saved model scene, keyed from its first root as HierarchyKeys
	/// keys them. It is loaded into `scene` beside `probeRoot`, a root already there (or none).
	public static void SceneEntityIds(Instance sceneInstance, Sedulous.Scene.Scene scene, EntityHandle probeRoot,
		Dictionary<String, Guid> outIds)
	{
		if (!(SceneStorage.LoadScene(sceneInstance, scene) case .Ok))
			return;
		var root = scene.FirstRoot;
		while (root.IsAssigned && (root == probeRoot))
			root = scene.GetNextSibling(root);
		if (!root.IsAssigned)
			return;
		let keys = scope Dictionary<String, EntityHandle>();
		defer { for (let entry in keys) delete entry.key; }
		HierarchyKeys(scene, root, "", keys);
		for (let entry in keys)
			outIds.Add(new String(entry.key), scene.GetEntityId(entry.value));
	}

	/// The clip the animator starts on: the model's idle when it has one (a clip named Idle,
	/// or else one whose name contains it), else its first. The clips are the manifest's
	/// siblings; their names are the importer's, from the source's animation names.
	public static int RestingClip(Instance manifestInstance, ModelManifestSource manifest)
	{
		int containing = -1;
		for (int i < manifest.AnimationGuid.Count)
		{
			for (let sibling in manifestInstance.OwningGroup.Instances)
			{
				if (sibling.Id != manifest.AnimationGuid[i])
					continue;
				if (sibling.Name.Equals("Idle", true))
					return i;
				if ((containing < 0) && sibling.Name.IndexOf("idle", true) >= 0)
					containing = i;
			}
		}
		return (containing >= 0) ? containing : 0;
	}

	/// What a finished model import generates, by its options (null is the defaults): the
	/// prefab unless GeneratePrefab is off, the scene when GenerateScene is on. Every host runs
	/// it once an import has landed, so a model imported anywhere gets the same assets; the
	/// editor adds its own effects (refreshing placed instances) around it. False, generating
	/// nothing, when `primary` is not a model manifest. A result's Instance is null when that
	/// one was not asked for, or failed (logged).
	public static bool GenerateForImport(Instance primary, ImportOptions options,
		out ModelPrefabResult outPrefab, out ModelPrefabResult outScene)
	{
		outPrefab = .();
		outScene = .();
		if ((primary == null) || (primary.TypeName != typeof(ModelManifestAsset).GetFullName(.. scope .())))
			return false;
		var wantPrefab = true;
		var wantScene = false;
		if (let modelOptions = options as ModelImportOptions)
		{
			wantPrefab = modelOptions.GeneratePrefab;
			wantScene = modelOptions.GenerateScene;
		}
		if (wantPrefab)
			outPrefab = GenerateModelPrefab(primary);
		if (wantScene)
			outScene = GenerateModelScene(primary);
		return true;
	}

	/// Writes the model as "Prefab" beside its manifest, refreshing an existing one.
	public static ModelPrefabResult GenerateModelPrefab(Instance manifestInstance)
	{
		var result = ModelPrefabResult();
		let typeName = typeof(PrefabDocument).GetFullName(.. scope .());
		let name = scope String();
		var prefab = FindSibling(manifestInstance.OwningGroup, "Prefab", typeName, name);
		result.Regenerated = prefab != null;

		let ids = scope ModelEntityIds();
		let scene = scope Sedulous.Scene.Scene(manifestInstance.Name);
		EntityHandle root = ?;
		if (!KeptEntityIds(manifestInstance, prefab, ids) || !BuildModelScene(manifestInstance, scene, out root, ids))
		{
			result.Regenerated = false;
			return result;
		}

		let payload = scope MemoryStream();
		if (!(PrefabCapture.Capture(scene, root, payload) case .Ok))
		{
			GlobalLog(.Error, "Editor: model prefab: capture failed for '{}'", manifestInstance.Name);
			result.Regenerated = false;
			return result;
		}

		// Made only now, so a model that does not build leaves no empty document behind.
		if (prefab == null)
			prefab = manifestInstance.OwningGroup.CreateInstance(name, typeName);
		if (prefab == null)
		{
			GlobalLog(.Error, "Editor: model prefab: could not create the 'Prefab' instance beside '{}'", manifestInstance.Name);
			return result;
		}

		let doc = scope PrefabDocument();
		doc.Name.Set(manifestInstance.Name);
		if (!(prefab.WriteObject(doc) case .Ok) || !(prefab.WriteData("scene", payload.Bytes, .Text) case .Ok))
		{
			GlobalLog(.Error, "Editor: model prefab write failed for '{}'", manifestInstance.Name);
			result.Regenerated = false;
			return result;
		}
		result.Instance = prefab;
		return result;
	}

	/// Writes the model as a standalone "Scene" beside its manifest, refreshing an existing
	/// one.
	public static ModelPrefabResult GenerateModelScene(Instance manifestInstance)
	{
		var result = ModelPrefabResult();
		let typeName = typeof(SceneDocument).GetFullName(.. scope .());
		let name = scope String();
		var sceneInstance = FindSibling(manifestInstance.OwningGroup, "Scene", typeName, name);
		result.Regenerated = sceneInstance != null;

		let ids = scope ModelEntityIds();
		let scene = scope Sedulous.Scene.Scene(manifestInstance.Name);
		EntityHandle root = ?;
		if (!KeptEntityIds(manifestInstance, sceneInstance, ids) || !BuildModelScene(manifestInstance, scene, out root, ids))
		{
			result.Regenerated = false;
			return result;
		}

		// Made only now, so a model that does not build leaves no empty document behind.
		if (sceneInstance == null)
			sceneInstance = manifestInstance.OwningGroup.CreateInstance(name, typeName);
		if (sceneInstance == null)
		{
			GlobalLog(.Error, "Editor: model scene: could not create the 'Scene' instance beside '{}'", manifestInstance.Name);
			return result;
		}

		if (!(SceneStorage.SaveScene(scene, sceneInstance) case .Ok))
		{
			GlobalLog(.Error, "Editor: model scene write failed for '{}'", manifestInstance.Name);
			result.Regenerated = false;
			return result;
		}
		result.Instance = sceneInstance;
		return result;
	}

	/// The instance named `name` in the group when there is one, reused when it is a
	/// `typeName`; a same named instance of another type is left alone and "<name>.2" is used
	/// instead. Null when the one to use does not exist yet; `outName` is the name to make it
	/// under.
	private static Instance FindSibling(Group group, StringView name, StringView typeName, String outName)
	{
		outName.Set(name);
		var instance = group.GetInstance(name);
		if ((instance != null) && (instance.TypeName != typeName))
		{
			outName.Append(".2");
			instance = group.GetInstance(outName);
		}
		return instance;
	}

	/// Fills a mesh component's material list from the manifest.
	///
	/// The manifest records the slots each mesh uses and its submeshes index THAT run, so an
	/// entity binds only the materials it draws rather than the model's whole table: a model
	/// sharing one table across thousands of nodes gave every one of them all of it. A mesh
	/// whose parts name no material has none (the default material draws it, not the model's
	/// first: an FBX shadow plane drew the character's texture). Only a manifest recording no
	/// slot lists at all leaves the whole table, which is what its submeshes index.
	public static void BindMeshMaterials(ModelManifestSource manifest, int meshIndex,
		List<Ref<Material>> outMaterials)
	{
		let slots = manifest.MaterialSlotsOf(meshIndex);
		if (manifest.MeshSlotStart.IsEmpty)
		{
			for (let g in manifest.MaterialGuid)
				outMaterials.Add(Ref<Material>(g));
			return;
		}
		for (let slot in slots)
		{
			// An unresolvable slot stays an EMPTY ref rather than shifting the ones after it,
			// which would bind every later submesh to the wrong material.
			let resolved = ((slot >= 0) && (slot < manifest.MaterialGuid.Count))
				? manifest.MaterialGuid[slot] : Guid.Empty;
			outMaterials.Add(Ref<Material>(resolved));
		}
	}
}
