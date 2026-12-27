using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Resource;
using Sedulous.Sprites;
using Sedulous.Texture.Resource;

namespace Sedulous.Sprites.Resource;

/// The cooked atlas: the sheet's texture by reference, its size and scale, its frames and its
/// clips.
[Serializable]
class SpriteAtlasSource
{
	public Ref<Sedulous.Texture.Resource.Texture> Texture;
	/// Nought when unknown, which the atlas then takes from its texture.
	public int32 SheetWidth;
	public int32 SheetHeight;
	public float PixelsPerUnit = 100.0f;
	public List<SpriteFrame> Frames = new .() ~ DeleteContainerAndItems!(_);
	public List<SpriteClip> Clips = new .() ~ DeleteContainerAndItems!(_);
}

/// A sheet's texture with its named frames and clips, as a sprite draws and an animator plays
/// them.
class SpriteAtlas
{
	private Ref<Sedulous.Texture.Resource.Texture> mTexture;
	private int32 mSheetWidth;
	private int32 mSheetHeight;
	private float mPixelsPerUnit = 100.0f;
	private List<SpriteFrame> mFrames = new .() ~ DeleteContainerAndItems!(_);
	private List<SpriteClip> mClips = new .() ~ DeleteContainerAndItems!(_);
	/// Keys borrowed from the frames' and clips' names.
	private Dictionary<StringView, SpriteFrame> mFrameIndex = new .() ~ delete _;
	private Dictionary<StringView, SpriteClip> mClipIndex = new .() ~ delete _;

	/// Takes the source's frames and clips, and its texture reference unbound.
	public void Adopt(SpriteAtlasSource source)
	{
		mTexture = .(source.Texture.Id);
		mSheetWidth = source.SheetWidth;
		mSheetHeight = source.SheetHeight;
		mPixelsPerUnit = (source.PixelsPerUnit > 0.0f) ? source.PixelsPerUnit : 100.0f;
		mFrameIndex.Clear();
		mClipIndex.Clear();
		Swap!(mFrames, source.Frames);
		Swap!(mClips, source.Clips);
		ClearAndDeleteItems!(source.Frames);
		ClearAndDeleteItems!(source.Clips);
		for (let frame in mFrames)
			mFrameIndex.TryAdd(frame.Name, frame);
		for (let clip in mClips)
			mClipIndex.TryAdd(clip.Name, clip);
	}

	/// Binds the sheet's texture through the manager.
	public void Bind(ResourceManager manager) => mTexture.Bind(manager);

	/// Points the sheet at a texture made in code, which wins over the binding.
	public void SetTexture(Sedulous.Texture.Resource.Texture texture) => mTexture.SetDirect(texture);

	/// Null until the sheet's texture has loaded.
	public Sedulous.Texture.Resource.Texture Texture => mTexture.Get;
	public Guid TextureId => mTexture.Id;

	public float PixelsPerUnit => mPixelsPerUnit;

	/// As cooked, else the texture's, else nought while it loads.
	public int32 SheetWidth
	{
		get
		{
			if (mSheetWidth > 0)
				return mSheetWidth;
			let texture = mTexture.Get;
			return (texture != null) ? (int32)texture.Width : 0;
		}
	}

	public int32 SheetHeight
	{
		get
		{
			if (mSheetHeight > 0)
				return mSheetHeight;
			let texture = mTexture.Get;
			return (texture != null) ? (int32)texture.Height : 0;
		}
	}

	public Span<SpriteFrame> Frames => mFrames;
	public Span<SpriteClip> Clips => mClips;

	/// Null for a name the sheet does not have; the first of a repeated name.
	public SpriteFrame FindFrame(StringView name) => mFrameIndex.TryGetValue(name, let frame) ? frame : null;
	public SpriteClip FindClip(StringView name) => mClipIndex.TryGetValue(name, let clip) ? clip : null;
}

/// Builds a cooked atlas, binding its sheet's texture through the manager. Synchronous only: the
/// bind records the atlas to texture edge, which belongs to the manager's thread.
class SpriteAtlasFactory : IResourceFactory
{
	public uint64 ProductTypeId => ResourceManager.ProductTypeIdOf<SpriteAtlas>();
	public Type CookedType => typeof(SpriteAtlasSource);

	public Object Create(ResourceManager manager, Instance instance)
	{
		let stored = instance.ReadObject();
		if (stored == null)
			return null;
		defer delete stored;
		let source = stored as SpriteAtlasSource;
		if (source == null)
			return null;
		let atlas = new SpriteAtlas();
		atlas.Adopt(source);
		atlas.Bind(manager);
		return atlas;
	}
}

/// Registration for the sprite atlas resource.
[SerializableRegistry]
static class SpriteResources
{
	/// This library's resource module: its type registration and the factory the engine
	/// composition creates from.
	public static ResourceModule Module => sModule ?? (sModule = new .("sprites", () => RegisterAll(), new .(
		.ByDefault<SpriteAtlas, SpriteAtlasSource, SpriteAtlasFactory>())));
	private static ResourceModule sModule ~ delete _;
}
