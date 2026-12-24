using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Content;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Script;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.Script.Pipeline;
using Sedulous.Engine.Project;
using Sedulous.Engine.Composition;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;
using Sedulous.VFS;
using NativeSample;
using NativeSample.Notes;
using Sedulous.Run;
using Sedulous.Script.Resource;
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Run;
using AngelScript;

namespace Sedulous.Integration.Plugins;

/// The reference game's own plugin package (Data/SampleProjects/NativeSample) in every host. Its
/// four parts are Beef projects of the workspace, linked here as a host links its plugins; a
/// project that enables it loads, in each host, the parts that host's role takes, and each part's
/// contribution arrives with it and leaves with it:
///   - Engine: the spin manager, in every scene (where the host offers the engine's service);
///   - Pipeline: the note asset type, its builder and its creator, in the host's registries;
///   - Tooling: the nativesample_notes MCP tool, in every MCP server the host serves;
///   - Editor: the Project > Native Sample Notes action, in the editor.
static class NativeSampleTests
{
	private const String cId = "nativesample";

	private static void Entries(List<EnabledPlugin> outEntries)
	{
		let entry = new EnabledPlugin();
		entry.Id.Set(cId);
		outEntries.Add(entry);
	}

	private static bool SpinContributed() => SceneModuleContributions.Global.Contains(NativeSampleEnginePart.SpinManagerType);

	/// The four parts register themselves with the package's manifest, which reads and passes the
	/// checks for this engine.
	[Test]
	public static void ThePackageRegistersItsFourPartsAndItsManifestReads()
	{
		bool[PluginPartKind.Count] seen = default;
		for (let part in PluginRegistry.Parts)
		{
			if (part.PluginId != cId)
				continue;
			Test.Assert(!seen[(int)part.Kind], "one part a kind");
			seen[(int)part.Kind] = true;
			let manifest = scope PluginManifest();
			Test.Assert(PluginManifest.Read(part.ManifestXml, manifest) case .Ok);
			for (int i < PluginPartKind.Count)
				Test.Assert(manifest.HasPart((PluginPartKind)i));
			let why = scope String();
			Test.Assert(manifest.Check(EngineVersion.String, why), why);
		}
		for (int i < PluginPartKind.Count)
			Test.Assert(seen[i], "every kind linked");
	}

	/// An editor's host loads every part, each contribution arriving through its service; a cook's
	/// takes the Engine and Pipeline parts alone, and a host that offers no engine service (an Engine
	/// part finds none and adds nothing) gets no scene manager. Everything leaves as the host unloads.
	[Test]
	public static void EachHostLoadsItsRolesPartsAndEveryContributionLeavesWithIt()
	{
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		let session = scope ProjectSession();
		let server = scope McpServer();
		let editor = scope EditorContext();
		let engineServices = scope EnginePluginServices();
		let pipelineServices = scope PipelinePluginServices(PipelineRegistries(builders, importers, creators));
		let toolServices = scope McpPluginServices();
		toolServices.AttachServer(server, session);
		defer toolServices.DetachServer(server);
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		Entries(entries);
		Test.Assert(!SpinContributed());
		{
			let subsystems = scope SubsystemManager();
			let host = scope PluginHost(subsystems, .Editor, EngineVersion.String);
			Test.Assert(engineServices.Attach(host) && pipelineServices.Attach(host) && toolServices.Attach(host));
			Test.Assert(host.Provide(editor));
			Test.Assert(host.AddRegistered() case .Ok);
			host.Load((Span<EnabledPlugin>)entries, scope .());
			Test.Assert(host.IsLoaded(cId));
			Test.Assert(SpinContributed(), "Engine");
			Test.Assert(builders.Find(typeof(NoteAsset)) != null, "Pipeline: the builder");
			Test.Assert(creators.FindByLabel(Notes.cCreator) != null, "and the creator");
			Test.Assert(GlobalSerializableRegistry.IsRegistered(NoteAsset.TypeId), "and its types");
			Test.Assert(server.HasTool(NativeSampleToolingPart.cTool), "Tooling");
			Test.Assert(editor.Actions.Find(NativeSampleEditorPart.cAction) != null, "Editor");
			host.Unload();
			Test.Assert(!SpinContributed());
			Test.Assert(builders.Find(typeof(NoteAsset)) == null);
			Test.Assert(creators.FindByLabel(Notes.cCreator) == null);
			Test.Assert(!GlobalSerializableRegistry.IsRegistered(NoteAsset.TypeId));
			Test.Assert(!server.HasTool(NativeSampleToolingPart.cTool));
			Test.Assert(editor.Actions.Find(NativeSampleEditorPart.cAction) == null);
		}
		{
			let subsystems = scope SubsystemManager();
			let host = scope PluginHost(subsystems, .Cook, EngineVersion.String);
			Test.Assert(pipelineServices.Attach(host) && toolServices.Attach(host));
			Test.Assert(host.Provide(editor));
			Test.Assert(host.AddRegistered() case .Ok);
			host.Load((Span<EnabledPlugin>)entries, scope .());
			Test.Assert(host.IsLoaded(cId));
			Test.Assert(builders.Find(typeof(NoteAsset)) != null, "the cook's builder");
			Test.Assert(!SpinContributed(), "no engine service offered, so no scene manager");
			Test.Assert(!server.HasTool(NativeSampleToolingPart.cTool) && (editor.Actions.Find(NativeSampleEditorPart.cAction) == null),
				"a cook takes no Tooling or Editor part");
			host.Unload();
			Test.Assert(builders.Find(typeof(NoteAsset)) == null);
		}
	}

