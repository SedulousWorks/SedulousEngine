using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Sprites;
using Sedulous.Texture.Pipeline;

namespace Sedulous.Sprites.Pipeline;

/// Imports a sprite sheet's property list as a sprite atlas holding its frames, and the texture the
/// list names (its own stem's .png when it names none) as a sprite texture beside it, named for the
/// texture with "_sheet" after. A re-import replaces the frames and keeps the atlas's clips and
/// scale, and both guids. A property list that is not a sprite sheet (a particle system's) is
/// refused with NotSupported, a sheet whose texture is missing with NotFound.
class SpriteAtlasFileImporter : IFileImporter
{
	private const String cAtlasType = "Sedulous.Sprites.Pipeline.SpriteAtlasAsset";
	private const String cTextureType = "Sedulous.Texture.Pipeline.TextureAsset";

	public StringView Label => "Sprite Atlas";

	public bool Accepts(StringView @extension) => @extension == "plist";

	public StringView AssetTypeName(StringView sourcePath) => cAtlasType;

	/// The atlas, and its texture under the name it takes.
	public void DescribeImport(StringView sourcePath, ImportOptions options, Object prepared, ImportPlan outPlan)
	{
		ImportPaths.SingleAssetPlan(sourcePath, outPlan);
		let named = scope String();
		let text = scope String();
		if (ReadText(sourcePath, text))
		{
			let sheet = scope PropertyListSpriteSheet();
			if (sheet.Read(text) case .Ok)
				named.Set(sheet.TextureFileName);
		}
		let sheetName = SheetName(TexturePath(sourcePath, named, .. scope .()), .. scope .());
		outPlan.Add(new ImportPlanEntry(.Texture, sheetName, sheetName));
	}

	public void StoredSelection(Group group, StringView sourcePath, ImportPlan outPlan)
		=> ImportPaths.SingleAssetStoredSelection(group, sourcePath, cAtlasType, outPlan);

	public Result<Instance, ErrorCode> Import(StringView sourcePath, ImportContext context,
		Group group, ImportOptions options, Object prepared,
		List<DeferredImportWrite> deferredWrites)
	{
		let text = scope String();
		if (!ReadText(sourcePath, text))
			return .Err(.NotFound);
		let sheet = scope PropertyListSpriteSheet();
		if (sheet.Read(text) case .Err(let sheetError))
			return .Err(PropertyListSpriteSheet.IsSpriteSheet(text) ? sheetError : .NotSupported);
		let texturePath = TexturePath(sourcePath, sheet.TextureFileName, .. scope .());
		if (!FileExists(texturePath))
			return .Err(.NotFound);

		// The texture first, so the atlas names it.
		let defaultName = SheetName(texturePath, .. scope .());
		let sheetName = (options != null) ? options.SelectionName(.Texture, defaultName) : (StringView)defaultName;
		let textureNaming = scope ImportOptions();
		textureNaming.Selection.Add(new ImportPlanEntry(.Asset, ImportPaths.StemOf(ImportPaths.FileNameOf(texturePath)), sheetName));
		let textureFile = scope String();
		let textureClaim = ImportPaths.ClaimSingleAsset(context, group, textureNaming, texturePath, cTextureType, textureFile);
		if (textureClaim case .Err(let textureClaimError))
			return .Err(textureClaimError);
		let textureInstance = textureClaim.Value;
		let textureObject = textureInstance.ReadObject();
		defer delete textureObject;
		var texture = textureObject as TextureAsset;
		if (texture == null)
			texture = scope:: TextureAsset();
		let freshTexture = texture.FileName.IsEmpty;
		texture.FileName.Set(textureFile);
		if (freshTexture)
			texture.SetupForSprite();
		if (textureInstance.WriteObject(texture) case .Err(let textureWriteError))
			return .Err(textureWriteError);

		let atlasFile = scope String();
		let atlasClaim = ImportPaths.ClaimSingleAsset(context, group, options, sourcePath, cAtlasType, atlasFile);
		if (atlasClaim case .Err(let atlasClaimError))
			return .Err(atlasClaimError);
		let atlasInstance = atlasClaim.Value;

		// A re-import replaces the frames and keeps what was authored on the atlas: its clips and
		// its scale.
		let atlasObject = atlasInstance.ReadObject();
		defer delete atlasObject;
		var atlas = atlasObject as SpriteAtlasAsset;
		if (atlas == null)
			atlas = scope:: SpriteAtlasAsset();
		atlas.FileName.Set(atlasFile);
		atlas.Texture.SetId(textureInstance.Id);
		atlas.TakeSheet(sheet);
		if (atlasInstance.WriteObject(atlas) case .Err(let atlasWriteError))
			return .Err(atlasWriteError);
		return .Ok(atlasInstance);
	}

	private static bool ReadText(StringView path, String outText)
	{
		let bytes = scope List<uint8>();
		if ((ReadFile(path, bytes) case .Err) || bytes.IsEmpty)
			return false;
		outText.Append(StringView((char8*)bytes.Ptr, bytes.Count));
		return true;
	}

	/// The texture a list names, beside the list; its own stem's .png when it names none.
	private static void TexturePath(StringView sourcePath, StringView named, String outPath)
	{
		let folder = PathParent(sourcePath, .. scope .());
		let file = scope String();
		if (!named.IsEmpty)
			file.Set(named);
		else
			file.AppendF("{}.png", ImportPaths.StemOf(ImportPaths.FileNameOf(sourcePath)));
		if (folder.IsEmpty)
			outPath.Set(file);
		else
			PathJoin(folder, file, outPath);
	}

	private static void SheetName(StringView texturePath, String outName)
		=> outName.AppendF("{}_sheet", ImportPaths.StemOf(ImportPaths.FileNameOf(texturePath)));
}
