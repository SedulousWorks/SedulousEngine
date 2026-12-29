using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.Scene;
using Sedulous.Sprites;
using Sedulous.Sprites.Resource;
using Sedulous.Texture.Resource;

namespace Sedulous.Engine.Render.Tests;

/// A sprite drawing a frame of an atlas, the pivot a sprite stands on, a sprite saved before
/// the atlas reading as the centred texture it was, the roll that turns a sprite about its
/// facing, and the blend, a distortion among its settings.
class SpriteAtlasExtractTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-5f;

	[Test]
	public static void ASpriteDrawsItsAtlasFrameStandingOnItsPivot()
	{
		// The sheet's texture with no device: extraction only passes its view along. The sheet's
		// size is left to the texture; a 32 by 48 picture trimmed to 20 by 30, stored turned.
		let sheetView = TextureViewHandle(7, (1 << 24) | 1);
		let sheetSampler = SamplerHandle(9, (1 << 24) | 1);
		let sheet = scope Texture();
		sheet.Adopt(null, .Invalid, sheetView, sheetSampler, 128, 64, .RGBA8Unorm);
		let source = scope SpriteAtlasSource();
		source.PixelsPerUnit = 16.0f;
		source.Frames.Add(new .("idle_0.png", 36, 2, 20, 30, .(1.0f, -4.0f), 32, 48, true));
		let atlas = scope SpriteAtlas();
		atlas.Adopt(source);
		atlas.SetTexture(sheet);

		let scene = scope Scene("world");
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let hero = scene.CreateEntity("Hero");
		let sprite = sprites.Add(hero);
		sprite.Atlas.SetDirect(atlas);
		sprite.Frame.Set("idle_0.png");
		sprite.Pivot = .(0.5f, 0.0f);
		scene.UpdateTransforms();

		{
			let snapshot = scope ExtractedScene();
			RenderExtract.ExtractSpritesInto(scene, snapshot, 1);
			Test.Assert(snapshot.Size == 1);
			let data = (SpriteRenderData)snapshot.Items[0];
			Test.Assert(data.Texture == sheetView);
			Test.Assert(data.Sampler == sheetSampler, "the sheet's own sampling");
			Test.Assert(Near(data.Size.X, 20.0f / 16.0f) && Near(data.Size.Y, 30.0f / 16.0f));
			Test.Assert(Near(data.Offset.X, 1.0f / 16.0f) && Near(data.Offset.Y, 20.0f / 16.0f));
			Test.Assert(Near(data.UvRect.X, 36.0f / 128.0f) && Near(data.UvRect.Y, 2.0f / 64.0f));
			Test.Assert(Near(data.UvRect.Z, 30.0f / 128.0f) && Near(data.UvRect.W, 20.0f / 64.0f));
			Test.Assert(data.UvRotated);
		}

		// A frame the atlas does not have draws nothing, as an unset texture does.
		sprites.Edit(hero).Frame.Set("missing");
		{
			let snapshot = scope ExtractedScene();
			RenderExtract.ExtractSpritesInto(scene, snapshot, 1);
			Test.Assert(snapshot.Size == 0);
		}
	}

	[Test]
	public static void AWholeTextureStandsOnItsPivotToo()
	{
		let scene = scope Scene("world");
		let sprite = scene.AddSystem<SpriteComponentManager>().Add(scene.CreateEntity("Sign"));
		sprite.Texture = TextureViewHandle(1, (1 << 24) | 1);
		sprite.Size = .(2.0f, 4.0f);
		sprite.Pivot = .(0.0f, 0.0f);
		scene.UpdateTransforms();

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSpritesInto(scene, snapshot, 1);
		Test.Assert(snapshot.Size == 1);
		let data = (SpriteRenderData)snapshot.Items[0];
		Test.Assert(Near(data.Size.X, 2.0f) && Near(data.Size.Y, 4.0f));
		Test.Assert(Near(data.Offset.X, 1.0f) && Near(data.Offset.Y, 2.0f));
		Test.Assert(!data.UvRotated);
		Test.Assert(!data.Sampler.IsValid, "a raw view has no asset to say how it samples");
	}

	/// A version 1 sprite record has no atlas, frame or pivot: it loads through the manager and
	/// reads as the centred texture it was, consuming nothing past its fields.
	[Test]
	public static void AVersionOneSpriteRecordReadsAsACentredTexture()
	{
		let textureId = Guid(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11);
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("sprite"), 1);
			var texture = textureId;
			var size = Float2(2.0f, 3.0f);
			var uvRect = Float4(0.0f, 0.0f, 0.5f, 0.5f);
			var tint = Color(1.0f, 1.0f, 1.0f, 1.0f);
			uint32 orientation = 2;
			bool additive = true;
			bool visible = true;
			SerializeValue(writer, "texture", ref texture);
			writer.Key("size");
			Sedulous.Core.Serialization.Serialize(writer, ref size);
			writer.Key("uvRect");
			Sedulous.Core.Serialization.Serialize(writer, ref uvRect);
			writer.Key("tint");
			Sedulous.Core.Serialization.Serialize(writer, ref tint);
			SerializeValue(writer, "orientation", ref orientation);
			SerializeValue(writer, "additive", ref additive);
			SerializeValue(writer, "visible", ref visible);
			EndVersionedPayload(writer);
			uint32 trailing = 77;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let entity = scene.CreateEntity("Sign");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		sprites.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "a version 1 record loads");
		let sprite = sprites.Get(entity);
		Test.Assert(sprite.TextureAsset.Id == textureId);
		Test.Assert(sprite.Orientation == .WorldAligned);
		Test.Assert(sprite.Blend == .Additive, "the old switch reads into the blend");
		Test.Assert(sprite.Atlas.Id == Guid());
		Test.Assert(sprite.Frame.IsEmpty);
		Test.Assert(Near(sprite.Pivot.X, 0.5f) && Near(sprite.Pivot.Y, 0.5f));
		Test.Assert(trailing == 77, "nothing past the version 1 fields was consumed");
		Test.Assert(!sprite.PostTonemap);
	}

	/// A version 2 sprite record has no PostTonemap: it reads as drawn before the tone map,
	/// consuming nothing past its fields.
	[Test]
	public static void AVersionTwoSpriteRecordReadsAsDrawnBeforeTheToneMap()
	{
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("sprite"), 2);
			var texture = Guid();
			var size = Float2(2.0f, 3.0f);
			var uvRect = Float4(0.0f, 0.0f, 1.0f, 1.0f);
			var tint = Color(1.0f, 1.0f, 1.0f, 1.0f);
			uint32 orientation = 0;
			bool additive = false;
			bool visible = true;
			var atlas = Guid();
			let frame = scope String("idle_1.png");
			var pivot = Float2(0.5f, 0.0f);
			SerializeValue(writer, "texture", ref texture);
			writer.Key("size");
			Sedulous.Core.Serialization.Serialize(writer, ref size);
			writer.Key("uvRect");
			Sedulous.Core.Serialization.Serialize(writer, ref uvRect);
			writer.Key("tint");
			Sedulous.Core.Serialization.Serialize(writer, ref tint);
			SerializeValue(writer, "orientation", ref orientation);
			SerializeValue(writer, "additive", ref additive);
			SerializeValue(writer, "visible", ref visible);
			SerializeValue(writer, "atlas", ref atlas);
			Sedulous.Core.Serialization.Serialize(writer, "frame", frame);
			SerializeValue(writer, "pivot", ref pivot);
			EndVersionedPayload(writer);
			uint32 trailing = 77;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let entity = scene.CreateEntity("Sign");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		sprites.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "a version 2 record loads");
		let sprite = sprites.Get(entity);
		Test.Assert(sprite.Frame == "idle_1.png");
		Test.Assert(!sprite.PostTonemap);
		Test.Assert(trailing == 77, "nothing past the version 2 fields was consumed");
	}

	/// A roll reaches the draw beside the sprite's orientation, and leaves its culling radius as
	/// it was: a turn about the quad's centre stays inside the circle its diagonal draws.
	[Test]
	public static void ARollReachesTheDrawWithTheSpritesOrientation()
	{
		let scene = scope Scene("world");
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let entity = scene.CreateEntity("Spark");
		let sprite = sprites.Add(entity);
		sprite.Texture = TextureViewHandle(1, (1 << 24) | 1);
		sprite.Size = .(2.0f, 1.0f);
		scene.UpdateTransforms();

		float unturnedRadius = 0.0f;
		{
			let snapshot = scope ExtractedScene();
			RenderExtract.ExtractSpritesInto(scene, snapshot, 1);
			Test.Assert(snapshot.Size == 1);
			let data = (SpriteRenderData)snapshot.Items[0];
			Test.Assert(data.Roll == 0.0f);
			unturnedRadius = data.WorldRadius;
		}

		sprites.Edit(entity).Roll = 0.75f;
		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSpritesInto(scene, snapshot, 1);
		Test.Assert(snapshot.Size == 1);
		let data = (SpriteRenderData)snapshot.Items[0];
		Test.Assert(Near(data.Roll, 0.75f));
		Test.Assert(data.Orientation == (uint32)SpriteOrientation.CameraFacing);
		Test.Assert(Near(data.WorldRadius, unturnedRadius));
	}

	/// A version 3 sprite record has no roll: it reads unturned, consuming nothing past its
	/// fields.
	[Test]
	public static void AVersionThreeSpriteRecordReadsUnturned()
	{
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("sprite"), 3);
			var texture = Guid();
			var size = Float2(2.0f, 3.0f);
			var uvRect = Float4(0.0f, 0.0f, 1.0f, 1.0f);
			var tint = Color(1.0f, 1.0f, 1.0f, 1.0f);
			uint32 orientation = 0;
			bool additive = false;
			bool visible = true;
			var atlas = Guid();
			let frame = scope String("idle_1.png");
			var pivot = Float2(0.5f, 0.0f);
			bool postTonemap = true;
			SerializeValue(writer, "texture", ref texture);
			writer.Key("size");
			Sedulous.Core.Serialization.Serialize(writer, ref size);
			writer.Key("uvRect");
			Sedulous.Core.Serialization.Serialize(writer, ref uvRect);
			writer.Key("tint");
			Sedulous.Core.Serialization.Serialize(writer, ref tint);
			SerializeValue(writer, "orientation", ref orientation);
			SerializeValue(writer, "additive", ref additive);
			SerializeValue(writer, "visible", ref visible);
			SerializeValue(writer, "atlas", ref atlas);
			Sedulous.Core.Serialization.Serialize(writer, "frame", frame);
			SerializeValue(writer, "pivot", ref pivot);
			SerializeValue(writer, "postTonemap", ref postTonemap);
			EndVersionedPayload(writer);
			uint32 trailing = 77;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let entity = scene.CreateEntity("Sign");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		sprites.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "a version 3 record loads");
		let sprite = sprites.Get(entity);
		Test.Assert(sprite.PostTonemap);
		Test.Assert(sprite.Roll == 0.0f);
		Test.Assert(trailing == 77, "nothing past the version 3 fields was consumed");
	}

	/// The current version saves the roll and reads it back.
	[Test]
	public static void TheCurrentVersionKeepsTheRoll()
	{
		let stream = scope MemoryStream();
		{
			let scene = scope Scene();
			let sprites = scene.AddSystem<SpriteComponentManager>();
			let entity = scene.CreateEntity("Spark");
			sprites.Add(entity).Roll = -0.5f;
			let writer = scope BinarySerializer(stream, .Write);
			sprites.WriteComponent(writer, entity);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let entity = scene.CreateEntity("Spark");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		sprites.ReadComponent(reader, entity);
		Test.Assert(reader.IsOk);
		Test.Assert(Near(sprites.Get(entity).Roll, -0.5f));
	}

	/// A version 4 sprite record has an additive switch rather than a blend: the switch reads into
	/// the blend, the roll is kept, the distortion settings take their defaults, and nothing past
	/// its fields is consumed.
	[Test]
	public static void AVersionFourSpritesAdditiveSwitchReadsIntoItsBlend()
	{
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("sprite"), 4);
			var texture = Guid();
			var size = Float2(2.0f, 3.0f);
			var uvRect = Float4(0.0f, 0.0f, 1.0f, 1.0f);
			var tint = Color(1.0f, 1.0f, 1.0f, 1.0f);
			uint32 orientation = 0;
			bool additive = true;
			bool visible = true;
			var atlas = Guid();
			let frame = scope String();
			var pivot = Float2(0.5f, 0.5f);
			bool postTonemap = false;
			float roll = 0.5f;
			SerializeValue(writer, "texture", ref texture);
			writer.Key("size");
			Sedulous.Core.Serialization.Serialize(writer, ref size);
			writer.Key("uvRect");
			Sedulous.Core.Serialization.Serialize(writer, ref uvRect);
			writer.Key("tint");
			Sedulous.Core.Serialization.Serialize(writer, ref tint);
			SerializeValue(writer, "orientation", ref orientation);
			SerializeValue(writer, "additive", ref additive);
			SerializeValue(writer, "visible", ref visible);
			SerializeValue(writer, "atlas", ref atlas);
			Sedulous.Core.Serialization.Serialize(writer, "frame", frame);
			SerializeValue(writer, "pivot", ref pivot);
			SerializeValue(writer, "postTonemap", ref postTonemap);
			SerializeValue(writer, "roll", ref roll);
			EndVersionedPayload(writer);
			uint32 trailing = 77;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let entity = scene.CreateEntity("Glow");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		sprites.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "a version 4 record loads");
		let sprite = sprites.Get(entity);
		Test.Assert(sprite.Blend == .Additive);
		Test.Assert(Near(sprite.Roll, 0.5f));
		Test.Assert(sprite.DistortionShape == .Texture);
		Test.Assert(Near(sprite.DistortionStrength, 0.1f));
		Test.Assert(trailing == 77, "nothing past the version 4 fields was consumed");
	}

	/// The current version saves the blend and every distortion setting and reads them back.
	[Test]
	public static void TheCurrentVersionKeepsTheDistortionSettings()
	{
		let stream = scope MemoryStream();
		{
			let scene = scope Scene();
			let sprites = scene.AddSystem<SpriteComponentManager>();
			let entity = scene.CreateEntity("Wave");
			let wave = sprites.Add(entity);
			wave.Blend = .Distortion;
			wave.DistortionShape = .Swirl;
			wave.DistortionStrength = -0.4f;
			wave.DistortionScroll = .(0.1f, 0.2f);
			wave.DistortionRadius = 0.7f;
			wave.DistortionWidth = 0.05f;
			let writer = scope BinarySerializer(stream, .Write);
			sprites.WriteComponent(writer, entity);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let entity = scene.CreateEntity("Wave");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		sprites.ReadComponent(reader, entity);
		Test.Assert(reader.IsOk);
		let read = sprites.Get(entity);
		Test.Assert(read.Blend == .Distortion);
		Test.Assert(read.DistortionShape == .Swirl);
		Test.Assert(Near(read.DistortionStrength, -0.4f));
		Test.Assert(Near(read.DistortionScroll.X, 0.1f) && Near(read.DistortionScroll.Y, 0.2f));
		Test.Assert(Near(read.DistortionRadius, 0.7f));
		Test.Assert(Near(read.DistortionWidth, 0.05f));
	}

	/// A distorting sprite draws in the Distortion category with its settings, whatever its post
	/// tone map switch says, since it draws no colour.
	[Test]
	public static void ADistortingSpriteDrawsInTheDistortionCategoryWithItsSettings()
	{
		let scene = scope Scene("world");
		let sprite = scene.AddSystem<SpriteComponentManager>().Add(scene.CreateEntity("Haze"));
		sprite.Texture = TextureViewHandle(1, (1 << 24) | 1);
		sprite.PostTonemap = true;
		sprite.Blend = .Distortion;
		sprite.DistortionShape = .Ring;
		sprite.DistortionStrength = 0.3f;
		sprite.DistortionScroll = .(0.5f, -0.25f);
		sprite.DistortionRadius = 0.6f;
		sprite.DistortionWidth = 0.1f;
		scene.UpdateTransforms();

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSpritesInto(scene, snapshot, 1);
		Test.Assert(snapshot.Size == 1);
		let data = (SpriteRenderData)snapshot.Items[0];
		Test.Assert(data.Category == RenderCategories.Distortion);
		Test.Assert(!data.Additive);
		Test.Assert(data.Distortion.Shape == .Ring);
		Test.Assert(Near(data.Distortion.Strength, 0.3f));
		Test.Assert(Near(data.Distortion.Scroll.X, 0.5f) && Near(data.Distortion.Scroll.Y, -0.25f));
		Test.Assert(Near(data.Distortion.Radius, 0.6f));
		Test.Assert(Near(data.Distortion.Width, 0.1f));
	}

	/// A ring or a swirl needs no picture and is drawn without one; an offset map with no picture
	/// has nothing to read and is left out, as a coloured sprite without one is.
	[Test]
	public static void OnlyAnOffsetMapDistortionNeedsAPicture()
	{
		let scene = scope Scene("world");
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let ring = sprites.Add(scene.CreateEntity("Ring"));
		ring.Blend = .Distortion;
		ring.DistortionShape = .Ring;
		let map = sprites.Add(scene.CreateEntity("Map"));
		map.Blend = .Distortion;
		map.DistortionShape = .Texture;
		scene.UpdateTransforms();

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSpritesInto(scene, snapshot, 1);
		Test.Assert(snapshot.Size == 1);
		let data = (SpriteRenderData)snapshot.Items[0];
		Test.Assert(data.Distortion.Shape == .Ring);
		Test.Assert(!data.Texture.IsValid);
	}
}
