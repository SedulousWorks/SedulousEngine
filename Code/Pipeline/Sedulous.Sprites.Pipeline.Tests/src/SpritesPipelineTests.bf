using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Sprites;
using Sedulous.Sprites.Pipeline;
using Sedulous.Sprites.Resource;
using Sedulous.Texture.Pipeline;
using Sedulous.VFS;

namespace Sedulous.Sprites.Pipeline.Tests;

/// A cocos2d sheet brought in with its texture, cooked, and brought in again; a particle system's
/// list and a sheet without its texture refused.
class SpritesPipelineTests
{
	private const String cSheet = """
		<?xml version="1.0" encoding="UTF-8"?>
		<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		<plist version="1.0"><dict><key>frames</key><dict>
		<key>hero_idle_000.png</key><dict><key>frame</key><string>{{2,2},{32,48}}</string>
		<key>offset</key><string>{0,0}</string><key>rotated</key><false/>
		<key>sourceSize</key><string>{32,48}</string></dict>
		<key>hero_idle_001.png</key><dict><key>frame</key><string>{{36,2},{32,48}}</string>
		<key>offset</key><string>{0,0}</string><key>rotated</key><true/>
		<key>sourceSize</key><string>{32,48}</string></dict>
		</dict><key>metadata</key><dict><key>format</key><integer>2</integer>
		<key>size</key><string>{128,64}</string>
		<key>textureFileName</key><string>hero_pages.png</string></dict></dict></plist>
		""";

	private static void Register()
	{
		SpriteResources.RegisterAll();
		TexturePipeline.RegisterAll();
		SpritesPipeline.RegisterAll();
	}

	private static void WriteText(StringView path, StringView text)
	{
		Test.Assert(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok);
	}

