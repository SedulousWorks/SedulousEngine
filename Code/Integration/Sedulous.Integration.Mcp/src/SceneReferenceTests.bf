using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Editor.Mcp;
using Sedulous.Editor.Project;
using Sedulous.Engine.Composition;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Script.Resource;
using Sedulous.Xml.Serialization;
using static Sedulous.Integration.Mcp.McpCalls;
using Sedulous.VFS;

namespace Sedulous.Integration.Mcp;

/// The scene format reference: the generated schema's joins, the example's round trip
/// through the real reader, the determinism contract, and the live surface every host serves.
static class SceneReferenceTests
{
	/// The builders (cooked form to asset type); the factory descriptions come from the engine
	/// composition, so nothing else is composed here. OWNED by the caller.
	private static void InstallPhysicsScene(Sedulous.Scene.Scene scene) => scene.AddSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();

	/// The physics block is the physics plugin's: its scene system arrives as the plugin's load
	/// contributes it. The contribution's system type, for its removal; nought when it was there.
	private static uint64 ContributePhysics()
	{
		let type = TypeIdOf(typeof(Sedulous.Engine.Physics.PhysicsSceneSystem).GetFullName(.. scope .()));
		if (SceneModuleContributions.Global.Contains(type))
			return 0;
		var physics = SceneModuleContribution();
		physics.Id = "physics.scene";
		physics.Install = => InstallPhysicsScene;
		physics.SystemType = type;
		SceneModuleContributions.Global.Add(physics);
		return type;
	}

	private static void Withdraw(uint64 contributed)
	{
		if (contributed != 0)
			SceneModuleContributions.Global.Remove(contributed);
	}

	private static SceneReference Generate()
	{
		let contributed = ContributePhysics();
		defer Withdraw(contributed);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		return SceneReference.Generate(builders);
	}

	private static JsonValue Field(JsonValue fields, StringView key) => Named(fields, "key", key);

	[Test]
	public static void ThePhysicsSettingsBlockListsItsFieldsInWireOrderAndTheLookupFoldsCase()
	{
		let reference = Generate();
		defer delete reference;
		let physics = SceneReference.FindEntry(reference.Schema, "physics");
		Test.Assert(physics != null);
		Test.Assert(physics.Get("system").AsString() == "physics");
		Test.Assert(physics.Get("dataVersions").Count >= 1);
		Test.Assert(physics.Get("dataVersions").At(0).Get("typeName").AsString() == "physics");
		let fields = physics.Get("fields");
		Test.Assert(fields.At(0).Get("key").AsString() == "gravity", "wire order, not declaration order alone");
		let groupNames = Field(fields, "groupNames");
		Test.Assert(groupNames != null);
		Test.Assert(groupNames.Get("kind").AsString() == "array");
		Test.Assert(groupNames.Get("count").AsNumber() == 0, "empty at default");
		Test.Assert(groupNames.Get("elementType").AsString() == "String");
		// Every key has a reflected field here, so nothing is unreflected; nested math values
		// (the gravity vector's x, y, z) have no reflected fields to miss either.
		Test.Assert(physics.Get("unreflected").Count == 0);
		// The lookup folds case and also answers to the settings type's name.
		Test.Assert(SceneReference.FindEntry(reference.Schema, "PHYSICS") != null);
		Test.Assert(SceneReference.FindEntry(reference.Schema, physics.Get("type").Get("name").AsString()) != null);
		Test.Assert(SceneReference.FindEntry(reference.Schema, "no-such-block") == null);
		// A key whose data does not live in a field of the component is listed: the spline's
		// points and closed flag are its curve's.
		let spline = SceneReference.FindEntry(reference.Schema, "spline");
		Test.Assert(HasString(spline.Get("unreflected"), "points"));
	}

