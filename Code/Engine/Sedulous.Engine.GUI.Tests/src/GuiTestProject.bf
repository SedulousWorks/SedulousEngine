using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Fonts.Resource;
using Sedulous.GUI.Resources;
using Sedulous.Resource;
using Sedulous.RHI.Null;
using Sedulous.Sprites;
using Sedulous.Sprites.Resource;
using Sedulous.Texture.Resource;
using Sedulous.VFS;
using Sedulous.VG.Resource;

namespace Sedulous.Engine.GUI.Tests;

/// A content database of cooked GUI assets in a scratch folder, and a resource manager over it
/// with their factories: documents, sheets, vector images, textures (on the Null device), fonts
/// and sprite atlases.
class GuiTestProject
{
	private String mFolder = new .() ~ delete _;
	private NullDevice mDevice;
	private SerializableRegistry mSerializables;
	private SerializerFactory mSerializers;
	private NativeFileSystem mMount;
	private ContentDatabase mDatabase;
	private GuiDocumentFactory mDocuments;
	private GuiStyleSheetFactory mSheets;
	private VectorImageFactory mVectors;
	private TextureFactory mTextures;
	private FontFactory mFonts;
	private SpriteAtlasFactory mAtlases;
	private ResourceManager mResources;

	public ResourceManager Resources => mResources;

	public this(StringView folder)
	{
		mFolder.Set(folder);
		RemoveDirectoryRecursive(mFolder);
		CreateDirectory(mFolder);
		mDevice = new NullDevice();
		mSerializables = new SerializableRegistry();
		GuiResources.RegisterAll(mSerializables);
		VGResources.RegisterAll(mSerializables);
		TextureResources.RegisterAll(mSerializables);
		FontResources.RegisterAll(mSerializables);
		SpriteResources.RegisterAll(mSerializables);
		mMount = new NativeFileSystem(mFolder);
		mSerializers = new (stream, mode) => new BinarySerializerContext(stream, mode);
		mDatabase = new ContentDatabase(mMount, mSerializers, "asset", mSerializables);
		mDocuments = new GuiDocumentFactory();
		mSheets = new GuiStyleSheetFactory();
		mVectors = new VectorImageFactory();
		mTextures = new TextureFactory(mDevice);
		mFonts = new FontFactory();
		mAtlases = new SpriteAtlasFactory();
		mResources = new ResourceManager(mDatabase);
		mResources.AddFactory(mDocuments);
		mResources.AddFactory(mSheets);
		mResources.AddFactory(mVectors);
		mResources.AddFactory(mTextures);
		mResources.AddFactory(mFonts);
		mResources.AddFactory(mAtlases);
	}

	public ~this()
	{
		// The manager first (it releases its products through the factories and the device),
		// then what it read through, the device last.
		delete mResources;
		delete mAtlases;
		delete mFonts;
		delete mTextures;
		delete mVectors;
		delete mSheets;
		delete mDocuments;
		delete mDatabase;
		delete mSerializers;
		delete mMount;
		delete mSerializables;
		delete mDevice;
		RemoveDirectoryRecursive(mFolder);
	}

	public Guid Document(StringView name, StringView markup)
	{
		let instance = mDatabase.RootGroup.CreateInstance(name, "Sedulous.GUI.Resources.GuiDocumentSource");
		let source = scope GuiDocumentSource();
		source.Markup.Set(markup);
		Test.Assert(instance.WriteObject(source) case .Ok);
		return instance.Id;
	}

	public Guid Sheet(StringView name, StringView css)
	{
		let instance = mDatabase.RootGroup.CreateInstance(name, "Sedulous.GUI.Resources.GuiStyleSheetSource");
		RewriteSheet(instance.Id, css);
		return instance.Id;
	}

	/// The sheet cooked again with `css`, and reloaded as the editor's re-cook does.
	public void RewriteSheet(Guid id, StringView css)
	{
		let source = scope GuiStyleSheetSource();
		source.Css.Set(css);
		Test.Assert(mDatabase.GetInstance(id).WriteObject(source) case .Ok);
		mResources.Reload(id);
	}

	public Guid Vector(StringView name, StringView svg)
	{
		let instance = mDatabase.RootGroup.CreateInstance(name, "Sedulous.VG.Resource.VectorImageResource");
		let source = scope VectorImageResource();
		source.Svg.Set(svg);
		Test.Assert(instance.WriteObject(source) case .Ok);
		return instance.Id;
	}

