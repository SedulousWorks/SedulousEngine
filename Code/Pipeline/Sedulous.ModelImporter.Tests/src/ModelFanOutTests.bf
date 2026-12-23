using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Materials.Pipeline;
using Sedulous.Model;
using Sedulous.Texture.Pipeline;

namespace Sedulous.ModelImporter.Tests;

/// Dropping a model file: what lands in the project.
class ModelFanOutTests
{
	[Test]
	public static void TheImporterClaimsTheModelExtensions()
	{
		let importer = scope ModelFileImporter();
		Test.Assert(importer.Accepts("glb"));
		Test.Assert(importer.Accepts("gltf"));
		Test.Assert(importer.Accepts("fbx"));
		Test.Assert(importer.Accepts("obj"));
		Test.Assert(!importer.Accepts("png"));
	}

	/// Everything inside the file becomes its own asset in a subgroup named after the file,
	/// and the manifest records what they are and how the hierarchy arranges them.
	[Test]
	public static void EverythingInTheModelFansOutIntoItsOwnSubgroup()
	{
		let fixture = scope ImportFixture("scratch_model_fanout");
		let dropped = scope String();
		fixture.WriteDroppedFile("character.glb", "not read: the model arrives prepared",
			dropped);

		let prepared = scope LoadedModel();
		ModelFixture.Character(prepared.Model);

		let importer = scope ModelFileImporter();
		let imported = importer.Import(dropped, fixture.Context, fixture.RootGroup, null,
			prepared, null);
		Test.Assert(imported case .Ok);
		let instance = imported.Value;
		Test.Assert(instance.TypeName == "Sedulous.ModelImporter.ModelManifestAsset");

		let group = fixture.RootGroup.GetGroup("character");
		Test.Assert(group != null);

		let manifest = ImportFixture.ReadManifest(instance);
		Test.Assert(manifest != null);
		defer delete manifest;

		Test.Assert(manifest.Manifest.MeshGuid.Count == 2);
		Test.Assert(manifest.Manifest.MaterialGuid.Count == 1);
		Test.Assert(manifest.Manifest.SkeletonGuid != Guid.Empty);
		Test.Assert(manifest.Manifest.AnimationGuid.Count == 1);
		Test.Assert(manifest.Manifest.NodeParent.Count == 4);
		// The skinned mesh is flagged as one, and the prop beside it is not.
		Test.Assert(manifest.Manifest.MeshSkinned[0]);
		Test.Assert(!manifest.Manifest.MeshSkinned[1]);

		// The provenance copy lands in the sources tree under the dropped file's own name, in the
		// model's own folder (its group's).
		let copied = scope String();
		fixture.SubPath("Sources/character/character.glb", copied);
		Test.Assert(FileExists(copied));
	}

	/// The asset takes the image's FILE STEM, not the name authored inside the model: the
	/// fixture's image is named after something it is not, which is the shape that once
	/// produced an asset matching neither its file nor its contents.
	[Test]
	public static void ATextureIsNamedAfterItsFileAndRecordsItsProvenance()
	{
		let fixture = scope ImportFixture("scratch_model_texture_names");
		let dropped = scope String();
		fixture.WriteDroppedFile("character.glb", "x", dropped);

		let prepared = scope LoadedModel();
		ModelFixture.Character(prepared.Model);

		let importer = scope ModelFileImporter();
		let imported = importer.Import(dropped, fixture.Context, fixture.RootGroup, null,
			prepared, null);
		Test.Assert(imported case .Ok);

		let group = imported.Value.OwningGroup;
		Test.Assert(group.GetInstance("authored_name_lies") == null);
		let texture = group.GetInstance("Texture");
		Test.Assert(texture != null);

		let object = texture.ReadObject();
		Test.Assert(object != null);
		let asset = Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as TextureAsset;
		Test.Assert(asset != null);
		defer delete asset;
		Test.Assert(asset.SourceHint == "textures/Texture.png");
		Test.Assert(asset.EmbeddedWidth == 2);
		Test.Assert(asset.EmbeddedHeight == 2);
	}

