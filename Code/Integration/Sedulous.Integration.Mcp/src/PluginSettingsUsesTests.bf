using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Runtime;
using Sedulous.Settings;
using Sedulous.Scene.Resource;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Registration;
using Sedulous.Engine.Project;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;
using Sedulous.VFS;
using static Sedulous.Integration.Mcp.McpCalls;

namespace Sedulous.Integration.Mcp;

/// A fixture plugin's settings naming assets, as the dialogue's name its cast.
[Reflect(.All)]
class BellSettings : ISerializable
{
	[Setting("Tone", "SceneDocument", "(none)", "Bell")]
	public Guid ToneId = .();
	[Setting("Echo", "SceneDocument", "(none)", "Bell")]
	public Guid EchoId = .();

	public void Serialize(ISerializer ar)
	{
		SerializeValue(ar, "toneId", ref ToneId);
		SerializeValue(ar, "echoId", ref EchoId);
	}
}

/// The bell plugin's part, which reads its settings as it loads.
class BellPart : PluginPart
{
	public BellSettings Settings;

	public override StringView PluginId => "bell";
	public override PluginPartKind Kind => .Engine;
	public override void Load(PluginContext context) { Settings = context.Settings<BellSettings>(); }
	public override void Unload(PluginContext context) { Settings = null; }
}

/// An asset a loaded plugin's settings name is in use: asset_uses names the setting as
/// `<plugin>.<setting>`, asset_delete refuses over it, and project_health reports the setting when
/// what it names is gone.
static class PluginSettingsUsesTests
{
	[Test]
	public static void AnAssetALoadedPluginsSettingsNameIsAUseAndADanglingOneAHealthFinding()
	{
		let dir = Scratch("mcp_plugins_uses", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		let server = scope McpServer();
		AllowScratch(server);
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);
		let operations = scope InlineProjectOperations(session, builders, "", "");
		AssetUsesTool.Register(server, session, builders);
		AssetDeleteTool.Register(server, session, builders, operations);
		ProjectHealthTool.Register(server, session, builders);
		let create = With(With(Obj(), "directory", dir), "name", "Uses");
		create.Set("languages", JsonValue.MakeArray());
		delete CallOk(server, "project_create", create);
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		let tone = session.Project.SourceDb.RootGroup.CreateInstance("Tone", typeof(SceneDocument).GetFullName(.. scope .()));
		Test.Assert(tone.WriteObject(scope SceneDocument()) case .Ok);
		var rng = Sedulous.Core.Random(17);
		let ghost = Guid.Generate(ref rng); // names no asset

		let settings = session.Project.Settings;
		let bell = new EnabledPlugin();
		bell.Id.Set("bell");
		bell.Platforms.Add(new .(PluginHost.HostPlatform));
		settings.Plugins.Add(bell);

		let manifest = scope PluginManifest();
		manifest.Id.Set("bell");
		manifest.Name.Set("Bell");
		manifest.Version.Set("1.0.0");
		manifest.EngineVersion.Set(EngineVersion.String);
		let part = new PluginManifestPart();
		part.Kind.Set("Engine");
		manifest.Parts.Add(part);
		let platform = new PluginPlatform();
		platform.Platform.Set(PluginHost.HostPlatform);
		manifest.Platforms.Add(platform);
		let xml = manifest.Write(.. scope .());
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Mcp, EngineVersion.String);
		let bellPart = scope BellPart();
		Test.Assert(host.AddLinked(xml, scope PluginPart[](bellPart)) case .Ok);
		host.Load((Span<EnabledPlugin>)settings.Plugins, scope .());
		Test.Assert(bellPart.Settings != null);
		bellPart.Settings.ToneId = tone.Id;
		bellPart.Settings.EchoId = ghost;
		let before = session.Plugins;
		session.Plugins = host;
		defer { session.Plugins = before; host.Unload(); }

		let toneArgs = With(Obj(), "guid", tone.Id.ToString(.. scope .()));
		let uses = CallOk(server, "asset_uses", toneArgs);
		defer delete uses;
		let named = uses.Get("projectSettingsUses");
		Test.Assert((named.Count == 1) && (named.At(0).AsString() == "bell.toneId"));

		let refused = scope String();
		CallErr(server, "asset_delete", With(Obj(), "guid", tone.Id.ToString(.. scope .())), refused);
		Test.Assert(refused.Contains("by the project settings: bell.toneId"), refused);
		Test.Assert(session.Project.SourceDb.GetInstance(tone.Id) != null);

		let health = CallOk(server, "project_health", Obj());
		defer delete health;
		let dangling = health.Get("projectSettingsDangling");
		Test.Assert((dangling.Count == 1) && (dangling.At(0).AsString() == "bell.echoId"));
	}
}
