using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;
using Sedulous.Engine.Run;
using static Sedulous.Integration.Mcp.McpCalls;

namespace Sedulous.Integration.Mcp;

/// An agent sets up play in editor's saves for a test, as a story is set just before a beat:
/// save_write writes a slot and the global store, save_list orders the slots as the game does,
/// save_read reads a store back, and what was written is what the game's saves open. A bad value
/// refuses the call and writes nothing; the writes wait while a run holds the saves; save_delete
/// takes a slot, or every save.
static class McpSaveTests
{
	static JsonValue Args(StringView text) => JsonValue.Parse(text);

	[Test]
	public static void AnAgentWritesPlayInEditorsSavesAndTheGamesSavesOpenWhatItWrote()
	{
		let dir = Scratch("mcp_saves", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		PipelineRegistration.RegisterAllCreators(creators);

		let server = scope McpServer();
		AllowScratch(server);
		let logBuffer = scope EditorLogBuffer();
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		let operations = scope InlineProjectOperations(session, builders, "", "");
		EngineTools.Register(server, session, builders, importers, creators, logBuffer, scope EngineToolPaths(), operations);
		ProjectOpenTools.Register(server, session, owner);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Fair"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		// Nothing yet.
		{
			let listed = CallOk(server, "save_list", Obj());
			defer delete listed;
			Test.Assert(!listed.Get("global").Get("exists").AsBool());
			Test.Assert(listed.Get("slots").Count == 0);
		}

		// A story set just before a beat, in slot 2, and an option in the global store.
		{
			let wrote = CallOk(server, "save_write", Args("""
				{"slot":"Two","values":[{"key":"flag.dummies_done","kind":"bool","value":true},
				{"key":"world.scene","kind":"text","value":"Hometown"},{"key":"errands","kind":"int","value":3},
				{"key":"ghost","kind":"floats","value":[1,2.5]}]}
				"""));
			defer delete wrote;
			Test.Assert(wrote.Get("savedAt").AsNumber() > 0.0);
		}
		delete CallOk(server, "save_write", Args("{\"values\":[{\"key\":\"textSpeed\",\"kind\":\"float\",\"value\":1.5}]}"));
		delete CallOk(server, "save_write", Args("{\"slot\":\"one\",\"values\":[{\"key\":\"x\",\"kind\":\"int\",\"value\":1}]}"));

		let listed = CallOk(server, "save_list", Obj());
		defer delete listed;
		Test.Assert(listed.Get("global").Get("exists").AsBool());
		Test.Assert(listed.Get("slots").Count == 2);

		// Read back as written, the slot name folded.
		{
			let read = CallOk(server, "save_read", Args("{\"slot\":\"two\"}"));
			defer delete read;
			Test.Assert(read.Get("exists").AsBool());
			Test.Assert(read.Get("values").Count == 4);
		}

		// What the game's saves open: the same folder under the project's Editor/.
		{
			let saves = scope RunSaves();
			saves.Open(listed.Get("folder").AsString());
			Test.Assert(saves.Global.Values.GetFloat("textSpeed", 0.0f) == 1.5f);
			let two = saves.Resolve(saves.OpenSlot("two"));
			Test.Assert(two != null);
			Test.Assert(two.Values.GetBool("flag.dummies_done", false));
			Test.Assert(two.Values.GetText("world.scene", "") == "Hometown");
			Test.Assert(two.Values.GetInt("errands", 0) == 3);
			let ghost = scope List<float>();
			Test.Assert(two.Values.GetFloats("ghost", ghost) && (ghost.Count == 2) && (ghost[1] == 2.5f));
			Test.Assert(!two.Values.Has("textSpeed"));
		}

		// A bad value refuses the call and writes nothing; so does a bad slot name.
		let text = scope String();
		CallErr(server, "save_write", Args("{\"slot\":\"two\",\"clear\":true,\"values\":[{\"key\":\"errands\",\"kind\":\"int\",\"value\":\"three\"}]}"), text);
		Test.Assert(text.Contains("Nothing was written"));
		{
			let read = CallOk(server, "save_read", Args("{\"slot\":\"two\"}"));
			defer delete read;
			Test.Assert(read.Get("values").Count == 4);
		}
		CallErr(server, "save_write", Args("{\"slot\":\"no spaces\"}"), text);

		// A run holding the saves (a Game tab playing, on the editor host): writes wait, reads do not.
		session.SavesInUse = new () => true;
		CallErr(server, "save_write", Args("{\"slot\":\"two\"}"), text);
		Test.Assert(text.Contains("pie_stop"));
		CallErr(server, "save_delete", Args("{\"all\":true}"), text);
		delete CallOk(server, "save_read", Args("{\"slot\":\"two\"}"));
		DeleteAndNullify!(session.SavesInUse);

		// A slot, then every save.
		{
			let deleted = CallOk(server, "save_delete", Args("{\"slot\":\"one\"}"));
			defer delete deleted;
			Test.Assert(deleted.Get("deleted").AsBool());
			let again = CallOk(server, "save_delete", Args("{\"slot\":\"one\"}"));
			defer delete again;
			Test.Assert(!again.Get("deleted").AsBool(), "nothing left to delete");
			let after = CallOk(server, "save_list", Obj());
			defer delete after;
			Test.Assert(after.Get("slots").Count == 1);
		}

		// A player's slots, apart from the folder's own, as the game reaches them after
		// Saves.SetPlayer; listed, read, and deleted whole.
		{
			delete CallOk(server, "save_write", Args("{\"slot\":\"1\",\"player\":\"Ann01\",\"values\":[{\"key\":\"level\",\"kind\":\"int\",\"value\":4}]}"));
			let mine = CallOk(server, "save_list", Args("{\"player\":\"ann01\"}"));
			defer delete mine;
			Test.Assert(mine.Get("players").Count == 1);
			Test.Assert(mine.Get("players").At(0).AsString() == "ann01");
			Test.Assert(mine.Get("slots").Count == 1);
			Test.Assert(mine.Get("slots").At(0).Get("name").AsString() == "1");
			let own = CallOk(server, "save_read", Args("{\"slot\":\"1\"}"));
			defer delete own;
			Test.Assert(!own.Get("exists").AsBool(), "not the folder's own");

			let saves = scope RunSaves();
			saves.Open(mine.Get("folder").AsString());
			Test.Assert(saves.SetPlayer("ANN01"));
			let one = saves.Resolve(saves.ReadSlot("1"));
			Test.Assert(one != null);
			Test.Assert(one.Values.GetInt("level", 0) == 4);

			CallErr(server, "save_list", Args("{\"player\":\"a/b\"}"), text);
			let gone = CallOk(server, "save_delete", Args("{\"player\":\"ann01\"}"));
			defer delete gone;
			Test.Assert(gone.Get("deleted").AsBool());
			let after = CallOk(server, "save_list", Obj());
			defer delete after;
			Test.Assert(after.Get("players").Count == 0);
		}
		{
			let all = CallOk(server, "save_delete", Args("{\"all\":true}"));
			defer delete all;
			Test.Assert(all.Get("deleted").AsBool());
			let after = CallOk(server, "save_list", Obj());
			defer delete after;
			Test.Assert(!after.Get("global").Get("exists").AsBool());
		}
	}
}
