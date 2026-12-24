using System;
using System.IO;
using Sedulous.Core;
using Sedulous.Script;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Pipeline.Registration;
using Sedulous.Script.Pipeline;
using Sedulous.Editor.Mcp;
using static Sedulous.Integration.Mcp.McpCalls;

namespace Sedulous.Integration.Mcp;

/// script_validate and script_create over the real cooks: every kind's starter compiles
/// through the tool, broken source reports a line, a created file validates and is named by its
/// key, and names uniquify.
static class ScriptToolsTests
{
	[Test]
	public static void EveryStartersCompilesAndBrokenSourceReportsALine()
	{
		PipelineRegistration.RegisterPipelineTypes();
		AngelScriptAsItsPluginRegisters(); // this host loads no plugins
		defer PipelineRegistration.Teardown();
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		ScriptValidateTool.Register(server);

		let cook = ScriptLanguageCooks.Find("angelscript");
		Test.Assert(cook != null);
		// The harvest names `on` handlers; the game's launch/update/exit are invoked by
		// name by the run and are not handlers, so the run starter proves its class only. Each
		// starter's class is named after its asset.
		for (let (starterKind, className, handler, kind) in scope (BehaviorKind, StringView, StringView, StringView)[](
			(.Entity, "Coin", "onUpdate", "EntityBehavior"), (.Scene, "Arena", "onStart", "SceneBehavior"), (.Run, "Heist", "", "RunBehavior")))
		{
			let starter = scope String();
			cook.NewAssetTemplate(starterKind, className, starter);
			let ok = CallOk(server, "script_validate", With(With(With(Obj(), "source", starter), "language", "angelscript"), "name", "Starter.as"));
			defer delete ok;
			Test.Assert(ok.Get("valid").AsBool(), scope $"{starterKind}: {ok.Get("errors").ToString(.. scope .())}");
			Test.Assert(ok.Get("errors").Count == 0);
			Test.Assert(ok.Get("className").AsString() == className, scope $"{starterKind} -> {ok.Get("className").AsString()}");
			Test.Assert(ok.Get("kind").AsString() == kind, scope $"{starterKind}: {ok.Get("kind").AsString()}");
			Test.Assert(handler.IsEmpty || HasString(ok.Get("handlers"), handler), scope $"{starterKind}: {handler} harvested");
			Test.Assert(ok.Get("checkLevel").AsString() == "compile");
		}

		let bad = CallOk(server, "script_validate", With(With(Obj(), "source", "class Broken {\n  void onUpdate(float dt) { this is not code }\n}\n"), "language", "angelscript"));
		defer delete bad;
		Test.Assert(!bad.Get("valid").AsBool());
		Test.Assert(bad.Get("errors").Count >= 1);
		Test.Assert(bad.Get("errors").At(0).Get("line").AsInt() >= 1, "the line is read off the message");
		Test.Assert(!bad.Get("errors").At(0).Get("message").AsString().IsEmpty);

		// A warning comes apart from the errors, and the script is valid.
		let shaded = CallOk(server, "script_validate", With(With(With(Obj(), "source", "class Shade { int f() { int a = 1; { int a = 2; return a; } } }\n"), "language", "angelscript"), "name", "Shade.as"));
		defer delete shaded;
		Test.Assert(shaded.Get("valid").AsBool(), shaded.Get("errors").ToString(.. scope .()));
		Test.Assert(shaded.Get("errors").Count == 0);
		Test.Assert(shaded.Get("warnings").Count == 1);
		Test.Assert(shaded.Get("warnings").At(0).Get("line").AsInt() == 1);

		// A missing required argument is a PROTOCOL error, -32602, not a tool failure.
		let response = CallResponse(server, "script_validate", With(Obj(), "language", "angelscript"));
		defer delete response;
		Test.Assert((response.Get("error") != null) && (response.Get("error").Get("code").AsInt() == -32602));

		// A language with no cook here is refused by name, with the languages the host has: they
		// are the registered cooks, not a list fixed in the tool.
		let cobol = CallResponse(server, "script_validate", With(With(Obj(), "source", "x"), "language", "cobol"));
		defer delete cobol;
		let refusal = cobol.Get("result").Get("content").At(0).Get("text").AsString();
		Test.Assert(cobol.Get("result").Get("isError").AsBool(), scope String(refusal));
		Test.Assert(refusal.StartsWith("no 'cobol' language here") && refusal.Contains("(this host has: ") && refusal.Contains("angelscript"), scope String(refusal));

		// With no cook at all the list says so; and a language whose cook registers after the tool
		// did (its plugin loading with a project) is checked at the call.
		PipelineRegistration.Teardown();
		let bare = scope McpServer();
		ScriptValidateTool.Register(bare);
		let none = CallResponse(bare, "script_validate", With(With(Obj(), "source", "x"), "language", "angelscript"));
		defer delete none;
		let noneText = none.Get("result").Get("content").At(0).Get("text").AsString();
		Test.Assert(none.Get("result").Get("isError").AsBool() && noneText.EndsWith("(this host has: none)"), scope String(noneText));
		PipelineRegistration.RegisterPipelineTypes();
		AngelScriptAsItsPluginRegisters(); // this host loads no plugins
		let later = CallOk(bare, "script_validate", With(With(Obj(), "source", "class Later {}\n"), "language", "angelscript"));
		defer delete later;
		Test.Assert(later.Get("valid").AsBool(), later.Get("errors").ToString(.. scope .()));
	}

