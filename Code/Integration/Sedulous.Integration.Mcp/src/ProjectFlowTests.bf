using System;
using System.IO;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Engine.Project;
using Sedulous.Mcp;
using Sedulous.Mcp.Reflection;
using Sedulous.Mcp.Script;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.VFS;
using Sedulous.Editor.Mcp;
using static Sedulous.Integration.Mcp.McpCalls;

namespace Sedulous.Integration.Mcp;

/// The agent shaped project flow, headless, through the tools in the order the guide
/// teaches: create, open, inspect, import, cook, and the whole engine surface in script_api
/// with no device anywhere.
static class ProjectFlowTests
{
	[Test]
	public static void AnAgentCreatesOpensAndInspectsAProject()
	{
		let dir = Scratch("mcp_fixture_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		ReflectionTools.Register(server);
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);

		// The surface an agent lists before guessing.
		let listed = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
		defer delete listed;
		Test.Assert(listed.Get("result").Get("tools").Count >= 5);

		let created = CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Fixture"));
		defer delete created;
		Test.Assert(created.Get("created").AsBool());
		let opened = CallOk(server, "project_open", With(Obj(), "directory", dir));
		defer delete opened;
		Test.Assert(opened.Get("name").AsString() == "Fixture");
		let info = CallOk(server, "project_info", Obj());
		defer delete info;
		Test.Assert(info.Get("name").AsString() == "Fixture");
		Test.Assert(!info.Get("directory").AsString().IsEmpty);
		Test.Assert(!info.Get("sourcesRoot").AsString().IsEmpty);

		// The settings group as the Project Settings dialog's tabs: every setting in one
		// category, General first.
		let categories = info.Get("settingCategories");
		Test.Assert((categories != null) && (categories.Count > 1));
		Test.Assert(categories.KeyAt(0) == "General");
		var grouped = 0;
		var levelsOnQuality = false;
		for (int i < categories.Count)
		{
			let names = categories.Get(categories.KeyAt(i));
			grouped += names.Count;
			for (int n < names.Count)
				levelsOnQuality |= (categories.KeyAt(i) == "Quality") && (names.At(n).AsString() == "qualityLevelIds");
		}
		Test.Assert(grouped == info.Get("settings").Count);
		Test.Assert(levelsOnQuality);
		Test.Assert(FileExists(PathJoin(dir, "Project.xml", .. scope .())));

		// A second create at the same place is a tool error with real text, not a fault.
		let again = scope String();
		CallErr(server, "project_create", With(With(Obj(), "directory", dir), "name", "Again"), again);
		Test.Assert(again.Contains("could not create"));
	}

	/// project_create seeds the editor's starter content: Snowline, made over MCP, had no
	/// default UI font, so its exported game showed no text (the engine's built-in font is not
	/// in a dist).
	[Test]
	public static void ProjectCreateSeedsTheDefaultUiFontTheSkyAndThePrimitives()
	{
		let dir = Scratch("mcp_seeded_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let dataRoot = scope String();
		FindDataRoot(dataRoot);
		Test.Assert(!dataRoot.IsEmpty);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();

		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner, dataRoot);
		let created = CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Seeded"));
		defer delete created;
		Test.Assert(created.Get("seeded").AsBool());

		let project = Sedulous.Editor.Project.EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let font = project.Settings.DefaultUiFontId;
		Test.Assert(font.IsSet, "a default UI font");
		let fontInstance = project.SourceDb.GetInstance(font);
		Test.Assert(fontInstance != null);
		let object = fontInstance.ReadObject();
		defer delete object;
		let asset = object as Sedulous.Fonts.Pipeline.FontAsset;
		Test.Assert(asset != null);
		Test.Assert(asset.Family == "Roboto");
		Test.Assert(asset.Mode == .DistanceField, "one bake draws every size clean");
		let root = project.SourceDb.RootGroup;
		Test.Assert((root.GetGroup("Environment") != null) && (root.GetGroup("Environment").GetInstance("Sky") != null));
		// Each in its group's folder.
		Test.Assert(FileExists(PathJoin(dir, "Sources/Environment/kloofendal_48d_partly_cloudy_puresky_1k.hdr", .. scope .())));
		Test.Assert(!FileExists(PathJoin(dir, "Sources/BlueSky.hdr", .. scope .())), "the large one no more");
		// Every primitive, not only the first three.
		let meshes = root.GetGroup("Meshes");
		Test.Assert(meshes != null);
		for (let name in StringView[?]("Cube", "Sphere", "Plane", "Cylinder", "Cone", "Torus"))
			Test.Assert(meshes.GetInstance(name) != null, scope String(name));
		Test.Assert(FileExists(PathJoin(dir, "Sources/Fonts/Roboto-Regular.ttf", .. scope .())));
	}

	[Test]
	public static void ProjectInfoBeforeAnyProjectIsOpenIsAToolError()
	{
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		let text = scope String();
		CallErr(server, "project_info", Obj(), text);
		Test.Assert(text.Contains("project_open"));
	}

