using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Runtime;
using Sedulous.VFS;

namespace Sedulous.Engine.Project;

/// An enabled plugin's content, linked into a project: its Content/ at Plugins/<id> in the source
/// database's mount, and its Sources/ (when it has any) at the same path in the sources mount.
/// Read-only for an official plugin in an editor distribution, whose copy is the install's;
/// editable in a source checkout, where an edit writes into the package, and always for a
/// project's own package.
class PluginContentLink
{
	public String Id = new .() ~ delete _;
	/// Plugins/<id>, in both mounts.
	public String Path = new .() ~ delete _;
	/// The package's Content/, on disk.
	public String Content = new .() ~ delete _;
	/// The package's Sources/, on disk; empty when it has none.
	public String Sources = new .() ~ delete _;
	public bool ReadOnly;
	/// The plugin's, from its manifest (empty when that does not read).
	public String Version = new .() ~ delete _;
	/// The engine's, not a project package: its content cooks per engine version too.
	public bool Official;
}

static class PluginContentLinks
{
	/// The content links of the plugins `settings` enables, for the project at `projectDir`,
	/// appended to `outLinks` (the caller's to delete): a project package's from its folder, an
	/// official plugin's from its package in this binary's checkout, else from the copy the editor
	/// distribution at `dataRoot` keeps. A plugin with no Content/ has none. Each carries its
	/// plugin's version, read from the package's manifest.
	public static void Find(StringView projectDir, ProjectSettings settings, StringView dataRoot, List<PluginContentLink> outLinks)
	{
		let listed = scope List<LinkedPluginFolder>();
		defer { ClearAndDeleteItems!(listed); }
		PluginPackages.OwnPackageFolders(listed);
		let distribution = PluginPackages.IsDistribution(dataRoot);
		for (let entry in settings.Plugins)
		{
			let official = entry.Path.IsEmpty;
			let package = scope String();
			if (official)
				PluginPackages.FindPluginPackageFolder(dataRoot, entry.Id, listed, package);
			else
				PathJoin(projectDir, entry.Path, package);
			if (package.IsEmpty)
				continue;
			let content = PathJoin(package, ProjectLayout.ContentDir, .. scope .());
			if (!DirectoryExists(content))
				continue;
			let link = new PluginContentLink();
			link.Id.Set(entry.Id);
			link.Path.AppendF("{}/{}", ProjectLayout.PluginContentGroup, entry.Id);
			link.Content.Set(content);
			let sources = PathJoin(package, ProjectLayout.SourcesDir, .. scope .());
			if (DirectoryExists(sources))
				link.Sources.Set(sources);
			link.ReadOnly = official && distribution;
			link.Official = official;
			let manifest = scope PluginManifest();
			if (PluginManifest.Load(package, manifest) case .Ok)
				link.Version.Set(manifest.Version);
			outLinks.Add(link);
		}
	}
}

/// Of two records with one guid, the one that keeps it (ContentScanOptions.KeepsIdentity, by their
/// paths): the project's own over a plugin's (Plugins/<id>), and of two plugins' the one the
/// settings list first; two of one rank, the first read keeps it, as with no rule. The editor and
/// a player run from a project folder both scan by it.
class ContentIdentityOrder
{
	/// The enabled plugins' ids, in the manifest's order.
	private List<String> mOrder = new .() ~ DeleteContainerAndItems!(_);

	public this(ProjectSettings settings)
	{
		for (let entry in settings.Plugins)
			mOrder.Add(new .(entry.Id));
	}

	/// Whether the record at `heldPath` keeps its guid when the one at `claimingPath` claims it.
	public bool Keeps(StringView heldPath, StringView claimingPath) => Rank(heldPath) <= Rank(claimingPath);

	/// The project's own first (0), then the plugins in the settings' order, then any other
	/// plugin's.
	private int Rank(StringView path)
	{
		if (!SourcePath.AfterFolder(path, ProjectLayout.PluginContentGroup, let rest))
			return 0;
		for (int i < mOrder.Count)
			if (SourcePath.AfterFolder(rest, mOrder[i], let inPlugin))
				return i + 1;
		return mOrder.Count + 1;
	}
}
