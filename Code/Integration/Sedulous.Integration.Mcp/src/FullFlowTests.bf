using System;
using Sedulous.Content;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Engine.Composition;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.ModelImporter;
using Sedulous.Pipeline.Registration;
using Sedulous.Script.Pipeline;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;
using static Sedulous.Integration.Mcp.McpCalls;
using Sedulous.VFS;

namespace Sedulous.Integration.Mcp;

/// ONE sequence through the tools in the order the guide teaches: create, open, import a
/// real source (the starter), cook it clean, write a scene from a real save, validate it
/// by guid, and read the project as sound with nothing dirty and nothing failed.
static class FullFlowTests
{
	[Test]
	public static void TheFullAgentFlow()
	{
		let dir = Scratch("mcp_full_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		AngelScriptAsItsPluginRegisters(); // the language the flow writes; this host loads no plugins
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllImporters(importers);

		// The flow runs over the SHARED engine surface (what every host serves) plus the
		// stdio host's project_create and project_open.
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let logBuffer = scope EditorLogBuffer();
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		let operations = scope InlineProjectOperations(session, builders, "", "");
		EngineTools.Register(server, session, builders, importers, scope AssetCreatorRegistry(), logBuffer, scope EngineToolPaths(), operations);
		ProjectOpenTools.Register(server, session, owner);

		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Full"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		// A real source: the backend's own behavior starter, on disk.
		let starter = scope String();
		ScriptLanguageCooks.Find("angelscript").NewAssetTemplate(.Entity, "", starter);
		let sourcePath = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "mcp_full_starter.as", .. scope .());
		defer DeleteFile(sourcePath);
		File.WriteAllText(sourcePath, starter).IgnoreError();
		let imported = CallOk(server, "asset_import", With(With(Obj(), "source", sourcePath), "group", "scripts"));
		defer delete imported;
		Test.Assert(imported.Get("type").AsString() == typeof(ScriptClassAsset).GetFullName(.. scope .()));

		let cooked = CallOk(server, "asset_cook", Obj());
		defer delete cooked;
		Test.Assert(cooked.Get("cooked").AsInt() >= 1);
		Test.Assert(cooked.Get("failed").AsInt() == 0);

		// A scene from a real save, written through the tool and validated by guid.
		let xml = scope String();
		{
			let authored = scope Scene("hub");
			EngineSceneComposition.AddAllSceneManagers(authored);
			let root = authored.CreateEntity("root");
			authored.SetParent(authored.CreateEntity("child"), root);
			let seed = session.Project.SourceDb.RootGroup.CreateInstance("seed", McpTools.cSceneDocument);
			Test.Assert(SceneStorage.SaveScene(authored, seed) case .Ok);
			Test.Assert(McpTools.ReadSceneStream(seed, xml));
			Test.Assert(session.Project.SourceDb.DeleteInstance(seed.Id) case .Ok);
		}
		let written = CallOk(server, "scene_write", With(With(Obj(), "xml", xml), "name", "hub"));
		defer delete written;
		let valid = CallOk(server, "scene_validate", With(Obj(), "guid", written.Get("guid").AsString()));
		defer delete valid;
		Test.Assert(valid.Get("valid").AsBool());
		Test.Assert(valid.Get("componentValidation").AsString() == "full");

		let health = CallOk(server, "project_health", Obj());
		defer delete health;
		Test.Assert(health.Get("sound").AsBool());
		Test.Assert(health.Get("dirty").AsInt() == 0, scope $"{health.Get("dirty").AsInt()} dirty");
		Test.Assert(health.Get("failedCooks").AsInt() == 0);
		Test.Assert(health.Get("missingBehaviors").Count == 0);

		// A scene naming a behavior the code provides, and one it does not (a misspelt key): only
		// the second is missing, placed by its scene and entity, with the key it likely meant.
		{
			let code = session.Project.CodeRoot(.. scope .());
			Directory.CreateDirectory(code).IgnoreError();
			File.WriteAllText(PathJoin(code, "Mover.as", .. scope .()), starter).IgnoreError();
			let authored = scope Scene("level2");
			EngineSceneComposition.AddAllSceneManagers(authored);
			let behaviors = authored.GetSystem<Sedulous.Engine.Behavior.BehaviorComponentManager>();
			Test.Assert(behaviors != null);
			Test.Assert(behaviors.AddBehavior(authored.CreateEntity("hero"), "angelscript", "Mover.as"));
			Test.Assert(behaviors.AddBehavior(authored.CreateEntity("ghost"), "angelscript", "Movr.as"));
			let level2 = session.Project.SourceDb.RootGroup.CreateInstance("level2", McpTools.cSceneDocument);
			Test.Assert(level2 != null);
			Test.Assert(SceneStorage.SaveScene(authored, level2) case .Ok);
		}
		let named = CallOk(server, "project_health", Obj());
		defer delete named;
		Test.Assert(!named.Get("sound").AsBool());
		let missing = named.Get("missingBehaviors");
		Test.Assert(missing.Count == 1, missing.ToString(.. scope .()));
		Test.Assert(missing.At(0).Get("where").AsString() == "level2, entity ghost", scope String(missing.At(0).Get("where").AsString()));
		Test.Assert(missing.At(0).Get("language").AsString() == "angelscript");
		Test.Assert(missing.At(0).Get("class").AsString() == "Movr.as");
		Test.Assert((missing.At(0).Get("nearest").Count == 1) && (missing.At(0).Get("nearest").At(0).AsString() == "Mover.as"));
		Test.Assert(named.Get("danglingRefs").Count == 0, "a behavior is code, not an asset reference");
	}

