using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Model;
using Sedulous.ModelImporter;
using Sedulous.Pipeline.Importer;
using Sedulous.Scene.Pipeline;
using Sedulous.Engine.Physics;

namespace Sedulous.Physics.Pipeline;

/// Physics' settings in a model import: whether each static mesh gets a collision shape, and which
/// kind. The names are the ones the model import's own settings had, so what an import recorded
/// before still applies.
[Reflect(.NonStaticFields | .DefaultConstructor)]
class CollisionImportSettings : RefCounted
{
	/// A collision shape per static mesh, with colliders on the generated prefab.
	[DisplayName("Generate collision"), Description("Cook a collision shape per mesh and add colliders (and a static rigid body) to the generated prefab")]
	public bool GenerateCollision = false;
	/// Hulls, which a dynamic body can use, rather than exact triangle meshes.
	[DisplayName("Convex collision"), Description("Simplified convex hulls (dynamic-capable) instead of exact triangle meshes"), VisibleWhen("GenerateCollision")]
	public bool CollisionConvex = false;
}

/// The import half of physics' part of a model import: a CollisionShapeAsset for each static mesh
/// the selection keeps (a convex hull or the exact triangles, as the settings say), recorded in
/// the model's manifest. A skinned mesh gets none: what it collides as follows the pose, and a
/// shape cooked from the bind pose would be wrong the moment anything animated.
class CollisionImportContributor : ModelImportContributor
{
	private const String cAssetType = "Sedulous.Physics.Pipeline.CollisionShapeAsset";
	private ImportResourceKind mKind;

	public this(ImportResourceKind kind)
	{
		mKind = kind;
	}

	public override StringView Id => PhysicsModelContributors.cId;
	public override ImportResourceKind Kind => mKind;

	public override RefCounted CreateSettings() => new CollisionImportSettings();

	public override void PlanMesh(ModelMesh mesh, StringView sourceName, bool skinned, Object settings, List<String> outParts)
	{
		let collision = settings as CollisionImportSettings;
		if ((collision != null) && collision.GenerateCollision && !skinned)
			outParts.Add(PartName(sourceName, .. new .()));
	}

	public override void DescribePart(ModelMesh mesh, StringView sourceName, Object settings, StringView part,
		List<ImportPartFact> outFacts)
	{
		let collision = settings as CollisionImportSettings;
		outFacts.Add(new ImportPartFact("From the mesh", sourceName));
		outFacts.Add(new ImportPartFact("Shape", ((collision != null) && collision.CollisionConvex) ? "Convex hull" : "Triangle mesh"));
		outFacts.Add(new ImportPartFact("Triangles", ModelFileImporter.Grouped(ModelFileImporter.MeshTriangles(mesh), .. scope .())));
	}

	/// One shape per static mesh the selection keeps, named after the mesh asset (a renamed mesh
	/// renames its shape) unless the selection renamed the shape itself. The plan's key is the
	/// mesh's source name, stable under a rename.
	public override void Import(ModelContribution contribution)
	{
		let collision = contribution.Settings as CollisionImportSettings;
		if ((collision == null) || !collision.GenerateCollision)
			return;
		let options = contribution.Options;
		for (let mesh in contribution.Meshes)
		{
			if (mesh.Skinned)
				continue;
			let key = PartName(mesh.SourceName, .. scope .());
			if (!options.SelectionEnabled(mKind, key))
				continue;
			let name = PartName(mesh.AssetName, .. scope .());
			let renamed = options.SelectionName(mKind, key);
			if (renamed != key)
				name.Set(renamed); // an explicit rename beats the derived name
			let instance = contribution.Claim(name, cAssetType);
			if (instance == null)
				continue;
			let asset = scope CollisionShapeAsset();
			asset.SourceMesh = mesh.Id;
			asset.Cook = collision.CollisionConvex ? .ConvexHull : .TriangleMesh;
			if (instance.WriteObject(asset) case .Err)
				continue;
			contribution.Manifest.AddExtra(PhysicsModelContributors.cId, mesh.Index, instance.Id);
		}
	}

	/// A mesh's shape's name: the mesh's and ".collision", appended.
	private static void PartName(StringView meshName, String outName)
	{
		outName.Append(meshName);
		outName.Append(".collision");
	}
}

/// The scene half: each node drawing a mesh with a shape gets a collider of it, compounding into
/// one static body on the model's root.
class CollisionSceneContributor : ModelSceneContributor
{
	public override StringView Id => PhysicsModelContributors.cId;

	public override void Build(ModelSceneBuild build, Span<ModelMeshExtra> mine)
	{
		let manifest = build.Manifest;
		let colliders = build.Scene.AddSystem<ColliderComponentManager>();
		bool any = false;
		for (int i < Math.Min(manifest.NodeMesh.Count, build.Nodes.Count))
		{
			let mesh = manifest.NodeMesh[i];
			if ((mesh < 0) || (mesh >= manifest.MeshGuid.Count) || manifest.MeshGuid[mesh].IsNil)
				continue;
			for (let extra in mine)
			{
				if ((extra.Mesh == mesh) && !extra.Id.IsNil)
				{
					let collider = colliders.Add(build.Nodes[i]);
					collider.Shape = .Cooked;
					collider.CollisionShape.SetId(extra.Id);
					any = true;
					break;
				}
			}
		}
		if (!any)
			return;
		// A static body on the root, so the child colliders have something to hang off. Its own
		// shape stays a degenerate box; the real geometry comes from the colliders compounding in.
		let body = build.Scene.AddSystem<RigidBodyComponentManager>().Add(build.Root);
		body.Motion = .Static;
		body.Layer = .Static;
		body.HalfExtents = .(0.01f, 0.01f, 0.01f);
	}
}

/// Physics' part of a model import.
static class PhysicsModelContributors
{
	/// The id physics' part of a model import goes by: its kind of part, its settings and its
	/// records in a model's manifest.
	public const String cId = "physics.collision";

	/// Registers physics' part of a model import (idempotent): the collision shapes a model's
	/// static meshes get, their kind of part in the import window, and the colliders and the root's
	/// static body they put on the model's prefab.
	public static void Register()
	{
		let kind = ImportResourceKinds.Register(cId, "Collision", "Collision shape");
		ModelImportContributors.Register(new CollisionImportContributor(kind));
		ModelSceneContributors.Register(new CollisionSceneContributor());
	}

	/// Takes them out again.
	public static void Unregister()
	{
		ModelSceneContributors.Unregister(cId);
		ModelImportContributors.Unregister(cId);
		ImportResourceKinds.Unregister(cId);
	}
}
