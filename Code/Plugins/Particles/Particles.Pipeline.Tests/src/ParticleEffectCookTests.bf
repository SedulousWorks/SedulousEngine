using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.Resource;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.Texture;
using Sedulous.Texture.Resource;
using Sedulous.VFS;
using Sedulous.Xml.Serialization;

namespace Particles.Tests;

/// An AUTHORED effect through the cook and back.
///
/// Authored rather than imported: there is no source file, so what the builder does is clone a
/// graph of polymorphic modules and resolve its soft references, and both halves have to
/// survive for the effect to simulate on the other side.
class ParticleEffectCookTests
{
	private const String cRoot = "scratch_particles_pipeline";
	private const String cEffectType = "Particles.ParticleEffectResource";
	private const String cTextureType = "Sedulous.Texture.Resource.TextureResource";

	private static bool Near(float a, float b, float tolerance = 0.001f) => Abs(a - b) <= tolerance;

	private static void Register()
	{
		ParticlesPipeline.RegisterAll();
		ParticleResources.RegisterAll();
		ParticleModules.RegisterModules();
		TextureResources.RegisterAll();
	}

	[Test]
	public static void AnAuthoredEffectCooksLoadsBackAndSimulates()
	{
		RemoveDirectoryRecursive(cRoot);
		CreateDirectory(cRoot);
		defer { RemoveDirectoryRecursive(cRoot); }

		Register();

		let mount = scope NativeFileSystem(cRoot);
		SerializerFactory serializers = scope (stream, mode) =>
			new BinarySerializerContext(stream, mode);

		Guid id;
		{
			let database = scope ContentDatabase(mount, serializers, "rasset");
			let instance = database.RootGroup.CreateInstance("smoke", cEffectType);
			Test.Assert(instance != null);
			id = instance.Id;

			let asset = scope ParticleEffectAsset();
			let system = asset.Effect.AddSystem(1000, 777);
			system.Name.Set("smoke");
			system.BlendMode = .Alpha;
			system.Emitter.SpawnRate = 40.0f;
			system.AddInitializer<LifetimeInitializer>().Lifetime = .(2.0f, 3.0f);
			system.AddInitializer<SizeInitializer>().Size = .Constant(.(1.0f, 1.0f));
			system.AddBehavior<DragBehavior>().Drag = 0.3f;
			system.AddBehavior<SizeOverLifetimeBehavior>().Size = .Ease(1, 3); // an eased size, both axes

			let builder = scope ParticleEffectAssetBuilder();
			Test.Assert(builder.AssetType == typeof(ParticleEffectAsset));

			let context = scope AssetBuildContext();
			context.Output = instance;
			context.Database = database;
			context.Serializers = serializers;
			Test.Assert(builder.Build(asset, context) case .Ok);
		}

		let database = scope ContentDatabase(mount, serializers, "rasset");
		let manager = scope ResourceManager(database, null);
		let factory = scope ParticleEffectFactory();
		manager.AddFactory(factory);

		let bound = manager.Bind<ParticleEffectResource>(id);
		let resource = bound.Get;
		Test.Assert(resource != null);
		Test.Assert(resource.Effect.SystemCount == 1);

		let system = resource.Effect.GetSystem(0);
		Test.Assert(system != null);
		Test.Assert(system.MaxParticles == 1000);
		Test.Assert(system.Seed == 777);
		Test.Assert(system.BlendMode == .Alpha);
		Test.Assert(Near(system.Emitter.SpawnRate, 40.0f));
		Test.Assert(system.InitializerCount == 2);
		Test.Assert(system.BehaviorCount == 2);

		// And it RUNS: a clone whose modules came back as the wrong types spawns nothing.
		let instance = scope ParticleEffectInstance(resource.Effect);
		instance.Update(0.1f);
		Test.Assert(system.AliveCount > 0);
	}