	/// The package's own script types (the Spin component) are on the process's surfaces only while
	/// it is enabled, tagged with it, and a cook's surface hash follows them; the engine's surface
	/// holds none of them while it is not, and one leaked onto it refuses the plugin's publication.
	[Test]
	public static void ThePackagesScriptTypesAreOnTheSurfaceOnlyWhileItIsEnabled()
	{
		let surface = scope ScriptSurface();
		EngineScriptSurface.Populate(surface);
		ScriptSurfaces.Register(surface);
		defer ScriptSurfaces.Unregister(surface);
		const String cSpin = "NativeSample.SpinComponent";
		for (let t in surface.Types)
			Test.Assert(!t.FullName.StartsWith("NativeSample."), scope $"{t.FullName}: a plugin's type on the engine's surface");
		let before = surface.RuntimeHash();

		let engineServices = scope EnginePluginServices();
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		Entries(entries);
		{
			let subsystems = scope SubsystemManager();
			let host = scope PluginHost(subsystems, .Player, EngineVersion.String);
			Test.Assert(engineServices.Attach(host));
			Test.Assert(host.AddRegistered() case .Ok);
			host.Load((Span<EnabledPlugin>)entries, scope .());
			let spin = surface.Find(cSpin);
			Test.Assert((spin != null) && (spin.Plugin == cId));
			Test.Assert(surface.RuntimeHash() != before, "the cooks' hash follows the enabled set");
			host.Unload();
		}
		Test.Assert(surface.Find(cSpin) == null);
		Test.Assert(surface.RuntimeHash() == before);

		// A leak: the type on the surface while the plugin is not enabled refuses its publication.
		surface.AddType(cSpin, .Struct, ScriptDomains.Runtime);
		{
			let subsystems = scope SubsystemManager();
			let host = scope PluginHost(subsystems, .Player, EngineVersion.String);
			Test.Assert(engineServices.Attach(host));
			Test.Assert(host.AddRegistered() case .Ok);
			host.Load((Span<EnabledPlugin>)entries, scope .());
			Test.Assert(NativeSampleEnginePart.ScriptTypesRefused, "refused, loudly");
			Test.Assert(surface.Find(cSpin).Plugin.IsEmpty, "the leaked one untouched, none added");
			host.Unload();
		}
	}