	/// Re-dropping the SAME file with the group intact REUSES every instance: the identities
	/// survive, so placed references and generated prefabs keep working, and nothing
	/// duplicates itself under a numbered name.
	[Test]
	public static void ReImportingReusesTheInstancesItAlreadyCreated()
	{
		let fixture = scope ImportFixture("scratch_model_reimport");
		let dropped = scope String();
		fixture.WriteDroppedFile("character.glb", "x", dropped);

		let importer = scope ModelFileImporter();

		let first = scope LoadedModel();
		ModelFixture.Character(first.Model);
		let firstImport = importer.Import(dropped, fixture.Context, fixture.RootGroup, null,
			first, null);
		Test.Assert(firstImport case .Ok);

		let group = fixture.RootGroup.GetGroup("character");
		Test.Assert(group != null);
		let before = scope Dictionary<String, Guid>();
		defer { for (let name in before.Keys) delete name; }
		for (let instance in group.Instances)
			before[new String(instance.Name)] = instance.Id;
		Test.Assert(before.Count >= 3);

		let second = scope LoadedModel();
		ModelFixture.Character(second.Model);
		let secondImport = importer.Import(dropped, fixture.Context, fixture.RootGroup, null,
			second, null);
		Test.Assert(secondImport case .Ok);
		Test.Assert(secondImport.Value.Id == firstImport.Value.Id);

		let after = fixture.RootGroup.GetGroup("character");
		Test.Assert(after.Instances.Count == before.Count); // nothing duplicated
		for (let instance in after.Instances)
		{
			Test.Assert(before.TryGetValue(scope String(instance.Name), let id));
			Test.Assert(id == instance.Id); // the same identity, not a fresh one
		}
	}

	/// A kit of two parts, and the same file re-exported with one of them gone.
	const String cKitTwoParts = """
		{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0,1]}],
		"nodes":[{"name":"Gem","mesh":0},{"name":"Rock","mesh":1}],
		"meshes":[{"name":"Gem","primitives":[{"attributes":{"POSITION":0},"material":0}]},
		{"name":"Rock","primitives":[{"attributes":{"POSITION":0},"material":1}]}],
		"materials":[{"name":"Shiny","pbrMetallicRoughness":{"baseColorFactor":[0.1,0.5,0.7,1]}},
		{"name":"Stone","pbrMetallicRoughness":{"baseColorFactor":[0.4,0.4,0.4,1]}}],
		"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
		"bufferViews":[{"buffer":0,"byteLength":36}],
		"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}]}
		""";
	const String cKitOnePart = """
		{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
		"nodes":[{"name":"Gem","mesh":0}],
		"meshes":[{"name":"Gem","primitives":[{"attributes":{"POSITION":0},"material":0}]}],
		"materials":[{"name":"Shiny","pbrMetallicRoughness":{"baseColorFactor":[0.1,0.5,0.7,1]}}],
		"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
		"bufferViews":[{"buffer":0,"byteLength":36}],
		"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}]}
		""";

	/// Imports Kit.gltf as `document`, over whatever an earlier import of it left.
	private static Instance ImportKit(ImportFixture fixture, StringView document)
	{
		let dropped = scope String();
		fixture.WriteDroppedFile("Kit.gltf", document, dropped);
		let imported = scope ModelFileImporter().Import(dropped, fixture.Context, fixture.RootGroup, null, null, null);
		Test.Assert(imported case .Ok);
		return imported.Value;
	}