	[Test]
	public static void AssetListAndInfoReadTheOpenProjectsDatabase()
	{
		let dir = Scratch("mcp_asset_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		AssetTools.Register(server, session);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Assets"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		let empty = CallOk(server, "asset_list", Obj());
		defer delete empty;
		Test.Assert(empty.Get("count").AsInt() == 0, "a fresh project has no assets");

		// Seeded straight into the source database, read back through the tools.
		let id = Guid.Parse("12345678-1234-1234-1234-1234567890ab").Get();
		session.Project.SourceDb.RootGroup.CreateGroup("art").CreateInstanceWithId(id, "hero", "Sedulous.Texture.Pipeline.TextureAsset");
		let list = CallOk(server, "asset_list", Obj());
		defer delete list;
		Test.Assert(list.Get("count").AsInt() == 1);
		let first = list.Get("assets").At(0);
		Test.Assert(first.Get("name").AsString() == "hero");
		Test.Assert(first.Get("type").AsString() == "Sedulous.Texture.Pipeline.TextureAsset");
		Test.Assert(first.Get("group").AsString() == "art");
		let seen = CallOk(server, "asset_info", With(Obj(), "guid", "12345678-1234-1234-1234-1234567890ab"));
		defer delete seen;
		Test.Assert(seen.Get("name").AsString() == "hero");
		Test.Assert(seen.Get("group").AsString() == "art");

		// A well formed but absent guid, and a malformed one, are tool errors with text.
		let missing = scope String();
		CallErr(server, "asset_info", With(Obj(), "guid", "00000000-0000-0000-0000-000000000000"), missing);
		Test.Assert(missing.Contains("no asset"));
		let malformed = scope String();
		CallErr(server, "asset_info", With(Obj(), "guid", "not-a-guid"), malformed);
		Test.Assert(malformed.Contains("invalid guid"));
	}

	[Test]
	public static void AnAgentImportsAndCooksAScriptSource()
	{
		let dir = Scratch("mcp_write_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		// The host assembles the registries once, from the composition root.
		PipelineRegistration.RegisterPipelineTypes();
		AngelScriptAsItsPluginRegisters(); // this host loads no plugins
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllImporters(importers);

		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		AssetTools.Register(server, session);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Write"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		// A real source file on disk: a trivial class that cooks clean.
		let sourcePath = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "mcp_write_as_src.as", .. scope .());
		defer DeleteFile(sourcePath);
		File.WriteAllText(sourcePath, """
			class Mover
			{
				Entity self;
				Scene@ scene;
				float speed = 2.0f;
				void onUpdate(float dt) { }
			}
			""").IgnoreError();

		let imported = CallOk(server, "asset_import", With(With(Obj(), "source", sourcePath), "group", "scripts"));
		defer delete imported;
		Test.Assert(imported.Get("type").AsString() == "Sedulous.Script.Pipeline.ScriptClassAsset");
		Test.Assert(imported.Get("name").AsString() == "mcp_write_as_src");
		Test.Assert(imported.Get("importer").AsString() == "Script");
		Test.Assert(imported.Get("typeNamespace").AsString() == "Sedulous.Script.Pipeline");
		for (let timing in StringView[?]("deferredWrites", "prepareMs", "mainMs", "flushMs"))
			Test.Assert(imported.Get(timing) != null, scope $"the result reports {timing}");
		Test.Assert(imported.Get("alsoClaimableBy") == null, "one claimant, nothing to choose");
		Test.Assert(!imported.Get("guid").AsString().IsEmpty);
		let list = CallOk(server, "asset_list", Obj());
		defer delete list;
		Test.Assert(list.Get("count").AsInt() == 1);
		Test.Assert(list.Get("assets").At(0).Get("group").AsString() == "scripts");
		// A script is code: copied into the project's Code/ folder, in its group's folder there.
		Test.Assert(FileExists(PathJoin(dir, "Code/scripts/mcp_write_as_src.as", .. scope .())), "copied under Code/scripts/");
		Test.Assert(!FileExists(PathJoin(dir, "Sources/mcp_write_as_src.as", .. scope .())));
		Test.Assert(FileExists(PathJoin(dir, "Content/scripts/mcp_write_as_src.xasset", .. scope .())), "the source envelope");

		let cooked = CallOk(server, "asset_cook", Obj());
		defer delete cooked;
		Test.Assert(cooked.Get("planned").AsInt() == 1, scope $"planned {cooked.Get("planned").AsInt()}");
		Test.Assert(cooked.Get("cooked").AsInt() == 1);
		Test.Assert(cooked.Get("failed").AsInt() == 0);
		// The file under Code/ cooks into the cooked database where its path within Code/ puts it,
		// under the id its language and that path make (the asset is not what names it).
		Test.Assert(FileExists(PathJoin(dir, "Cooked/Code/scripts/mcp_write_as_src.as.rasset", .. scope .())), "the product");
		let classId = Sedulous.Script.Resource.BehaviorKeys.BehaviorClassId("angelscript", "scripts/mcp_write_as_src.as").ToString(.. scope .());
		let product = CallOk(server, "asset_info", With(With(Obj(), "guid", classId), "database", "cooked"));
		defer delete product;
		Test.Assert(product.Get("guid").AsString() == classId);

		// A second cook finds nothing to do.
		let again = CallOk(server, "asset_cook", Obj());
		defer delete again;
		Test.Assert(again.Get("planned").AsInt() == 0);
		Test.Assert(again.Get("upToDate").AsInt() == 1);
	}

	/// The importer disambiguation ruling: .png is claimed by three importers; the first is
	/// the default and the result names the others, a hint picks one, a bad hint lists them.
	[Test]
	public static void AnAmbiguousExtensionNamesItsClaimantsAndAHintChooses()
	{
		let dir = Scratch("mcp_import_hint_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllImporters(importers);
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Hint"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		// A 1x1 PNG, the smallest valid one.
		uint8[?] png = .(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
			0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
			0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
			0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
			0x44, 0xAE, 0x42, 0x60, 0x82);
		let sourcePath = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "mcp_hint_pixel.png", .. scope .());
		defer DeleteFile(sourcePath);
		Test.Assert(WriteFile(sourcePath, .(&png[0], png.Count)) case .Ok);

		let unhinted = CallOk(server, "asset_import", With(Obj(), "source", sourcePath));
		defer delete unhinted;
		let alternatives = unhinted.Get("alsoClaimableBy");
		Test.Assert(alternatives != null, "the alternatives are named");
		Test.Assert(alternatives.Count >= 1);
		let chosen = scope String(alternatives.At(0).AsString());
		Test.Assert(chosen != unhinted.Get("importer").AsString());

		let hinted = CallOk(server, "asset_import", With(With(With(Obj(), "source", sourcePath), "importer", chosen), "group", "hinted"));
		defer delete hinted;
		Test.Assert(hinted.Get("importer").AsString() == chosen);

		let bad = scope String();
		CallErr(server, "asset_import", With(With(Obj(), "source", sourcePath), "importer", "Nonsense"), bad);
		Test.Assert(bad.Contains("claimants are") && bad.Contains(chosen));
	}

	/// script_api reports the COMPLETE engine surface, headless, no device: the pipeline
	/// surface the cooks compile against contains the runtime's facades and components.
	[Test]
	public static void ScriptApiReportsTheCompleteEngineSurfaceHeadless()
	{
		PipelineRegistration.RegisterPipelineTypes();
		AngelScriptAsItsPluginRegisters(); // this host loads no plugins
		defer PipelineRegistration.Teardown();
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		ScriptTools.Register(server, PipelineRegistration.Surface);
		let api = CallOk(server, "script_api", With(Obj(), "language", "angelscript"));
		defer delete api;
		let reported = api.Get("languages").At(0);
		Test.Assert(reported.Get("language").AsString() == "angelscript");
		let types = reported.Get("types");
		for (let name in scope String[]("Scene", "InputFacade", "ApplicationRun", "GuiFacade", "Float3", "FontBakeMode"))
			Test.Assert(TypeEndingIn(types, name) != null, name);
		Test.Assert(Named(types, "scriptName", "Entity") != null, "the entity, as a script spells it");
		// The runtime surface and the pipeline's own types: the facades, and the components a
		// script takes from an entity.
		Test.Assert(reported.Get("typeCount").AsInt() > 40);
		Test.Assert(TypeEndingIn(types, "SkeletalAnimationComponent") != null, "components are script types");
		// Physics and audio are their plugins', with no project loading them.
		Test.Assert((TypeEndingIn(types, "PhysicsFacade") == null) && (TypeEndingIn(types, "RigidBodyComponent") == null));
		Test.Assert((TypeEndingIn(types, "AudioFacade") == null) && (TypeEndingIn(types, "AudioSourceComponent") == null));
		// The domain rides along: a pipeline type exists for tools, the facade for the player.
		let bakeMode = TypeEndingIn(types, "FontBakeMode");
		Test.Assert(!bakeMode.Get("inPlayer").AsBool() && (bakeMode.Get("domain").AsString() == "Pipeline"));
		let input = TypeEndingIn(types, "InputFacade");
		Test.Assert(input.Get("inPlayer").AsBool() && (input.Get("scriptName").AsString() == "InputFacade"));
		let run = TypeEndingIn(types, "ApplicationRun");
		Test.Assert(run.Get("scriptName").AsString() == "ApplicationRun", "the class; its members spell Run");
	}

	/// What script_api lists is what a script can use: a type's own properties and its bases',
	/// each writable only when its setter is bound. A skeletal animation's clip is a Ref, which
	/// crosses as the Guid it holds, so it is listed and writable; a Button's text is its base's
	/// property, bound on the Button too.
	[Test]
	public static void ScriptApiListsThePropertiesAScriptCanUseInheritedOnesToo()
	{
		PipelineRegistration.RegisterPipelineTypes();
		AngelScriptAsItsPluginRegisters(); // this host loads no plugins
		defer PipelineRegistration.Teardown();
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		ScriptTools.Register(server, PipelineRegistration.Surface);
		let api = CallOk(server, "script_api", With(Obj(), "language", "angelscript"));
		defer delete api;
		let types = api.Get("languages").At(0).Get("types");

		let animation = TypeEndingIn(types, "SkeletalAnimationComponent");
		Test.Assert(animation != null);
		let clip = PropertyNamed(animation, "Clip");
		Test.Assert(clip != null, "a Ref crosses as its Guid");
		Test.Assert(!clip.Get("readOnly").AsBool());
		Test.Assert(clip.Get("signature").AsString().StartsWith("Guid "), scope String(clip.Get("signature").AsString()));
		let speed = PropertyNamed(animation, "Speed");
		Test.Assert((speed != null) && !speed.Get("readOnly").AsBool());

		let button = TypeEndingIn(types, "Button");
		Test.Assert(button != null);
		let text = PropertyNamed(button, "Text");
		Test.Assert(text != null, "its base's property, bound on it");
		Test.Assert(!text.Get("readOnly").AsBool());
	}

	/// The property `name` of a listed type, or null.
	private static JsonValue PropertyNamed(JsonValue type, StringView name)
	{
		let members = type.Get("members");
		for (int i < members.Count)
		{
			let member = members.At(i);
			if ((member.Get("name").AsString() == name) && (member.Get("kind").AsString() == "property"))
				return member;
		}
		return null;
	}

	/// The bound type whose surface type name ends in `.name`, or null.
	private static JsonValue TypeEndingIn(JsonValue types, StringView name)
	{
		let suffix = scope $".{name}";
		for (int i < types.Count)
		{
			let full = types.At(i).Get("typeFullName");
			if ((full != null) && full.AsString().EndsWith(suffix))
				return types.At(i);
		}
		return null;
	}

	/// An agent makes the assets File > New makes: listed, created by label or by type, in a
	/// group or the creator's own folder, a taken name and an unknown or ambiguous creator
	/// refused, and what it made cooks.
	[Test]
	public static void AnAgentCreatesAssetsThatCook()
	{
		let dir = Scratch("mcp_create_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllImporters(importers);
		PipelineRegistration.RegisterAllCreators(creators);
		AudioPipelineAsLoaded.AddTo(builders, importers, creators); // the sound cue's creator, as with the plugin enabled

		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		AssetTools.Register(server, session);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		AssetCreateTools.Register(server, session, creators, operations);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Create"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		let listed = CallOk(server, "asset_creators", Obj());
		defer delete listed;
		Test.Assert(listed.Get("count").AsInt() == creators.Count);
		let inputMap = Named(listed.Get("creators"), "label", "Input Map");
		Test.Assert((inputMap != null) && inputMap.Get("type").AsString().EndsWith("InputMapAsset"));
		Test.Assert(Named(listed.Get("creators"), "label", "PBR Material").Get("defaultGroup").AsString() == "Materials");

		// By label, named, in a group made on the way.
		let controls = CallOk(server, "asset_create", With(With(With(Obj(), "creator", "Input Map"), "name", "Controls"), "group", "Input"));
		defer delete controls;
		Test.Assert((controls.Get("name").AsString() == "Controls") && (controls.Get("path").AsString() == "Input/Controls"));

		// By type, where one creator makes it; the creator's own name.
		let cue = CallOk(server, "asset_create", With(Obj(), "type", typeof(Sedulous.Audio.Pipeline.SoundCueAsset).GetFullName(.. scope .())));
		defer delete cue;
		Test.Assert(cue.Get("path").AsString() == "SoundCue");

		// A label in any case; no group lands in the creator's folder.
		let material = CallOk(server, "asset_create", With(Obj(), "creator", "pbr material"));
		defer delete material;
		Test.Assert(material.Get("path").AsString() == "Materials/Material");

		// Refused: a taken name, an unknown creator, a type two creators make.
		let taken = scope String();
		CallErr(server, "asset_create", With(With(With(Obj(), "creator", "Input Map"), "name", "Controls"), "group", "Input"), taken);
		Test.Assert(taken.Contains("already exists"), taken);
		let unknown = scope String();
		CallErr(server, "asset_create", With(Obj(), "creator", "Nope"), unknown);
		Test.Assert(unknown.Contains("no creator"), unknown);
		let ambiguous = scope String();
		CallErr(server, "asset_create", With(Obj(), "type", typeof(Sedulous.Materials.Pipeline.MaterialAsset).GetFullName(.. scope .())), ambiguous);
		Test.Assert(ambiguous.Contains("no single creator"), ambiguous);

		// What was made cooks.
		let cooked = CallOk(server, "asset_cook", Obj());
		defer delete cooked;
		Test.Assert(cooked.Get("failed").AsInt() == 0, scope $"failed {cooked.Get("failed").AsInt()}");
		Test.Assert(cooked.Get("cooked").AsInt() == 3, scope $"cooked {cooked.Get("cooked").AsInt()}");
	}

	/// asset_data_read hands out an asset's envelope; asset_data_write takes an edited one
	/// back only when it loads, as the engine's own reader reads it: an input map gets a Jump
	/// binding, and a foreign guid, a misspelled key and a changed type are each refused with
	/// the stored file untouched.
	[Test]
	public static void AnAgentEditsADataAssetThroughItsEnvelope()
	{
		let dir = Scratch("mcp_asset_data", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let creators = scope AssetCreatorRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllCreators(creators);

		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetCreateTools.Register(server, session, creators, operations);
		AssetDataTools.Register(server, session);
		int announced = 0;
		session.OnAssetWritten = new [&announced](id) => { announced++; };
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Data"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		let made = CallOk(server, "asset_create", With(With(Obj(), "creator", "Input Map"), "name", "Controls"));
		defer delete made;
		let guid = scope String(made.Get("guid").AsString());
		let read = CallOk(server, "asset_data_read", With(Obj(), "guid", guid));
		defer delete read;
		let original = scope String(read.Get("xml").AsString());
		Test.Assert(original.Contains("<string name=\"typeName\">Sedulous.Input.Pipeline.InputMapAsset</string>"));
		let jumpAt = original.IndexOf("<string name=\"name\">Jump</string>");
		Test.Assert(jumpAt > 0);
		let emptyBindings = "<array name=\"bindings\" count=\"0\"/>";
		let bindingsAt = original.IndexOf(emptyBindings, jumpAt);
		Test.Assert(bindingsAt > jumpAt);

		// Jump on Space: the key binding as the input map page writes one.
		let edited = scope String(original);
		edited.Remove(bindingsAt, StringView(emptyBindings).Length);
		edited.Insert(bindingsAt, scope $"""
			<array name="bindings" count="1">
			<u8 name="source">0</u8>
			<u32 name="code">{(uint32)Sedulous.Shell.KeyCode.Space}</u32>
			<u32 name="modifiers">0</u32>
			<i32 name="device">-1</i32>
			<f32 name="deadZone">0.15</f32>
			<f32 name="scale">1</f32>
			<bool name="invert">false</bool>
			<bool name="normalize">true</bool>
			<u32 name="negX">0</u32>
			<u32 name="posX">0</u32>
			<u32 name="negY">0</u32>
			<u32 name="posY">0</u32>
			<f32 name="regionX">0</f32>
			<f32 name="regionY">0</f32>
			<f32 name="regionW">1</f32>
			<f32 name="regionH">1</f32>
			<f32 name="stickRadius">0.15</f32>
			</array>
			""");
		let stored = session.Project.SourceDb.GetInstance(Guid.Parse(guid));
		let before = scope String();
		{
			let envelope = stored.OpenEnvelope();
			defer delete envelope;
			McpTools.ReadAllText(envelope, before);
		}

		// Refusals: each leaves the stored envelope exactly as it was, and announces nothing.
		{
			let otherGuid = scope String(edited);
			otherGuid.Replace(guid, "00000000-0000-0000-0000-000000000001");
			let refused = scope String();
			CallErr(server, "asset_data_write", With(With(Obj(), "guid", guid), "xml", otherGuid), refused);
			Test.Assert(refused.Contains("is not this asset's"), refused);
			let misspelled = scope String(edited);
			misspelled.Replace("<u8 name=\"source\">", "<u8 name=\"sauce\">");
			refused.Clear();
			CallErr(server, "asset_data_write", With(With(Obj(), "guid", guid), "xml", misspelled), refused);
			Test.Assert(refused.Contains("the payload did not read"), refused);
			Test.Assert(refused.Contains("no u8 'source' at payload/"), "and says which key, where");
			let retyped = scope String(edited);
			retyped.Replace("Sedulous.Input.Pipeline.InputMapAsset", "Sedulous.Audio.Pipeline.SoundCueAsset");
			refused.Clear();
			CallErr(server, "asset_data_write", With(With(Obj(), "guid", guid), "xml", retyped), refused);
			Test.Assert(refused.Contains("typeName"), refused);
			let after = scope String();
			let envelope = stored.OpenEnvelope();
			defer delete envelope;
			McpTools.ReadAllText(envelope, after);
			Test.Assert(after == before, "a refusal writes nothing");
			Test.Assert(announced == 0);
		}

		let written = CallOk(server, "asset_data_write", With(With(Obj(), "guid", guid), "xml", edited));
		defer delete written;
		Test.Assert(written.Get("written").AsBool());
		Test.Assert(announced == 1);
		let object = stored.ReadObject();
		defer delete object;
		let map = object as Sedulous.Input.Pipeline.InputMapAsset;
		Test.Assert(map != null);
		Sedulous.Input.InputAction jump = null;
		for (let action in map.Map.Sets[0].Actions)
			if (action.Name == "Jump")
				jump = action;
		Test.Assert((jump != null) && (jump.Bindings.Count == 1));
		Test.Assert(jump.Bindings[0].Code == (uint32)Sedulous.Shell.KeyCode.Space);
		Test.Assert(jump.Bindings[0].Source == .Key);
	}

	/// project_settings_set: the settings the Project Settings dialog edits, typed like its
	/// pickers, checked in full first, saved to the manifest, and read back by project_info.
	[Test]
	public static void AnAgentSetsTheProjectsSettings()
	{
		let dir = Scratch("mcp_settings", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let creators = scope AssetCreatorRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllCreators(creators);

		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetCreateTools.Register(server, session, creators, operations);
		int changed = 0;
		session.OnSettingsChanged = new [&changed]() => { changed++; };
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Settings"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		let map = CallOk(server, "asset_create", With(With(Obj(), "creator", "Input Map"), "name", "Controls"));
		defer delete map;
		let scene = CallOk(server, "asset_create", With(With(Obj(), "creator", "Scene"), "name", "Level1"));
		defer delete scene;
		let mapId = scope String(map.Get("guid").AsString());
		let sceneId = scope String(scene.Get("guid").AsString());

		// A scene where an input map goes is refused, and the scene given beside it with it.
		let refused = scope String();
		CallErr(server, "project_settings_set", With(With(Obj(), "defaultInputMapId", sceneId), "defaultSceneId", sceneId), refused);
		Test.Assert(refused.StartsWith("`defaultInputMapId` takes an asset of type InputMapAsset; 'Level1' is of type"), refused);
		Test.Assert(changed == 0);
		// The run behavior is a key the project's code provides, in the language given beside it.
		{
			let notBehavior = scope String();
			CallErr(server, "project_settings_set", With(With(Obj(), "runBehaviorClass", "Nowhere.as"), "runBehaviorLanguage", "angelscript"), notBehavior);
			Test.Assert(notBehavior == "`runBehaviorClass`: the project's code provides no angelscript behavior 'Nowhere.as'", notBehavior);
			Test.Assert(changed == 0);
		}
		{
			let info = CallOk(server, "project_info", Obj());
			defer delete info;
			Test.Assert(info.Get("settings").Get("defaultSceneId").IsNull, "nothing changed");
			Test.Assert(info.Get("settings").Get("guiStyleSheetIds").Count == 0, "the GUI's sheets: none until set");
		}
		// The engine GUI's sheets take the whole list, in order.
		{
			// The GUI's creators name no default group, so the sheets land at the root.
			let shared = CallOk(server, "asset_create", With(With(Obj(), "creator", "GUI Style Sheet"), "name", "Shared"));
			defer delete shared;
			let game = CallOk(server, "asset_create", With(With(Obj(), "creator", "GUI Style Sheet"), "name", "Game"));
			defer delete game;
			let sheets = JsonValue.MakeArray();
			sheets.Add(JsonValue.MakeString(shared.Get("guid").AsString()));
			sheets.Add(JsonValue.MakeString(game.Get("guid").AsString()));
			let arguments = Obj();
			arguments.Set("guiStyleSheetIds", sheets);
			let set = CallOk(server, "project_settings_set", arguments);
			defer delete set;
			let listed = set.Get("settings").Get("guiStyleSheetIds");
			Test.Assert((listed.Count == 2) && (listed.At(0).Get("path").AsString() == "Shared") && (listed.At(1).Get("path").AsString() == "Game"));
			Test.Assert((session.Project.Settings.GuiStyleSheetIds.Count == 2) && (changed == 1));
			changed = 0;
		}
		// A name that is no setting is refused with the list, not ignored: the server's refusal of
		// an argument the schema does not declare.
		{
			let unknown = scope String();
			CallRefusedArgument(server, "project_settings_set", With(With(Obj(), "defaultScene", sceneId), "defaultSceneId", sceneId), unknown);
			Test.Assert(unknown.StartsWith("project_settings_set: no argument 'defaultScene' (it takes: name, defaultSceneId, defaultInputMapId,"), unknown);
			// The MSAA count is a quality level's now: no setting of the project's.
			let msaa = scope String();
			CallRefusedArgument(server, "project_settings_set", With(Obj(), "renderMsaaSamples", 4), msaa);
			Test.Assert(msaa.StartsWith("project_settings_set: no argument 'renderMsaaSamples'"), msaa);
			Test.Assert(changed == 0);
		}

		let set = CallOk(server, "project_settings_set", With(With(Obj(), "defaultInputMapId", mapId), "defaultSceneId", sceneId));
		defer delete set;
		Test.Assert(changed == 1);
		Test.Assert(set.Get("settings").Get("defaultInputMapId").Get("path").AsString() == "Controls");
		Test.Assert(set.Get("settings").Get("defaultSceneId").Get("path").AsString() == "Scenes/Level1");
		Test.Assert(set.Get("settings").Get("renderMsaaSamples") == null, "the quality levels hold the count");
		Test.Assert(session.Project.Settings.DefaultScene == "Scenes/Level1", "the path mirror follows");

		// Saved: a reopen reads it from the manifest; then "" clears one and leaves the rest.
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));
		{
			let info = CallOk(server, "project_info", Obj());
			defer delete info;
			Test.Assert(info.Get("settings").Get("defaultInputMapId").Get("guid").AsString() == mapId);
		}
		let cleared = CallOk(server, "project_settings_set", With(Obj(), "defaultInputMapId", ""));
		defer delete cleared;
		Test.Assert(cleared.Get("settings").Get("defaultInputMapId").IsNull);
		Test.Assert(cleared.Get("settings").Get("defaultSceneId").Get("guid").AsString() == sceneId);

		// The display: the render resolution and fit, the window, choices by their cases'
		// names; a bad name or size is refused whole.
		{
			let display = CallOk(server, "project_settings_set", With(With(With(With(With(Obj(), "renderWidth", 640), "renderHeight", 360), "renderFit", "IntegerScale"), "windowMode", "Borderless"), "windowWidth", 1920));
			defer delete display;
			let settings = display.Get("settings");
			Test.Assert((settings.Get("renderWidth").AsInt() == 640) && (settings.Get("renderHeight").AsInt() == 360) && (settings.Get("renderFit").AsString() == "IntegerScale"));
			Test.Assert((settings.Get("windowMode").AsString() == "Borderless") && (settings.Get("windowWidth").AsInt() == 1920) && (settings.Get("windowHeight").AsInt() == 720));
			Test.Assert((session.Project.Settings.RenderFit == .IntegerScale) && (session.Project.Settings.WindowMode == .Borderless));
			let tooNarrow = scope String();
			CallErr(server, "project_settings_set", With(With(Obj(), "windowWidth", 0), "renderWidth", 100), tooNarrow);
			Test.Assert(tooNarrow.Contains("`windowWidth` takes 1 to 16384"), tooNarrow);
			// A choice outside its cases is refused by the schema, which lists them.
			{
				let response = CallResponse(server, "project_settings_set", With(With(Obj(), "windowMode", "borderless"), "renderWidth", 100));
				defer delete response;
				Test.Assert(response.Get("error") != null);
			}
			// The check itself refuses one too, naming the cases, for a caller with no schema.
			{
				let fields = scope List<System.Reflection.FieldInfo>();
				SettingFields.Of(typeof(ProjectSettings), fields);
				let changes = scope List<ReflectedFields.Change>();
				defer ClearAndDeleteItems(changes);
				let arguments = With(Obj(), "windowMode", "borderless");
				defer delete arguments;
				let error = scope String();
				Test.Assert(!ReflectedFields.Check(arguments, fields, session.Project.SourceDb, changes, error));
				Test.Assert(error == "`windowMode` takes Windowed, Fullscreen, Borderless", error);
			}
			Test.Assert(session.Project.Settings.RenderWidth == 640, "nothing changed");
		}

		// The quality levels: Render Quality assets made by asset_create, listed in an options
		// menu's order, and a default that must be one of them (as the list stands after the call).
		{
			changed = 0;
			let lowMade = CallOk(server, "asset_create", With(With(Obj(), "creator", "Render Quality"), "name", "Low"));
			defer delete lowMade;
			let highMade = CallOk(server, "asset_create", With(With(Obj(), "creator", "Render Quality"), "name", "High"));
			defer delete highMade;
			let low = scope String(lowMade.Get("guid").AsString());
			let high = scope String(highMade.Get("guid").AsString());
			JsonValue Quality(Span<StringView> ids, StringView startsAt)
			{
				let list = JsonValue.MakeArray();
				for (let id in ids)
					list.Add(JsonValue.MakeString(id));
				let arguments = Obj();
				arguments.Set("qualityLevelIds", list);
				arguments.Set("defaultQualityId", JsonValue.MakeString(startsAt));
				return arguments;
			}

			let outside = scope String();
			CallErr(server, "project_settings_set", Quality(scope StringView[](low), high), outside);
			Test.Assert(outside.StartsWith("`defaultQualityId` must be one of `qualityLevelIds`"), outside);
			let notALevel = scope String();
			CallErr(server, "project_settings_set", Quality(scope StringView[](low, sceneId), ""), notALevel);
			Test.Assert(notALevel.StartsWith("`qualityLevelIds[1]` takes an asset of type RenderQualityAsset"), notALevel);
			Test.Assert(changed == 0);

			let levels = CallOk(server, "project_settings_set", Quality(scope StringView[](low, high), high));
			defer delete levels;
			let listed = levels.Get("settings").Get("qualityLevelIds");
			Test.Assert((listed.Count == 2) && (listed.At(0).Get("guid").AsString() == low));
			Test.Assert(levels.Get("settings").Get("defaultQualityId").Get("guid").AsString() == high);
			Test.Assert(changed == 1);

			// Taking the default's level out of the list alone is refused; clearing both is not.
			let lowOnly = JsonValue.MakeArray();
			lowOnly.Add(JsonValue.MakeString(low));
			let alone = Obj();
			alone.Set("qualityLevelIds", lowOnly);
			let stranded = scope String();
			CallErr(server, "project_settings_set", alone, stranded);
			Test.Assert(stranded.StartsWith("`defaultQualityId` must be one of"), stranded);
			Test.Assert(session.Project.Settings.QualityLevelIds.Count == 2, "nothing changed");
			let none = CallOk(server, "project_settings_set", Quality(.(), ""));
			defer delete none;
			Test.Assert(none.Get("settings").Get("qualityLevelIds").Count == 0);
			Test.Assert(none.Get("settings").Get("defaultQualityId").IsNull);
		}
	}

	/// Every enum an input map stores as a number is one type_info names the cases of: an agent
	/// editing bindings through asset_data_write reads the codes against these.
	[Test]
	public static void TypeInfoNamesEveryInputCode()
	{
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		ReflectionTools.Register(server);
		(StringView type, StringView ns, StringView someCase)[?] expected = .(
			("KeyCode", "Sedulous.Shell", "Space"),
			("MouseButton", "Sedulous.Shell", "Left"),
			("GamepadButton", "Sedulous.Shell", "South"),
			("GamepadAxis", "Sedulous.Shell", "LeftX"),
			("StickCode", "Sedulous.Input", "Right"),
			("MouseAxisCode", "Sedulous.Input", "Wheel"),
			("BindingSource", "Sedulous.Input", "Composite2D"));
		for (let entry in expected)
		{
			let info = CallOk(server, "type_info", With(With(Obj(), "type", entry.type), "namespace", entry.ns));
			defer delete info;
			let cases = info.Get("enum");
			Test.Assert(cases != null, scope $"{entry.ns}.{entry.type} lists no cases");
			Test.Assert(Named(cases, "name", entry.someCase) != null, scope $"{entry.type} has no case '{entry.someCase}'");
		}
	}

	/// A model imported through the headless host gets its prefab, as in the editor: the host
	/// runs PipelineRegistration.AfterImport after every import. With the prefab option off it
	/// gets none, and the scene option adds a scene.
	[Test]
	public static void AHeadlessModelImportGeneratesItsPrefab()
	{
		let dir = Scratch("mcp_model_prefab", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let dataRoot = scope String();
		FindDataRoot(dataRoot);
		Test.Assert(!dataRoot.IsEmpty);
		let duck = PathJoin(dataRoot, "Samples/Models/Duck/glTF/Duck.gltf", .. scope .());
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllImporters(importers);

		let server = scope McpServer();
		AllowScratch(server, true); // the scratch folder and the engine's data (the duck), as a host allows them
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		AssetTools.Register(server, session);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		operations.OnImported = new (primary, options) => { PipelineRegistration.AfterImport(primary, options); };
		AssetWriteTools.Register(server, session, importers, operations);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Models"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		int CountOfType(StringView suffix)
		{
			let listed = CallOk(server, "asset_list", Obj());
			defer delete listed;
			int count = 0;
			let assets = listed.Get("assets");
			for (int i < assets.Count)
				if (assets.At(i).Get("type").AsString().EndsWith(suffix))
					count++;
			return count;
		}

		delete CallOk(server, "asset_import", With(With(Obj(), "source", duck), "group", "Plain"));
		Test.Assert(CountOfType(".PrefabDocument") == 1, "the default: a prefab");
		Test.Assert(CountOfType(".SceneDocument") == 0);

		let noPrefab = With(With(Obj(), "source", duck), "group", "Bare");
		let options = JsonValue.MakeObject();
		options.Set("Generate prefab", JsonValue.MakeBool(false));
		options.Set("Generate scene", JsonValue.MakeBool(true));
		noPrefab.Set("options", options);
		delete CallOk(server, "asset_import", noPrefab);
		Test.Assert(CountOfType(".PrefabDocument") == 1, "no second prefab");
		Test.Assert(CountOfType(".SceneDocument") == 1, "the scene it asked for");
	}

	/// A path a tool takes is used only inside the folders the host allows: the project it
	/// opened and the folders it named. Elsewhere the call is refused before anything is read or
	/// written, naming what is allowed; a plugin's package stays inside the project. The tools that
	/// reach outside the project say so with openWorldHint.
	[Test]
	public static void APathOutsideTheAllowedFoldersIsRefused()
	{
		let dir = Scratch("mcp_path_policy", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllImporters(importers);
		let server = scope McpServer();
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		ProjectExportTool.Register(server, session, operations);
		PluginTools.Register(server, session);

		// Nothing allowed yet: not even the scratch folder.
		let refused = scope String();
		CallErr(server, "project_create", With(With(Obj(), "directory", dir), "name", "Policy"), refused);
		Test.Assert(refused.Contains("outside the folders this host allows"), refused);
		Test.Assert(!DirectoryExists(dir), "nothing was created");

		AllowScratch(server);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Policy"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));
		Test.Assert(server.Paths.Project == PathNormalizeLexically(dir, .. scope .()), "the opened project is allowed");

		CallErr(server, "asset_import", With(Obj(), "source", "/mcp_outside_folder/rock.png"), refused..Clear());
		Test.Assert(refused.Contains("'/mcp_outside_folder/rock.png' is outside") && refused.Contains("--allow-path"), refused);
		CallErr(server, "project_export", With(Obj(), "out", "/mcp_outside_folder/Dist"), refused..Clear());
		Test.Assert(refused.Contains("is outside the folders this host allows"), refused);
		CallErr(server, "plugin_enable", With(With(Obj(), "id", "game"), "path", "../Elsewhere"), refused..Clear());
		Test.Assert(refused.Contains("'../Elsewhere' is not a path inside the project"), refused);
		Test.Assert(session.Project.Settings.FindPlugin("game") == null, "refused: the list is as it was");

		let listed = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
		defer delete listed;
		let tools = listed.Get("result").Get("tools");
		for (let name in scope StringView[]("project_create", "project_open", "asset_import", "project_export"))
		{
			let tool = Named(tools, "name", name);
			Test.Assert((tool != null) && tool.Get("annotations").Get("openWorldHint").AsBool(), scope $"{name} says it reaches outside the project");
		}
		Test.Assert(!Named(tools, "name", "asset_cook").Get("annotations").Get("openWorldHint").AsBool());
	}

	/// A project lists folders outside it for its tools (a game's sources beside it). Opened by an
	/// agent through the headless host, which has no one to ask, it reaches only those the user
	/// approved in the editor, and says which it does not.
	[Test]
	public static void ProjectOpenReachesTheMcpFoldersTheUserApprovedAndNamesTheRest()
	{
		let answersDir = Scratch("mcp_open_folders_answers", .. scope .());
		defer RemoveDirectoryRecursive(answersDir);
		Test.Assert(CreateDirectory(answersDir));
		let dir = Scratch("mcp_open_folders_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(Sedulous.Editor.Project.EditorProject.Create(dir, "Folders") case .Ok);
		let listed = scope List<String>();
		defer { ClearAndDeleteItems!(listed); }
		{
			let project = Sedulous.Editor.Project.EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			project.Settings.McpFolders.Add(new .("../mcp_open_folders_game"));
			project.Settings.McpFolders.Add(new .("../mcp_open_folders_art"));
			Test.Assert(project.SaveSettings() case .Ok);
			Sedulous.Editor.Project.McpFolders.Resolve(project.Directory, project.Settings, listed);
			let store = scope Sedulous.Settings.Settings();
			let projectKey = Sedulous.Editor.Project.McpFolders.ProjectKey(project.Directory, .. scope .());
			store.Section<Sedulous.Editor.Project.McpFolderAnswers>().Record(projectKey, listed[0], true);
			Test.Assert(Sedulous.Editor.Project.McpFolders.Save(scope NativeFileSystem(answersDir), store) case .Ok);
		}
		Test.Assert(listed.Count == 2);

		let server = scope McpServer();
		server.Paths.AddFolder(dir); // the project alone: the folders beside it are the answers' to give
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner, "", answersDir);
		let opened = CallOk(server, "project_open", With(Obj(), "directory", dir));
		defer delete opened;
		Test.Assert(opened.Get("mcpFolders").Count == 1);
		Test.Assert(opened.Get("mcpFolders").At(0).AsString() == listed[0]);
		Test.Assert(opened.Get("mcpFoldersNotApproved").Count == 1);
		Test.Assert(opened.Get("mcpFoldersNotApproved").At(0).AsString() == listed[1]);
		let resolved = scope String();
		let refusal = scope String();
		Test.Assert(server.Paths.Check(PathJoin(listed[0], "generated/Hud.xml", .. scope .()), resolved, refusal), refusal);
		Test.Assert(!server.Paths.Check(PathJoin(listed[1], "Rock.glb", .. scope .()), resolved, refusal));
	}
}