	/// EngineTools registers exactly cEngineToolCount tools: the surface every host serves,
	/// and only that.
	[Test]
	public static void EngineToolsRegistersExactlyTheSharedSurface()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let logBuffer = scope EditorLogBuffer();
		let session = scope ProjectSession();

		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let operations = scope InlineProjectOperations(session, builders, "", "");
		EngineTools.Register(server, session, builders, importers, scope AssetCreatorRegistry(), logBuffer, scope EngineToolPaths(), operations);
		Test.Assert(server.ToolCount == EngineTools.cEngineToolCount, scope $"{server.ToolCount} tools");

		let listed = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
		defer delete listed;
		let tools = listed.Get("result").Get("tools");
		bool Has(StringView name)
		{
			for (int i < tools.Count)
				if (tools.At(i).Get("name").AsString() == name)
					return true;
			return false;
		}
		// Spot checks across the families the root gathers ...
		Test.Assert(Has("type_list"));
		Test.Assert(Has("script_api"));
		Test.Assert(Has("project_info"));
		Test.Assert(Has("asset_cook"));
		Test.Assert(Has("scene_write"));
		Test.Assert(Has("project_export"));
		Test.Assert(Has("export_presets") && Has("export_preset_set"));
		Test.Assert(Has("asset_delete"));
		Test.Assert(Has("asset_rename"));
		Test.Assert(Has("known_issues"));
		// ... and what a HOST adds itself: never part of the shared surface.
		Test.Assert(!Has("project_open"));
		Test.Assert(!Has("project_create"));
		Test.Assert(!Has("host_info"));
	}

	/// LocateShippingDocs walks up to the checkout layout, accepts the distribution layout,
	/// and leaves a miss empty.
	[Test]
	public static void LocateShippingDocsFindsTheCheckoutAndTheDistribution()
	{
		RemoveDirectoryRecursive("mcp_docs_checkout");
		RemoveDirectoryRecursive("mcp_docs_dist");
		defer { RemoveDirectoryRecursive("mcp_docs_checkout"); RemoveDirectoryRecursive("mcp_docs_dist"); }
		for (let d in scope String[]("mcp_docs_checkout", "mcp_docs_checkout/Documentation",
			"mcp_docs_checkout/Documentation/Shipping", "mcp_docs_checkout/Bin", "mcp_docs_checkout/Bin/Debug",
			"mcp_docs_dist", "mcp_docs_dist/tool"))
			CreateDirectory(d);
		File.WriteAllText("mcp_docs_checkout/Documentation/Shipping/KnownIssues.md", "# known").IgnoreError();
		File.WriteAllText("mcp_docs_checkout/Documentation/Shipping/McpGuide.md", "# guide").IgnoreError();
		File.WriteAllText("mcp_docs_dist/KnownIssues.md", "# staged").IgnoreError();

		// The engine checkout: the executable sits under Bin, the docs two levels up.
		{
			let paths = scope EngineToolPaths();
			paths.LocateShippingDocs(scope StringView[]("mcp_docs_checkout/Bin/Debug"));
			Test.Assert(paths.ShippingDocsDir == "mcp_docs_checkout/Documentation/Shipping");
			Test.Assert(paths.KnownIssues == "mcp_docs_checkout/Documentation/Shipping/KnownIssues.md");
		}
		// A distribution: KnownIssues.md staged beside the tool, no docs directory at all.
		{
			let paths = scope EngineToolPaths();
			paths.LocateShippingDocs(scope StringView[]("mcp_docs_dist/tool"));
			Test.Assert(paths.KnownIssues == "mcp_docs_dist/KnownIssues.md");
			Test.Assert(paths.ShippingDocsDir.IsEmpty);
		}
		// A later start fills what an earlier one could not.
		{
			let paths = scope EngineToolPaths();
			paths.LocateShippingDocs(scope StringView[]("mcp_docs_dist/tool", "mcp_docs_checkout/Bin/Debug"));
			Test.Assert(paths.KnownIssues == "mcp_docs_dist/KnownIssues.md"); // the first hit stands
			Test.Assert(paths.ShippingDocsDir == "mcp_docs_checkout/Documentation/Shipping");
		}
		// Nowhere: both fields stay empty and nothing is invented.
		{
			let paths = scope EngineToolPaths();
			paths.LocateShippingDocs(scope StringView[]("mcp_docs_nowhere/q"));
			Test.Assert(paths.KnownIssues.IsEmpty);
			Test.Assert(paths.ShippingDocsDir.IsEmpty);
		}
	}

	/// A host whose operations take several pumps: every step answers not yet until the
	/// configured entry, then the outcome. The shape of the editor's background services,
	/// minus the services.
	class SlowOperations : IProjectOperations
	{
		public int AnswerOnEntry = 3;
		public int CookEntries = 0;
		public int ImportEntries = 0;
		public int ExportEntries = 0;
		public bool RefuseCook = false;

		public OperationStep Cook(ToolCall call, bool force, ref CookOutcome outOutcome, String outError)
		{
			CookEntries++;
			if (RefuseCook)
			{
				outError.Set("a cook is already running (the editor's build lock)");
				return .Failed;
			}
			if (CookEntries < AnswerOnEntry)
				return .NotYet;
			outOutcome.Planned = force ? 7 : 2;
			outOutcome.Cooked = outOutcome.Planned;
			return .Finished;
		}

		/// What the last import's model options said, when it had them.
		public bool SawModelOptions = false;
		public bool SawCollision = false;
		public bool SawPrefab = false;
		public float SawScale = 1.0f;
		public ModelUpAxis SawUpAxis = .Y;
		/// The parts on the last import's selection with settings of their own: "<part> <setting>"
		/// for each flag on.
		public List<String> SawPartFlags = new .() ~ DeleteContainerAndItems!(_);
		public int SawParts = 0;

		public OperationStep Import(ToolCall call, ImportRequest request, ImportOutcome outOutcome, String outError)
		{
			ImportEntries++;
			SawParts = 0;
			ClearAndDeleteItems!(SawPartFlags);
			if (request.Options != null)
			{
				for (let part in request.Options.Selection.Entries)
				{
					if (part.Settings == null)
						continue;
					SawParts++;
					let settings = scope List<ImportSetting>();
					ImportOptions.SettingsOf(part.Settings, settings);
					for (let setting in settings)
					{
						if ((setting.Field.FieldType == typeof(bool)) && *(bool*)setting.Address)
							SawPartFlags.Add(new $"{part.SourceName} {ImportOptions.SettingLabel(setting.Field, .. scope .())}");
					}
				}
			}
			if (let model = request.Options as ModelImportOptions)
			{
				SawModelOptions = true;
				let collision = model.FindBoolSetting("GenerateCollision"); // physics' setting, beside the model's
				SawCollision = (collision != null) && *collision;
				SawPrefab = model.GeneratePrefab;
				SawScale = model.Scale;
				SawUpAxis = model.UpAxis;
			}
			if (ImportEntries < AnswerOnEntry)
				return .NotYet;
			outOutcome.Name.Set("Mover");
			return .Finished;
		}

		public OperationStep Export(ToolCall call, ExportRequest request, ExportResult outResult, String outError)
		{
			ExportEntries++;
			if (ExportEntries < AnswerOnEntry)
				return .NotYet;
			PathJoin(request.OutRoot, request.Preset.Name, outResult.OutputDir);
			outResult.FilesStaged = 1;
			return .Finished;
		}

		public OperationStep Create(ToolCall call, CreateRequest request, CreateOutcome outOutcome, String outError)
		{
			outError.Append("not used here");
			return .Failed;
		}

		public OperationStep Delete(ToolCall call, Guid id, String outError)
		{
			outError.Append("not used here");
			return .Failed;
		}

		public OperationStep Rename(ToolCall call, Guid id, StringView name, String outError)
		{
			outError.Append("this host renames nothing");
			return .Failed;
		}
	}

	private static String ToolCallLine(StringView tool, StringView argumentsJson, String outLine)
	{
		outLine.AppendF("{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{{\"name\":\"{}\",\"arguments\":{}}}}}", tool, argumentsJson);
		return outLine;
	}

	/// Handles a line expected to be answered: the parsed response, OWNED by the caller.
	private static JsonValue Answered(McpServer server, StringView line)
	{
		let reply = scope String();
		Test.Assert(server.HandleLine(line, reply) == .Answered);
		return JsonValue.Parse(reply);
	}

	/// The write tools ride a host's operations: not finished until the host says so, then the
	/// shared result shape; a refusal is the tool's error.
	[Test]
	public static void TheWriteToolsRideAHostsOperations()
	{
		let dir = Scratch("mcp_slow_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllImporters(importers);

		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		let slow = scope SlowOperations();
		ProjectOpenTools.Register(server, session, owner);
		AssetWriteTools.Register(server, session, importers, slow);
		ProjectExportTool.Register(server, session, slow);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Slow"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));
		let ignored = scope String();

		// asset_cook: two not yet re-entries with the SAME line, then the counts.
		let cook = ToolCallLine("asset_cook", "{\"force\":true}", .. scope .());
		Test.Assert(server.HandleLine(cook, ignored) == .NotFinished);
		Test.Assert(server.HandleLine(cook, ignored) == .NotFinished);
		{
			let response = Answered(server, cook);
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool());
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(payload.Get("planned").AsInt() == 7);
		}
		Test.Assert(slow.CookEntries == 3);

		// asset_import: the routing refusal never reaches the operations; a routed file does.
		{
			let response = Answered(server, ToolCallLine("asset_import", "{\"source\":\"nothing.zzz\"}", .. scope .()));
			defer delete response;
			let result = response.Get("result");
			Test.Assert(result.Get("isError").AsBool());
		}
		Test.Assert(slow.ImportEntries == 0);
		// A vector image, not a script: the tool's routing is under test, and no language is here.
		let import = ToolCallLine("asset_import", "{\"source\":\"Mover.svg\"}", .. scope .());
		Test.Assert(server.HandleLine(import, ignored) == .NotFinished);
		Test.Assert(server.HandleLine(import, ignored) == .NotFinished);
		{
			let response = Answered(server, import);
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool());
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(payload.Get("name").AsString() == "Mover");
			Test.Assert(!payload.Has("options"), "the vector image importer has no options");
		}
		Test.Assert(!slow.SawModelOptions);

		// The importer's options: the dialog's toggles by label, case and spaces ignored; the
		// rest keep their defaults, and the result lists them all.
		{
			let response = Answered(server, ToolCallLine("asset_import", "{\"source\":\"Hero.gltf\",\"options\":{\"generateCollision\":true}}", .. scope .()));
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool(), scope String(result.Get("content").At(0).Get("text").AsString()));
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(payload.Get("options").Get("Generate collision").AsBool());
			Test.Assert(payload.Get("options").Get("Generate prefab").AsBool(), "a default kept");
			Test.Assert(slow.SawModelOptions && slow.SawCollision && slow.SawPrefab);
		}
		{
			let response = Answered(server, ToolCallLine("asset_import", "{\"source\":\"Hero.gltf\",\"options\":{\"wings\":true}}", .. scope .()));
			defer delete response;
			let text = response.Get("result").Get("content").At(0).Get("text").AsString();
			Test.Assert(text.StartsWith("the Model importer has no option 'wings'; its options are: Scale, Up axis, Textures, Materials"), scope String(text));
			let none = Answered(server, ToolCallLine("asset_import", "{\"source\":\"Mover.svg\",\"options\":{\"x\":true}}", .. scope .()));
			defer delete none;
			Test.Assert(none.Get("result").Get("content").At(0).Get("text").AsString().EndsWith("its options are: none"));
		}
		// A texture's usage brings its colour space; a colour space asked for as well is kept as asked.
		{
			let response = Answered(server, ToolCallLine("asset_import", "{\"source\":\"wall.png\",\"importer\":\"Texture\",\"options\":{\"Usage\":\"Mask\"}}", .. scope .()));
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool(), scope String(result.Get("content").At(0).Get("text").AsString()));
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(payload.Get("options").Get("Usage").AsString() == "Mask");
			Test.Assert(payload.Get("options").Get("Colour space").AsString() == "Linear", "a mask is data");
		}
		{
			let response = Answered(server, ToolCallLine("asset_import", "{\"source\":\"wall.png\",\"importer\":\"Texture\",\"options\":{\"Usage\":\"Mask\",\"Colour space\":\"Srgb\"}}", .. scope .()));
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool(), scope String(result.Get("content").At(0).Get("text").AsString()));
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(payload.Get("options").Get("Colour space").AsString() == "Srgb", "asked for: kept");
		}
		// A number, and a choice by its case's name; the result lists them so.
		{
			let response = Answered(server, ToolCallLine("asset_import", "{\"source\":\"Hero.gltf\",\"options\":{\"Scale\":0.01,\"up axis\":\"Z\"}}", .. scope .()));
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool(), scope String(result.Get("content").At(0).Get("text").AsString()));
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(Math.Abs(payload.Get("options").Get("Scale").AsNumber() - 0.01) < 1e-6);
			Test.Assert(payload.Get("options").Get("Up axis").AsString() == "Z");
			Test.Assert(Math.Abs(slow.SawScale - 0.01f) < 1e-6f);
			Test.Assert(slow.SawUpAxis == .Z);
		}
		{
			let badChoice = Answered(server, ToolCallLine("asset_import", "{\"source\":\"Hero.gltf\",\"options\":{\"Up axis\":\"X\"}}", .. scope .()));
			defer delete badChoice;
			Test.Assert(badChoice.Get("result").Get("content").At(0).Get("text").AsString() == "option 'Up axis' takes Y, Z");
			let badNumber = Answered(server, ToolCallLine("asset_import", "{\"source\":\"Hero.gltf\",\"options\":{\"Scale\":true}}", .. scope .()));
			defer delete badNumber;
			Test.Assert(badNumber.Get("result").Get("content").At(0).Get("text").AsString() == "option 'Scale' takes a number");
		}

		// A part's own settings: a clip by its name in the file, a setting by its label; the import
		// gets the clip on its selection with them, and the result lists them.
		{
			server.Paths.AddFolder(FindDataRoot(.. scope .())); // the engine's test models, as a host allows
			let fox = PathJoin(FindDataRoot(.. scope .()), "Tests/Models/FoxNested/glTF/Fox.gltf", .. scope .());
			let call = scope String();
			call.AppendF("{{\"source\":\"{}\",\"parts\":{{\"Run\":{{\"loop\":true,\"Root travel\":false}}}}}}", fox);
			slow.ImportEntries = slow.AnswerOnEntry; // the host answers at once
			let response = Answered(server, ToolCallLine("asset_import", call, .. scope .()));
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool(), scope String(result.Get("content").At(0).Get("text").AsString()));
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(payload.Get("parts").Get("Run").Get("Loop").AsBool());
			Test.Assert(!payload.Get("parts").Get("Run").Get("Root travel").AsBool());
			Test.Assert(slow.SawParts == 1);
			Test.Assert((slow.SawPartFlags.Count == 1) && (slow.SawPartFlags[0] == "Run Loop"));

			let noPart = scope String();
			noPart.AppendF("{{\"source\":\"{}\",\"parts\":{{\"Jump\":{{\"Loop\":true}}}}}}", fox);
			slow.ImportEntries = slow.AnswerOnEntry;
			let jump = Answered(server, ToolCallLine("asset_import", noPart, .. scope .()));
			defer delete jump;
			let jumpText = jump.Get("result").Get("content").At(0).Get("text").AsString();
			Test.Assert(jumpText.StartsWith("this file has no part 'Jump' with settings; its parts that have them are: "), scope String(jumpText));
			let noSetting = scope String();
			noSetting.AppendF("{{\"source\":\"{}\",\"parts\":{{\"Run\":{{\"Wings\":true}}}}}}", fox);
			slow.ImportEntries = slow.AnswerOnEntry;
			let wings = Answered(server, ToolCallLine("asset_import", noSetting, .. scope .()));
			defer delete wings;
			let wingsText = wings.Get("result").Get("content").At(0).Get("text").AsString();
			Test.Assert(wingsText.StartsWith("part 'Run' has no setting 'Wings'; its settings are: Loop"), scope String(wingsText));
		}

		// project_export: the preset is resolved by the tool (the synthesized host preset
		// here), the work by the operations.
		let export = ToolCallLine("project_export", "{}", .. scope .());
		Test.Assert(server.HandleLine(export, ignored) == .NotFinished);
		Test.Assert(server.HandleLine(export, ignored) == .NotFinished);
		{
			let response = Answered(server, export);
			defer delete response;
			let result = response.Get("result");
			Test.Assert(!result.Get("isError").AsBool());
			let payload = JsonValue.Parse(result.Get("content").At(0).Get("text").AsString());
			defer delete payload;
			Test.Assert(payload.Get("filesStaged").AsInt() == 1);
		}
		Test.Assert(slow.ExportEntries == 3);

		// A refusal from the operations is the tool's error text, at once.
		slow.RefuseCook = true;
		{
			let response = Answered(server, cook);
			defer delete response;
			let result = response.Get("result");
			Test.Assert(result.Get("isError").AsBool());
			Test.Assert(result.Get("content").At(0).Get("text").AsString() == "a cook is already running (the editor's build lock)");
		}
	}

	/// A two phase importer: the worker "reads" the file into a payload, placement puts the
	/// asset in the group, and one deferred stream write carries the bulk.
	class TwoPhaseImporter : IFileImporter
	{
		public int Prepares = 0;
		public bool SawPrepared = false;

		public StringView Label => "TwoPhase";
		public bool Accepts(StringView @extension) => @extension == "two";
		public bool WantsWorkerPrepare => true;

		public Object PrepareOnWorker(StringView sourcePath)
		{
			Prepares++;
			return new Object();
		}

		public Result<Instance, ErrorCode> Import(StringView sourcePath, ImportContext context, Group group,
			ImportOptions options, Object prepared, List<DeferredImportWrite> deferredWrites)
		{
			SawPrepared = (prepared != null);
			let instance = group.CreateInstance("Imported", "Tests.Blob");
			if (deferredWrites != null)
			{
				let write = new DeferredImportWrite();
				write.Instance = instance;
				write.StreamName.Set("bulk");
				write.Owned.Add(7);
				write.Owned.Add(9);
				deferredWrites.Add(write);
			}
			return instance;
		}
	}

	/// The stdio host's import is the editor's path run inline: the worker prepare, the
	/// placement with a deferred list, then the flush, each timed, and the bulk lands.
	[Test]
	public static void TheInlineImportRunsTheTwoPhasePath()
	{
		let dir = Scratch("mcp_inline_import", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Inline") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let session = scope ProjectSession();
		session.Project = project;
		let builders = scope BuilderRegistry();
		let operations = scope InlineProjectOperations(session, builders, "", "");
		let importer = scope TwoPhaseImporter();
		ImportRequest request = .();
		request.Source = "anything.two";
		request.Importer = importer;
		let outcome = scope ImportOutcome();
		let error = scope String();
		Test.Assert(operations.Import(scope ToolCall(), request, outcome, error) == .Finished, error);
		Test.Assert(importer.Prepares == 1);
		Test.Assert(importer.SawPrepared, "placement received the worker's payload");
		Test.Assert(outcome.DeferredWrites == 1);
		Test.Assert(outcome.Name == "Imported");
		Test.Assert(outcome.TypeNamespace == "Tests");
		let instance = project.SourceDb.GetInstance(outcome.Id);
		Test.Assert(instance != null);
		let bulk = instance.ReadData("bulk");
		Test.Assert(bulk != null, "the deferred write was flushed");
		defer delete bulk;
		Test.Assert(bulk.Size() == 2);
	}
}