	/// A re-import reuses what it makes again, by name, so identities survive; what the earlier
	/// import made and this one does not (a part the file dropped, its material) is removed, where
	/// it once stayed in the source database and went on cooking. What someone else put in the
	/// model's folder stays, and so does what was moved out of it. A manifest from before imports recorded what they made gives what it
	/// lists instead.
	[Test]
	public static void ReImportingAChangedFileRemovesWhatItNoLongerHas()
	{
		for (let olderManifest in bool[2](false, true))
		{
			let fixture = scope ImportFixture(olderManifest ? "scratch_model_reimport_stale_old" : "scratch_model_reimport_stale");
			let first = ImportKit(fixture, cKitTwoParts);
			let manifest = ImportFixture.ReadManifest(first);
			Test.Assert(manifest != null);
			defer delete manifest;
			Test.Assert(manifest.Manifest.MeshGuid.Count == 2);
			Test.Assert(manifest.Manifest.MaterialGuid.Count == 2);
			let gem = manifest.Manifest.MeshGuid[0];
			let rock = manifest.Manifest.MeshGuid[1];
			let shiny = manifest.Manifest.MaterialGuid[0];
			let stone = manifest.Manifest.MaterialGuid[1];
			Test.Assert(manifest.Imported.Count >= 4, scope $"{manifest.Imported.Count} recorded");
			if (olderManifest)
			{
				manifest.Imported.Clear();
				Test.Assert(first.WriteObject(manifest) case .Ok);
			}
			let notes = first.OwningGroup.CreateInstance("Notes", "Sedulous.Materials.Pipeline.MaterialAsset");
			Test.Assert(notes != null);
			let notesId = notes.Id;
			let firstId = first.Id;
			// The dropped part's mesh, moved out of the model's folder: no longer the import's to
			// remove.
			Test.Assert(fixture.Db.MoveInstance(rock, fixture.RootGroup) case .Ok);

			let second = ImportKit(fixture, cKitOnePart);
			Test.Assert(second.Id == firstId, "the manifest keeps its identity");
			Test.Assert(fixture.Db.GetInstance(gem) != null);
			Test.Assert(fixture.Db.GetInstance(shiny) != null);
			Test.Assert(fixture.Db.GetInstance(stone) == null, "the dropped part's material is gone");
			Test.Assert(fixture.Db.GetInstance(rock) != null, "its mesh, moved out of the model's folder, stays");
			Test.Assert(fixture.Db.GetInstance(notesId) != null, "what someone else put there stays");
		}
	}

	/// The one-part kit with its material recoloured.
	const String cKitRecoloured = """
		{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
		"nodes":[{"name":"Gem","mesh":0}],
		"meshes":[{"name":"Gem","primitives":[{"attributes":{"POSITION":0},"material":0}]}],
		"materials":[{"name":"Shiny","pbrMetallicRoughness":{"baseColorFactor":[1,0,0,1]}}],
		"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
		"bufferViews":[{"buffer":0,"byteLength":36}],
		"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}]}
		""";

	private static MaterialAsset ReadMaterialAsset(ImportFixture fixture, Guid id)
	{
		let instance = fixture.Db.GetInstance(id);
		Test.Assert(instance != null);
		let object = instance.ReadObject();
		Test.Assert(object != null);
		let asset = Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as MaterialAsset;
		Test.Assert(asset != null);
		return asset;
	}

	private static uint64 UniformsHash(MaterialAsset asset) =>
		HashBytes(asset.Source.UniformDefaults.Ptr, asset.Source.UniformDefaults.Count);

	/// Clears what the manifest recorded of the materials it wrote, as a manifest from before the
	/// record has none.
	private static void ForgetWritten(Instance model)
	{
		let manifest = ImportFixture.ReadManifest(model);
		Test.Assert(manifest != null);
		defer delete manifest;
		manifest.MaterialWritten.Clear();
		Test.Assert(model.WriteObject(manifest) case .Ok);
	}

