using System;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Net.Replication;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Engine.Composition;
using Sedulous.Editor.Mcp;
using static Sedulous.Integration.Mcp.McpCalls;

namespace Sedulous.Integration.Mcp;

/// The scene tools as an agent uses them: author, validate, write, read back byte for
/// byte, and the real refusals, over XML a REAL SaveScene wrote so the tools are proven
/// against the editor's own text. Then host_info's live state.
static class SceneFlowTests
{
	[Test]
	public static void SceneToolsAuthorValidateReadBackAndRefuse()
	{
		let dir = Scratch("mcp_scene_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		SceneTools.Register(server, session);
		ProjectResources.Register(server, session);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "SceneFix"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		// The seed: two entities, one the other's child, and a REAL component record on the
		// full manager set, exactly the set the validate scratch carries, so validation
		// exercises a genuine component payload end to end.
		let seedGuid = scope String();
		{
			let authored = scope Scene("arena");
			EngineSceneComposition.AddAllSceneManagers(authored);
			let hero = authored.CreateEntity("hero");
			let torch = authored.CreateEntity("torch");
			authored.SetParent(torch, hero);
			authored.GetSystem<NetworkComponentManager>().Add(hero);
			let instance = session.Project.SourceDb.RootGroup.CreateInstance("seed", McpTools.cSceneDocument);
			Test.Assert(instance != null);
			Test.Assert(SceneStorage.SaveScene(authored, instance) case .Ok);
			instance.Id.ToString(seedGuid);
		}
		let read = CallOk(server, "scene_read", With(Obj(), "guid", seedGuid));
		defer delete read;
		Test.Assert(read.Get("name").AsString() == "seed");
		let seedXml = scope String(read.Get("xml").AsString());
		Test.Assert(!seedXml.IsEmpty);
		Test.Assert(seedXml.Contains("net.Network"), "the component record is in the text");

		// scene_validate on the raw xml confirms the structure AND the payload: FULL.
		let valid = CallOk(server, "scene_validate", With(Obj(), "xml", seedXml));
		defer delete valid;
		Test.Assert(valid.Get("valid").AsBool());
		Test.Assert(valid.Get("sceneName").AsString() == "arena");
		Test.Assert(valid.Get("entityCount").AsInt() == 2);
		Test.Assert(valid.Get("rootCount").AsInt() == 1);
		Test.Assert(valid.Get("componentValidation").AsString() == "full");
		Test.Assert(valid.Get("warnings").Count == 0, scope $"{valid.Get("warnings").Count} warnings");

		// A record of a GENUINELY unknown component type is kept unread with a captured
		// warning: still valid, and the agent is told what this host has no code for. The
		// check's binary pass cannot carry the record, but a write keeps it, so the report
		// says that rather than that it was dropped.
		{
			let mangled = scope String(seedXml);
			mangled.Replace("net.Network", "bogus.NoSuchComponent");
			let report = CallOk(server, "scene_validate", With(Obj(), "xml", mangled));
			defer delete report;
			Test.Assert(report.Get("valid").AsBool());
			let warnings = report.Get("warnings");
			Test.Assert(warnings.Count >= 1, "the unread record is reported");
			bool kept = false;
			for (int i < warnings.Count)
			{
				let line = warnings.At(i).AsString();
				Test.Assert(!line.Contains("dropping"), scope String(line));
				if (line.StartsWith("1 component record(s) of types this host has no code for: a write keeps them"))
					kept = true;
			}
			Test.Assert(kept, "what a write and a cook by this host do with it");
		}

		// Every successful write announces the asset to the host (the editor host tells the open
		// pages editing it); a refused write announces nothing.
		let announced = scope System.Collections.List<Guid>();
		session.OnAssetWritten = new [&announced](id) => { announced.Add(id); };

		// scene_write creates a new scene from the xml; a scene as the editor saved it (what
		// scene_read gives) is stored byte identical.
		let written = CallOk(server, "scene_write", With(With(With(Obj(), "xml", seedXml), "name", "authored"), "group", "levels"));
		defer delete written;
		Test.Assert(written.Get("written").AsBool());
		let newGuid = scope String(written.Get("guid").AsString());
		Test.Assert(announced.Count == 1);
		Test.Assert(announced[0] == Guid.Parse(newGuid).Get());
		let readBack = CallOk(server, "scene_read", With(Obj(), "guid", newGuid));
		defer delete readBack;
		Test.Assert(readBack.Get("xml").AsString() == seedXml, "the editor's save, kept as is");

		// The same scene as a generator script writes it, laid out its own way and with its
		// numbers its own way (1.0 for 1), is stored as the editor saves it, so the file reads
		// like one the editor saved and a later save rewrites nothing.
		{
			let scripted = scope String(seedXml);
			scripted.Replace("><", ">\n\t<");
			let before = scripted.Length;
			scripted.Replace(">1</f32>", ">1.0</f32>");
			Test.Assert(scripted.Length > before, "the seed has a 1 to write as 1.0");
			let compact = CallOk(server, "scene_write", With(With(Obj(), "xml", scripted), "name", "scripted"));
			defer delete compact;
			let stored = CallOk(server, "scene_read", With(Obj(), "guid", compact.Get("guid").AsString()));
			defer delete stored;
			Test.Assert(stored.Get("xml").AsString() == seedXml, "stored as the editor saves it");
		}
		let storedValid = CallOk(server, "scene_validate", With(Obj(), "guid", newGuid));
		defer delete storedValid;
		Test.Assert(storedValid.Get("valid").AsBool());

		// The refusals, each with its reason.
		let garbage = scope String();
		CallErr(server, "scene_write", With(With(Obj(), "xml", "<not a scene>"), "name", "broken"), garbage);
		Test.Assert(garbage.Contains("refused"));
		let redirect = scope String();
		CallErr(server, "prefab_read", With(Obj(), "guid", newGuid), redirect);
		Test.Assert(redirect.Contains("scene_read"), "a scene through the prefab tool redirects");
		let taken = scope String();
		CallErr(server, "scene_write", With(With(Obj(), "xml", seedXml), "name", "seed"), taken);
		Test.Assert(taken.Contains("is already a scene") && taken.Contains(seedGuid) && taken.Contains("`guid`"),
			"a new asset never overwrites a same named one; the refusal names it and its guid");
		let neither = scope String();
		CallErr(server, "scene_validate", Obj(), neither);
		let both = scope String();
		CallErr(server, "scene_validate", With(With(Obj(), "xml", "x"), "guid", newGuid), both);
		Test.Assert(neither.Contains("exactly one") && both.Contains("exactly one"));
		Test.Assert(announced.Count == 2, "nothing refused was announced");

		// A single root scene is a legal prefab; two roots are refused with the reason.
		let okPrefab = CallOk(server, "prefab_write", With(With(Obj(), "xml", seedXml), "name", "goodprefab"));
		defer delete okPrefab;
		Test.Assert(okPrefab.Get("written").AsBool());
		Test.Assert(announced.Count == 3, "the prefab write announced too");
		// `name` makes a new asset: a name already taken in the group is refused, and what holds it
		// is left as it was. Another type's name (the scene "authored" in levels) is refused naming
		// the type; the tool's own type's name points at `guid` to overwrite it.
		{
			let otherType = scope String();
			CallErr(server, "prefab_write", With(With(With(Obj(), "xml", seedXml), "name", "authored"), "group", "levels"), otherType);
			Test.Assert(otherType.Contains("SceneDocument") && otherType.Contains(newGuid), otherType);
			let untouched = CallOk(server, "scene_read", With(Obj(), "guid", newGuid));
			defer delete untouched;
			Test.Assert(untouched.Get("xml").AsString() == seedXml, "the scene holding the name is as it was");
			let sameType = scope String();
			CallErr(server, "prefab_write", With(With(Obj(), "xml", seedXml), "name", "goodprefab"), sameType);
			Test.Assert(sameType.Contains("is already a prefab") && sameType.Contains("`guid`"), sameType);
			Test.Assert(announced.Count == 3, "neither wrote, neither announced");
		}
		{
			let twoRoots = scope Scene("pair");
			EngineSceneComposition.AddAllSceneManagers(twoRoots);
			twoRoots.CreateEntity("a");
			twoRoots.CreateEntity("b");
			let instance = session.Project.SourceDb.RootGroup.CreateInstance("pair", McpTools.cSceneDocument);
			Test.Assert(SceneStorage.SaveScene(twoRoots, instance) case .Ok);
			let pairRead = CallOk(server, "scene_read", With(Obj(), "guid", instance.Id.ToString(.. scope .())));
			defer delete pairRead;
			let refused = scope String();
			CallErr(server, "prefab_write", With(With(Obj(), "xml", pairRead.Get("xml").AsString()), "name", "badprefab"), refused);
			Test.Assert(refused.Contains("ONE root"));
		}

		// The scenes double as read only resources, listed LIVE from the source database:
		// the written scene appears with no re-registration, byte identical to scene_read.
		let listed = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"resources/list\"}");
		defer delete listed;
		let resources = listed.Get("result").Get("resources");
		let uri = scope $"project://scene/{newGuid}";
		let entry = Named(resources, "uri", uri);
		Test.Assert(entry != null, "the written scene is listed");
		Test.Assert(entry.Get("mimeType").AsString() == "application/xml");
		Test.Assert(entry.Get("name").AsString() == "levels/authored");
		let fetched = Ask(server, scope $"{{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"resources/read\",\"params\":{{\"uri\":\"{uri}\"}}}}");
		defer delete fetched;
		Test.Assert(fetched.Get("result").Get("contents").At(0).Get("text").AsString() == seedXml);
	}

