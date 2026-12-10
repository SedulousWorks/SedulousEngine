using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Graphics;
using Sedulous.Mcp;
using Sedulous.Runtime;
using Sedulous.Runtime.Client;
using Sedulous.Shell;
using Sedulous.Pipeline.Core;
using Sedulous.Engine.DefaultApp;
using Navigation;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Editor.App;
using Sedulous.Editor.Scene;
using Sedulous.Editor.Mcp;

namespace Sedulous.Integration.Plugins;

/// The navigation plugin's Editor part in an editor session. Opening a project that enables the
/// plugin adds the Navigation preferences, the zone's gizmo, its Bake Navigation action and the
/// navigation_bake tool on a served MCP server; closing the project takes each back.
static class NavigationEditorTests
{
	class HostOnly : IApplicationHost
	{
		public SubsystemManager Subsystems { get; } = new .() ~ delete _;

		public IShell Shell => null;
		public GraphicsDevice Graphics => null;
		public RenderWindow MainRenderWindow => null;

		public RenderWindow OpenWindow(WindowSettings windowSettings, RenderWindowDesc renderDesc) => null;
		public void CloseWindow(RenderWindow window) {}
		public void RequestExit(int code = 0) {}
	}

	static bool HasPreferences(EditorContext context)
	{
		for (let contribution in context.EditorSettingsContributions)
			if (contribution.Category == "Navigation")
				return true;
		return false;
	}

	static int ZoneExtras()
	{
		int count = 0;
		InspectorExtrasRegistry.ForEach(typeof(NavMeshZoneComponent), scope [&] (provider) => { count++; });
		return count;
	}

	[Test]
	public static void InTheEditorThePreferencesGizmoBakeAndToolComeAndGoWithThePlugin()
	{
		EditorAppSerializables.RegisterEditorProjectSettingsTypes();
		let dir = scope String();
		PathJoin(System.IO.Directory.GetCurrentDirectory(.. scope .()), "scratch_plugins_navigation_editor", dir);
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Navigation Tools", EditorProject.NewProjectLanguages, Span<StringView>()) case .Ok); // navigation's tools alone
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			let entry = new EnabledPlugin();
			entry.Id.Set("navigation");
			project.Settings.Plugins.Add(entry);
			Test.Assert(project.SaveSettings() case .Ok);
		}

		let host = scope HostOnly();
		let embedded = scope DefaultApplication();
		embedded.Configure(host);
		host.Subsystems.Startup();
		embedded.OnStartup(host);
		let context = scope EditorContext();
		let builders = scope BuilderRegistry();
		let cook = scope EditorCookService();
		defer cook.Shutdown();
		let thumbnails = scope ThumbnailService();
		let pageServices = scope AssetPageServicesSource();
		let pluginTools = scope McpPluginServices();
		let server = scope McpServer();
		pluginTools.AttachServer(server, null); // the editor's MCP host, already serving
		defer pluginTools.DetachServer(server);
		let providers = GizmoRendererProviders.Count;
		{
			let services = new EditorSessionServices();
			services.Context = context;
			services.Cook = cook;
			services.Builders = builders;
			services.Thumbnails = thumbnails;
			services.PageServices = pageServices;
			services.PluginTools = pluginTools;
			let session = scope EditorSession(services);
			session.SetEmbedded(host, embedded);
			Test.Assert(!HasPreferences(context) && (ZoneExtras() == 0) && !server.HasTool("navigation_bake"));

			Test.Assert(session.Open(dir));
			Test.Assert((context.Plugins != null) && context.Plugins.IsLoaded("navigation"));
			Test.Assert(HasPreferences(context), "the Navigation tab");
			Test.Assert(GizmoRendererProviders.Count == providers + 1, "the zone's gizmo");
			Test.Assert(ZoneExtras() == 1, "the zone's Bake Navigation");
			Test.Assert(server.HasTool("navigation_bake"));
			Test.Assert(host.Subsystems.HasSubsystem<NavigationSubsystem>(), "the run's subsystem, the Engine part's");

			session.Close();
			Test.Assert(context.Plugins == null);
			Test.Assert(!HasPreferences(context));
			Test.Assert(GizmoRendererProviders.Count == providers);
			Test.Assert(ZoneExtras() == 0);
			Test.Assert(!server.HasTool("navigation_bake"));
			Test.Assert(!host.Subsystems.HasSubsystem<NavigationSubsystem>());
		}
		host.Subsystems.Shutdown();
		embedded.OnShutdown(host);
		host.Subsystems.Dispose();
	}
}