	/// A material the user changed after the import (its shader, its values) is kept by a
	/// re-import, where it was reset to the import's; one left as the import wrote it takes what
	/// the file says now. A manifest from before imports recorded what they wrote keeps a material
	/// whose shader someone chose.
	[Test]
	public static void AReImportKeepsAMaterialChangedSinceAndRefreshesOneThatWasNot()
	{
		for (let olderManifest in bool[2](false, true))
		{
			let fixture = scope ImportFixture(olderManifest ? "scratch_model_reimport_material_old" : "scratch_model_reimport_material");
			let model = ImportKit(fixture, cKitOnePart);
			let manifest = ImportFixture.ReadManifest(model);
			Test.Assert(manifest != null);
			defer delete manifest;
			Test.Assert(manifest.Manifest.MaterialGuid.Count == 1);
			Test.Assert(manifest.MaterialWritten.Count == 1);
			Test.Assert(manifest.MaterialWritten[0] != 0);
			let shiny = manifest.Manifest.MaterialGuid[0];
			let imported = ReadMaterialAsset(fixture, shiny);
			defer delete imported;
			let importedShader = scope String(imported.Source.ShaderName);
			Test.Assert(importedShader != "unlit");
			let before = UniformsHash(imported);
			if (olderManifest)
				ForgetWritten(model);

			// Left as written, it follows the file: the second import's colour reaches it.
			Test.Assert(ImportKit(fixture, cKitRecoloured).Id == model.Id);
			let refreshed = ReadMaterialAsset(fixture, shiny);
			defer delete refreshed;
			Test.Assert(refreshed.Source.ShaderName == importedShader);
			let recoloured = UniformsHash(refreshed);
			Test.Assert(recoloured != before, "the file's new colour reaches a material left as written");

			// Changed by the user: a shader of their choosing. A re-import keeps it, values and all.
			refreshed.Source.ShaderName.Set("unlit");
			Test.Assert(fixture.Db.GetInstance(shiny).WriteObject(refreshed) case .Ok);
			if (olderManifest)
				ForgetWritten(model);
			ImportKit(fixture, cKitOnePart);
			let kept = ReadMaterialAsset(fixture, shiny);
			defer delete kept;
			Test.Assert(kept.Source.ShaderName == "unlit", "a shader the user chose stays");
			Test.Assert(UniformsHash(kept) == recoloured, "and so do its values");

			// The kept material's record carries forward, so a later re-import still sees the change.
			if (!olderManifest)
			{
				let after = ImportFixture.ReadManifest(model);
				Test.Assert(after != null);
				defer delete after;
				Test.Assert(after.MaterialWritten.Count == 1);
				Test.Assert(after.MaterialWritten[0] != 0);
				ImportKit(fixture, cKitRecoloured);
				let still = ReadMaterialAsset(fixture, shiny);
				defer delete still;
				Test.Assert(still.Source.ShaderName == "unlit");
			}
		}
	}

	/// A model whose material is named like the model itself (the platformer kit's Gem_Blue.gltf
	/// has a material "Gem_Blue"): the material takes a suffix, and the manifest keeps the file's
	/// name and its own instance, rather than being written into the material's.
	[Test]
	public static void AMaterialNamedLikeTheModelLeavesTheManifestItsOwnInstance()
	{
		let fixture = scope ImportFixture("scratch_gltf_samename");
		let dropped = scope String();
		fixture.WriteDroppedFile("Gem.gltf", """
			{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
			"nodes":[{"name":"Gem","mesh":0}],
			"meshes":[{"name":"Gem","primitives":[{"attributes":{"POSITION":0},"material":0}]}],
			"materials":[{"name":"Gem","pbrMetallicRoughness":{"baseColorFactor":[0.1,0.5,0.7,1]}}],
			"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
			"bufferViews":[{"buffer":0,"byteLength":36}],
			"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}]}
			""", dropped);

		let importer = scope ModelFileImporter();
		let imported = importer.Import(dropped, fixture.Context, fixture.RootGroup, null, null,
			null);
		Test.Assert(imported case .Ok);
		let instance = imported.Value;
		Test.Assert(instance.Name == "Gem");
		Test.Assert(instance.TypeName == "Sedulous.ModelImporter.ModelManifestAsset");

		let manifest = ImportFixture.ReadManifest(instance);
		Test.Assert(manifest != null);
		defer delete manifest;
		Test.Assert(manifest.Manifest.MaterialGuid.Count == 1);

		// The material is its own instance, a MaterialAsset under a suffixed name.
		let material = fixture.Db.GetInstance(manifest.Manifest.MaterialGuid[0]);
		Test.Assert(material != null);
		Test.Assert(material !== instance);
		Test.Assert(material.Name == "Gem.2");
		Test.Assert(material.TypeName == "Sedulous.Materials.Pipeline.MaterialAsset");
	}