	/// A project's own component is reached from scripts as an engine component is: with the
	/// package enabled, a behavior gives its entity a Spin (addTo), reads it back (of), and takes it
	/// off (removeFrom), on the surface the package published to.
	[Test]
	public static void AScriptReachesThePackagesSpinComponentAsAnEngineComponent()
	{
		AngelScriptBackend.Register();
		let surface = scope ScriptSurface();
		EngineScriptSurface.Populate(surface);
		ScriptSurfaces.Register(surface);
		defer ScriptSurfaces.Unregister(surface);
		let engineServices = scope EnginePluginServices();
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		Entries(entries);
		let subsystems = scope SubsystemManager();
		let plugins = scope PluginHost(subsystems, .Player, EngineVersion.String);
		Test.Assert(engineServices.Attach(plugins));
		Test.Assert(plugins.AddRegistered() case .Ok);
		plugins.Load((Span<EnabledPlugin>)entries, scope .());
		defer plugins.Unload();

		let source = """
			class Spinner : EntityBehavior
			{
				Entity self;
				float read = 0;
				bool gone = false;
				void onStart()
				{
					SpinComponent::addTo(self).TurnsPerSecond = 2.5f;
					read = SpinComponent::of(self).TurnsPerSecond;
					gone = SpinComponent::removeFrom(self) && (SpinComponent::of(self) is null);
				}
			}
			""";
		let host = scope BehaviorRunHost();
		host.Scripts.Configure = new (runtime) =>
			{
				runtime.Bind(surface);
				ClearAndDeleteItems!(runtime.Problems); // the binding's known gaps are not this test's
			};
		let runtime = host.Scripts.EnsureRuntime(AngelScriptBackend.cLanguage);
		Test.Assert(runtime.Compile("harvest", "Spinner.as", source), "it compiles against the published Spin");
		let record = scope BehaviorClassSource();
		record.Language.Set(AngelScriptBackend.cLanguage);
		record.ClassName.Set("Spinner");
		record.Kind = .Entity;
		record.SourceName.Set("Spinner.as");
		record.Source.Set(source);
		Test.Assert(ScriptHarvest.Harvest(runtime, "harvest", "Spinner", record));
		runtime.DiscardModule("harvest");
		let spinner = scope BehaviorClass();
		spinner.From(record);

		let run = scope RunBase("spins");
		let scene = scope Sedulous.Scene.Scene("spins");
		scene.SetRun(run);
		BehaviorScene.AddBehaviorSceneManagers(scene);
		scene.AddSystem<SpinManager>();
		scene.GetSystem<BehaviorSystem>().SetRunHost(host);
		let e = scene.CreateEntity("spinner");
		let behavior = new AttachedBehavior();
		behavior.BehaviorClass.SetDirect(spinner);
		scene.GetSystem<BehaviorComponentManager>().Add(e).Behaviors.Add(behavior);
		scene.Start();
		scene.SetSimulationEnabled(true);
		scene.Update(1.0f / 60.0f);
		let instance = scene.GetSystem<BehaviorComponentManager>().Get(e).Behaviors[0].Instance;
		Test.Assert(instance != null);
		var read = ScriptValue.Nil;
		var gone = ScriptValue.Nil;
		Test.Assert(instance.GetProperty("read", ref read) && (Math.Abs(read.AsNumber - 2.5) < 0.0001), "addTo gave it one, of read it");
		Test.Assert(instance.GetProperty("gone", ref gone) && gone.AsBool, "removeFrom took it off");
		Test.Assert(!scene.GetSystem<SpinManager>().HasComponent(e));
		scene.Stop();
	}