	/// The join the schema makes, shared with the editor's pickers: a product's asset types, a
	/// cooked form's the assets that cook to it, an authored record's product that record, none
	/// for a type nothing makes.
	[Test]
	public static void SourceAssetTypesForJoinsAProductToWhatMakesIt()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));

		let assets = scope List<Type>();
		SceneReference.SourceAssetTypesFor(builders, typeof(Sedulous.Engine.Render.EnvironmentProfile), assets);
		Test.Assert((assets.Count == 1) && (assets[0].GetName(.. scope .()) == "EnvironmentProfileAsset"));
		assets.Clear();
		SceneReference.SourceAssetTypesFor(builders, typeof(Sedulous.Texture.Resource.Texture), assets);
		Test.Assert(assets.Count == 2, "a texture's and a render texture's");
		assets.Clear();
		// A cooked form itself (a collision shape's mesh) takes each asset that cooks to one, or to
		// one derived from it: a skinned mesh's source is a static mesh's.
		SceneReference.SourceAssetTypesFor(builders, typeof(Sedulous.Geometry.StaticMeshSource), assets);
		Test.Assert(assets.Count == 2);
		let first = assets[0].GetName(.. scope .());
		let second = assets[1].GetName(.. scope .());
		Test.Assert(((first == "StaticMeshAsset") && (second == "SkinnedMeshAsset")) || ((first == "SkinnedMeshAsset") && (second == "StaticMeshAsset")));
		assets.Clear();
		// A mesh slot (a MeshComponent's, a Ref<StaticMesh>) takes static and skinned meshes, as
		// its factory builds either; a skinned mesh's slot takes skinned meshes alone.
		SceneReference.SourceAssetTypesFor(builders, typeof(Sedulous.Geometry.StaticMesh), assets);
		Test.Assert(assets.Count == 2);
		let staticFirst = assets[0].GetName(.. scope .());
		let staticSecond = assets[1].GetName(.. scope .());
		Test.Assert(((staticFirst == "StaticMeshAsset") && (staticSecond == "SkinnedMeshAsset")) || ((staticFirst == "SkinnedMeshAsset") && (staticSecond == "StaticMeshAsset")));
		assets.Clear();
		SceneReference.SourceAssetTypesFor(builders, typeof(Sedulous.Geometry.SkinnedMesh), assets);
		Test.Assert((assets.Count == 1) && (assets[0].GetName(.. scope .()) == "SkinnedMeshAsset"));
		assets.Clear();
		SceneReference.SourceAssetTypesFor(builders, typeof(String), assets);
		Test.Assert(assets.IsEmpty);
		// A product read from an authored record nothing cooks takes that record's assets: a
		// prefab reference picks prefab documents.
		SceneReference.SourceAssetTypesFor(builders, typeof(Sedulous.Scene.Resource.PrefabResource), assets);
		Test.Assert((assets.Count == 1) && (assets[0] == typeof(Sedulous.Scene.Resource.PrefabDocument)));
		assets.Clear();
		// By the reference field's type: a Ref<T> as its T, a scene reference its scenes, which
		// nothing builds or loads; a type that is no reference takes nothing.
		SceneReference.AssetTypesForReference(builders, typeof(Sedulous.Resource.Ref<Sedulous.Scene.Resource.PrefabResource>), assets);
		Test.Assert((assets.Count == 1) && (assets[0] == typeof(Sedulous.Scene.Resource.PrefabDocument)));
		assets.Clear();
		SceneReference.AssetTypesForReference(builders, typeof(Sedulous.Scene.Resource.SceneRef), assets);
		Test.Assert((assets.Count == 1) && (assets[0] == typeof(Sedulous.Scene.Resource.SceneDocument)));
		assets.Clear();
		SceneReference.AssetTypesForReference(builders, typeof(Guid), assets);
		Test.Assert(assets.IsEmpty);
	}

	/// Every enum field names its cases, a settings block's as well as a component's: an agent
	/// writes the number, and the names are how it knows which.
	[Test]
	public static void EveryEnumFieldNamesItsCases()
	{
		let reference = Generate();
		defer delete reference;
		let empty = scope String();
		for (let section in StringView[]("components", "settings"))
		{
			let entries = reference.Schema.Get(section);
			for (int e < entries.Count)
			{
				let fields = entries.At(e).Get("fields");
				for (int f = 0; (fields != null) && (f < fields.Count); f++)
				{
					let cases = fields.At(f).Get("enum");
					if ((cases != null) && (cases.Count == 0))
						empty.AppendF(" {}.{}", section, fields.At(f).Get("key").AsString());
				}
			}
		}
		Test.Assert(empty.IsEmpty, scope $"enum fields with no cases:{empty}");
	}

	[Test]
	public static void EntityRefsAreRefEntityAndEveryResourceRefJoinsToItsAssetType()
	{
		let reference = Generate();
		defer delete reference;

		// mesh.mesh: Ref<StaticMesh>, the geometry module's description, StaticMeshSource, the
		// builder, its asset; and the skinned mesh's builder, whose source derives from it, a
		// second (the factory builds a skinned mesh from it).
		let mesh = SceneReference.FindEntry(reference.Schema, "mesh");
		Test.Assert(mesh != null);
		let meshField = Field(mesh.Get("fields"), "mesh");
		Test.Assert(meshField.Get("kind").AsString() == "guid");
		Test.Assert(meshField.Get("ref").Get("resource").AsString() == "StaticMesh");
		Test.Assert(meshField.Get("ref").Get("asset").AsString() == "StaticMeshAsset");
		let meshAssets = meshField.Get("ref").Get("assets");
		Test.Assert(meshAssets != null);
		Test.Assert(HasString(meshAssets, "StaticMeshAsset") && HasString(meshAssets, "SkinnedMeshAsset"));
		Test.Assert(!HasString(mesh.Get("unreflected"), "mesh"));

		// postprocess.gradingLut: Ref<Texture>, whose factory reads a texture's record and a
		// render texture's, so both asset types are named; `asset` stays the first.
		let post = SceneReference.FindEntry(reference.Schema, "postprocess");
		Test.Assert(post != null);
		let textureRef = Field(post.Get("fields"), "gradingLut").Get("ref");
		Test.Assert(textureRef != null);
		Test.Assert(textureRef.Get("asset").AsString() == "TextureAsset");
		let assets = textureRef.Get("assets");
		Test.Assert((assets != null) && (assets.Count == 2));
		Test.Assert(HasString(assets, "TextureAsset") && HasString(assets, "RenderTextureAsset"));

		// The block's profile joins through the render profiles' module and builder.
		let profileRef = Field(post.Get("fields"), "profile").Get("ref");
		Test.Assert(profileRef != null);
		Test.Assert(profileRef.Get("resource").AsString() == "PostProcessProfile");
		Test.Assert(profileRef.Get("asset").AsString() == "PostProcessProfileAsset");
		// A reference with one asset type names no list.
		Test.Assert(profileRef.Get("assets") == null);

		// Entity references are ref: entity: a single one a guid field, a list of them an array
		// annotated through its element type (the animation mesh targets).
		bool sawEntityRef = false;
		bool sawEntityRefList = false;
		let components = reference.Schema.Get("components");
		for (int c < components.Count)
		{
			let fields = components.At(c).Get("fields");
			for (int i < fields.Count)
			{
				let field = fields.At(i);
				let reference2 = field.Get("ref");
				if ((reference2 != null) && (reference2.AsString() == "entity"))
				{
					let kind = field.Get("kind").AsString();
					Test.Assert((kind == "guid") || (kind == "array"));
					sawEntityRef |= kind == "guid";
					sawEntityRefList |= kind == "array";
				}
				// Every resource reference resolves: the composition describes a factory for each
				// runtime type a component references and a builder produces each cooked form, so
				// no host serves a resource name alone. The sprite's atlas until a sheet imports
				// as one: nothing builds a sprite atlas yet.
				if ((reference2 != null) && (reference2.Get("resource") != null)
					&& (reference2.Get("resource").AsString() != "SpriteAtlas"))
					Test.Assert(reference2.Get("asset") != null, scope $"{field.Get("key").AsString()} names no asset");
			}
		}
		Test.Assert(sawEntityRef && sawEntityRefList);

		// Enum names ride along: the light's type field names its values; its range carries the
		// inspector's bounds; its colour is a math value, an object of r, g, b, a.
		let light = SceneReference.FindEntry(reference.Schema, "light");
		Test.Assert(Field(light.Get("fields"), "type").Get("enum").Count >= 2);
		Test.Assert(Field(light.Get("fields"), "range").Get("range").Get("max").AsNumber() == 500);
		Test.Assert(Field(light.Get("fields"), "intensity").Get("range").Get("step").AsNumber() == 0.1);
		Test.Assert(Field(light.Get("fields"), "color").Get("fields").Count == 4);
		Test.Assert(!HasString(light.Get("unreflected"), "r"));
	}

	[Test]
	public static void TheOverrideSectionsWorkedHashIsTheRealOneAndEveryKindNamesItsPayloadKey()
	{
		let reference = Generate();
		defer delete reference;
		let overrides = reference.Schema.Get("scriptOverrides");
		let example = overrides.Get("hash").Get("example");
		let name = example.Get("name").AsString();
		Test.Assert(!name.IsEmpty);
		Test.Assert(example.Get("nameHash").AsString() == ScriptPropertyNames.HashOf(name).ToString(.. scope .()));

		let kinds = overrides.Get("kinds");
		Test.Assert(kinds.Count == ScriptPropertyNames.TypeNames.Count);
		StringView PayloadKey(StringView kindName)
		{
			let kind = Named(kinds, "name", kindName);
			return (kind != null) ? kind.Get("payload").At(0).Get("key").AsString() : "";
		}
		Test.Assert(PayloadKey("float") == "number");
		Test.Assert(PayloadKey("bool") == "boolean");
		Test.Assert(PayloadKey("string") == "text");
		Test.Assert(PayloadKey("vec3") == "vector");
		Test.Assert(PayloadKey("entity") == "id");
		Test.Assert(PayloadKey("asset") == "id");
		// The record framing as the wire has it: the hash, then the value's tag inline, then the
		// payload key the tag selects.
		let record = overrides.Get("record");
		Test.Assert(record.Count == 2);
		Test.Assert((record.At(0).Get("key").AsString() == "nameHash") && (record.At(0).Get("kind").AsString() == "u64"));
		Test.Assert((record.At(1).Get("key").AsString() == "kind") && (record.At(1).Get("kind").AsString() == "u8"));
		// The example's behaviour carries one override per kind, hashed from "<kind>Value".
		Test.Assert(reference.ExampleXml.Contains(ScriptPropertyNames.HashOf("floatValue").ToString(.. scope .())));
	}

	/// The type id text names the constants the type id function uses: an empty name hashes to
	/// the basis, and one byte is one xor and one multiply by the prime.
	[Test]
	public static void TheTypeIdTextNamesTheHashTheTypeIdsUse()
	{
		let reference = Generate();
		defer delete reference;
		let text = reference.Schema.Get("format").Get("typeIds").AsString();
		Test.Assert(TypeIdOf("") == FnvOffsetBasis);
		// At run time: Beef folds a constant `&*` of two uint64 constants wrongly (see the backlog).
		var oneByte = FnvOffsetBasis;
		oneByte ^= (uint64)'a';
		oneByte = oneByte &* FnvPrime;
		Test.Assert(TypeIdOf("a") == oneByte);
		Test.Assert(text.Contains(scope $"offset basis {FnvOffsetBasis}, prime {FnvPrime}"), scope String(text));
	}

	[Test]
	public static void TheExampleLoadsThroughTheRealReaderAndSceneValidateFindsItValid()
	{
		// Physics enabled for the whole check: the example names its block.
		let contributed = ContributePhysics();
		defer Withdraw(contributed);
		let reference = Generate();
		defer delete reference;
		Test.Assert(!reference.ExampleXml.IsEmpty);

		// Through the real reader into the full composition, every record routed to a manager.
		let stream = scope MemoryStream();
		stream.Write(Span<uint8>((uint8*)reference.ExampleXml.Ptr, reference.ExampleXml.Length));
		stream.Seek(0, .Begin);
		let loaded = scope Scene("loaded");
		EngineSceneComposition.AddAllSceneManagers(loaded);
		let reader = scope SceneStreamReader();
		Test.Assert(reader.Open(stream) case .Ok(let ar));
		SceneSerializer.SerializeScene(ar, loaded, .Referenced, true, reader.Encoding);
		Test.Assert(ar.IsOk);
		Test.Assert(loaded.UnresolvedComponents.IsEmpty);
		// Root, Child, and one entity per serializable manager (the schema's components list).
		let components = reference.Schema.Get("components");
		Test.Assert(loaded.EntityCount == 2 + (uint32)components.Count);
		for (int i < components.Count)
			Test.Assert(components.At(i).Get("recorded") == null, "every manager took its default component");

		// Through the tool an agent loops on.
		let server = scope McpServer();
		let session = scope ProjectSession();
		SceneTools.Register(server, session);
		let report = CallOk(server, "scene_validate", With(Obj(), "xml", reference.ExampleXml));
		defer delete report;
		Test.Assert(report.Get("valid").AsBool());
		Test.Assert(report.Get("warnings").Count == 0, scope $"{report.Get("warnings").Count} warnings");
		Test.Assert(report.Get("entityCount").AsInt() == loaded.EntityCount);
	}

	[Test]
	public static void TwoGenerationsAreByteIdenticalAndTheFormatNamesTheStream()
	{
		let first = Generate();
		defer delete first;
		let second = Generate();
		defer delete second;
		Test.Assert(first.ExampleXml == second.ExampleXml);
		Test.Assert(first.SchemaJson == second.SchemaJson);
		Test.Assert(!first.SchemaJson.IsEmpty);
		// The format section names the stream as the writer lays it out.
		let format = first.Schema.Get("format");
		Test.Assert(format.Get("version").AsNumber() == 3);
		let sections = format.Get("sections");
		Test.Assert(sections.Count >= 6);
		Test.Assert(sections.At(0).Get("key").AsString() == "magic");
		Test.Assert(sections.At(1).Get("key").AsString() == "version");
		Test.Assert(sections.At(3).Get("key").AsString() == "entities");
		Test.Assert(sections.At(4).Get("key").AsString() == "components");
		Test.Assert(sections.At(5).Get("key").AsString() == "systemSettings");
	}

	[Test]
	public static void EngineToolsServesBothGeneratedResourcesAndComponentSchema()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		let importers = scope ImporterRegistry();
		let logBuffer = scope EditorLogBuffer();
		let session = scope ProjectSession(); // the stdio host's shape: no project open
		let server = scope McpServer();
		let operations = scope InlineProjectOperations(session, builders, "", "");
		EngineTools.Register(server, session, builders, importers, scope AssetCreatorRegistry(), logBuffer, scope EngineToolPaths(), operations);

		let listed = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"resources/list\"}");
		defer delete listed;
		let resources = listed.Get("result").Get("resources");
		Test.Assert(Named(resources, "uri", SceneReference.cExampleUri).Get("mimeType").AsString() == "application/xml");
		Test.Assert(Named(resources, "uri", SceneReference.cSchemaUri).Get("mimeType").AsString() == "application/json");

		// The served bytes are the generator's for this composition: deterministic, so a fresh
		// generation over the same registrations reproduces them.
		let expected = SceneReference.Generate(builders);
		defer delete expected;
		String Read(StringView uri, String outText)
		{
			let reply = Ask(server, scope $"{{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"resources/read\",\"params\":{{\"uri\":\"{uri}\"}}}}");
			defer delete reply;
			outText.Set(reply.Get("result").Get("contents").At(0).Get("text").AsString());
			return outText;
		}
		Test.Assert(Read(SceneReference.cExampleUri, .. scope .()) == expected.ExampleXml);
		let served = Read(SceneReference.cSchemaUri, .. scope .());
		Test.Assert(served == expected.SchemaJson);
		// And that host resolves asset types like any other: the join reads the composition.
		let parsed = JsonValue.Parse(served);
		defer delete parsed;
		Test.Assert(Field(SceneReference.FindEntry(parsed, "mesh").Get("fields"), "mesh").Get("ref").Get("asset").AsString() == "StaticMeshAsset");

		// component_schema("light") is the light's entry; an unknown name errs and lists what
		// exists.
		let light = CallOk(server, "component_schema", With(Obj(), "type", "light"));
		defer delete light;
		Test.Assert(light.Get("wireName").AsString() == "light");
		Test.Assert(light.Get("type").Get("name").AsString() == "LightComponent");
		Test.Assert(light.Get("fields").Count > 0);
		let refused = CallErr(server, "component_schema", With(Obj(), "type", "no_such_component"), .. scope .());
		Test.Assert(refused.Contains("light"));
	}

	/// The reference describes what is registered when it is read: a component contributed after
	/// the tools are registered (a plugin loading) is in component_schema and the
	/// schema, and gone again once its contribution is removed (the module unloading).
	[Test]
	public static void AComponentContributedAfterTheToolsIsServedAndLeavesWithItsContribution()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		let importers = scope ImporterRegistry();
		let logBuffer = scope EditorLogBuffer();
		let session = scope ProjectSession();
		let server = scope McpServer();
		let operations = scope InlineProjectOperations(session, builders, "", "");
		EngineTools.Register(server, session, builders, importers, scope AssetCreatorRegistry(), logBuffer, scope EngineToolPaths(), operations);

		let contributions = SceneModuleContributions.Global;
		let probeType = TypeIdOf(typeof(ProbeManager).GetFullName(.. scope .()));
		contributions.Remove(probeType); // the list is process wide: start without it
		CallErr(server, "component_schema", With(Obj(), "type", "test.Probe"), .. scope .());

		var probe = SceneModuleContribution();
		probe.Id = "test.probe";
		probe.Install = => InstallProbe;
		probe.SystemType = probeType;
		contributions.Add(probe);
		defer contributions.Remove(probeType);

		let entry = CallOk(server, "component_schema", With(Obj(), "type", "test.Probe"));
		defer delete entry;
		Test.Assert(entry.Get("wireName").AsString() == "test.Probe");
		Test.Assert(Field(entry.Get("fields"), "rate") != null, "its fields recorded");
		let listed = Ask(server, scope $"{{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"resources/read\",\"params\":{{\"uri\":\"{SceneReference.cSchemaUri}\"}}}}");
		defer delete listed;
		Test.Assert(listed.Get("result").Get("contents").At(0).Get("text").AsString().Contains("test.Probe"), "in the schema too");

		contributions.Remove(probeType);
		CallErr(server, "component_schema", With(Obj(), "type", "test.Probe"), .. scope .());
	}

	private static void InstallProbe(Scene scene) => scene.AddSystem<ProbeManager>();

	/// The documented prefab instance record is the serializer's: a scene holding one instance
	/// writes exactly the documented keys, in the documented order, and the format section
	/// lists them.
	[Test]
	public static void ThePrefabInstanceRecordIsTheKeysTheSerializerWrites()
	{
		let scene = scope Scene("probe");
		let pending = new PendingPrefabInstance();
		pending.PrefabId = Guid.Create();
		scene.AddPendingPrefabInstance(pending); // parked: re-emitted verbatim on save
		let xml = scope XmlSerializer();
		SceneSerializer.SerializeScene(xml, scene, .Referenced, true, .Text);
		Test.Assert(xml.IsOk);
		let text = xml.GetOutput(.. scope .());

		// The record's own keys: the lines two tabs inside prefabInstances.
		let start = text.IndexOf("name=\"prefabInstances\"");
		Test.Assert(start >= 0);
		let keys = scope List<String>();
		defer { ClearAndDeleteItems!(keys); }
		for (let line in StringView(text, start).Split('\n'))
		{
			if (line.StartsWith("\t</array>"))
				break;
			if (!line.StartsWith("\t\t<") || line.StartsWith("\t\t\t") || line.StartsWith("\t\t</"))
				continue;
			let at = line.IndexOf("name=\"");
			if (at < 0)
				continue;
			let rest = StringView(line, at + 6);
			keys.Add(new String(rest, 0, rest.IndexOf('"')));
		}
		Test.Assert(keys.Count == SceneReference.cPrefabInstanceKeys.Count, scope $"{keys.Count} keys written");
		for (int i < keys.Count)
			Test.Assert(keys[i] == SceneReference.cPrefabInstanceKeys[i], scope $"key {i}: '{keys[i]}' written, '{SceneReference.cPrefabInstanceKeys[i]}' documented");

		let reference = Generate();
		defer delete reference;
		let schema = JsonValue.Parse(reference.SchemaJson);
		defer delete schema;
		let fields = schema.Get("format").Get("prefabInstanceRecord").Get("fields");
		Test.Assert(fields.Count == SceneReference.cPrefabInstanceKeys.Count);
		for (int i < fields.Count)
			Test.Assert(fields.At(i).Get("key").AsString() == SceneReference.cPrefabInstanceKeys[i]);
	}
}

/// A component a plugin would contribute at run time.
[SerializableComponent("test.Probe")]
struct ProbeComponent : ISerializable
{
	public float Rate = 2.0f;

	public this() {}

	public void Serialize(ISerializer ar) mut
	{
		SerializeValue(ar, "rate", ref Rate);
	}
}

class ProbeManager : SerializableComponentManager<ProbeComponent>
{
}
