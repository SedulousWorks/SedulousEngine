using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Model.Resource;
using Sedulous.Pipeline.Importer;

namespace Sedulous.ModelImporter;

/// What each registered contributor makes for a model's meshes (physics' collision shapes),
/// recorded in the manifest's extras.
static class ModelImportContributions
{
	private const String cManifestType = "Sedulous.ModelImporter.ModelManifestAsset";

	/// Asks each contributor to make its parts for the meshes the import made; the mesh slots held
	/// for a LOD chain or left out are not offered.
	public static void Import(Group group, ModelManifestSource manifest, List<String> claimed, ImportOptions options,
		List<String> meshSourceNames)
	{
		manifest.ClearExtras();
		let contributors = ModelImportContributors.All;
		if (contributors.IsEmpty)
			return;
		let meshes = scope List<ContributedMesh>();
		defer { ClearAndDeleteItems!(meshes); }
		for (int i < manifest.MeshGuid.Count)
		{
			if (manifest.MeshGuid[i].IsNil)
				continue;
			let mesh = new ContributedMesh();
			mesh.Index = (int32)i;
			mesh.Id = manifest.MeshGuid[i];
			mesh.Skinned = (i < manifest.MeshSkinned.Count) && manifest.MeshSkinned[i];
			mesh.SourceName.Set((i < meshSourceNames.Count) ? meshSourceNames[i] : "mesh");
			mesh.AssetName.Set(mesh.SourceName);
			for (let candidate in group.Instances)
			{
				if (candidate.Id == mesh.Id)
				{
					mesh.AssetName.Set(candidate.Name);
					break;
				}
			}
			meshes.Add(mesh);
		}
		let contribution = scope ModelContribution();
		contribution.Group = group;
		contribution.Options = options;
		contribution.Meshes = meshes;
		contribution.Manifest = manifest;
		contribution.Claim = scope (name, typeName) => ClaimedInstances.Claim(group, name, typeName, claimed);
		for (let contributor in contributors)
		{
			contribution.Settings = options.Added(contributor.Id);
			contributor.Import(contribution);
		}
	}

	/// What an earlier import recorded for a contributor not registered now (a plugin the project
	/// has turned off) stays in the manifest, moved to its mesh's new place (a mesh no longer there
	/// drops its records), so the contributor finds it again when it is back.
	public static void KeepAbsent(Group group, StringView stem, ModelManifestSource manifest)
	{
		let previous = group.GetInstanceIgnoringCase(stem);
		if ((previous == null) || (previous.TypeName != cManifestType))
			return;
		let object = previous.ReadObject();
		defer { if (object != null) delete object; }
		let before = object as ModelManifestAsset;
		if (before == null)
			return;
		let old = before.Manifest;
		for (int r < old.ExtraCount)
		{
			let contributor = old.ExtraContributor[r];
			let mesh = old.ExtraMesh[r];
			if ((ModelImportContributors.Find(contributor) != null) || (mesh < 0) || (mesh >= old.MeshGuid.Count))
				continue;
			let meshId = old.MeshGuid[mesh];
			if (meshId.IsNil)
				continue;
			for (int i < manifest.MeshGuid.Count)
			{
				if (manifest.MeshGuid[i] == meshId)
				{
					manifest.AddExtra(contributor, (int32)i, old.ExtraGuid[r]);
					break;
				}
			}
		}
	}
}