	/// A script using the package's own type cannot run where the project does not enable the
	/// package: an export for that platform is refused naming the script and the plugin, and
	/// script_validate with that platform says so; where it is enabled, both pass.
	[Test]
	public static void AScriptUsingThePackagesTypeIsRefusedWhereThePackageIsNotEnabled()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_plugins_scripts", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Scripted Spins") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let entry = new EnabledPlugin();
		entry.Id.Set(cId);
		entry.Platforms.Add(new .("Linux64"));
		project.Settings.Plugins.Add(entry);
		let source = "class Spinner\n{\n\tSpinComponent@ spin;\n}\n";
		let sources = project.SourcesRoot(.. scope .());
		CreateDirectory(PathJoin(sources, "scripts", .. scope .()));
		Test.Assert(WriteFile(PathJoin(sources, "scripts/Spinner.as", .. scope .()), .((uint8*)source.Ptr, source.Length)) case .Ok);
		let instance = project.SourceDb.RootGroup.CreateInstance("Spinner", typeof(ScriptClassAsset).GetFullName(.. scope .()));
		let asset = scope ScriptClassAsset();
		asset.FileName.Set("scripts/Spinner.as");
		asset.Language.Set("angelscript");
		Test.Assert(instance.WriteObject(asset) case .Ok);

		let engineServices = scope EnginePluginServices();
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Export, EngineVersion.String);
		Test.Assert(engineServices.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		host.Load((Span<EnabledPlugin>)project.Settings.Plugins, scope .());
		Test.Assert(host.IsLoaded(cId));

		let web = scope String();
		ExportPlugins.CheckScriptsOn(project, host, "Web", web);
		Test.Assert(web.Contains("script 'scripts/Spinner.as' cannot run on Web, where plugin(s) 'nativesample' are not enabled"), web);
		let linux = scope String();
		ExportPlugins.CheckScriptsOn(project, host, "Linux64", linux);
		Test.Assert(linux.IsEmpty, linux);

		// script_validate with a platform: the same check, for an agent.
		let server = scope McpServer();
		let session = scope ProjectSession();
		session.Project = project;
		session.Plugins = host;
		ScriptValidateTool.Register(server, session);
		let arguments = JsonValue.MakeObject();
		arguments.Set("source", JsonValue.MakeString(source));
		arguments.Set("language", JsonValue.MakeString("angelscript"));
		arguments.Set("platform", JsonValue.MakeString("Web"));
		let validated = scope String();
		Test.Assert(Call(server, "script_validate", arguments, validated), validated);
		{
			let result = JsonValue.Parse(validated);
			defer delete result;
			Test.Assert(!result.Get("valid").AsBool(), validated);
			Test.Assert(result.Get("absentPlugins").AsString() == "'nativesample'", validated);
		}
		session.Project = null;
		session.Plugins = null;
		host.Unload();
	}

	/// In a player's host the spin manager joins a scene and turns each spinning entity about its
	/// axis while the scene simulates, and not while it does not.
	[Test]
	public static void InAPlayersHostTheSpinTurnsItsEntitiesWhileTheSceneSimulates()
	{
		let engineServices = scope EnginePluginServices();
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		Entries(entries);
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Player, EngineVersion.String);
		Test.Assert(engineServices.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		host.Load((Span<EnabledPlugin>)entries, scope .());
		Test.Assert(host.IsLoaded(cId));
		{
			let scene = scope Sedulous.Scene.Scene("spinners");
			SceneModuleContributions.Global.InstallAll(scene);
			let spins = scene.GetSystem<SpinManager>();
			Test.Assert(spins != null);
			let entity = scene.CreateEntity("Spinner");
			let spin = spins.Add(entity);
			spin.TurnsPerSecond = 0.25f;
			let tilted = scene.CreateEntity("Tilted");
			let tiltedSpin = spins.Add(tilted);
			tiltedSpin.Axis = .(1.0f, 0.0f, 0.0f);
			tiltedSpin.TurnsPerSecond = 0.5f;
			scene.Update(1.0f);
			// A quarter turn about up, a half about x.
			let quarter = scene.GetLocalTransform(entity).Rotation;
			Test.Assert((Math.Abs(quarter.Y - 0.70710678f) < 1e-4f) && (Math.Abs(quarter.W - 0.70710678f) < 1e-4f), "a quarter turn");
			let half = scene.GetLocalTransform(tilted).Rotation;
			Test.Assert((Math.Abs(Math.Abs(half.X) - 1.0f) < 1e-4f) && (Math.Abs(half.W) < 1e-4f), "a half turn about x");
			scene.SetSimulationEnabled(false);
			scene.Update(1.0f);
			let still = scene.GetLocalTransform(entity).Rotation;
			Test.Assert((Math.Abs(still.Y - quarter.Y) < 1e-6f) && (Math.Abs(still.W - quarter.W) < 1e-6f), "not while it does not simulate");
		}
		host.Unload();
		Test.Assert(!SpinContributed());
	}

	/// A tool's plugins (the cook's) take the Engine and Pipeline parts, offered the engine's service
	/// as the player and the editor offer it: the builder and the scene manager arrive, and leave
	/// with the tool's plugins.
	[Test]
	public static void ACooksPluginsBringTheBuilderAndTheSceneManagerAndTakeThemAway()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_plugins_cook", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Cook Notes") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		Entries(project.Settings.Plugins);
		let builders = scope BuilderRegistry();
		{
			let plugins = scope ToolPlugins(.Cook, project, PipelineRegistries(builders, null, null));
			Test.Assert(plugins.Host.IsLoaded(cId));
			Test.Assert(builders.Find(typeof(NoteAsset)) != null);
			Test.Assert(SpinContributed(), "a tool offers the engine's service, so its scenes get the manager");
		}
		Test.Assert(builders.Find(typeof(NoteAsset)) == null);
		Test.Assert(!SpinContributed());
	}

	/// Through the standalone MCP host: an agent opens a project that enables the package, creates
	/// a note with its creator, cooks it with its builder and reads it with its tool; a project
	/// that does not enable it has neither the tool nor the creator.
	[Test]
	public static void AnAgentCreatesCooksAndReadsTheGamesNotesThroughItsPlugin()
	{
		let cwd = Directory.GetCurrentDirectory(.. scope .());
		let dir = PathJoin(cwd, "scratch_plugins_mcp", .. scope .());
		let plain = PathJoin(cwd, "scratch_plugins_mcp_plain", .. scope .());
		RemoveDirectoryRecursive(dir);
		RemoveDirectoryRecursive(plain);
		defer RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(plain);
		Test.Assert(EditorProject.Create(dir, "Mcp Notes") case .Ok);
		Test.Assert(EditorProject.Create(plain, "Plain") case .Ok);
		{
			let project = EditorProject.Open(dir);
			defer delete project;
			Entries(project.Settings.Plugins);
			Test.Assert(project.SaveSettings() case .Ok);
		}

		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		let pluginTools = scope McpPluginServices();
		let server = scope McpServer();
		server.Paths.AddFolder(Directory.GetCurrentDirectory(.. scope .())); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		owner.PluginRegistries = PipelineRegistries(builders, importers, creators);
		owner.PluginTools = pluginTools;
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		AssetCreateTools.Register(server, session, creators, operations);
		SceneTools.Register(server, session);
		SceneReference.RegisterComponentSchemaTool(server, builders);
		ProjectOpenTools.Register(server, session, owner);
		pluginTools.AttachServer(server, session);

		let opened = scope String();
		Test.Assert(Call(server, "project_open", Arguments("directory", dir), opened), opened);
		Test.Assert((session.Plugins != null) && session.Plugins.IsLoaded(cId));
		let made = scope String();
		let create = JsonValue.MakeObject();
		create.Set("creator", JsonValue.MakeString(Notes.cCreator));
		create.Set("name", JsonValue.MakeString("First"));
		Test.Assert(Call(server, "asset_create", create, made), made);
		let madeJson = JsonValue.Parse(made);
		defer delete madeJson;
		let id = Guid.Parse(madeJson.Get("guid").AsString());
		Test.Assert(id case .Ok);
		let cooked = scope String();
		Test.Assert(Call(server, "asset_cook", JsonValue.MakeObject(), cooked), cooked);
		{
			let cookedJson = JsonValue.Parse(cooked);
			defer delete cookedJson;
			Test.Assert(cookedJson.Get("failed").AsInt() == 0, cooked);
		}
		{
			let read = session.Project.CookedDb.ReadObject(id.Get());
			defer delete read;
			let product = read as NoteProduct;
			Test.Assert((product != null) && (product.Text == "A note from the game's own code"));
		}
		let notes = scope String();
		Test.Assert(Call(server, NativeSampleToolingPart.cTool, JsonValue.MakeObject(), notes), notes);
		{
			let notesJson = JsonValue.Parse(notes);
			defer delete notesJson;
			Test.Assert(notesJson.Get("count").AsInt() == 1, notes);
			Test.Assert(notesJson.Get("notes").At(0).Get("name").AsString() == "First", notes);
			Test.Assert(notesJson.Get("notes").At(0).Get("text").AsString() == "A note from the game's own code", notes);
		}

		// The scene tools know the Engine part's component: the schema has it, and a scene holding one
		// validates without a warning.
		let schemaText = scope String();
		Test.Assert(Call(server, "component_schema", Arguments("type", "nativesample.Spin"), schemaText), schemaText);
		{
			let schema = JsonValue.Parse(schemaText);
			defer delete schema;
			Test.Assert(schema.Get("wireName").AsString() == "nativesample.Spin", schemaText);
			let version = schema.Get("dataVersions").At(0);
			let entity = "6d1c1a52-3a51-4f0e-9a1b-2a6c7d8e9f01";
			let xml = scope String();
			xml.AppendF("<root><u32 name=\"magic\">3586350318</u32><u32 name=\"version\">3</u32><string name=\"name\">Spin</string>");
			xml.AppendF("<array name=\"entities\" count=\"1\"><string name=\"id\">{}</string><string name=\"name\">Spinner</string><u8 name=\"active\">1</u8>", entity);
			xml.Append("<string name=\"parent\">00000000-0000-0000-0000-000000000000</string>");
			xml.Append("<object name=\"position\"><f32 name=\"x\">0</f32><f32 name=\"y\">0</f32><f32 name=\"z\">0</f32></object>");
			xml.Append("<object name=\"rotation\"><f32 name=\"x\">0</f32><f32 name=\"y\">0</f32><f32 name=\"z\">0</f32><f32 name=\"w\">1</f32></object>");
			xml.Append("<object name=\"scale\"><f32 name=\"x\">1</f32><f32 name=\"y\">1</f32><f32 name=\"z\">1</f32></object></array>");
			xml.AppendF("<array name=\"components\" count=\"1\"><object><string name=\"owner\">{}</string><string name=\"type\">nativesample.Spin</string>", entity);
			xml.AppendF("<object name=\"data\"><array name=\"dataVersions\" count=\"1\"><u64 name=\"type\">{}</u64><u32 name=\"version\">{}</u32></array>",
				version.Get("type").AsString(), version.Get("version").AsInt());
			xml.Append("<f32 name=\"turnsPerSecond\">0.5</f32><object name=\"axis\"><f32 name=\"x\">0</f32><f32 name=\"y\">1</f32><f32 name=\"z\">0</f32></object>");
			xml.Append("</object></object></array><array name=\"systemSettings\" count=\"0\"/><u8 name=\"prefabMode\">4</u8><array name=\"prefabInstances\" count=\"0\"/></root>");
			let validated = scope String();
			Test.Assert(Call(server, "scene_validate", Arguments("xml", xml), validated), validated);
			let result = JsonValue.Parse(validated);
			defer delete result;
			Test.Assert(result.Get("valid").AsBool() && (result.Get("warnings").Count == 0), validated);
		}

		// A project that does not enable it: the plugin's tool and creator leave with it.
		Test.Assert(Call(server, "project_open", Arguments("directory", plain), opened..Clear()), opened);
		Test.Assert(!server.HasTool(NativeSampleToolingPart.cTool));
		Test.Assert(creators.FindByLabel(Notes.cCreator) == null);

		session.Plugins = null;
		DeleteAndNullify!(owner.Plugins);
		session.Project = null;
		DeleteAndNullify!(owner.Project);
		pluginTools.DetachServer(server);
	}

	/// The sample's export presets: its desktop preset, which ships the project's own player, so
	/// Build Project makes that player in the preset's config (ShippingRelease) beside Debug.
	[Test]
	public static void TheSamplesDesktopPresetShipsTheProjectsOwnPlayer()
	{
		let dataRoot = scope String();
		FindDataRoot(dataRoot);
		let source = PathJoin(dataRoot, "SampleProjects/NativeSample", .. scope .());
		let presets = scope ExportPresetSet();
		Test.Assert(ExportPresetsFile.Load(scope NativeFileSystem(source), presets) case .Ok);
		Test.Assert(presets.Presets.Count == 1);
		let desktop = presets.Presets[0];
		Test.Assert((desktop.Platform == "Linux64") && desktop.TemplateId.IsEmpty && (desktop.EffectiveConfig == "Release"));
#if BF_PLATFORM_LINUX
		let configs = scope List<String>();
		defer { ClearAndDeleteItems!(configs); }
		ProjectBuild.PlayerConfigs(presets, configs);
		Test.Assert((configs.Count == 2) && (configs[0] == "Debug") && (configs[1] == "ShippingRelease"));
#endif
	}

	/// The sample itself (Data/SampleProjects/NativeSample) reads at the current data versions with
	/// its package loaded, every spin record of its scene resolving into the plugin's manager, and
	/// cooks through the tools an agent uses, its note through the plugin's builder. A scratch copy
	/// of its sources, so nothing writes into the tracked tree.
	[Test]
	public static void TheSampleReadsWithItsPackageLoadedItsSpinsResolveAndItCooks()
	{
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let dataRoot = scope String();
		FindDataRoot(dataRoot);
		Test.Assert(!dataRoot.IsEmpty, "the Data/.dataroot walk from the test binary");
		let source = PathJoin(dataRoot, "SampleProjects/NativeSample", .. scope .());
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_nativesample_versions", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		// Its sources and package alone: a local Build Project's .cache stays behind.
		Test.Assert(CreateDirectory(dir));
		Test.Assert(ExportTemplates.CopyFile(source, ProjectLayout.ManifestFile, dir, ProjectLayout.ManifestFile));
		Test.Assert(ExportTemplates.CopyTree(PathJoin(source, ProjectLayout.ContentDir, .. scope .()), PathJoin(dir, ProjectLayout.ContentDir, .. scope .())));
		Test.Assert(ExportTemplates.CopyTree(PathJoin(source, ProjectLayout.PluginsDir, .. scope .()), PathJoin(dir, ProjectLayout.PluginsDir, .. scope .())));

		let builders = scope BuilderRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, dataRoot);
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllImporters(importers);
		let creators = scope AssetCreatorRegistry();
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(project.Settings.FindPlugin(cId) != null, "the sample enables its package");
			let engineServices = scope EnginePluginServices();
			let pipelineServices = scope PipelinePluginServices(PipelineRegistries(builders, importers, creators));
			let subsystems = scope SubsystemManager();
			let host = scope PluginHost(subsystems, .Editor, EngineVersion.String);
			Test.Assert(engineServices.Attach(host) && pipelineServices.Attach(host));
			Test.Assert(host.AddRegistered() case .Ok);
			host.Load((Span<EnabledPlugin>)project.Settings.Plugins, scope .());
			Test.Assert(host.IsLoaded(cId));
			int read = 0;
			int spins = 0;
			ReadAll(project.SourceDb.RootGroup, ref read, ref spins);
			// The Cube and Plane primitives, the Welcome note and the scene Spinners; ten spins: the
			// row of five, the carousel's hub and its four riders.
			Test.Assert(read >= 4, scope $"read {read} instances");
			Test.Assert(spins == 10, scope $"{spins} spin records resolved");
			host.Unload();
		}

		// And it COOKS, the stdio host enabling the package as it opens the project.
		let server = scope McpServer();
		server.Paths.AddFolder(Directory.GetCurrentDirectory(.. scope .())); // the test's scratch folder, as a host allows its own
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		owner.PluginRegistries = PipelineRegistries(builders, importers, creators);
		ProjectOpenTools.Register(server, session, owner);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		let opened = scope String();
		Test.Assert(Call(server, "project_open", Arguments("directory", dir), opened), opened);
		let force = JsonValue.MakeObject();
		force.Set("force", JsonValue.MakeBool(true));
		let cooked = scope String();
		Test.Assert(Call(server, "asset_cook", force, cooked), cooked);
		{
			let cookedJson = JsonValue.Parse(cooked);
			defer delete cookedJson;
			// The two meshes and the note; the scene stages rather than cooks. Every native class
			// built in cooks as the project's code, and this binary builds in some made to fail
			// their cook (NativeBehaviorCookTests'): those fail here, and nothing else does.
			Test.Assert(cookedJson.Get("cooked").AsInt() >= 3, cooked);
			Test.Assert(cookedJson.Get("failed").AsInt() == NativeClassesThatFail(), cooked);
		}
		session.Plugins = null;
		DeleteAndNullify!(owner.Plugins);
		session.Project = null;
		DeleteAndNullify!(owner.Project);
	}

	/// Every instance under `group` reads back, a scene as its stream into a scratch scene of the
	/// full composition and the scene managers the loaded plugins contribute; the spin components
	/// the scenes hold counted into `spins`.
	private static void ReadAll(Group group, ref int read, ref int spins)
	{
		for (let instance in group.Instances)
		{
			let object = instance.ReadObject();
			Test.Assert(object != null, scope $"sample instance refused: {instance.Name}");
			delete object;
			if (instance.TypeName == McpDocumentNames.cSceneDocument)
			{
				let scratch = scope Sedulous.Scene.Scene(instance.Name);
				EngineSceneComposition.AddAllSceneManagers(scratch); // the plugin's Spin manager among them
				Test.Assert(SceneStorage.LoadScene(instance, scratch) case .Ok, scope $"sample scene stream refused: {instance.Name}");
				spins += (int)scratch.GetSystem<SpinManager>().Count;
			}
			read++;
		}
		for (let child in group.Groups)
			ReadAll(child, ref read, ref spins);
	}

	/// The game's logic in native code: an agent lists the package's native behaviors, makes their
	/// assets by name and cooks them, and they run with no script runtime: Bobber bobs an entity in
	/// a scene and NativeGame counts the run's frames.
	[Test]
	public static void AnAgentListsTheGamesNativeBehaviorsMakesAndCooksTheirAssetsAndTheyRun()
	{
		ScriptPipeline.RegisterAll(); // the asset types, the Native Behavior one among them
		ScriptResources.RegisterAll(); // the cooked class's type, read back by its name
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_plugins_native_behaviors", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Native Behaviors") case .Ok);
		{
			let project = EditorProject.Open(dir);
			defer delete project;
			Entries(project.Settings.Plugins);
			Test.Assert(project.SaveSettings() case .Ok);
		}

		let builders = scope BuilderRegistry();
		builders.Register(new NativeBehaviorAssetBuilder());
		let importers = scope ImporterRegistry();
		let creators = scope AssetCreatorRegistry();
		let pluginTools = scope McpPluginServices();
		let server = scope McpServer();
		server.Paths.AddFolder(Directory.GetCurrentDirectory(.. scope .()));
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		owner.PluginRegistries = PipelineRegistries(builders, importers, creators);
		owner.PluginTools = pluginTools;
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetWriteTools.Register(server, session, importers, operations);
		AssetCreateTools.Register(server, session, creators, operations);
		NativeBehaviorTools.Register(server, session);
		ProjectOpenTools.Register(server, session, owner);
		pluginTools.AttachServer(server, session);
		let opened = scope String();
		Test.Assert(Call(server, "project_open", Arguments("directory", dir), opened), opened);

		let listed = scope String();
		Test.Assert(Call(server, "native_behavior_list", JsonValue.MakeObject(), listed), listed);
		{
			let json = JsonValue.Parse(listed);
			defer delete json;
			let bobber = Find(json.Get("classes"), "Bobber");
			Test.Assert(bobber != null, listed);
			Test.Assert(bobber.Get("kind").AsString() == "EntityBehavior");
			Test.Assert(bobber.Get("className").AsString() == "NativeSample.Bobber");
			Test.Assert(bobber.Get("properties").Count == 2); // height, period
			Test.Assert(bobber.Get("properties").At(0).Get("name").AsString() == "height");
			Test.Assert(bobber.Get("assets").Count == 0);
			Test.Assert(Find(json.Get("classes"), "Showcase").Get("kind").AsString() == "SceneBehavior");
			let game = Find(json.Get("classes"), "NativeGame");
			Test.Assert(game.Get("kind").AsString() == "RunBehavior");
			Test.Assert(game.Get("properties").Count == 0); // its frame count is its own
		}

		Guid bobberId = default;
		Guid gameId = default;
		for (let name in StringView[?]("Bobber", "NativeGame"))
		{
			let create = JsonValue.MakeObject();
			create.Set("creator", JsonValue.MakeString("Native Behavior"));
			create.Set("name", JsonValue.MakeString(name));
			let made = scope String();
			Test.Assert(Call(server, "asset_create", create, made), made);
			let madeJson = JsonValue.Parse(made);
			defer delete madeJson;
			let id = Guid.Parse(madeJson.Get("guid").AsString()).Get();
			if (name == "Bobber")
				bobberId = id;
			else
				gameId = id;
		}
		{
			let again = scope String();
			Test.Assert(Call(server, "native_behavior_list", JsonValue.MakeObject(), again), again);
			let json = JsonValue.Parse(again);
			defer delete json;
			Test.Assert(Find(json.Get("classes"), "Bobber").Get("assets").Count == 1); // the asset now names it
		}
		let cooked = scope String();
		Test.Assert(Call(server, "asset_cook", JsonValue.MakeObject(), cooked), cooked);
		{
			let cookedJson = JsonValue.Parse(cooked);
			defer delete cookedJson;
			Test.Assert(cookedJson.Get("failed").AsInt() == 0, cooked);
		}
		let bobber = scope BehaviorClass();
		let game = scope BehaviorClass();
		ReadCooked(session, bobberId, bobber);
		ReadCooked(session, gameId, game);
		Test.Assert(bobber.Language == NativeBehaviorTypes.cLanguage);
		Test.Assert(bobber.Kind == .Entity);

		// Bobber bobs its entity: a quarter of a two-second bob puts it at the top, its height up.
		{
			let run = scope RunBase("native");
			let host = scope BehaviorRunHost();
			let scene = scope Sedulous.Scene.Scene("native");
			scene.SetRun(run);
			BehaviorScene.AddBehaviorSceneManagers(scene);
			scene.GetSystem<BehaviorSystem>().SetRunHost(host);
			let cube = scene.CreateEntity("cube");
			let attached = new AttachedBehavior();
			attached.BehaviorClass.SetDirect(bobber);
			scene.GetSystem<BehaviorComponentManager>().Add(cube).Behaviors.Add(attached);
			scene.Start();
			scene.SetSimulationEnabled(true);
			scene.Update(0.25f);
			scene.Update(0.25f);
			Test.Assert(Math.Abs(scene.GetLocalTransform(cube).Position.Y - 0.25f) < 0.01f, scope $"{scene.GetLocalTransform(cube).Position.Y}");
			Test.Assert(host.Scripts.Runtime == null); // no script runtime was made
			scene.Stop();
		}

		// NativeGame counts the run's frames as the run's behavior.
		{
			let run = scope ApplicationRun();
			Test.Assert(run.StartRunBehavior(game), scope String(run.RunBehaviorFault));
			for (int i < 3)
				run.TickScript(1.0f / 60.0f, 1.0f);
			var frames = ScriptValue.Nil;
			Test.Assert(run.GetRunBehaviorProperty("frames", ref frames));
			Test.Assert(frames.AsInt == 3);
			run.StopRunBehavior();
		}
	}

	/// The cooked class `id` names, read into `outClass`.
	private static void ReadCooked(ProjectSession session, Guid id, BehaviorClass outClass)
	{
		let read = session.Project.CookedDb.ReadObject(id);
		defer delete read;
		let source = read as BehaviorClassSource;
		Test.Assert(source != null);
		outClass.From(source);
	}

	/// How many native classes built in would fail their cook.
	static int NativeClassesThatFail()
	{
		int failing = 0;
		for (let type in Type.Types)
		{
			if (!NativeBehaviorTypes.IsNativeBehavior(type) || (NativeBehaviorTypes.KindOf(type) == .None))
				continue;
			let record = scope BehaviorClassSource();
			if (!NativeBehaviorHarvest.Harvest(type, record, scope String()))
				failing++;
		}
		return failing;
	}

	/// The class named `name` in a native_behavior_list's classes; null when none is.
	private static JsonValue Find(JsonValue classes, StringView name)
	{
		for (int i < classes.Count)
		{
			if (classes.At(i).Get("name").AsString() == name)
				return classes.At(i);
		}
		return null;
	}

	private static JsonValue Arguments(StringView key, StringView value)
	{
		let arguments = JsonValue.MakeObject();
		arguments.Set(key, JsonValue.MakeString(value));
		return arguments;
	}

	/// A tools/call through the real JSON-RPC path; the tool's text into `outText`, true when it
	/// succeeded. The arguments are consumed.
	private static bool Call(McpServer server, StringView tool, JsonValue arguments, String outText)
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
