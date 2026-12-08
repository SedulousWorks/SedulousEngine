using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Model;
using Sedulous.Model.Resource;
using Sedulous.Pipeline.Importer;

namespace Sedulous.ModelImporter;

/// One mesh of the model being imported, as a contributor sees it.
class ContributedMesh
{
	/// Its place in the manifest's MeshGuid.
	public int32 Index = 0;
	/// The mesh asset's.
	public Guid Id = .();
	/// Deformed by the model's skeleton.
	public bool Skinned = false;
	/// The mesh's base name in the plan ("Crate"), the key of what is made from it.
	public String SourceName = new .() ~ delete _;
	/// The mesh asset's name as imported (it differs when renamed).
	public String AssetName = new .() ~ delete _;
}

/// What a contributor's Import is given.
class ModelContribution
{
	/// The model's own group.
	public Group Group;
	/// The import's options (its selection: which parts are kept, renamed).
	public ImportOptions Options;
	/// The contributor's settings (CreateSettings), or null.
	public Object Settings;
	/// Every mesh the model imported, in manifest order.
	public List<ContributedMesh> Meshes;
	/// The manifest, which it records what it made in (ModelManifestSource.AddExtra).
	public ModelManifestSource Manifest;
	/// An instance named after `name` of type `typeName` in the model's group: one an earlier
	/// import of this model made (its guid kept), else a new one; null when none can be had.
	public delegate Instance(StringView name, StringView typeName) Claim;
}

/// What else a model import makes for its meshes, from outside the model importer: a plugin's
/// pipeline part registers one (physics' collision shapes), and the import asks each for its
/// settings, the parts it would make and what they are, and then to make them. What it made is
/// recorded in the manifest under its id, for the scene half (ModelSceneContributor) to build
/// into the model's prefab. Nothing in the model importer names a contributor: without one
/// registered, a model imports with no such parts and offers no settings for them.
abstract class ModelImportContributor
{
	/// Stable id, recorded in manifests beside what it made ("physics.collision").
	public abstract StringView Id { get; }

	/// The kind its parts are in the import's plan (ImportResourceKinds.Register).
	public abstract ImportResourceKind Kind { get; }

	/// Its settings for one import, a reflected object (defaults set), added to the import's
	/// options under its id; null when it has none. The caller's reference.
	public abstract RefCounted CreateSettings();

	/// The parts it would make from `mesh` (`sourceName` its base name in the plan) under
	/// `settings`, their names in the plan, appended; none when its settings make none.
	public abstract void PlanMesh(ModelMesh mesh, StringView sourceName, bool skinned, Object settings, List<String> outParts);

	/// What part `part` (one PlanMesh named for `mesh`) is, a fact each, appended.
	public abstract void DescribePart(ModelMesh mesh, StringView sourceName, Object settings, StringView part,
		List<ImportPartFact> outFacts);

	/// Makes its parts (those the selection keeps) and records each in the manifest.
	public abstract void Import(ModelContribution contribution);
}

/// The contributors registered with model import.
static class ModelImportContributors
{
	/// Owned, in the order registered.
	private static List<ModelImportContributor> sContributors = new .() ~ DeleteContainerAndItems!(_);

	/// Adds `contributor` and TAKES it, replacing (and deleting) one with its id.
	public static void Register(ModelImportContributor contributor)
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
	public static ModelImportContributor Find(StringView id)
	{
		for (let contributor in sContributors)
		{
			if (contributor.Id == id)
				return contributor;
		}
		return null;
	}

	/// The contributor whose parts are of `kind`, or null.
	public static ModelImportContributor ForKind(ImportResourceKind kind)
	{
		for (let contributor in sContributors)
		{
			if (contributor.Kind == kind)
				return contributor;
		}
		return null;
	}

	/// Every contributor, in the order they were registered.
	public static Span<ModelImportContributor> All => sContributors;
}
