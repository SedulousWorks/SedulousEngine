using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Runtime;
using Sedulous.Engine.Project;

namespace Sedulous.Engine.Project.Tests;

/// Where an enabled plugin's content is linked from, and whether it may be edited. An official
/// plugin's is its package in a source checkout and the copy under the data root in an editor
/// distribution, read-only there; a project package's is its folder, always editable.
class PluginContentLinksTests
{
	[Test]
	public static void AnOfficialPluginsInADistributionIsReadOnlyAProjectPackagesEditable()
	{
		let root = PathJoin(GetCurrentDirectory(.. scope .()), "scratch_project_plugin_content", .. scope .());
		RemoveDirectoryRecursive(root);
		defer RemoveDirectoryRecursive(root);
		let data = PathJoin(root, "Data", .. scope .());
		let project = PathJoin(root, "Game", .. scope .());
		Test.Assert(CreateDirectory(PathJoin(data, "Plugins/torch/Content", .. scope .())));
		Test.Assert(CreateDirectory(PathJoin(data, "Plugins/torch/Sources", .. scope .())));
		Test.Assert(CreateDirectory(PathJoin(data, "Plugins/plain", .. scope .()))); // no content
		Test.Assert(CreateDirectory(PathJoin(project, "Plugins/Lamp/Content", .. scope .())));
		{
			let manifest = scope PluginManifest();
			manifest.Id.Set("lamp");
			manifest.Version.Set("2.1.0");
			Test.Assert(System.IO.File.WriteAllText(PathJoin(project, scope $"Plugins/Lamp/{PluginManifest.cFileName}", .. scope .()), manifest.Write(.. scope .())) case .Ok);
		}

		let settings = scope ProjectSettings();
		for (let id in StringView[?]("torch", "plain", "lamp"))
		{
			let entry = new EnabledPlugin();
			entry.Id.Set(id);
			if (id == "lamp")
				entry.Path.Set("Plugins/Lamp");
			settings.Plugins.Add(entry);
		}

		// Without the distribution's marker, the copy is editable (as a checkout's package is).
		let links = scope List<PluginContentLink>();
		defer { ClearAndDeleteItems!(links); }
		PluginContentLinks.Find(project, settings, data, links);
		Test.Assert(links.Count == 2);
		Test.Assert(links[0].Id == "torch");
		Test.Assert(links[0].Path == "Plugins/torch");
		Test.Assert(links[0].Content == PathJoin(data, "Plugins/torch/Content", .. scope .()));
		Test.Assert(links[0].Sources == PathJoin(data, "Plugins/torch/Sources", .. scope .()));
		Test.Assert(!links[0].ReadOnly);
		Test.Assert(links[1].Id == "lamp");
		Test.Assert(links[1].Content == PathJoin(project, "Plugins/Lamp/Content", .. scope .()));
		Test.Assert(links[1].Sources.IsEmpty);
		Test.Assert(!links[1].ReadOnly);
		Test.Assert(links[0].Official);
		Test.Assert(!links[1].Official);
		Test.Assert(links[1].Version == "2.1.0", "from the package's manifest; its cook key takes it");

		// In a distribution the official plugin's content is read-only; the project's own package
		// stays editable.
		Test.Assert(WriteFile(PathJoin(data, PluginPackages.cDistributionMarker, .. scope .()), Span<uint8>()) case .Ok);
		ClearAndDeleteItems!(links);
		PluginContentLinks.Find(project, settings, data, links);
		Test.Assert(links.Count == 2);
		Test.Assert(links[0].ReadOnly);
		Test.Assert(!links[1].ReadOnly);
	}
}
