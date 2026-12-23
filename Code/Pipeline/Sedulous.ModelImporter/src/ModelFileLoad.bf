using System;
using Sedulous.Model;
using Sedulous.Model.FBX;
using Sedulous.Model.GLTF;
using Sedulous.Model.IO;

namespace Sedulous.ModelImporter;

/// Loading a model file through every format this library knows.
///
/// The load makes loaders of its own and picks one by the file's extension, never going through
/// the process-wide registry: a loader keeps the file it reads until it goes, so a registered
/// one that a second load (an import's worker beside a preview or another import) reached at the
/// same time would have its data reset or be called after the first load had returned.
static class ModelFileLoad
{
	/// Loads the file, leaving the model's bounds calculated on success.
	public static ModelLoadResult Load(StringView path, Model outModel)
	{
		let gltf = scope GltfLoader();
		let fbx = scope FbxLoader();
		let @extension = ModelLoaderRegistry.GetExtension(path, .. scope .());
		IModelLoader loader = null;
		if (gltf.SupportsExtension(@extension))
			loader = gltf;
		else if (fbx.SupportsExtension(@extension))
			loader = fbx;
		if (loader == null)
			return .UnsupportedFormat;

		let loaded = loader.Load(path, outModel);
		if (loaded == .Ok)
			outModel.CalculateBounds();
		return loaded;
	}
}
