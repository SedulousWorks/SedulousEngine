using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Runtime;
using Sedulous.VFS;
using Sedulous.Engine.DefaultApp;

namespace Sedulous.Engine.DefaultApp.Tests;

/// The probe package's Engine part: nothing but a plugin to load.
class DataProbePart : PluginPart
{
	public override StringView PluginId => "data_probe";
	public override PluginPartKind Kind => .Engine;
	public override void Load(PluginContext context) { }
	public override void Unload(PluginContext context) { }
}

/// A project's own package carries data files in its Data/, read at the paths they would have
/// under the data root: laid over the app's data mount once the plugin loads, and gone with its
/// host.
class PluginDataMountTests
{
	private static void LoadProbe(DefaultApplication app, DataProbePart probe)
	{
		let plugins = app.CreatePluginHost(.Player);
		Test.Assert(plugins != null);
		let manifest = scope PluginManifest();
		manifest.Id.Set("data_probe");
		manifest.Version.Set("0.1.0");
		manifest.EngineVersion.Set("0.1");
		let part = new PluginManifestPart();
		part.Kind.Set("Engine");
		manifest.Parts.Add(part);
		let platform = new PluginPlatform();
		platform.Platform.Set(PluginHost.HostPlatform);
		manifest.Platforms.Add(platform);
		PluginPart[1] parts = .(probe);
		Test.Assert(plugins.AddLinked(manifest.Write(.. scope .()), parts) case .Ok);
		let report = scope PluginLoadReport();
		plugins.Load(scope StringView[]("data_probe"), report);
		Test.Assert(report.Loaded.Count == 1, (report.Refused.Count > 0) ? report.Refused[0].Reason : "");
	}

	[Test]
	public static void AProjectPackagesDataIsInTheDataMountWhileItsPluginIsLoaded()
	{
		let project = PathJoin(GetCurrentDirectory(.. scope .()), "scratch_defaultapp_plugin_data", .. scope .());
		RemoveDirectoryRecursive(project);
		defer RemoveDirectoryRecursive(project);
		let disk = scope NativeFileSystem(project);
		uint8[1] one = .(1);
		Test.Assert(disk.Save("Plugins/Probe/Data/Editor/Probe/Page.xml", .(&one[0], 1)) case .Ok);

		let host = scope StubHost();
		let app = scope DefaultApplication();
		app.Configure(host);
		let data = app.DataFileSystem;
		Test.Assert(!data.Exists("Editor/Probe/Page.xml"));

		let probe = scope DataProbePart();
		let enabled = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(enabled); }
		let entry = new EnabledPlugin();
		entry.Id.Set("data_probe");
		entry.Path.Set("Plugins/Probe");
		enabled.Add(entry);

		LoadProbe(app, probe);
		app.LayProjectPluginData(project, enabled);
		Test.Assert(data.Exists("Editor/Probe/Page.xml"));
		Test.Assert(data.Exists(".dataroot"), "the data root is still there beneath it");

		app.DestroyPluginHost();
		Test.Assert(!data.Exists("Editor/Probe/Page.xml"));

		// A package that holds a path the data root holds is not laid at all.
		Test.Assert(disk.Save("Plugins/Probe/Data/.dataroot", .(&one[0], 1)) case .Ok);
		LoadProbe(app, probe);
		app.LayProjectPluginData(project, enabled);
		Test.Assert(!data.Exists("Editor/Probe/Page.xml"));
		app.DestroyPluginHost();

		host.Subsystems.Startup();
		app.OnStartup(host);
		host.Subsystems.Shutdown();
		app.OnShutdown(host);
		host.Subsystems.Dispose();
	}

	/// An editor distribution has no package folders: it keeps the official plugins' data files
	/// under its data root, Plugins/<id>/Data, and its host lays them over the root as a checkout's
	/// are laid from the packages.
	[Test]
	public static void ADistributionsPluginDataUnderPluginsIsReadAtTheEnginesPaths()
	{
		let root = PathJoin(GetCurrentDirectory(.. scope .()), "scratch_defaultapp_dist_data", .. scope .());
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		let disk = scope NativeFileSystem(root);
		uint8[1] one = .(1);
		Test.Assert(disk.Save(".dataroot", .(&one[0], 1)) case .Ok);
		Test.Assert(disk.Save("Plugins/torch/Data/Editor/Torch/Page.xml", .(&one[0], 1)) case .Ok);

		let host = scope StubHost();
		let app = scope DefaultApplication();
		app.SetDataRoot(root);
		app.Configure(host);
		Test.Assert(app.DataFileSystem.Exists("Editor/Torch/Page.xml"));
		Test.Assert(app.DataFileSystem.Exists("Plugins/torch/Data/Editor/Torch/Page.xml"), "the copy itself stays where it is");

		host.Subsystems.Startup();
		app.OnStartup(host);
		host.Subsystems.Shutdown();
		app.OnShutdown(host);
		host.Subsystems.Dispose();
	}
}
