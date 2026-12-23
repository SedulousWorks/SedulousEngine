using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Content;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Runtime;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Resource;
using Sedulous.Input;
using Sedulous.Engine.Run;
using Sedulous.Engine.Behavior;
using Dialogue;

namespace Sedulous.Integration.Plugins;

/// The dialogue plugin's assets cooked through the standalone MCP host's tools, as an agent or the
/// editor cooks them. A project enables the plugin; its dialogue files each name their cast and
/// dialogue assets. A file that names only what the project has cooks to its compiled
/// conversations, one with an error (a jump to a conversation the other file lacks among them)
/// fails the cook, and File > New's three creators make their assets, a new dialogue file taking
/// the settings' default cast and dialogue assets. The plugin's MCP tools check every file or one
/// without cooking (dialogue_validate) and read one's conversations (dialogue_read). Conversation
/// ids are a file's own: two files may share one, and a jump into another file names it by its
/// dialogue asset.
static class DialogueCookTests
{
	/// A dialogue file in Sources/Dialogue/ and its asset in the Dialogue group, whose folder that is (so
	/// placing the project's files leaves it where it is), naming `cast` and `assets`; its guid.
	static Guid AddDialogueFile(EditorProject project, StringView name, StringView text, Guid cast, Guid assets)
	{
		let root = project.SourceDb.RootGroup;
		var group = root.GetGroup("Dialogue");
		if (group == null)
			group = root.CreateGroup("Dialogue");
		let fileName = scope $"Dialogue/{name}.dialogue";
		let path = project.SourceFile(fileName, .. scope .());
		CreateDirectory(PathParent(path, .. scope .()));
		Test.Assert(WriteFile(path, Span<uint8>((uint8*)text.Ptr, text.Length)) case .Ok);
		let instance = group.CreateInstance(name, typeof(DialogueAsset).GetFullName(.. scope .()));
		Test.Assert(instance != null);
		let asset = scope DialogueAsset();
		asset.FileName.Set(fileName);
		asset.Cast = cast;
		asset.Assets = assets;
		Test.Assert(instance.WriteObject(asset) case .Ok);
		return instance.Id;
	}

	/// A scratch project enabling dialogue: its cast (a keeper and a visitor), its dialogue assets (the
	/// second file, as `lane`) and two clean dialogue files naming them, the first jumping into the
	/// second, both with a conversation `gate`, the second jumping within itself by its own name; the settings declare a command and a provided flag,
	/// and name the cast and the assets as a new file's defaults. The first file's guid.
	static Guid MakeProject(StringView dir, out Guid lane, out Guid castId, out Guid assetsId)
	{
		RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Dialogue Cook", Span<StringView>(), Span<StringView>()) case .Ok); // no script language and no physics: it uses neither
		let project = EditorProject.Open(dir);
		defer delete project;
		let root = project.SourceDb.RootGroup;

		let castInstance = root.CreateInstance("Cast", typeof(DialogueCastAsset).GetFullName(.. scope .()));
		let cast = scope DialogueCastAsset();
		let keeper = new DialogueSpeaker();
		keeper.Id.Set("keeper");
		keeper.ShownName.Set("The Keeper");
		keeper.Moods.Add(new .("neutral", .()));
		keeper.Moods.Add(new .("worried", .()));
		cast.Speakers.Add(keeper);
		let visitor = new DialogueSpeaker();
		visitor.Id.Set("visitor");
		cast.Speakers.Add(visitor);
		Test.Assert(castInstance.WriteObject(cast) case .Ok);

		let listInstance = root.CreateInstance("Dialogue Assets", typeof(DialogueAssetListAsset).GetFullName(.. scope .()));

		let gate = AddDialogueFile(project, "Gate",
			"conversation gate\n" +
			"@ keeper worried: Who goes there?\n" +
			"choice\n" +
			"> A friend.\n" +
			"  set friendly\n" +
			"> Nobody. #line:nobody\n" +
			"end\n" +
			"if seen_gate\n" +
			"  @ visitor: Again.\n" +
			"end\n" +
			"cue lights dim\n" +
			"jump lane in lane\n",
			castInstance.Id, listInstance.Id);
		lane = AddDialogueFile(project, "Lane",
			"conversation gate\n" +
			"@ visitor: The other gate.\n" +
			"jump lane in lane\n" +
			"conversation lane\n" +
			"@ visitor: Down the lane.\n",
			castInstance.Id, listInstance.Id);
		let list = scope DialogueAssetListAsset();
		list.Entries.Add(new .("lane", lane));
		list.Entries.Add(new .("gate", gate)); // the first file's own, which it does not refer to
		Test.Assert(listInstance.WriteObject(list) case .Ok);
		castId = castInstance.Id;
		assetsId = listInstance.Id;

		let settings = scope DialogueSettings();
		settings.Cast = castInstance.Id;
		settings.Assets = listInstance.Id;
		settings.Commands.Add(new .("cue <event:text>"));
		settings.ProvidedFlags.Add(new .("seen_*"));
		DialoguePluginTests.EnableAudio(project.Settings.Plugins); // dialogue depends on audio
		let entry = new EnabledPlugin();
		entry.Id.Set("dialogue");
		Test.Assert(EnabledPlugin.WriteSettings(settings, entry.Settings) case .Ok);
		project.Settings.Plugins.Add(entry);
		Test.Assert(project.SaveSettings() case .Ok);
		return gate;
	}