	/// Prefab instances are counted, apart from the scene's own entities, and one whose prefab
	/// is not a prefab of the project is a warning from validate and from write.
	[Test]
	public static void ValidationCountsPrefabInstancesAndWarnsOnAMissingPrefab()
	{
		let dir = Scratch("mcp_scene_prefabs", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		SceneTools.Register(server, session);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Prefabs"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		// A one-entity prefab, written the agent's way.
		let prefabId = scope String();
		{
			let block = scope Scene("block");
			EngineSceneComposition.AddAllSceneManagers(block);
			block.CreateEntity("block");
			let staging = session.Project.SourceDb.RootGroup.CreateInstance("staging", McpTools.cSceneDocument);
			Test.Assert(SceneStorage.SaveScene(block, staging) case .Ok);
			let read = CallOk(server, "scene_read", With(Obj(), "guid", staging.Id.ToString(.. scope .())));
			defer delete read;
			let written = CallOk(server, "prefab_write", With(With(Obj(), "xml", read.Get("xml").AsString()), "name", "Block"));
			defer delete written;
			prefabId.Set(written.Get("guid").AsString());
		}

		// A level with one entity of its own and two instances: the prefab, and a guid that
		// names nothing.
		let missing = Guid.Create();
		let levelXml = scope String();
		{
			let level = scope Scene("level");
			EngineSceneComposition.AddAllSceneManagers(level);
			level.CreateEntity("sun");
			let good = new PendingPrefabInstance();
			good.PrefabId = Guid.Parse(prefabId);
			level.AddPendingPrefabInstance(good);
			let bad = new PendingPrefabInstance();
			bad.PrefabId = missing;
			level.AddPendingPrefabInstance(bad);
			let instance = session.Project.SourceDb.RootGroup.CreateInstance("level", McpTools.cSceneDocument);
			Test.Assert(SceneStorage.SaveScene(level, instance) case .Ok);
			let read = CallOk(server, "scene_read", With(Obj(), "guid", instance.Id.ToString(.. scope .())));
			defer delete read;
			levelXml.Set(read.Get("xml").AsString());
		}
		let report = CallOk(server, "scene_validate", With(Obj(), "xml", levelXml));
		defer delete report;
		Test.Assert(report.Get("valid").AsBool());
		Test.Assert(report.Get("entityCount").AsInt() == 1, "the scene's own entities only");
		Test.Assert(report.Get("prefabInstances").AsInt() == 2);
		let warnings = report.Get("warnings");
		Test.Assert(warnings.Count == 1, scope $"{warnings.Count} warnings");
		Test.Assert(warnings.At(0).AsString().StartsWith(scope $"prefab instance 1: {missing} is not a prefab in this project"), scope String(warnings.At(0).AsString()));

		let written = CallOk(server, "scene_write", With(With(Obj(), "xml", levelXml), "name", "authored"));
		defer delete written;
		Test.Assert(written.Get("warnings").Count == 1, "the write reports it too");

		// Written without their roots' ids, the instances are stored with ones, so the entities
		// they spawn have the same ids at every load.
		{
			let authored = session.Project.SourceDb.GetInstance(Guid.Parse(written.Get("guid").AsString()));
			Test.Assert(authored != null);
			let stored = scope Scene("stored");
			EngineSceneComposition.AddAllSceneManagers(stored);
			Test.Assert(SceneStorage.LoadScene(authored, stored) case .Ok);
			let roots = scope System.Collections.List<Guid>();
			stored.ForEachPendingPrefabInstance(scope [&](pending) => { roots.Add(pending.RootLiveId); });
			Test.Assert(roots.Count == 2);
			Test.Assert(roots[0] != Guid.Empty);
			Test.Assert(roots[1] != Guid.Empty);
			Test.Assert(roots[0] != roots[1]);
		}
	}

	[Test]
	public static void HostInfoReportsPidStampVersionsAndLiveState()
	{
		let dir = Scratch("mcp_host_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let server = scope McpServer();
		AllowScratch(server); // the test's scratch folder, as a host allows its own
		server.SetServerInfo("test-host", "9.9.9");
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		ProjectInfoTool.Register(server, session);
		McpHostInfo.Register(server, "stamp-abc123", new (outState) =>
			{
				outState.Set("projectOpen", JsonValue.MakeBool(session.IsOpen));
			});
		let info = CallOk(server, "host_info", Obj());
		defer delete info;
		Test.Assert(info.Get("pid").AsNumber() > 0);
		Test.Assert(info.Get("buildStamp").AsString() == "stamp-abc123");
		Test.Assert(info.Get("serverName").AsString() == "test-host");
		Test.Assert(info.Get("serverVersion").AsString() == "9.9.9");
		Test.Assert(!info.Get("protocolVersion").AsString().IsEmpty);
		Test.Assert(!info.Get("host").Get("projectOpen").AsBool());

		// LIVE, not captured at registration.
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "H"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));
		let after = CallOk(server, "host_info", Obj());
		defer delete after;
		Test.Assert(after.Get("host").Get("projectOpen").AsBool());
	}
}
