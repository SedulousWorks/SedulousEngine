using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Resource;
using Sedulous.Sprites;
using Sedulous.Sprites.Resource;
using Sedulous.VFS;

namespace Sedulous.Sprites.Resource.Tests;

/// A cooked atlas written to a database and bound through the manager.
class SpriteAtlasTests
{
	[Test]
	public static void ABoundAtlasFindsItsFramesAndClipsByNameAndNamesItsSheet()
	{
		SpriteResources.RegisterAll();
		let root = "scratch_sprite_atlas_db";
		RemoveDirectoryRecursive(root);
		CreateDirectory(root);
		defer RemoveDirectoryRecursive(root);
		let serializables = scope SerializableRegistry();
		SpriteResources.RegisterAll(serializables);
		let mount = scope NativeFileSystem(root);
		SerializerFactory serializers = new (stream, mode) => new BinarySerializerContext(stream, mode);
		defer delete serializers;

		let sheet = Guid.FromName(Guid.Empty, "hero.png");
		Guid atlasId;
		{
			let db = scope ContentDatabase(mount, serializers, "asset", serializables);
			let instance = db.RootGroup.CreateInstance("hero", "Sedulous.Sprites.Resource.SpriteAtlasSource");
			Test.Assert(instance != null);
			atlasId = instance.Id;

			let source = scope SpriteAtlasSource();
			source.Texture.SetId(sheet);
			source.SheetWidth = 128;
			source.SheetHeight = 64;
			source.PixelsPerUnit = 32.0f;
			source.Frames.Add(new .("idle_0.png", 0, 0, 32, 32, .(0.0f, 0.0f), 32, 32, false));
			source.Frames.Add(new .("idle_1.png", 32, 0, 32, 32, .(0.0f, 0.0f), 32, 32, true));
			let idle = new SpriteClip();
			idle.Name.Set("idle");
			idle.Frames.Add(new .("idle_0.png"));
			idle.Frames.Add(new .("idle_1.png"));
			idle.Loop = false;
			idle.Events.Add(new .(1, "blink"));
			source.Clips.Add(idle);
			Test.Assert(instance.WriteObject(source) case .Ok);
		}

		let db = scope ContentDatabase(mount, serializers, "asset", serializables);
		let factory = scope SpriteAtlasFactory();
		let manager = scope ResourceManager(db);
		manager.AddFactory(factory);

		let atlas = manager.Bind<SpriteAtlas>(atlasId).Get;
		Test.Assert(atlas != null);
		Test.Assert(atlas.TextureId == sheet);
		Test.Assert(atlas.Texture == null, "nothing here makes textures");
		Test.Assert((atlas.SheetWidth == 128) && (atlas.SheetHeight == 64));
		Test.Assert(atlas.PixelsPerUnit == 32.0f);
		Test.Assert((atlas.FindFrame("idle_1.png") != null) && atlas.FindFrame("idle_1.png").Rotated);
		Test.Assert(atlas.FindFrame("missing") == null);
		let clip = atlas.FindClip("idle");
		Test.Assert((clip != null) && !clip.Loop);
		Test.Assert((clip.Events.Count == 1) && (clip.Events[0].Name == "blink"));
		Test.Assert(clip.Frames.Count == 2);
		Test.Assert(atlas.FindClip("walk") == null);
	}
}
