using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Model.Resource;
using Sedulous.Physics.Pipeline;
using Sedulous.Pipeline.Importer;
using Sedulous.Xml;
using Sedulous.Xml.Serialization;

namespace Sedulous.ModelImporter.Tests;

/// Physics' collision shapes in a model import, a contributor's part: its settings beside the
/// model's, its parts in the plan, and its shapes recorded in the manifest. Registered for a test
/// and taken out after it, so the other tests import with no contributor.
class ModelCollisionImportTests
{
	private static StringView FactOf(List<ImportPartFact> facts, StringView label)
	{
		for (let fact in facts)
		{
			if (fact.Label == label)
				return fact.Value;
		}
		return default;
	}

	/// A static mesh gets a shape, a skinned one none, because a shape cooked from the bind pose
	/// is wrong the moment anything animates. With physics gone, a reimport keeps the shapes the
	/// model has and the settings that made them, for when it is back.
	[Test]
	public static void PhysicsCollisionIsAContributorsSettingsPartsAndShapesKeptWhileItIsGone()
	{
		PhysicsModelContributors.Register();
		defer PhysicsModelContributors.Unregister();
		let fixture = scope ImportFixture("scratch_model_collision");
		let dropped = scope String();
		fixture.WriteDroppedFile("character.glb", "x", dropped);
		let importer = scope ModelFileImporter();

		let options = importer.CreateOptions();
		defer delete options;
		// Its settings sit beside the model's own, under its id, found by label as the model's are.
		Test.Assert(options.Added(PhysicsModelContributors.cId) != null);
		Test.Assert(options.GetSettings(.. scope .()).Count == 11);
		Test.Assert(options.FindSetting("Generate collision", ?));
		let generate = options.FindBoolSetting("GenerateCollision");
		let convex = options.FindBoolSetting("CollisionConvex");
		Test.Assert((generate != null) && (convex != null));
		Test.Assert(!*generate, "opt in");
		*generate = true;
		*convex = true;

		// Its parts in the plan, under its registered kind, with what each is: one, for the static
		// mesh.
		Test.Assert(ImportResourceKinds.Find(PhysicsModelContributors.cId, let collision));
		Test.Assert(collision.Label == "Collision");
		let prepared = scope LoadedModel();
		ModelFixture.Character(prepared.Model);
		let plan = scope ImportPlan();
		importer.DescribeImport(dropped, options, prepared, plan);
		ImportPlanEntry shape = null;
		int shapes = 0;
		for (let entry in plan.Entries)
		{
			if (entry.Kind == collision)
			{
				shape = entry;
				shapes++;
			}
		}
		Test.Assert(shapes == 1);
		Test.Assert(shape.SourceName.EndsWith(".collision"));
		let facts = scope List<ImportPartFact>();
		defer { ClearAndDeleteItems!(facts); }
		importer.DescribePart(dropped, options, prepared, shape, facts);
		Test.Assert(FactOf(facts, "Shape") == "Convex hull");
		Test.Assert(!FactOf(facts, "Triangles").IsEmpty);

		// The import makes a shape for the static mesh, recorded under the contributor's id.
		let imported = importer.Import(dropped, fixture.Context, fixture.RootGroup, options, prepared, null);
		Test.Assert(imported case .Ok);
		let manifest = ImportFixture.ReadManifest(imported.Value);
		Test.Assert(manifest != null);
		defer delete manifest;
		let source = manifest.Manifest;
		Test.Assert(source.ExtraCount == 1);
		Test.Assert(source.ExtraContributor[0] == PhysicsModelContributors.cId);
		let mesh = source.ExtraMesh[0];
		Test.Assert(!source.MeshSkinned[mesh]);
		let instance = fixture.Db.GetInstance(source.ExtraGuid[0]);
		Test.Assert(instance != null);
		let object = instance.ReadObject();
		defer delete object;
		let asset = object as CollisionShapeAsset;
		Test.Assert(asset != null);
		Test.Assert(asset.SourceMesh == source.MeshGuid[mesh]);
		Test.Assert(asset.Cook == .ConvexHull);
		let recorded = options.SettingsText(.. scope .());
		Test.Assert(recorded.Contains("GenerateCollision=true\n"), recorded);

		// Physics gone (a project that turned it off): no setting, no part, and a reimport keeps
		// the shapes the model has and the settings that made them.
		PhysicsModelContributors.Unregister();
		let without = importer.CreateOptions();
		defer delete without;
		without.ReadSettingsText(recorded);
		Test.Assert(!without.FindSetting("Generate collision", ?));
		Test.Assert(without.SettingsText(.. scope .()).Contains("GenerateCollision=true\n"));
		let again = scope LoadedModel();
		ModelFixture.Character(again.Model);
		let plain = scope ImportPlan();
		importer.DescribeImport(dropped, without, again, plain);
		for (let entry in plain.Entries)
			Test.Assert((uint8)entry.Kind < (uint8)ImportResourceKind.FirstRegistered);
		let reimported = importer.Import(dropped, fixture.Context, fixture.RootGroup, without, again, null);
		Test.Assert(reimported case .Ok);
		let kept = ImportFixture.ReadManifest(reimported.Value);
		Test.Assert(kept != null);
		defer delete kept;
		Test.Assert(kept.Manifest.ExtraCount == 1);
		Test.Assert(kept.Manifest.ExtraContributor[0] == PhysicsModelContributors.cId);
		Test.Assert(kept.Manifest.ExtraGuid[0] == source.ExtraGuid[0]);
		Test.Assert(kept.Manifest.MeshGuid[kept.Manifest.ExtraMesh[0]] == source.MeshGuid[mesh]);
	}