	/// A system's texture is an edit time PATH, which the build resolves to the cooked
	/// texture's identity, and the factory then binds to a live proxy.
	[Test]
	public static void ATexturePathResolvesToAnIdentityAndBinds()
	{
		RemoveDirectoryRecursive(cRoot);
		CreateDirectory(cRoot);
		defer { RemoveDirectoryRecursive(cRoot); }

		Register();

		let mount = scope NativeFileSystem(cRoot);
		SerializerFactory serializers = scope (stream, mode) =>
			new BinarySerializerContext(stream, mode);

		Guid effectId;
		Guid textureId;
		{
			let database = scope ContentDatabase(mount, serializers, "rasset");

			let textureInstance = database.RootGroup.CreateInstance("smoketex", cTextureType);
			Test.Assert(textureInstance != null);
			textureId = textureInstance.Id;

			let record = scope TextureResource();
			record.Width = 2;
			record.Height = 2;
			record.Format = .RGBA8Unorm;
			Test.Assert(textureInstance.WriteObject(record) case .Ok);
			let pixels = scope uint8[2 * 2 * 4];
			Test.Assert(textureInstance.WriteData("data", pixels) case .Ok);

			let effectInstance = database.RootGroup.CreateInstance("effect", cEffectType);
			Test.Assert(effectInstance != null);
			effectId = effectInstance.Id;

			let asset = scope ParticleEffectAsset();
			let system = asset.Effect.AddSystem(500);
			system.RenderMode = .Billboard;
			system.AddInitializer<LifetimeInitializer>().Lifetime = .(1.0f);
			asset.SetSystemTexturePath(0, "smoketex");

			let context = scope AssetBuildContext();
			context.Output = effectInstance;
			context.Database = database;
			context.Serializers = serializers;
			Test.Assert(scope ParticleEffectAssetBuilder().Build(asset, context) case .Ok);
		}

		// Headless GPU: the null device gives the texture factory a device to build through.
		//
		// DECLARED FIRST so it is freed LAST: the manager's cached products release their GPU
		// objects THROUGH this device when they go.
		let device = scope NullDevice();
		let database = scope ContentDatabase(mount, serializers, "rasset");
		let manager = scope ResourceManager(database, null);
		let effects = scope ParticleEffectFactory();
		let textures = scope TextureFactory(device);
		manager.AddFactory(effects);
		manager.AddFactory(textures);

		let bound = manager.Bind<ParticleEffectResource>(effectId);
		let resource = bound.Get;
		Test.Assert(resource != null);

		// The path became the texture's cooked identity during the build...
		Test.Assert(resource.Effect.GetSystem(0).TextureRef.Id == textureId);
		// ...and the factory bound the system's reference, which follows the texture's reloads.
		let texture = resource.Effect.GetSystem(0).TextureRef.Get;
		Test.Assert(texture != null);
		Test.Assert(texture.GpuTexture.IsValid);
	}

	/// Its builder's version moved with the product's (each system its sub-emitters), which is what
	/// cooks the old products again: the recipe folds the version in.
	[Test]
	public static void TheBuildersVersionMovedWithTheProducts()
	{
		Test.Assert(scope ParticleEffectAssetBuilder().Version == 15);
		Test.Assert(ParticleEffectResource.DataVersion == 11);
		Test.Assert(ParticleEffectAsset.DataVersion == 10);
	}

	// A fixture beside this project's sources, found up from where the tests run.
	private static bool Fixture(StringView name, String outText)
	{
		var dir = GetCurrentDirectory(.. scope .());
		for (int i < 8)
		{
			for (let under in StringView[2]("Code/Plugins/Particles/Particles.Pipeline.Tests", "Plugins/Particles/Particles.Pipeline.Tests"))
			{
				let file = PathJoin(PathJoin(dir, under, .. scope .()), name, .. scope .());
				if (FileExists(file))
					return System.IO.File.ReadAllText(file, outText) case .Ok;
			}
			let parent = PathParent(dir, .. scope .());
			if (parent == dir)
				break;
			dir.Set(parent);
		}
		return false;
	}

