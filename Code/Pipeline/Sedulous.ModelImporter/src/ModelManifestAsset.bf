using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Model.Resource;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;

namespace Sedulous.ModelImporter;

/// The source asset an import writes for the model as a whole: the manifest it produced, plus
/// the decisions that produced it.
///
/// The identities inside are SOURCE identities, and the cook writes the manifest through
/// unchanged, so a source identity and its product's are the same one. That is what lets a
/// material written at import already name the textures written beside it.
[DisplayName("Model")]
[Serializable]
class ModelManifestAsset : Asset
{
	/// The manifest the cook writes out verbatim. The file name beside it is the model file
	/// the import read, which is also the seed a re-import starts from.
	public ModelManifestSource Manifest = new .() ~ delete _;

	/// Re-import memory: the review dialog's decisions from the import that wrote this, which
	/// a re-import merges onto the fresh plan instead of asking again.
	public ImportPlan ImportSelection = new .() ~ delete _;

	/// What the import that wrote this made in the model's folder, by identity: its meshes,
	/// materials, textures, skeleton, clips and contributions. A re-import removes what the one
	/// before it made and it no longer does, so parts a changed file dropped do not pile up.
	[Appended]
	public List<Guid> Imported = new .() ~ delete _;

	/// Parallel to the manifest's materials: a hash of each material's file as the import wrote
	/// it, zero for none. A re-import keeps a material whose file no longer matches, which is one
	/// the user has changed since (its shader, its values), and refreshes one that does.
	[Appended]
	public List<uint64> MaterialWritten = new .() ~ delete _;

	/// A .gltf's sidecars, which sit beside it and move with it; a .glb holds its own.
	public override void CompanionFiles(StringView fileOnDisk, List<String> outFiles)
	{
		if (ImportPaths.ExtensionLower(fileOnDisk, .. scope .()) != "gltf")
			return;
		let bytes = scope List<uint8>();
		if (ReadFile(fileOnDisk, bytes) case .Err)
			return;
		GltfSidecars.Uris(StringView((char8*)bytes.Ptr, bytes.Count), outFiles);
	}
}