	/// A manifest from before version 4 had its collision shapes in a list beside its meshes; they
	/// read as the collision contributor's records (a nil one is no shape).
	[Test]
	public static void AManifestFromBeforeVersion4ReadsItsCollisionShapesAsTheContributorsRecords()
	{
		let shapeId = Guid(0x5a1f0c2e, 0, 0x4000, 0x80, 0, 0, 0, 0, 0, 0, 0xc1);
		let record = scope ModelManifestSource();
		record.MeshGuid.Add(shapeId); // the old list is written as this one, its ids taken for the shapes'
		record.MeshGuid.Add(.());
		record.MeshSkinned.Add(false);
		record.MeshSkinned.Add(false);
		record.MeshMaterial.Add(-1);
		record.MeshMaterial.Add(-1);
		let text = scope String();
		{
			let writer = scope XmlSerializer();
			Serialize(writer, (ISerializable)record);
			writer.GetOutput(text);
		}

		// The same text as version 3 wrote it: its collision list where the field stood.
		let start = text.IndexOf("<array name=\"meshGuid\"");
		Test.Assert(start >= 0, text);
		let end = text.IndexOf("</array>", start) + "</array>".Length;
		let shapes = scope String(text, start, end - start);
		shapes.Replace("meshGuid", "collisionGuid");
		let older = scope String(text);
		let slot = older.IndexOf("<array name=\"meshMaterialSlot\"");
		Test.Assert(slot >= 0, text);
		older.Insert(slot, shapes);
		let versioned = "<u32 name=\"version\">4</u32>";
		Test.Assert(older.Contains(versioned), text);
		older.Replace(versioned, "<u32 name=\"version\">3</u32>");

		let document = scope XmlDocument();
		Test.Assert(document.Parse(older) == .Ok, older);
		let reader = scope XmlSerializer(document);
		let back = scope ModelManifestSource();
		Serialize(reader, (ISerializable)back);
		Test.Assert(reader.IsOk, older);
		Test.Assert(back.ExtraCount == 1, older);
		Test.Assert(back.ExtraContributor[0] == ModelManifestSource.cFormerCollisionContributor);
		Test.Assert(back.ExtraMesh[0] == 0);
		Test.Assert(back.ExtraGuid[0] == shapeId);
		Test.Assert(back.CollisionGuid.IsEmpty);
	}
}