	[Test]
	public static void ASheetImportsWithItsTextureCooksItsFramesAndKeepsItsClipsOnReimport()
	{
		Register();
		let root = "scratch_sprite_atlas_import";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		let drop = PathJoin(root, "drop", .. scope .());
		let sources = PathJoin(root, "sources", .. scope .());
		let db = PathJoin(root, "db", .. scope .());
		let outRoot = PathJoin(root, "out", .. scope .());
		CreateDirectory(root);
		StringView[4] folders = .(drop, sources, db, outRoot);
		for (int i < folders.Count)
			Test.Assert(CreateDirectory(folders[i]));
		let plist = PathJoin(drop, "hero.plist", .. scope .());
		WriteText(plist, cSheet);
		WriteText(PathJoin(drop, "hero_pages.png", .. scope .()), "PNG1234");

		let sourcesMount = scope NativeFileSystem(sources);
		let dbMount = scope NativeFileSystem(db);
		SerializerFactory factory = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let database = scope ContentDatabase(dbMount, factory, "asset");
		let group = database.RootGroup;
		let context = scope ImportContext(sourcesMount);
		ImportPaths.ImportLedgerPath(PathJoin(root, ".cache", .. scope .()), context.LedgerPath);
		let importer = scope SpriteAtlasFileImporter();
		Test.Assert(importer.Accepts("plist"));

		let plan = scope ImportPlan();
		importer.DescribeImport(plist, null, null, plan);
		Test.Assert(plan.Find(.Texture, "hero_pages_sheet") != null);

		Instance atlasInstance = null;
		if (importer.Import(plist, context, group, null, null, null) case .Ok(let made))
			atlasInstance = made;
		Test.Assert(atlasInstance != null);
		Test.Assert(atlasInstance.Name == "hero");
		let atlasObject = atlasInstance.ReadObject();
		defer delete atlasObject;
		let atlas = atlasObject as SpriteAtlasAsset;
		Test.Assert(atlas != null);
		Test.Assert(atlas.FileName.Value == "hero.plist");

		let sheetInstance = group.GetInstance("hero_pages_sheet");
		Test.Assert(sheetInstance != null);
		Test.Assert(atlas.Texture.Id == sheetInstance.Id);
		let textureObject = sheetInstance.ReadObject();
		defer delete textureObject;
		let texture = textureObject as TextureAsset;
		Test.Assert(texture != null);
		Test.Assert(texture.FileName.Value == "hero_pages.png");
		Test.Assert(texture.MagFilter == .Nearest);
		Test.Assert(!texture.GenerateMipmaps);

		// The cook reads the frames from the copied list.
		atlas.PixelsPerUnit = 32.0f;
		let idle = new SpriteClip();
		idle.Name.Set("idle");
		idle.Frames.Add(new .("hero_idle_000.png"));
		idle.Frames.Add(new .("hero_idle_001.png"));
		atlas.Clips.Add(idle);
		Test.Assert(atlasInstance.WriteObject(atlas) case .Ok);

		let outMount = scope NativeFileSystem(outRoot);
		let cooked = scope ContentDatabase(outMount, factory, "rasset");
		let output = cooked.RootGroup.CreateInstance("hero", "Sedulous.Sprites.Resource.SpriteAtlasSource");
		Test.Assert(output != null);
		let build = scope AssetBuildContext();
		build.Sources = sourcesMount;
		build.Output = output;
		let builder = scope SpriteAtlasAssetBuilder();
		let warnings = scope List<String>();
		defer { ClearAndDeleteItems!(warnings); }
		builder.Warnings(atlas, warnings);
		Test.Assert(warnings.IsEmpty);
		Test.Assert(builder.Build(atlas, build) case .Ok);
		let productObject = output.ReadObject();
		defer delete productObject;
		let product = productObject as SpriteAtlasSource;
		Test.Assert(product != null);
		Test.Assert(product.Texture.Id == sheetInstance.Id);
		Test.Assert((product.SheetWidth == 128) && (product.SheetHeight == 64));
		Test.Assert(product.PixelsPerUnit == 32.0f);
		Test.Assert((product.Frames.Count == 2) && product.Frames[1].Rotated);
		Test.Assert((product.Clips.Count == 1) && (product.Clips[0].Name == "idle"));

		// Brought in again over itself: the frames come from the file, the clips and scale stay.
		context.OnConflict = .Replace;
		Instance again = null;
		if (importer.Import(plist, context, group, null, null, null) case .Ok(let remade))
			again = remade;
		Test.Assert((again != null) && (again.Id == atlasInstance.Id));
		let keptObject = again.ReadObject();
		defer delete keptObject;
		let kept = keptObject as SpriteAtlasAsset;
		Test.Assert(kept != null);
		Test.Assert((kept.Clips.Count == 1) && (kept.Clips[0].Name == "idle"));
		Test.Assert(kept.PixelsPerUnit == 32.0f);
		Test.Assert(kept.Texture.Id == sheetInstance.Id);

		// A clip of no frames, twice, and no texture: all three said.
		let empty = new SpriteClip();
		empty.Name.Set("idle");
		kept.Clips.Add(empty);
		kept.Texture.SetId(Guid.Empty);
		ClearAndDeleteItems!(warnings);
		builder.Warnings(kept, warnings);
		Test.Assert(warnings.Count == 3);
	}

	[Test]
	public static void AParticleSystemsListOrASheetWithoutItsTextureIsRefused()
	{
		Register();
		let root = "scratch_sprite_atlas_refused";
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		let drop = PathJoin(root, "drop", .. scope .());
		let db = PathJoin(root, "db", .. scope .());
		let src = PathJoin(root, "src", .. scope .());
		CreateDirectory(root);
		StringView[3] folders = .(drop, db, src);
		for (int i < folders.Count)
			Test.Assert(CreateDirectory(folders[i]));
		let particles = PathJoin(drop, "spark.plist", .. scope .());
		WriteText(particles, "<plist><dict><key>maxParticles</key><integer>50</integer></dict></plist>");
		let lonely = PathJoin(drop, "lonely.plist", .. scope .());
		WriteText(lonely, cSheet);

		let dbMount = scope NativeFileSystem(db);
		SerializerFactory factory = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let database = scope ContentDatabase(dbMount, factory, "asset");
		let context = scope ImportContext(scope NativeFileSystem(src));
		let importer = scope SpriteAtlasFileImporter();
		Test.Assert(importer.Import(particles, context, database.RootGroup, null, null, null) case .Err(.NotSupported));
		Test.Assert(importer.Import(lonely, context, database.RootGroup, null, null, null) case .Err(.NotFound));
		Test.Assert(database.RootGroup.Instances.IsEmpty);
	}
}