	[Test]
	public static void ScriptCreateSeedsAStarterFileNamedByItsKeyThatValidatesAndUniquifies()
	{
		let dir = Scratch("mcp_script_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		AngelScriptAsItsPluginRegisters(); // this host loads no plugins
		defer PipelineRegistration.Teardown();
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		AssetTools.Register(server, session);
		ScriptValidateTool.Register(server);
		ScriptCreateTool.Register(server, session);

		// No project: a refusal with guidance.
		let refused = scope String();
		CallErr(server, "script_create", With(With(Obj(), "name", "Mover"), "language", "angelscript"), refused);
		Test.Assert(refused.Contains("project_open"));

		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Scripts"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		let created = CallOk(server, "script_create", With(With(With(Obj(), "name", "Mover"), "language", "angelscript"), "folder", "gameplay"));
		defer delete created;
		// A new script is in the project's Code/ folder, in the folder asked for there; its key is
		// its path within Code/, and it has no asset.
		Test.Assert(created.Get("key").AsString() == "gameplay/Mover.as", scope String(created.Get("key").AsString()));
		Test.Assert(created.Get("fileName").AsString() == "Code/gameplay/Mover.as");
		Test.Assert(created.Get("guid") == null);
		Test.Assert(created.Get("kind").AsString() == "entity");
		let sourceFile = scope String(created.Get("sourceFile").AsString());
		Test.Assert(FileExists(sourceFile), "the starter is on disk");
		Test.Assert(sourceFile.EndsWith("/Code/gameplay/Mover.as"), sourceFile);

		// The file's content validates through the tool: the tools compose.
		let source = scope String();
		Test.Assert(File.ReadAllText(sourceFile, source) case .Ok);
		let validated = CallOk(server, "script_validate", With(With(Obj(), "source", source), "language", "angelscript"));
		defer delete validated;
		Test.Assert(validated.Get("valid").AsBool());
		Test.Assert(validated.Get("className").AsString() == "Mover", "the class is named after its file");

		// A second Mover gets a file of its own rather than overwriting.
		let second = CallOk(server, "script_create", With(With(With(Obj(), "name", "Mover"), "language", "angelscript"), "folder", "gameplay"));
		defer delete second;
		Test.Assert(second.Get("key").AsString() == "gameplay/Mover.2.as", scope String(second.Get("key").AsString()));
		Test.Assert(FileExists(scope String(second.Get("sourceFile").AsString())));

		// At the top of Code/ with no folder; a folder that leaves Code/ is refused, and so is a
		// name that is not one file name.
		let top = CallOk(server, "script_create", With(With(Obj(), "name", "Wolf"), "language", "angelscript"));
		defer delete top;
		Test.Assert(top.Get("key").AsString() == "Wolf.as", scope String(top.Get("key").AsString()));
		let outside = scope String();
		CallErr(server, "script_create", With(With(With(Obj(), "name", "Wolf"), "language", "angelscript"), "folder", "../Outside"), outside);
		Test.Assert(outside.Contains("not a path within Code/"), outside);
		let nested = scope String();
		CallErr(server, "script_create", With(With(Obj(), "name", "a/Wolf"), "language", "angelscript"), nested);
		Test.Assert(nested.Contains("not one plain file name"), nested);

		// A name that is not an identifier becomes one: the class still reads as the file.
		let spaced = CallOk(server, "script_create", With(With(Obj(), "name", "3d Player-Controller"), "language", "angelscript"));
		defer delete spaced;
		let spacedSource = scope String();
		Test.Assert(File.ReadAllText(scope String(spaced.Get("sourceFile").AsString()), spacedSource) case .Ok);
		Test.Assert(spacedSource.Contains("class _3dPlayerController"), spacedSource);

		// The run kind seeds a run behavior named after the file.
		let game = CallOk(server, "script_create", With(With(With(Obj(), "name", "Main"), "language", "angelscript"), "kind", "run"));
		defer delete game;
		let gameSource = scope String();
		Test.Assert(File.ReadAllText(scope String(game.Get("sourceFile").AsString()), gameSource) case .Ok);
		Test.Assert(gameSource.Contains("class Main : RunBehavior"), gameSource);
	}
}
