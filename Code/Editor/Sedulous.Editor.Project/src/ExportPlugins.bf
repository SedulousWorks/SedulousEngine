using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.Engine.Project;
using Sedulous.Runtime;
using Sedulous.Script;
using Sedulous.Script.Pipeline;
using internal Sedulous.Editor.Project;

namespace Sedulous.Editor.Project;

/// Which player a preset's dist runs, and whether the project's plugins let the export go ahead.
class PlayerChoice
{
	/// The project's own player (ProjectBuild's), not the template's.
	public bool OwnPlayer = false;
	/// Which player and why, for the result and the log.
	public String Reason = new .() ~ delete _;
	/// Why the export cannot go ahead (empty when it can).
	public String Refusal = new .() ~ delete _;
	/// The plugins the project enables on the preset's platform.
	public List<String> Enabled = new .() ~ DeleteContainerAndItems!(_);
}

/// What the project's plugins mean for an export: the player it ships, the refusals, the plugins'
/// deploy files beside it, and the scripts that cannot run where a plugin is not enabled.
static class ExportPlugins
{
	/// The manifest of the plugin `entry` names: its project package's, else the copy the template
	/// carries (plugins/<id>/ in an imported one, the checkout's package for the host template),
	/// else the engine's package under `enginePackages`. False when there is none.
	public static bool FindManifest(EditorProject project, ExportTemplate template, EnabledPlugin entry, PluginManifest outManifest,
		StringView enginePackages = "")
	{
		let dir = PackageDir(project, template, entry, .. scope .(), enginePackages);
		if (dir.IsEmpty)
			return false;
		return (PluginManifest.Load(dir, outManifest) case .Ok) && (outManifest.Id == entry.Id);
	}

	/// Where `entry`'s plugin's files are for an export with `template`: the project's package, the
	/// template's plugins/<id>/, the checkout's package for the host template, or for a plugin
	/// another template does not carry the engine's package under `enginePackages` (EnginePackages:
	/// what the game's own player is built from). Empty for none.
	public static void PackageDir(EditorProject project, ExportTemplate template, EnabledPlugin entry, String outDir,
		StringView enginePackages = "")
	{
		outDir.Clear();
		if (!entry.Path.IsEmpty)
		{
			PathJoin(project.Directory, entry.Path, outDir);
			return;
		}
		if (template.IsHost)
		{
			PluginPackages.FindPackage(template.PackagesRoot, entry.Id, outDir);
			return;
		}
		let carried = PathJoin(PathJoin(template.Directory, ExportTemplates.cPluginsDir, .. scope .()), entry.Id, .. scope .());
		if (DirectoryExists(carried))
		{
			outDir.Set(carried);
			return;
		}
		PluginPackages.FindPackage(enginePackages, entry.Id, outDir);
	}

	/// The engine's plugin packages, into `outRoot`: Code/Plugins of the checkout `dataRoot` is in,
	/// which Build Project builds the game's own player from (a project's editor runs from the
	/// project's build, not the checkout's); else the checkout's this binary was built in. Empty
	/// outside a checkout.
	public static void EnginePackages(StringView dataRoot, String outRoot)
	{
		outRoot.Clear();
		let checkout = scope String();
		if (ProjectBuild.FindCheckout(dataRoot, checkout))
		{
			let packages = PathJoin(checkout, "Code/Plugins", .. scope .());
			if (DirectoryExists(packages))
			{
				outRoot.Set(packages);
				return;
			}
		}
		PluginPackages.PackagesRootOf(GetExecutableDirectory(.. scope .()), outRoot);
	}