	public Guid Texture(StringView name, uint32 width, uint32 height)
	{
		let instance = mDatabase.RootGroup.CreateInstance(name, "Sedulous.Texture.Resource.RenderTextureResource");
		let record = scope RenderTextureResource();
		record.Width = width;
		record.Height = height;
		Test.Assert(instance.WriteObject(record) case .Ok);
		return instance.Id;
	}

	/// A sprite atlas on `texture`: frames a and b side by side, a trimmed one (10 by 20 cut from a
	/// 32 by 32 frame, centred), a rotated one, and clips walk (a, b, once) and turned (a and the
	/// rotated frame).
	public Guid Atlas(StringView name, Guid texture)
	{
		let instance = mDatabase.RootGroup.CreateInstance(name, "Sedulous.Sprites.Resource.SpriteAtlasSource");
		let source = scope SpriteAtlasSource();
		source.Texture.SetId(texture);
		source.Frames.Add(new SpriteFrame("a", 0, 0, 16, 16, .Zero, 16, 16, false));
		source.Frames.Add(new SpriteFrame("b", 16, 0, 16, 16, .Zero, 16, 16, false));
		source.Frames.Add(new SpriteFrame("trim", 32, 0, 10, 20, .Zero, 32, 32, false));
		source.Frames.Add(new SpriteFrame("turned", 48, 0, 16, 16, .Zero, 16, 16, true));
		let walk = new SpriteClip();
		walk.Name.Set("walk");
		walk.Frames.Add(new .("a"));
		walk.Frames.Add(new .("b"));
		walk.SecondsPerFrame = 0.2f;
		walk.Loop = false;
		source.Clips.Add(walk);
		let turned = new SpriteClip();
		turned.Name.Set("turned");
		turned.Frames.Add(new .("a"));
		turned.Frames.Add(new .("turned"));
		source.Clips.Add(turned);
		Test.Assert(instance.WriteObject(source) case .Ok);
		return instance.Id;
	}

	/// A font asset of family `family`: one 24 pixel coverage bake of an 'A' over a 2x2 atlas,
	/// enough to be bound and chosen.
	public Guid Font(StringView name, StringView family)
	{
		let instance = mDatabase.RootGroup.CreateInstance(name, "Sedulous.Fonts.Resource.FontResource");
		let record = scope FontResource();
		record.Family.Set(family);
		record.Pixels = (uint32)FontResourcePixels.Coverage;
		let pixelHeight = 24.0f;
		record.EntryPixelHeight.Add(pixelHeight);
		record.EntryAscent.Add(19.2f);
		record.EntryDescent.Add(-4.8f);
		record.EntryLineGap.Add(1.0f);
		record.EntryScale.Add(1.0f);
		record.EntryAtlasWidth.Add(2);
		record.EntryAtlasHeight.Add(2);
		record.EntryWhitePixelU.Add(0.25f);
		record.EntryWhitePixelV.Add(0.25f);
		record.EntryDistanceFieldRange.Add(0.0f);
		record.EntryOversampleX.Add(1.0f);
		record.EntryOversampleY.Add(1.0f);
		record.EntryPixelOffset.Add(0);
		record.EntryPixelBytes.Add(4);
		record.GlyphCodepoint.Add((int32)'A');
		record.GlyphIndex.Add(1);
		record.GlyphAdvanceWidth.Add(12.0f);
		record.GlyphLeftSideBearing.Add(0);
		record.GlyphBoundsX.Add(0);
		record.GlyphBoundsY.Add(0);
		record.GlyphBoundsWidth.Add(2);
		record.GlyphBoundsHeight.Add(2);
		record.GlyphHasBitmap.Add(true);
		record.EntryGlyphCount.Add(1);
		record.EntryKerningCount.Add(0);
		record.RegionGlyph.Add(1);
		record.RegionX.Add(0);
		record.RegionY.Add(0);
		record.RegionWidth.Add(2);
		record.RegionHeight.Add(2);
		record.RegionOffsetX.Add(0);
		record.RegionOffsetY.Add(-19.2f);
		record.RegionAdvanceX.Add(12.0f);
		record.EntryRegionCount.Add(1);
		Test.Assert(instance.WriteObject(record) case .Ok);
		uint8[4] pixels = .(0x40, 0x80, 0xC0, 0xFF);
		Test.Assert(instance.WriteData("data", pixels) case .Ok);
		return instance.Id;
	}

	/// `id` as "{guid}".
	public static void Braced(Guid id, String outText)
	{
		outText.Append('{');
		id.ToString(outText);
		outText.Append('}');
	}
}