	// The fixture read through an instance's envelope as an editor reads an authored one, its guid
	// the instance's (OWNED by the caller), or null with the reason.
	private static ParticleEffectAsset ReadFixture(StringView name, String outReason)
	{
		let text = scope String();
		Test.Assert(Fixture(name, text), scope String(name));
		RemoveDirectoryRecursive("scratch_pfx_v0_db");
		CreateDirectory("scratch_pfx_v0_db");
		defer { RemoveDirectoryRecursive("scratch_pfx_v0_db"); }
		let mount = scope NativeFileSystem("scratch_pfx_v0_db");
		SerializerFactory serializers = scope (stream, mode) => new XmlSerializerContext(stream, mode);
		let database = scope ContentDatabase(mount, serializers, "xasset");
		let instance = database.RootGroup.CreateInstance("Sparkle", typeof(ParticleEffectAsset).GetFullName(.. scope .()));
		Test.Assert(instance != null);
		// The fixture's own id is another's: the instance's in its place.
		text.Replace("c0314b33-c9fc-1248-9a29-b93e8f2dff8a", instance.Id.ToString(.. scope .()));
		let stream = scope MemoryStream();
		stream.Write(.((uint8*)text.Ptr, text.Length));
		stream.Seek(0, .Begin);
		let object = instance.ReadObjectFrom(stream, outReason);
		let asset = object as ParticleEffectAsset;
		if ((object != null) && (asset == null))
			delete object;
		return asset;
	}

	/// PaperKid's Sparkle as git had it before the asset had an envelope of its own (its data version
	/// 0: two systems, the effect's empty links list) reads as the editor reads it, nothing lost; and
	/// the same asset with effect-level links (written in that layout: one into Flash, one into
	/// nothing) has them on its systems, as they behaved.
	[Test]
	public static void AVersionZeroAssetReadsItsEffectLinksOntoItsSystems()
	{
		Register();
		{
			let reason = scope String();
			let asset = ReadFixture("SparkleV0.xasset", reason);
			defer delete asset;
			Test.Assert(asset != null, reason);
			Test.Assert(asset.Effect.SystemCount == 2);
			Test.Assert(asset.Effect.GetSystem(0).Name == "Glints");
			Test.Assert(asset.Effect.GetSystem(1).Name == "Flash");
			Test.Assert(asset.Effect.GetSystem(0).SubEmitters.IsEmpty && asset.Effect.GetSystem(1).SubEmitters.IsEmpty);
			Test.Assert(asset.SystemTexturePath(1) == "Textures/SoftDot", "what follows the links still reads");
			// Written before a system carried its stretch scale: the 0.1 it drew with.
			Test.Assert(asset.Effect.GetSystem(0).StretchScale == 0.1f);
		}
		{
			let reason = scope String();
			let asset = ReadFixture("SparkleV0Links.xasset", reason);
			defer delete asset;
			Test.Assert(asset != null, reason);
			let fx = asset.Effect;
			Test.Assert(fx.SystemCount == 2);
			// Every module the file names is one this build knows: none dropped on read.
			Test.Assert((fx.GetSystem(0).InitializerCount == 5) && (fx.GetSystem(0).BehaviorCount == 4), "every module read");
			Test.Assert((fx.GetSystem(1).InitializerCount == 5) && (fx.GetSystem(1).BehaviorCount == 2), "every module read");
			Test.Assert(fx.GetSystem(0).SubEmitters.Count == 1, "the link into Flash is the glints' own");
			Test.Assert(fx.GetSystem(0).SubEmitters[0].ChildSystemIndex == 1);
			Test.Assert(fx.GetSystem(0).SubEmitters[0].SpawnCount == 40);
			Test.Assert(fx.GetSystem(1).SubEmitters.IsEmpty, "never into itself; the link into nothing dropped");
		}
	}