	/// The player for `platform`'s dist, or why there is none: the project's own when a package of
	/// its own is enabled there (a host platform's or Android's preset only: another platform's export
	/// takes a template, and no template carries a project's package); else the template's, when it carries
	/// every plugin enabled there at a version at least the one the plugin's manifest names. Refused
	/// for an entry enabled on a platform its plugin does not support, a plugin in no package the
	/// export can find, a plugin the template lacks or carries older, and a script in an official
	/// language whose plugin the project does not enable on `platform`, each named. With `native`
	/// the dist ships the game's own player, so what the template carries is not asked; a plugin's
	/// manifest is looked for under `enginePackages` (EnginePackages) last.
	public static void ChoosePlayer(EditorProject project, ExportTemplate template, StringView platform, PlayerChoice outChoice,
		bool native = false, StringView enginePackages = "")
	{
		for (let entry in project.Settings.Plugins)
		{
			let manifest = scope PluginManifest();
			if (!FindManifest(project, template, entry, manifest, enginePackages))
			{
				outChoice.Refusal.AppendF("plugin '{}' is in no package the export can find (the project's, the template's or the engine's)", entry.Id);
				return;
			}
			let enablement = entry.EnablementOn(manifest, platform);
			if (enablement == .NotEnabled)
				continue;
			if (enablement == .Unsupported)
			{
				outChoice.Refusal.AppendF("plugin '{}' is enabled on {}, which it does not support", entry.Id, platform);
				return;
			}
			outChoice.Enabled.Add(new .(entry.Id));
			if (!entry.Path.IsEmpty)
			{
				if ((platform != BuildLayout.HostPlatformName) && !ExportAndroid.IsAndroidPlatform(platform))
				{
					outChoice.Refusal.AppendF("the project's own package '{}' is enabled on {}, whose export takes a template, and a template carries no project package", entry.Id, platform);
					return;
				}
				if (!outChoice.OwnPlayer)
				{
					outChoice.OwnPlayer = true;
					outChoice.Reason.Set(scope $"the project's own package '{entry.Id}' is enabled on {platform}");
				}
				continue;
			}
			if (native)
				continue;
			let carried = template.FindPlugin(entry.Id);
			if (carried == null)
			{
				outChoice.Refusal.AppendF("template '{}' does not carry plugin '{}' (make the template from a player that links it)", template.Id, entry.Id);
				return;
			}
			let have = PluginVersion.Parse(carried.Version);
			let want = PluginVersion.Parse(manifest.Version);
			if ((have case .Err) || (want case .Err) || !PluginVersion.AtLeast(have.Get(), want.Get()))
			{
				outChoice.Refusal.AppendF("template '{}' carries plugin '{}' {}, older than {}", template.Id, entry.Id, carried.Version, manifest.Version);
				return;
			}
		}
		// A script runs only where its language's plugin is enabled: one in a language the project
		// does not enable here would not run in the game the export makes.
		let scriptType = typeof(ScriptClassAsset).GetFullName(.. scope .());
		let instances = scope List<Instance>();
		EditorProject.CollectInstances(project.SourceDb.RootGroup, instances);
		for (let instance in instances)
		{
			if (instance.TypeName != scriptType)
				continue;
			let object = instance.ReadObject();
			defer delete object;
			let script = object as ScriptClassAsset;
			let language = ((script == null) || script.Language.IsEmpty) ? StringView("angelscript") : StringView(script.Language);
			bool official = false;
			for (let former in ProjectSettings.LanguagesBecamePlugins)
				official = official || (former.Id == language);
			bool enabledHere = false;
			for (let id in outChoice.Enabled)
				enabledHere = enabledHere || (id == language);
			if (official && !enabledHere)
			{
				outChoice.Refusal.AppendF("script '{}' is written in {}, and the project does not enable plugin '{}' on {}", instance.Name, language, language, platform);
				return;
			}
		}
		if (!outChoice.OwnPlayer)
			outChoice.Reason.Set(scope $"template '{template.Id}' carries every plugin enabled on {platform}");
	}

