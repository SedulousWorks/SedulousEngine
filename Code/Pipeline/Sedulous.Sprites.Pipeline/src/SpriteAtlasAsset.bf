using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.Resource;
using Sedulous.Sprites;
using Sedulous.Sprites.Resource;

namespace Sedulous.Sprites.Pipeline;

/// A sprite atlas. Its file is the cocos2d property list naming the sheet's frames, which the cook
/// reads; what is authored on the asset is the texture the frames lie on, the scale they draw at
/// and the clips that play them. So a reimported list changes the frames and keeps the clips.
[DisplayName("Sprite Atlas")]
[Category("Rendering")]
[Serializable]
class SpriteAtlasAsset : Asset
{
	/// The sheet's texture asset.
	[DisplayName("Texture")]
	public Ref<Sedulous.Texture.Resource.Texture> Texture;
	/// How many of the sheet's pixels make one world unit.
	[DisplayName("Pixels per Unit")]
	public float PixelsPerUnit = 100.0f;
	[DisplayName("Clips")]
	public List<SpriteClip> Clips = new .() ~ DeleteContainerAndItems!(_);
}

/// Cooks an atlas: the frames read from its sheet's property list, with the texture, the scale and
/// the clips the asset carries.
class SpriteAtlasAssetBuilder : IAssetBuilder
{
	public Type AssetType => typeof(SpriteAtlasAsset);
	public Type ProductType => typeof(SpriteAtlasSource);
	/// Its scan reads only the asset, so the cook keeps it while the asset is unchanged.
	public bool ScanReadsOnlyTheAsset => true;

	/// No texture, two clips of one name, or a clip with no frames: each cooks, and each is almost
	/// always a slip.
	public void Warnings(Asset asset, List<String> outWarnings)
	{
		let atlas = (SpriteAtlasAsset)asset;
		if (atlas.Texture.Id == Guid.Empty)
			outWarnings.Add(new .("sprite atlas has no texture"));
		let names = scope HashSet<StringView>();
		for (let clip in atlas.Clips)
		{
			if (!names.Add(clip.Name))
				outWarnings.Add(new $"sprite atlas has two clips named '{clip.Name}'");
			if (clip.Frames.IsEmpty)
				outWarnings.Add(new $"sprite clip '{clip.Name}' has no frames");
		}
	}

	/// The texture is a runtime reference, ordering the cook; the sheet's list is the asset's own
	/// file, read and hashed as such.
	public void ScanDependencies(Asset asset, AssetBuildContext context, AssetDependencies outDeps)
	{
		let atlas = (SpriteAtlasAsset)asset;
		if (atlas.Texture.Id != Guid.Empty)
			outDeps.References.Add(atlas.Texture.Id);
	}

	public Result<void, ErrorCode> Build(Asset asset, AssetBuildContext context)
	{
		if (context.Output == null)
			return .Err(.InvalidArgument);
		let atlas = (SpriteAtlasAsset)asset;
		let cooked = scope SpriteAtlasSource();
		cooked.Texture.SetId(atlas.Texture.Id);
		cooked.PixelsPerUnit = (atlas.PixelsPerUnit > 0.0f) ? atlas.PixelsPerUnit : 100.0f;
		for (let clip in atlas.Clips)
		{
			let copy = new SpriteClip();
			copy.CopyFrom(clip);
			cooked.Clips.Add(copy);
		}
		if (!atlas.FileName.IsEmpty)
		{
			let text = scope String();
			if (AssetSource.ReadText(context, atlas.FileName.Value, text) case .Err(let readError))
			{
				GlobalLog(.Error, "Sprites: the sprite atlas's sheet '{}' is missing", atlas.FileName.Value);
				return .Err(readError);
			}
			let sheet = scope CocosSpriteSheet();
			if (sheet.Read(text) case .Err(let sheetError))
			{
				GlobalLog(.Error, "Sprites: the sprite atlas's sheet '{}' is not a sprite sheet this engine reads", atlas.FileName.Value);
				return .Err(sheetError);
			}
			cooked.SheetWidth = sheet.Width;
			cooked.SheetHeight = sheet.Height;
			Swap!(cooked.Frames, sheet.Frames);
		}
		return context.Output.WriteObject(cooked);
	}
}

/// Registration for the sprite authoring types.
[SerializableRegistry]
static class SpritesPipeline
{
}
