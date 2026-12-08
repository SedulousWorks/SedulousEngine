using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Scene;
using Sedulous.Model.Resource;

namespace Sedulous.Scene.Pipeline;

/// A model's scene as its prefab is being built, for a contributor to add to.
class ModelSceneBuild
{
	public Sedulous.Scene.Scene Scene;
	public ModelManifestSource Manifest;
	/// An entity per manifest node, in its order.
	public List<EntityHandle> Nodes;
	/// The model's root, the nodes' parent.
	public EntityHandle Root;
}

/// One of a manifest's contributor records: its mesh (an index into MeshGuid) and the id of what
/// the contributor made for it.
struct ModelMeshExtra
{
	public int32 Mesh;
	public Guid Id;

	public this(int32 mesh, Guid id)
	{
		Mesh = mesh;
		Id = id;
	}
}

/// The scene half of a model import's contributors (the model importer's
/// ModelImportContributor): when a model's prefab or scene is built, each contributor whose
/// records the manifest holds adds the components that use what it made (physics' colliders and
/// the root's static body). A manifest's records for a contributor not registered are skipped,
/// and kept in the manifest, so the prefab gets them again when it is back.
abstract class ModelSceneContributor
{
	/// The id of the import contributor whose records it builds from ("physics.collision").
	public abstract StringView Id { get; }

	/// Adds what uses `mine` (the manifest's records under its id, at least one) to the build.
	public abstract void Build(ModelSceneBuild build, Span<ModelMeshExtra> mine);
}

/// The scene contributors registered.
static class ModelSceneContributors
{
	/// Owned, in the order registered.
	private static List<ModelSceneContributor> sContributors = new .() ~ DeleteContainerAndItems!(_);

	/// Adds `contributor` and TAKES it, replacing (and deleting) one with its id.
	public static void Register(ModelSceneContributor contributor)
	{
		if (contributor == null)
			return;
		for (int i < sContributors.Count)
		{
			if (sContributors[i].Id == contributor.Id)
			{
				delete sContributors[i];
				sContributors[i] = contributor;
				return;
			}
		}
		sContributors.Add(contributor);
	}

	/// Removes and deletes the contributor `id`; false when there is none.
	public static bool Unregister(StringView id)
	{
		for (int i < sContributors.Count)
		{
			if (sContributors[i].Id == id)
			{
				delete sContributors[i];
				sContributors.RemoveAt(i);
				return true;
			}
		}
		return false;
	}

	/// The contributor `id`, or null.
	public static ModelSceneContributor Find(StringView id)
	{
		for (let contributor in sContributors)
		{
			if (contributor.Id == id)
				return contributor;
		}
		return null;
	}

	/// Runs every contributor the manifest has records for over `build`, in the order the records
	/// first name them; the records of one not registered are left as they are.
	public static void BuildAll(ModelSceneBuild build)
	{
		let manifest = build.Manifest;
		let done = scope List<StringView>();
		let mine = scope List<ModelMeshExtra>();
		for (int r < manifest.ExtraCount)
		{
			let id = manifest.ExtraContributor[r];
			if (done.Contains(id))
				continue;
			done.Add(id);
			let contributor = Find(id);
			if (contributor == null)
			{
				GlobalLog(.Information, "Import: model prefab: no '{}' here, its parts left out", id);
				continue;
			}
			mine.Clear();
			for (int e < manifest.ExtraCount)
			{
				if (manifest.ExtraContributor[e] == id)
					mine.Add(.(manifest.ExtraMesh[e], manifest.ExtraGuid[e]));
			}
			contributor.Build(build, mine);
		}
	}
}
