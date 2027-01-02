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

/// A sprite atlas holds the sheet itself: the texture its frames lie on, the frames, the scale they
/// draw at and the clips that play them, in the engine's own format. An importer fills the frames
/// from a foreign sheet (the asset's file names it); a reimport replaces them and keeps the rest.
/// The cook reads the asset alone, except for an atlas saved before atlases held their frames,
/// whose frames it reads from that file in memory.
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
	/// Every frame, in order. Not a row of the property page, which would list hundreds;
	/// sprite_atlas_read reports them. Appended: an atlas saved before reads with none.
	[Hidden, Appended]
	public SpriteFrameList Frames = new .() ~ delete _;
	/// The sheet's size in pixels; nought when not known, the texture's then.
	[DisplayName("Sheet Width"), Appended]
	public int32 SheetWidth;
	[DisplayName("Sheet Height"), Appended]
	public int32 SheetHeight;

	/// False for an atlas saved before atlases held their frames: it names a file and has none.
	public bool HasOwnFrames => !Frames.Items.IsEmpty || FileName.IsEmpty;

	/// Takes a sheet's frames and size, keeping everything else.
	public void TakeSheet(PropertyListSpriteSheet sheet)
	{
		ClearAndDeleteItems!(Frames.Items);
		Swap!(Frames.Items, sheet.Frames);
		SheetWidth = sheet.Width;
		SheetHeight = sheet.Height;
	}
}

/// Cooks an atlas from the asset alone: its frames, texture, scale and clips. It reads no file, so a
/// sheet made in the editor cooks as an imported one does. The one exception is an atlas saved
/// before atlases held their frames, whose frames are read from the file it names, in memory: a
/// cook never writes a source.
class SpriteAtlasAssetBuilder : IAssetBuilder
{
	public Type AssetType => typeof(SpriteAtlasAsset);
	public Type ProductType => typeof(SpriteAtlasSource);
	/// Its scan reads only the asset, so the cook keeps it while the asset is unchanged.
	public bool ScanReadsOnlyTheAsset => true;

	/// No texture, two clips of one name, a clip with no frames, or a clip naming a frame the sheet
	/// lacks: each cooks, and each is almost always a slip.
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

		// An atlas whose frames are still in its file is checked once it holds them.
		if (!atlas.HasOwnFrames)
			return;
		let frames = scope HashSet<StringView>();
		for (let frame in atlas.Frames.Items)
			frames.Add(frame.Name);
		for (let clip in atlas.Clips)
		{
			for (let frame in clip.Frames)
			{
				if (!frames.Contains(frame))
				{
					outWarnings.Add(new $"sprite clip '{clip.Name}' names frame '{frame}', which the sheet lacks");
					break;
				}
			}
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
		cooked.SheetWidth = atlas.SheetWidth;
		cooked.SheetHeight = atlas.SheetHeight;
		for (let frame in atlas.Frames.Items)
		{
			let copy = new SpriteFrame();
			copy.CopyFrom(frame);
			cooked.Frames.Add(copy);
		}
		if (!atlas.HasOwnFrames)
		{
			let sheet = scope PropertyListSpriteSheet();
			if (ReadSheet(atlas, context, sheet) case .Err(let sheetError))
				return .Err(sheetError);
			cooked.SheetWidth = sheet.Width;
			cooked.SheetHeight = sheet.Height;
			Swap!(cooked.Frames, sheet.Frames);
		}
		return context.Output.WriteObject(cooked);
	}

	/// The sheet the file an atlas names holds, read through the build's sources into `outSheet`.
	public static Result<void, ErrorCode> ReadSheet(SpriteAtlasAsset atlas, AssetBuildContext context, PropertyListSpriteSheet outSheet)
	{
		let text = scope String();
		if (AssetSource.ReadText(context, atlas.FileName.Value, text) case .Err(let readError))
		{
			GlobalLog(.Error, "Sprites: the sprite atlas's sheet '{}' is missing", atlas.FileName.Value);
			return .Err(readError);
		}
		if (outSheet.Read(text) case .Err(let sheetError))
		{
			GlobalLog(.Error, "Sprites: the sprite atlas's sheet '{}' is not a sprite sheet this engine reads", atlas.FileName.Value);
			return .Err(sheetError);
		}
		return .Ok;
	}
}

/// Registration for the sprite authoring types.
[SerializableRegistry]
static class SpritesPipeline
{
}