	[Test]
	public static void ADialogueFileCooksToItsConversationsOneWithAnErrorDoesNotAndFileNewMakesTheDialoguesAssets()
	{
		let cwd = Directory.GetCurrentDirectory(.. scope .());
		let dir = PathJoin(cwd, "scratch_plugins_dialogue_cook", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Guid lane, castId, assetsId;
		let gate = MakeProject(dir, out lane, out castId, out assetsId);

		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		let pluginTools = scope McpPluginServices();
		let server = scope McpServer();
		server.Paths.AddFolder(cwd);
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		owner.PluginRegistries = PipelineRegistries(builders, importers, creators);
		owner.PluginTools = pluginTools;
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		AssetCreateTools.Register(server, session, creators, operations);
		ProjectOpenTools.Register(server, session, owner);
		PluginTools.Register(server, session);
		pluginTools.AttachServer(server, session);

		let text = scope String();
		Test.Assert(Call(server, "project_open", Arguments("directory", dir), text), text);
		Test.Assert((session.Plugins != null) && session.Plugins.IsLoaded("dialogue"));
		Test.Assert(builders.Find(typeof(DialogueAsset)) != null);
		Test.Assert(builders.Find(typeof(DialogueCastAsset)) != null);

		// The clean file cooks: its conversation compiled, its texts by line id; the cast cooks too.
		Test.Assert(Call(server, "asset_cook", JsonValue.MakeObject(), text..Clear()), text);
		{
			let cooked = JsonValue.Parse(text);
			defer delete cooked;
			Test.Assert(cooked.Get("failed").AsInt() == 0, text);
		}
		{
			let read = session.Project.CookedDb.ReadObject(gate);
			defer delete read;
			let source = read as DialogueSource;
			Test.Assert((source != null) && (source.Conversations.Count == 1));
			Test.Assert(source.Cast == castId, "the runner loads it for the lines' speakers");
			let conversation = source.Conversations[0];
			Test.Assert(conversation.Id == "gate");
			Test.Assert(conversation.Steps[0].Kind == .Line);
			Test.Assert(conversation.Steps.Back.Kind == .End);
			let jump = conversation.Steps[conversation.Steps.Count - 2];
			Test.Assert(jump.Kind == .Jump);
			Test.Assert(jump.Name == "lane");
			Test.Assert(jump.Asset == lane);
			bool cue = false;
			for (let step in conversation.Steps)
				cue |= (step.Kind == .Command) && (step.Name == "cue");
			Test.Assert(cue);
			bool nobody = false;
			for (let line in source.Lines)
				nobody |= (line.Id == "nobody") && (line.Text == "Nobody.");
			Test.Assert(nobody);
		}
		{
			let read = session.Project.CookedDb.ReadObject(lane);
			defer delete read;
			let source = read as DialogueSource;
			Test.Assert((source != null) && (source.Conversations.Count == 2));
			let selfJump = source.Conversations[0].Steps[1];
			Test.Assert((selfJump.Kind == .Jump) && (selfJump.File == "lane"));
			Test.Assert(selfJump.Asset == Guid(), "a jump into its own file by its own name takes no asset");
		}
		{
			// Loaded, the resource names the cast; an export takes the cast and every dialogue asset
			// but the file itself.
			let loaded = scope DialogueFactory().Create(null, session.Project.CookedDb.GetInstance(gate));
			defer delete loaded;
			let resource = loaded as DialogueResource;
			Test.Assert((resource != null) && (resource.Cast == castId));
			let read = session.Project.SourceDb.ReadObject(gate);
			defer delete read;
			let context = scope AssetBuildContext();
			context.SourceDatabase = session.Project.SourceDb;
			context.Source = session.Project.SourceDb.GetInstance(gate);
			let deps = scope AssetDependencies();
			builders.Find(typeof(DialogueAsset)).ScanDependencies(read as DialogueAsset, context, deps);
			Test.Assert(deps.References.Contains(castId));
			Test.Assert(deps.References.Contains(lane));
			Test.Assert(!deps.References.Contains(gate), "not itself");
			// The other file is its text, not a read: two files reading each other would be a cycle.
			Test.Assert(deps.Reads.Contains(castId) && deps.Reads.Contains(assetsId));
			Test.Assert(!deps.Reads.Contains(lane) && !deps.Reads.Contains(gate));
			bool laneText = false;
			for (let file in deps.Files)
				laneText |= (file.Value == "Dialogue/Lane.dialogue");
			Test.Assert(laneText, "the other file's text");
		}
		{
			// A run's runner plays the cooked file through the application's resources, its cast's
			// names on the line it publishes on the run's bus; its host labels an action with what
			// the player's map binds it to.
			let resources = scope ResourceManager(session.Project.CookedDb);
			let dialogues = scope DialogueFactory();
			let casts = scope DialogueCastFactory();
			resources.AddFactory(dialogues);
			resources.AddFactory(casts);
			let run = scope ApplicationRun();
			let source = scope ResourceSource(new () => resources);
			run.Get<BehaviorRunHost>().SetService(source);
			let runner = scope DialogueRunService(scope DialogueSettings(), run);
			int lines = 0;
			delegate void(Variant) listener = scope [&] (payload) =>
				{
					let notice = payload.Get<Object>() as DialogueLineNotice;
					Test.Assert(notice != null);
					Test.Assert((notice.ShownName == "The Keeper") && (notice.Mood == "worried"), "the cast's, through the run's resources");
					Test.Assert(notice.Text == "Who goes there?");
					lines++;
				};
			run.Events.Subscribe(StringHash(DialogueEvents.Line), listener);
			Test.Assert(runner.Play(gate, "gate"));
			Test.Assert(runner.Waiting == .Line);
			run.Events.Drain();
			Test.Assert(lines == 1, "the line went out on the run's bus");
			runner.Stop();
			run.Events.Drain();

			let map = scope InputMap();
			let set = new ActionSet();
			set.Name.Set("gameplay");
			map.Sets.Add(set);
			let action = new InputAction();
			action.Name.Set("Interact");
			var key = Binding();
			key.Source = .Key;
			key.Code = (uint32)Sedulous.Shell.KeyCode.E;
			action.Bindings.Add(key);
			set.Actions.Add(action);
			run.Get<ActionRuntime>().SetMap(map);
			let expected = BindingNames.DescribeBinding(key, .. scope .());
			Test.Assert(!expected.IsEmpty);
			let runHost = scope DialogueRunHost(scope DialogueSettings(), run);
			Test.Assert(runHost.ActionLabel("Interact", .. scope .()) == expected);
			Test.Assert(runHost.ActionLabel("Missing", .. scope .()).IsEmpty);
		}

		// A file naming a mood the keeper lacks does not cook, nor one jumping to a conversation the
		// other file lacks.
		AddDialogueFile(session.Project, "Wrong",
			"conversation wrong\n" +
			"@ keeper angry: Out!\n", castId, assetsId);
		AddDialogueFile(session.Project, "Astray",
			"conversation astray\n" +
			"@ visitor: This way.\n" +
			"jump nowhere in lane\n", castId, assetsId);
		Test.Assert(Call(server, "asset_cook", JsonValue.MakeObject(), text..Clear()), text);
		{
			let failing = JsonValue.Parse(text);
			defer delete failing;
			Test.Assert(failing.Get("failed").AsInt() == 2, text);
		}

		// Its settings as the MCP tools read and set them: numbers and colours too.
		{
			Test.Assert(Call(server, "plugin_list", JsonValue.MakeObject(), text..Clear()), text);
			let listed = JsonValue.Parse(text);
			defer delete listed;
			let settings = listed.Get("plugins").At(2).Get("settings"); // after audio's backend and audio
			Test.Assert(settings.Get("typingSpeed")?.AsNumber() == 40.0, text);
			Test.Assert(settings.Get("fadeSeconds")?.AsNumber() == 0.5, text);
			Test.Assert(settings.Get("fadeColor")?.Count == 4, text);
			Test.Assert(settings.Get("fadeColor").At(3).AsNumber() == 1.0, text);
		}
		bool SetSettings(StringView name, JsonValue value, String outText)
		{
			let values = JsonValue.MakeObject();
			values.Set(name, value);
			let arguments = Arguments("id", "dialogue");
			arguments.Set("settings", values);
			return Call(server, "plugin_settings_set", arguments, outText);
		}
		JsonValue Channels(params double[] values)
		{
			let array = JsonValue.MakeArray();
			for (let value in values)
				array.Add(JsonValue.MakeNumber(value));
			return array;
		}
		Test.Assert(!SetSettings("fadeSeconds", JsonValue.MakeNumber(50.0), text..Clear()));
		Test.Assert(text.Contains("`fadeSeconds` takes a number from 0 to 10"), text);
		Test.Assert(!SetSettings("fadeSeconds", JsonValue.MakeString("slow"), text..Clear()));
		Test.Assert(!SetSettings("fadeColor", JsonValue.MakeString("white"), text..Clear()));
		Test.Assert(text.Contains("`fadeColor` takes a colour as [r, g, b] or [r, g, b, a], each 0 to 1"), text);
		Test.Assert(!SetSettings("fadeColor", Channels(1.0, 1.0), text..Clear()), "too few channels");
		Test.Assert(!SetSettings("fadeColor", Channels(1.0, 1.0, 2.0), text..Clear()), "a channel past 1");
		Test.Assert(SetSettings("fadeSeconds", JsonValue.MakeNumber(2.0), text..Clear()), text);
		Test.Assert(SetSettings("fadeColor", Channels(1.0, 0.5, 0.25), text..Clear()), text);
		{
			let held = session.Plugins.Settings("dialogue") as DialogueSettings;
			Test.Assert(held != null);
			Test.Assert(held.FadeSeconds == 2.0f);
			Test.Assert((held.FadeColor.X == 1.0f) && (held.FadeColor.Y == 0.5f) && (held.FadeColor.Z == 0.25f));
			Test.Assert(held.FadeColor.W == 1.0f, "three channels: opaque");
		}

		// The plugin's tools: the checks over every file, without cooking, and one file's conversations.
		Test.Assert(Call(server, DialogueToolingPart.cValidateTool, JsonValue.MakeObject(), text..Clear()), text);
		{
			let validated = JsonValue.Parse(text);
			defer delete validated;
			let files = validated.Get("files");
			Test.Assert(files.Count == 4, text); // Gate, Lane, Wrong, Astray
			Test.Assert(validated.Get("errors").AsInt() == 2, text);
			bool wrongTold = false;
			for (int i < files.Count)
			{
				let file = files.At(i);
				let name = file.Get("name").AsString();
				Test.Assert(file.Get("ok").AsBool() == ((name != "Wrong") && (name != "Astray")), scope String(name));
				if (name != "Wrong")
					continue;
				let problems = file.Get("problems");
				Test.Assert(problems.Count == 1, text);
				Test.Assert(problems.At(0).Get("line").AsInt() == 2);
				Test.Assert(problems.At(0).Get("severity").AsString() == "error");
				Test.Assert(problems.At(0).Get("message").AsString().Contains("no mood `angry`"), text);
				wrongTold = true;
			}
			Test.Assert(wrongTold);
		}
		let gateText = gate.ToString(.. scope .());
		Test.Assert(Call(server, DialogueToolingPart.cValidateTool, Arguments("asset", gateText), text..Clear()), text);
		{
			let validated = JsonValue.Parse(text);
			defer delete validated;
			Test.Assert(validated.Get("files").Count == 1, text);
			Test.Assert(validated.Get("files").At(0).Get("name").AsString() == "Gate");
			Test.Assert(validated.Get("files").At(0).Get("ok").AsBool());
			Test.Assert(validated.Get("errors").AsInt() == 0);
		}
		Test.Assert(Call(server, DialogueToolingPart.cReadTool, Arguments("asset", gateText), text..Clear()), text);
		{
			let read = JsonValue.Parse(text);
			defer delete read;
			Test.Assert(read.Get("name").AsString() == "Gate");
			Test.Assert(read.Get("problems").Count == 0, text);
			let conversations = read.Get("conversations");
			Test.Assert(conversations.Count == 1, text);
			let talk = conversations.At(0);
			Test.Assert(talk.Get("id").AsString() == "gate");
			let lines = talk.Get("lines");
			Test.Assert(lines.Count == 2, text);
			Test.Assert(lines.At(0).Get("speaker").AsString() == "keeper");
			Test.Assert(lines.At(0).Get("mood").AsString() == "worried");
			Test.Assert(lines.At(0).Get("text").AsString() == "Who goes there?");
			Test.Assert(lines.At(0).Get("line").AsInt() == 2);
			Test.Assert(lines.At(1).Get("speaker").AsString() == "visitor");
			Test.Assert(lines.At(1).Get("mood") == null, "no mood, none given");
			let choices = talk.Get("choices");
			Test.Assert(choices.Count == 1, text);
			let answers = choices.At(0).Get("answers");
			Test.Assert(answers.Count == 2, text);
			Test.Assert(answers.At(0).Get("text").AsString() == "A friend.");
			Test.Assert(answers.At(1).Get("id").AsString() == "nobody");
			Test.Assert(answers.At(1).Get("text").AsString() == "Nobody.");
			let commands = talk.Get("commands");
			Test.Assert(commands.Count == 1, text);
			Test.Assert(commands.At(0).Get("name").AsString() == "cue");
			Test.Assert(commands.At(0).Get("arguments").Get("event").AsString() == "lights dim", text);
			Test.Assert(talk.Get("jumps").Count == 1);
			Test.Assert(talk.Get("jumps").At(0).AsString() == "lane in lane", text);
			Test.Assert((talk.Get("flagsWritten").Count == 1) && (talk.Get("flagsWritten").At(0).AsString() == "friendly"), text);
			Test.Assert((talk.Get("flagsRead").Count == 1) && (talk.Get("flagsRead").At(0).AsString() == "seen_gate"), text);
		}
		// A jump within the file names no file; a file whose source is gone reads as an error.
		let loop = AddDialogueFile(session.Project, "Loop",
			"conversation loop\n" +
			"@ visitor: Round again.\n" +
			"jump loop\n", castId, assetsId);
		Test.Assert(Call(server, DialogueToolingPart.cReadTool, Arguments("asset", loop.ToString(.. scope .())), text..Clear()), text);
		{
			let read = JsonValue.Parse(text);
			defer delete read;
			Test.Assert(read.Get("conversations").At(0).Get("jumps").At(0).AsString() == "loop", text);
		}
		Test.Assert(DeleteFile(session.Project.SourceFile("Dialogue/Loop.dialogue", .. scope .())));
		Test.Assert(!Call(server, DialogueToolingPart.cReadTool, Arguments("asset", loop.ToString(.. scope .())), text..Clear()), "its source is gone");
		Test.Assert(text.Contains("missing"), text);
		Test.Assert(Call(server, DialogueToolingPart.cValidateTool, Arguments("asset", loop.ToString(.. scope .())), text..Clear()), text);
		{
			let validated = JsonValue.Parse(text);
			defer delete validated;
			Test.Assert(!validated.Get("files").At(0).Get("ok").AsBool());
			Test.Assert(validated.Get("errors").AsInt() == 1, text);
			Test.Assert(validated.Get("files").At(0).Get("error").AsString().Contains("missing"), text);
		}
		Test.Assert(!Call(server, DialogueToolingPart.cReadTool, Arguments("asset", ""), text..Clear()), "no asset named");
		Test.Assert(text.Contains("guid"), text);
		Test.Assert(!Call(server, DialogueToolingPart.cReadTool, Arguments("asset", castId.ToString(.. scope .())), text..Clear()), "the cast is no dialogue file");
		Test.Assert(!Call(server, DialogueToolingPart.cValidateTool, Arguments("asset", castId.ToString(.. scope .())), text..Clear()), "the cast is no dialogue file");

		// File > New: the three creators make their types.
		Guid Create(StringView creator, StringView name, Type type)
		{
			let arguments = Arguments("creator", creator);
			arguments.Set("name", JsonValue.MakeString(name));
			let made = scope String();
			Test.Assert(Call(server, "asset_create", arguments, made), made);
			let result = JsonValue.Parse(made);
			defer delete result;
			Test.Assert(result.Get("type").AsString() == type.GetFullName(.. scope .()), made);
			return Guid.Parse(result.Get("guid").AsString()).GetValueOrDefault();
		}
		let village = Create(DialogueCreators.cDialogueCreator, "Village", typeof(DialogueAsset));
		{
			let read = session.Project.SourceDb.ReadObject(village);
			defer delete read;
			let asset = read as DialogueAsset;
			Test.Assert(asset != null);
			Test.Assert((asset.Cast == castId) && (asset.Assets == assetsId), "the settings' defaults");
		}
		Create(DialogueCreators.cDialogueCastCreator, "Second Cast", typeof(DialogueCastAsset));
		Create(DialogueCreators.cDialogueAssetsCreator, "More Assets", typeof(DialogueAssetListAsset));

		session.Plugins = null;
		DeleteAndNullify!(owner.Plugins);
		session.Project = null;
		DeleteAndNullify!(owner.Project);
		pluginTools.DetachServer(server);
	}

	/// The levels a conversation names load from the source database into a scratch scene: their
	/// entities' names, each level loaded once; a level that is not there gives none.
	[Test]
	public static void ALevelsEntitiesAreReadFromItsScene()
	{
		let cwd = Directory.GetCurrentDirectory(.. scope .());
		let dir = PathJoin(cwd, "scratch_plugins_dialogue_level", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Dialogue Level") case .Ok);
		let project = EditorProject.Open(dir);
		defer delete project;
		let instance = project.SourceDb.RootGroup.CreateInstance("Village", typeof(SceneDocument).GetFullName(.. scope .()));
		{
			let scene = scope Scene("Village");
			scene.CreateEntity("Keeper");
			scene.CreateEntity("Well");
			Test.Assert(SceneStorage.SaveScene(scene, instance) case .Ok);
		}
		let levels = scope LoadedLevels(project.SourceDb);
		let names = levels.EntityNames(instance.Id);
		Test.Assert((names != null) && (names.Count == 2));
		Test.Assert(names.Contains("Keeper") && names.Contains("Well"));
		Test.Assert(levels.EntityNames(instance.Id) === names, "loaded once");
		Test.Assert(levels.EntityNames(Guid(9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9)) == null);
	}

	static JsonValue Arguments(StringView key, StringView value)
	{
		let arguments = JsonValue.MakeObject();
		arguments.Set(key, JsonValue.MakeString(value));
		return arguments;
	}

	/// A tools/call through the real JSON-RPC path; the tool's text into `outText`, true when it
	/// succeeded. The arguments are consumed.
	static bool Call(McpServer server, StringView tool, JsonValue arguments, String outText)
	{
		let parameters = JsonValue.MakeObject();
		parameters.Set("name", JsonValue.MakeString(tool));
		parameters.Set("arguments", arguments);
		let request = JsonValue.MakeObject();
		defer delete request;
		request.Set("jsonrpc", JsonValue.MakeString("2.0"));
		request.Set("id", JsonValue.MakeNumber(1));
		request.Set("method", JsonValue.MakeString("tools/call"));
		request.Set("params", parameters);
		let line = scope String();
		Test.Assert(server.HandleLine(request.ToString(.. scope String()), line) == .Answered, "a call gets a reply");
		let response = JsonValue.Parse(line);
		defer delete response;
		Test.Assert(response.Get("error") == null, scope $"{tool}: a protocol error");
		let result = response.Get("result");
		outText.Set(result.Get("content").At(0).Get("text").AsString());
		return !result.Get("isError").AsBool();
	}
}