	/// The database holds names case aside ("Skeleton" and "skeleton" are one file on some file
	/// systems), so a part named like the model in another case takes a suffix as one named alike
	/// does: a file named Skeleton with an unnamed skin gave its skeleton "skeleton", and the
	/// manifest's "Skeleton" was then refused, failing the import. Imported again, each part keeps
	/// its instance.
	[Test]
	public static void APartNamedLikeTheModelInAnotherCaseLeavesTheManifestItsOwnName()
	{
		let fixture = scope ImportFixture("scratch_gltf_casename");
		let importer = scope ModelFileImporter();

		// A skinned model whose file is named like its unnamed skin's skeleton, in another case.
		let dropped = scope String();
		fixture.WriteDroppedFile("Skeleton.glb", "not read: the model arrives prepared", dropped);
		let first = scope LoadedModel();
		ModelFixture.Character(first.Model);
		first.Model.Skins[0].Name.Clear();
		let imported = importer.Import(dropped, fixture.Context, fixture.RootGroup, null, first, null);
		Test.Assert(imported case .Ok);
		let model = imported.Value;
		Test.Assert(model.Name == "Skeleton");
		let manifest = ImportFixture.ReadManifest(model);
		Test.Assert(manifest != null);
		defer delete manifest;
		let skeleton = fixture.Db.GetInstance(manifest.Manifest.SkeletonGuid);
		Test.Assert(skeleton != null);
		Test.Assert(skeleton.Name == "skeleton.2");

		// A material named like the model in another case takes a suffix the same way, and so does
		// a mesh whose name the model's folder already holds in another case, from before (a mesh
		// too: one held in another case is another entry's, whatever its type).
		let stray = fixture.RootGroup.CreateGroup("Gem").CreateInstance("SHARD", "Sedulous.Geometry.Pipeline.StaticMeshAsset");
		Test.Assert(stray != null);
		let gemFile = scope String();
		fixture.WriteDroppedFile("Gem.gltf", """
			{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
			"nodes":[{"name":"Gem","mesh":0}],
			"meshes":[{"name":"Shard","primitives":[{"attributes":{"POSITION":0},"material":0}]}],
			"materials":[{"name":"gem","pbrMetallicRoughness":{"baseColorFactor":[0.1,0.5,0.7,1]}}],
			"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
			"bufferViews":[{"buffer":0,"byteLength":36}],
			"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}]}
			""", gemFile);
		let gemImported = importer.Import(gemFile, fixture.Context, fixture.RootGroup, null, null, null);
		Test.Assert(gemImported case .Ok);
		let gem = gemImported.Value;
		Test.Assert(gem.Name == "Gem");
		let gemManifest = ImportFixture.ReadManifest(gem);
		Test.Assert(gemManifest != null);
		defer delete gemManifest;
		Test.Assert(gemManifest.Manifest.MaterialGuid.Count == 1);
		let material = fixture.Db.GetInstance(gemManifest.Manifest.MaterialGuid[0]);
		Test.Assert(material != null);
		Test.Assert(material.Name == "gem.2");
		Test.Assert(gemManifest.Manifest.MeshGuid.Count == 1);
		let mesh = fixture.Db.GetInstance(gemManifest.Manifest.MeshGuid[0]);
		Test.Assert(mesh != null);
		Test.Assert(mesh.Name == "Shard.2");
		Test.Assert(mesh !== stray);

		// A model whose own name its folder holds in another case, a manifest left from before:
		// the new manifest takes the next free name and leaves that one as it was.
		let held = fixture.RootGroup.CreateGroup("Lamp").CreateInstance("LAMP", "Sedulous.ModelImporter.ModelManifestAsset");
		Test.Assert(held != null);
		let lampFile = scope String();
		fixture.WriteDroppedFile("Lamp.gltf", """
			{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
			"nodes":[{"name":"Lamp","mesh":0}],
			"meshes":[{"name":"Shade","primitives":[{"attributes":{"POSITION":0}}]}],
			"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
			"bufferViews":[{"buffer":0,"byteLength":36}],
			"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}]}
			""", lampFile);
		let lampImported = importer.Import(lampFile, fixture.Context, fixture.RootGroup, null, null, null);
		Test.Assert(lampImported case .Ok);
		Test.Assert(lampImported.Value !== held);
		Test.Assert(lampImported.Value.Name == "Lamp.2");
		Test.Assert(held.Name == "LAMP");

		// Imported again, each part keeps its instance.
		let second = scope LoadedModel();
		ModelFixture.Character(second.Model);
		second.Model.Skins[0].Name.Clear();
		let again = importer.Import(dropped, fixture.Context, fixture.RootGroup, null, second, null);
		Test.Assert(again case .Ok);
		Test.Assert(again.Value.Id == model.Id);
		let againManifest = ImportFixture.ReadManifest(again.Value);
		Test.Assert(againManifest != null);
		defer delete againManifest;
		Test.Assert(againManifest.Manifest.SkeletonGuid == manifest.Manifest.SkeletonGuid);
	}
}
