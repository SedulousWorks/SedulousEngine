using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Materials;
using Sedulous.Materials.Pipeline;
using Sedulous.Materials.Resource;
using Sedulous.Model;
using Sedulous.Model.Resource;
using Sedulous.Pipeline.Importer;

namespace Sedulous.ModelImporter;

/// Fanning a model's materials out as material assets.
///
/// EVERY authored texture is wired into the material's own source rather than only the albedo,
/// so a material picked straight out of the browser renders fully textured instead of only
/// looking right when a model spawns it.
static class ModelImportMaterials
{
	private const String cAssetType = "Sedulous.Materials.Pipeline.MaterialAsset";

	/// `before` is the manifest an earlier import of the model wrote, null for a first import: a
	/// material the user has changed since it wrote it is kept rather than written over.
	public static void Import(Model model, Group group, List<Guid> textureGuids,
		Dictionary<uint64, Guid> alphaCopies, ModelManifestAsset manifestAsset, ModelManifestAsset before,
		StringView fileName, List<String> claimed, List<DeferredImportWrite> deferredWrites, ImportOptions options)
	{
		let manifest = manifestAsset.Manifest;
		let written = manifestAsset.MaterialWritten;
		int kept = 0;
		let bakedPacked = scope Dictionary<uint64, Guid>();

		let materials = model.Materials;
		for (int i < materials.Length)
		{
			let material = materials[i];
			let materialName = scope String();
			ImportedNames.ForAsset(material.Name, "mat", i, materialName);

			if (!options.SelectionEnabled(.Material, materialName))
			{
				// Deselected, but the slots still HOLD: a submesh names its material by index,
				// and dropping the entry would point every later mesh at the wrong one.
				manifest.MaterialGuid.Add(.Empty);
				manifest.MaterialAlbedo.Add(.Empty);
				written.Add(0);
				continue;
			}

			// On the built-in its shading model names, every texture it reads wired in; FBX's
			// separate metal and rough maps baked into one packed texture asset here, once a pair.
			let asset = scope MaterialAsset();
			ModelMaterialBuild.Build(model, material, materialName, textureGuids,
				scope (roughIndex, metalIndex) => ModelImportTextures.GetOrBakePacked(model, group, bakedPacked, roughIndex, metalIndex,
					claimed, deferredWrites), asset);

			// An alpha tested material reads the copy of its base colour that keeps its own
			// cutoff's coverage, where the texture's asset keeps another's or none
			// (ModelImportTextures.Import).
			let albedoIndex = material.BaseColorTextureIndex;
			var albedo = ((albedoIndex >= 0) && (albedoIndex < textureGuids.Count)) ? textureGuids[albedoIndex] : Guid.Empty;
			if ((albedoIndex >= 0) && (ModelTextureClassify.BaseColorAlphaUse(material) == .Tested)
				&& alphaCopies.TryGetValue(ModelTextureClassify.AlphaCopyKey(albedoIndex, ModelTextureClassify.AlphaCutoffStep(material.AlphaCutoff)), let copy))
			{
				for (int slot < asset.Source.TextureSlots.Count)
				{
					if (asset.Source.TextureSlots[slot] == "AlbedoMap")
						asset.Source.TextureIds[slot] = copy;
				}
				albedo = copy;
			}

			let instance = ClaimedInstances.Claim(group,
				options.SelectionName(.Material, materialName), cAssetType, claimed);
			uint64 recorded = 0;
			if ((instance != null) && ChangedSinceImport(instance, asset, before, out recorded))
			{
				kept++;
				manifest.MaterialGuid.Add(instance.Id);
				manifest.MaterialAlbedo.Add(albedo);
				written.Add(recorded);
				continue;
			}
			if ((instance == null) || (instance.WriteObject(asset) case .Err))
			{
				manifest.MaterialGuid.Add(.Empty);
				manifest.MaterialAlbedo.Add(.Empty);
				written.Add(0);
				continue;
			}
			manifest.MaterialGuid.Add(instance.Id);
			manifest.MaterialAlbedo.Add(albedo);
			written.Add(FileHash(instance));
		}
		if (kept > 0)
			Sedulous.Core.Logging.GlobalLog(.Information, "Import: '{}': kept {} material(s) changed since the last import", fileName, kept);
	}

	/// Whether a material an earlier import wrote has been changed since, which a re-import keeps:
	/// its file no longer matches the hash that import recorded for it. A manifest from before the
	/// record has none, and then a shader other than the one this import chooses is the change: a
	/// model file names no shader, so only someone choosing one put it there. `recorded` is what
	/// to carry forward for a kept material.
	private static bool ChangedSinceImport(Instance instance, MaterialAsset imported, ModelManifestAsset before,
		out uint64 recorded)
	{
		recorded = 0;
		if ((before == null) || !instance.StatEnvelope(?))
			return false; // new to this import: nothing of the user's to keep
		let guids = before.Manifest.MaterialGuid;
		for (int i < guids.Count)
		{
			if ((guids[i] != instance.Id) || (i >= before.MaterialWritten.Count) || (before.MaterialWritten[i] == 0))
				continue;
			recorded = before.MaterialWritten[i];
			return FileHash(instance) != recorded;
		}
		let object = instance.ReadObject();
		defer { if (object != null) delete object; }
		let current = object as MaterialAsset;
		if (current == null)
			return false;
		return (current.Source.ShaderId != imported.Source.ShaderId)
			|| (current.Source.ShaderName != imported.Source.ShaderName);
	}

	/// A hash of an instance's file as it is on disk, zero when it has none.
	private static uint64 FileHash(Instance instance)
	{
		let envelope = instance.OpenEnvelope();
		if (envelope == null)
			return 0;
		defer delete envelope;
		let chunk = scope uint8[16 * 1024]*;
		var hash = HashBytes(null, 0);
		while (true)
		{
			let read = envelope.Read(.(chunk, 16 * 1024));
			if (read <= 0)
				break;
			hash = HashBytes(chunk, read, hash);
		}
		return hash;
	}
}