	/// Written now, the asset carries its own envelope at version 1 and reads back as itself.
	[Test]
	public static void AnAssetWrittenNowCarriesItsVersionAndReadsBack()
	{
		Register();
		let buffer = scope MemoryStream();
		{
			let context = scope XmlSerializerContext(buffer, .Write);
			let asset = scope ParticleEffectAsset();
			let shells = asset.Effect.AddSystem(16);
			asset.Effect.AddSystem(16);
			var link = SubEmitterLink.Default();
			link.ChildSystemIndex = 1;
			shells.SubEmitters.Add(link);
			asset.Serialize(context.Serializer);
			context.Flush(buffer);
		}
		let text = scope String((char8*)buffer.Bytes.Ptr, buffer.Bytes.Length);
		Test.Assert(text.Contains("dataVersions") && text.Contains("subEmitters") && !text.Contains("\"links\""), text);
		buffer.Seek(0, .Begin);
		let context = scope XmlSerializerContext(buffer, .Read);
		let read = scope ParticleEffectAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk);
		Test.Assert((read.Effect.SystemCount == 2) && (read.Effect.GetSystem(0).SubEmitters.Count == 1));
		Test.Assert(read.Effect.GetSystem(0).SubEmitters[0].ChildSystemIndex == 1);
	}

	/// A version 1 asset (each system its sub-emitters, no stretch scale yet) reads with the 0.1
	/// every stretched billboard drew with, and what follows in each system still reads; written
	/// now, a system's own stretch reads back.
	[Test]
	public static void AVersionOneAssetsSystemsKeepTheStretchTheyDrewWith()
	{
		Register();
		let buffer = scope MemoryStream();
		{
			let context = scope XmlSerializerContext(buffer, .Write);
			let asset = scope ParticleEffectAsset();
			let sparks = asset.Effect.AddSystem(16);
			sparks.StretchScale = 0.6f;
			sparks.PrewarmTime = 2.5f;
			asset.Serialize(context.Serializer);
			context.Flush(buffer);
		}
		let text = scope String((char8*)buffer.Bytes.Ptr, buffer.Bytes.Length);
		Test.Assert(text.Contains("\"stretch\""), text);
		{
			buffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(buffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk);
			Test.Assert(read.Effect.GetSystem(0).StretchScale == 0.6f, "written now, its own");
		}

		// The same asset as version 1 wrote it: no stretch and no start delay, its version 1.
		let old = AsVersion(text, 1, .. scope .());
		let oldBuffer = scope MemoryStream();
		oldBuffer.Write(.((uint8*)old.Ptr, old.Length));
		oldBuffer.Seek(0, .Begin);
		let context = scope XmlSerializerContext(oldBuffer, .Read);
		let read = scope ParticleEffectAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk, old);
		Test.Assert(read.Effect.GetSystem(0).StretchScale == 0.1f, "the 0.1 it drew with");
		Test.Assert(read.Effect.GetSystem(0).PrewarmTime == 2.5f, "what follows still reads");
	}

	/// `text` without its every element named `name` (`<tag name="...">...</tag>` or
	/// `<tag .../>`), whatever it holds.
	private static void RemoveField(String text, StringView name)
	{
		let key = scope String()..AppendF("name=\"{}\"", name);
		while (true)
		{
			let at = text.IndexOf(key);
			if (at < 0)
				return;
			let open = text.Substring(0, at).LastIndexOf('<');
			Test.Assert(open >= 0, text);
			var tagEnd = open + 1;
			while ((tagEnd < text.Length) && (text[tagEnd] != ' ') && (text[tagEnd] != '>'))
				tagEnd++;
			let close = scope String()..AppendF("</{}>", StringView(text, open + 1, tagEnd - open - 1));
			var end = text.IndexOf('>', at);
			Test.Assert(end > 0, text);
			if (text[end - 1] != '/')
			{
				// An element of elements closes after its children, at the first close of its tag
				// that is not a child's of the same tag: none nests its own tag here.
				let closeAt = text.IndexOf(close, end);
				Test.Assert(closeAt > 0, text);
				end = closeAt + close.Length - 1;
			}
			text.Remove(open, end + 1 - open);
		}
	}

	/// The asset `text` (written at the current layout) as the layout `version` wrote it: the
	/// fields added after it gone, and its version so. The asset's envelope comes first: its
	/// version is the first one written.
	private static void AsVersion(StringView text, uint32 version, String outText)
	{
		outText.Set(text);
		let current = scope String()..AppendF("<u32 name=\"version\">{}</u32>", ParticleEffectSerialization.cLayout);
		let versionAt = outText.IndexOf(current);
		Test.Assert(versionAt > 0, outText);
		outText.Remove(versionAt, current.Length);
		outText.Insert(versionAt, scope String()..AppendF("<u32 name=\"version\">{}</u32>", version));
		if (version < 10)
		{
			for (let field in StringView[]("distortionShape", "distortionStrength", "distortionScroll",
				"distortionRadius", "distortionWidth"))
				RemoveField(outText, field);
		}
		if (version < 9)
			RemoveField(outText, "textureMode");
		if (version < 8)
			RemoveField(outText, "every");
		if (version < 7)
			RemoveField(outText, "randomStart");
		if (version < 5)
			RemoveField(outText, "depthBias");
		if (version < 4)
			RemoveField(outText, "offset");
		if (version < 3)
			RemoveField(outText, "startDelay");
		if (version < 2)
			RemoveField(outText, "stretch");
	}

	/// An emitter's start delay persists through the asset's text; the same asset as version 2
	/// wrote it (no start delay) reads with none, and nothing after it shifts.
	[Test]
	public static void AStartDelayPersistsAndAVersionTwoAssetHasNone()
	{
		Register();
		let buffer = scope MemoryStream();
		{
			let context = scope XmlSerializerContext(buffer, .Write);
			let asset = scope ParticleEffectAsset();
			let ring = asset.Effect.AddSystem(16);
			ring.Emitter.StartDelay = 0.25f;
			ring.PrewarmTime = 2.5f;
			asset.Serialize(context.Serializer);
			context.Flush(buffer);
		}
		let text = scope String((char8*)buffer.Bytes.Ptr, buffer.Bytes.Length);
		Test.Assert(text.Contains("\"startDelay\""), text);
		{
			buffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(buffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk);
			Test.Assert(read.Effect.SystemCount == 1);
			Test.Assert(read.Effect.GetSystem(0).Emitter.StartDelay == 0.25f);
		}

		let old = AsVersion(text, 2, .. scope .());
		let oldBuffer = scope MemoryStream();
		oldBuffer.Write(.((uint8*)old.Ptr, old.Length));
		oldBuffer.Seek(0, .Begin);
		let context = scope XmlSerializerContext(oldBuffer, .Read);
		let read = scope ParticleEffectAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk, old);
		Test.Assert(read.Effect.SystemCount == 1);
		Test.Assert(read.Effect.GetSystem(0).Emitter.StartDelay == 0.0f);
		Test.Assert(read.Effect.GetSystem(0).PrewarmTime == 2.5f, "what follows still reads");
	}

	/// A system's distortion settings persist through the asset's text; the same asset as version
	/// 9 wrote it reads with the defaults, and nothing after them shifts.
	[Test]
	public static void ASystemsDistortionPersistsAndAVersionNineAssetHasTheDefaults()
	{
		Register();
		let buffer = scope MemoryStream();
		{
			let context = scope XmlSerializerContext(buffer, .Write);
			let asset = scope ParticleEffectAsset();
			let haze = asset.Effect.AddSystem(16);
			haze.BlendMode = .Distortion;
			haze.DistortionShape = .Ring;
			haze.DistortionStrength = -0.3f;
			haze.DistortionScroll = .(0.25f, 0.5f);
			haze.DistortionRadius = 0.6f;
			haze.DistortionWidth = 0.15f;
			haze.Emitter.SpawnRate = 7.0f;
			asset.Serialize(context.Serializer);
			context.Flush(buffer);
		}
		let text = scope String((char8*)buffer.Bytes.Ptr, buffer.Bytes.Length);
		{
			buffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(buffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk);
			Test.Assert(read.Effect.SystemCount == 1);
			let system = read.Effect.GetSystem(0);
			Test.Assert(system.BlendMode == .Distortion);
			Test.Assert(system.DistortionShape == .Ring);
			Test.Assert(system.DistortionStrength == -0.3f);
			Test.Assert((system.DistortionScroll.X == 0.25f) && (system.DistortionScroll.Y == 0.5f));
			Test.Assert(system.DistortionRadius == 0.6f);
			Test.Assert(system.DistortionWidth == 0.15f);
		}

		let old = AsVersion(text, 9, .. scope .());
		Test.Assert(!old.Contains("distortionShape"), old);
		let oldBuffer = scope MemoryStream();
		oldBuffer.Write(.((uint8*)old.Ptr, old.Length));
		oldBuffer.Seek(0, .Begin);
		let context = scope XmlSerializerContext(oldBuffer, .Read);
		let read = scope ParticleEffectAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk, old);
		Test.Assert(read.Effect.SystemCount == 1);
		let system = read.Effect.GetSystem(0);
		Test.Assert(system.DistortionShape == .Texture);
		Test.Assert(system.DistortionStrength == 0.1f);
		Test.Assert(system.Emitter.SpawnRate == 7.0f, "what follows still reads");
	}

	/// A system's offset, depth bias, flipbook random start, sub-emitter Every and trail texture
	/// mode persist through the asset's text; the same asset as an older layout wrote it reads with none of what came
	/// after, and nothing after them shifts.
	[Test]
	public static void ASystemsNewerFieldsPersistAndOlderAssetsHaveNone()
	{
		Register();
		let buffer = scope MemoryStream();
		{
			let context = scope XmlSerializerContext(buffer, .Write);
			let asset = scope ParticleEffectAsset();
			let flash = asset.Effect.AddSystem(16);
			flash.Offset = .(0.0f, 1.5f, 0.25f);
			flash.DepthBias = 0.4f;
			flash.Flipbook.Enabled = true;
			flash.Flipbook.RandomStart = true;
			flash.Trail.TextureMode = .Stretch;
			asset.Effect.AddSystem(16); // what the link spawns into
			var shed = SubEmitterLink.Default();
			shed.Trigger = .Distance;
			shed.Every = 0.75f;
			shed.ChildSystemIndex = 1;
			flash.SubEmitters.Add(shed);
			flash.Emitter.StartDelay = 0.5f;
			asset.Serialize(context.Serializer);
			context.Flush(buffer);
		}
		let text = scope String((char8*)buffer.Bytes.Ptr, buffer.Bytes.Length);
		Test.Assert(text.Contains("\"offset\""), text);
		{
			buffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(buffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk);
			Test.Assert(read.Effect.GetSystem(0).Offset.Y == 1.5f);
			Test.Assert(read.Effect.GetSystem(0).Offset.Z == 0.25f);
			Test.Assert(read.Effect.GetSystem(0).DepthBias == 0.4f);
			Test.Assert(read.Effect.GetSystem(0).Flipbook.RandomStart);
			Test.Assert(read.Effect.GetSystem(0).SubEmitters.Count == 1);
			Test.Assert(read.Effect.GetSystem(0).SubEmitters[0].Every == 0.75f);
			Test.Assert(read.Effect.GetSystem(0).Trail.TextureMode == .Stretch);
		}

		// Written before a trail had its texture mode: the column, and its Every still read.
		{
			let column = AsVersion(text, 8, .. scope .());
			Test.Assert(!column.Contains("\"textureMode\""), column);
			let columnBuffer = scope MemoryStream();
			columnBuffer.Write(.((uint8*)column.Ptr, column.Length));
			columnBuffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(columnBuffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk, column);
			Test.Assert(read.Effect.GetSystem(0).Trail.TextureMode == .Column);
			Test.Assert(read.Effect.GetSystem(0).SubEmitters[0].Every == 0.75f);
		}

		// Written before a link had its Every: the default, and the link otherwise whole.
		{
			let untimed = AsVersion(text, 7, .. scope .());
			Test.Assert(!untimed.Contains("\"every\""), untimed);
			let untimedBuffer = scope MemoryStream();
			untimedBuffer.Write(.((uint8*)untimed.Ptr, untimed.Length));
			untimedBuffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(untimedBuffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk, untimed);
			Test.Assert(read.Effect.GetSystem(0).SubEmitters.Count == 1);
			Test.Assert(read.Effect.GetSystem(0).SubEmitters[0].Every == 0.1f);
			Test.Assert(read.Effect.GetSystem(0).SubEmitters[0].ChildSystemIndex == 1);
			Test.Assert(read.Effect.GetSystem(0).Flipbook.RandomStart);
		}

		// Written before a flipbook had a random start: every particle starts alike.
		{
			let aligned = AsVersion(text, 6, .. scope .());
			Test.Assert(!aligned.Contains("\"randomStart\""), aligned);
			let alignedBuffer = scope MemoryStream();
			alignedBuffer.Write(.((uint8*)aligned.Ptr, aligned.Length));
			alignedBuffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(alignedBuffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk, aligned);
			Test.Assert(!read.Effect.GetSystem(0).Flipbook.RandomStart);
			Test.Assert(read.Effect.GetSystem(0).Flipbook.Enabled);
			Test.Assert(read.Effect.GetSystem(0).DepthBias == 0.4f);
		}

		// Written before a system carried its depth bias: none, and the offset still read.
		{
			let unbiased = AsVersion(text, 4, .. scope .());
			Test.Assert(!unbiased.Contains("\"depthBias\""), unbiased);
			let unbiasedBuffer = scope MemoryStream();
			unbiasedBuffer.Write(.((uint8*)unbiased.Ptr, unbiased.Length));
			unbiasedBuffer.Seek(0, .Begin);
			let context = scope XmlSerializerContext(unbiasedBuffer, .Read);
			let read = scope ParticleEffectAsset();
			read.Serialize(context.Serializer);
			Test.Assert(context.Serializer.IsPayloadOk, unbiased);
			Test.Assert(read.Effect.GetSystem(0).DepthBias == 0.0f);
			Test.Assert(read.Effect.GetSystem(0).Offset.Y == 1.5f);
		}

		let old = AsVersion(text, 3, .. scope .());
		Test.Assert(!old.Contains("\"offset\""), old);
		let oldBuffer = scope MemoryStream();
		oldBuffer.Write(.((uint8*)old.Ptr, old.Length));
		oldBuffer.Seek(0, .Begin);
		let context = scope XmlSerializerContext(oldBuffer, .Read);
		let read = scope ParticleEffectAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk, old);
		Test.Assert(read.Effect.GetSystem(0).Offset.Y == 0.0f);
		Test.Assert(read.Effect.GetSystem(0).Emitter.StartDelay == 0.5f, "what follows still reads");
	}

	/// One system tinted `tint`, under no curve (0), an alpha curve (1) or a colour curve (2), as
	/// the asset's text.
	private static void WrittenWithCurve(Float4 tint, int curve, String outText)
	{
		let buffer = scope MemoryStream();
		let context = scope XmlSerializerContext(buffer, .Write);
		let asset = scope ParticleEffectAsset();
		let system = asset.Effect.AddSystem(8);
		system.AddInitializer<ColorInitializer>().Color = .Constant(tint);
		if (curve == 1)
			system.AddBehavior<AlphaOverLifetimeBehavior>().Curve = .Linear(1.0f, 0.0f);
		else if (curve == 2)
			system.AddBehavior<ColorOverLifetimeBehavior>().Curve = .Linear(.(1, 0, 0, 1), .(0, 0, 1, 0));
		asset.Serialize(context.Serializer);
		context.Flush(buffer);
		outText.Set(StringView((char8*)buffer.Bytes.Ptr, buffer.Bytes.Length));
	}

	/// The start tint the asset `text` reads with: its first system's colour initializer's.
	private static Float4 StartTint(StringView text)
	{
		let buffer = scope MemoryStream();
		buffer.Write(.((uint8*)text.Ptr, text.Length));
		buffer.Seek(0, .Begin);
		let context = scope XmlSerializerContext(buffer, .Read);
		let read = scope ParticleEffectAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk, scope String(text));
		let initializer = read.Effect.GetSystem(0).GetInitializer(0) as ColorInitializer;
		Test.Assert(initializer != null);
		return initializer.Color.Min;
	}

	private static bool Same(Float4 a, Float4 b) =>
		(Abs(a.X - b.X) < 1e-6f) && (Abs(a.Y - b.Y) < 1e-6f) && (Abs(a.Z - b.Z) < 1e-6f) && (Abs(a.W - b.W) < 1e-6f);

	/// An asset from before the lifetime curves scaled the start colour reads drawing as it did:
	/// under an alpha curve its colour initializer's alpha becomes one (the curve replaced it),
	/// under a colour curve the whole start colour white; a system without a curve keeps its own.
	[Test]
	public static void AVersionFiveAssetsCurveColoursDrawAsTheyDid()
	{
		Register();
		let tint = Float4(0.78f, 0.72f, 0.62f, 0.75f);
		let none = WrittenWithCurve(tint, 0, .. scope .());
		let alpha = WrittenWithCurve(tint, 1, .. scope .());
		let colour = WrittenWithCurve(tint, 2, .. scope .());

		Test.Assert(Same(StartTint(alpha), tint), "written now, its own");
		Test.Assert(Same(StartTint(AsVersion(none, 5, .. scope .())), tint), "no curve: its own");
		Test.Assert(Same(StartTint(AsVersion(alpha, 5, .. scope .())), .(0.78f, 0.72f, 0.62f, 1.0f)), "the alpha the curve replaced");
		Test.Assert(Same(StartTint(AsVersion(colour, 5, .. scope .())), .(1, 1, 1, 1)), "the colour the curve replaced");
	}

	/// What each system draws with is declared as a reference, so a cook of the effect cooks it.
	[Test]
	public static void AnEffectDeclaresWhatItsSystemsDrawWithAsReferencesSoACookOfItCooksThem()
	{
		let asset = scope ParticleEffectAsset();
		let sparks = asset.Effect.AddSystem(64);
		let debris = asset.Effect.AddSystem(64);
		let texture = Guid(0x11, 0x1, 0, 0, 0, 0, 0, 0, 0, 0, 0);
		let mesh = Guid(0x22, 0x2, 0, 0, 0, 0, 0, 0, 0, 0, 0);
		let material = Guid(0x33, 0x3, 0, 0, 0, 0, 0, 0, 0, 0, 0);
		sparks.TextureRef = .(texture);
		debris.MeshRef = .(mesh);
		debris.MaterialRefs.Add(.(Guid.Empty)); // an empty slot
		debris.MaterialRefs.Add(.(material));
		let builder = scope ParticleEffectAssetBuilder();
		let context = scope AssetBuildContext();
		let deps = scope AssetDependencies();
		builder.ScanDependencies(asset, context, deps);
		Test.Assert(deps.References.Count == 3, "the empty slot left out");
		Test.Assert(deps.References[0] == texture);
		Test.Assert(deps.References[1] == mesh);
		Test.Assert(deps.References[2] == material);
		Test.Assert(deps.Reads.IsEmpty, "runtime references: an edit of them re-cooks nothing");
	}
}