	/// The script types of the plugins `plugins` loaded that the project does not enable on
	/// `platform`, by full name (appended to `outHidden`, from the process's script surfaces), and
	/// their ids, quoted and comma separated (appended to `outNames`): what a script there cannot use.
	public static void AbsentPluginTypes(EditorProject project, PluginHost plugins, StringView platform, List<String> outHidden, String outNames)
	{
		for (let id in plugins.Loaded)
		{
			let entry = project.Settings.FindPlugin(id);
			let manifest = plugins.Manifest(id);
			if ((entry == null) || (manifest == null) || (entry.EnablementOn(manifest, platform) == .Enabled))
				continue;
			let names = scope List<String>();
			defer { ClearAndDeleteItems!(names); }
			for (let surface in ScriptSurfaces.All)
				surface.PluginTypes(id, names);
			for (let name in names)
			{
				bool listed = false;
				for (let have in outHidden)
					listed |= have == name;
				if (!listed)
					outHidden.Add(new .(name));
			}
			outNames.AppendF(outNames.IsEmpty ? "'{}'" : ", '{}'", id);
		}
	}

	/// Why `platform` cannot run the project's scripts, appended to `outWhy` (nothing when it can):
	/// the plugins `plugins` loaded that the project does not enable there are absent, so every
	/// script asset is checked against the surfaces without their types, and the first that fails
	/// is named with the plugins and its first problem. Nothing is checked when the platform has
	/// every plugin loaded (or there is no host).
	public static void CheckScriptsOn(EditorProject project, PluginHost plugins, StringView platform, String outWhy)
	{
		if (plugins == null)
			return;
		let hidden = scope List<String>();
		defer { ClearAndDeleteItems!(hidden); }
		let absent = scope String();
		AbsentPluginTypes(project, plugins, platform, hidden, absent);
		if (hidden.IsEmpty)
			return;
		let views = scope List<StringView>();
		for (let name in hidden)
			views.Add(name);
		let instances = scope List<Instance>();
		ExportStaging.CollectAllInstances(project.SourceDb.RootGroup, instances);
		let scriptType = typeof(ScriptClassAsset).GetFullName(.. scope .());
		for (let instance in instances)
		{
			if (instance.TypeName != scriptType)
				continue;
			let object = instance.ReadObject();
			defer delete object;
			let script = object as ScriptClassAsset;
			if (script == null)
				continue;
			let cook = ScriptLanguageCooks.Find(script.Language.IsEmpty ? "angelscript" : StringView(script.Language));
			let bytes = scope List<uint8>();
			if ((cook == null) || (ReadFile(project.SourceFile(script.FileName.Value, .. scope .()), bytes) case .Err))
				continue; // the cook reports a script it cannot read or has no cook for
			let problems = scope List<String>();
			defer { ClearAndDeleteItems!(problems); }
			let className = scope String();
			if (cook.Check(StringView((char8*)bytes.Ptr, bytes.Count), script.FileName.Value, className, problems, (Span<StringView>)views,
				scope SourcesIncludeReader(project.SourcesMount)))
				continue;
			outWhy.AppendF("script '{}' cannot run on {}, where plugin(s) {} are not enabled", script.FileName.Value, platform, absent);
			if (!problems.IsEmpty)
				outWhy.AppendF(": {}", problems[0]);
			return;
		}
	}

	/// The deploy files of the plugins `choice` enables for `platform`, beside the player in
	/// `outDir`, from where each plugin's files are (PackageDir). False (logged) when a deploy file a
	/// manifest lists is missing.
	public static bool StageDeployFiles(EditorProject project, ExportTemplate template, PlayerChoice choice, StringView platform,
		StringView outDir, ref int staged)
	{
		for (let entry in project.Settings.Plugins)
		{
			if (!choice.Enabled.Contains(entry.Id))
				continue;
			let dir = PackageDir(project, template, entry, .. scope .());
			let manifest = scope PluginManifest();
			if (dir.IsEmpty || (PluginManifest.Load(dir, manifest) case .Err))
				continue;
			let target = manifest.FindPlatform(platform);
			if (target == null)
				continue;
			for (let file in target.Deploy)
			{
				if (!ExportTemplates.CopyFile(dir, file, outDir, PathFilename(file, .. scope .())))
				{
					GlobalLog(.Error, "Export: plugin '{}': its deploy file '{}' for {} is missing", entry.Id, file, platform);
					return false;
				}
				staged++;
			}
		}
		return true;
	}
}
