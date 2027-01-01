using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Content;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.VFS;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Cook;
using Sedulous.Engine.Project;
using Sedulous.Runtime;
using Sedulous.Script.Resource;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Mcp;

/// project_health: one call = "is this project sound". Sweeps the whole source database with
/// the SAME live machinery the other tools trust: dangling references (every forward edge
/// whose target no longer exists in the source database), broken sources (a buildable
/// asset whose envelope no longer deserializes, a scene whose stream no longer loads), and
/// the cook state (the plan's dirty split, orphaned products, sources with no builder, and
/// records whose last cook FAILED), and each behavior a scene, a prefab or a setting names by its
/// key that no file or class of the project's code provides, with the nearest keys that exist.
/// `sound` is true only when nothing is broken: dirty is
/// normal workflow state and never unsounds a project.
static class ProjectHealthTool
{
	private class Context
	{
		public ProjectSession Session;
		public BuilderRegistry Builders;
	}

	/// One broken forward edge: `From` points at `To`, which is not in the source database.
	private class Dangling
	{
		public Instance From;
		public Guid To;
		public String Edge = new .() ~ delete _;
	}

	/// What a builder flags in an asset as a likely mistake though it cooks.
	private class Warning
	{
		public Instance Asset;
		public String Message ~ delete _;
	}

	private class Sweep
	{
		public List<Dangling> DanglingRefs = new .() ~ DeleteContainerAndItems!(_);
		/// Buildable, but ReadObject fails.
		public List<Instance> Undeserializable = new .() ~ delete _;
		/// Scene or prefab whose stream does not load.
		public List<Instance> UnreadableScenes = new .() ~ delete _;
		/// What a builder flags as a likely mistake though it cooks (IAssetBuilder.Warnings).
		public List<Warning> Warnings = new .() ~ DeleteContainerAndItems!(_);
		/// No registered builder; scenes and prefabs excluded, they stage rather than cook.
		public int Unbuildable = 0;
		/// Every edge from a plugin's asset (one under Plugins/<id>), for the check of what it may
		/// reach.
		public List<(Instance from, Guid to)> PluginEdges = new .() ~ delete _;
		/// Every behavior a scene or prefab names, and those the settings name.
		public List<NamedBehavior> Behaviors = new .() ~ DeleteContainerAndItems!(_);
	}

	public static void Register(McpServer server, ProjectSession session, BuilderRegistry builders)
	{
		let context = new Context();
		context.Session = session;
		context.Builders = builders;
		server.RegisterTool("project_health",
			"""
			Full project soundness sweep: dangling references (any asset/scene/settings edge whose target is missing from the source database), sources that no longer deserialize, scenes/prefabs that no longer load, plus the cook state (dirty vs up-to-date, orphaned products, sources with no builder, last-cook failures). Also lists warnings (without flipping sound): what an asset's builder flags as a likely mistake though it cooks, such as a sound cue with no clip. Returns sound=true only when nothing is broken; a dirty count alone is normal - run asset_cook to clear it. A plugin's content (Plugins/<id>) adds pluginIdClashes, a guid its record shares with another (answering: the one a reference reaches), and pluginReferences, its asset referring to one outside its plugin and those it depends on. missingBehaviors lists each behavior a scene, a prefab or a setting names that no file or class of the project's code provides ({where, language, class, nearest}: the keys closest to it, as what was likely meant). Call after destructive changes (delete/rename) or before an export to catch breakage early; fix dangling refs by re-pointing or restoring the missing asset (asset_uses on the missing guid's users shows impact).
			""",
			scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) => Health(context, outResult, outError),
			context);
	}

	private static bool Health(Context context, JsonValue outResult, String outError)
	{
		let session = context.Session;
		if (!session.IsOpen)
		{
			outError.Append(McpTools.cNoProject);
			return false;
		}
		let project = session.Project;
		let db = project.SourceDb;
		let sourcesMount = scope NativeFileSystem(project.SourcesRoot(.. scope .()));
		project.LinkSourceFolders(sourcesMount);

		let sweep = scope Sweep();
		SweepGroup(db.RootGroup, db, context.Builders, sourcesMount, sweep);

		// Settings edges: manifest fields pointing at instances that no longer exist, and a loaded
		// plugin's as `<plugin>.<setting>`.
		let settingsDangling = JsonValue.MakeArray();
		SettingFields.ForEachAsset(project.Settings, scope [&](key, id) =>
			{
				if (id.IsSet && (db.GetInstance(id) == null))
					settingsDangling.Add(JsonValue.MakeString(key));
			});
		let lastDangling = scope String();
		SettingFields.ForEachPluginAsset(context.Session.Plugins, scope [&](plugin, key, id) =>
			{
				let name = scope $"{plugin}.{key}";
				if ((db.GetInstance(id) == null) && (name != lastDangling))
				{
					settingsDangling.Add(JsonValue.MakeString(name));
					lastDangling.Set(name);
				}
			});

		// Behaviors named where no file or class provides them: the scenes' and the settings'.
		NamedBehaviors.CollectSettingBehaviors(project, session.Plugins, sweep.Behaviors);
		let missing = scope List<MissingBehavior>();
		defer { ClearAndDeleteItems!(missing); }
		NamedBehaviors.FindMissing(project, sweep.Behaviors, missing);
		let missingBehaviors = JsonValue.MakeArray();
		for (let entry in missing)
		{
			let item = JsonValue.MakeObject();
			item.Set("where", JsonValue.MakeString(entry.Where));
			item.Set("language", JsonValue.MakeString(entry.Key.Language));
			item.Set("class", JsonValue.MakeString(entry.Key.Key));
			let nearest = JsonValue.MakeArray();
			for (let key in entry.Nearest)
				nearest.Add(JsonValue.MakeString(key));
			item.Set("nearest", nearest);
			missingBehaviors.Add(item);
		}

		// Cook state: the plan only, no build, plus the persisted records' failure flags.
		let cacheMount = scope NativeFileSystem(project.CacheRoot(.. scope .()));
		let driver = scope CookDriver(db, project.CookedDb, context.Builders, sourcesMount, cacheMount);
		driver.SetCode(project.ListCode(.. scope .()));
		driver.SetRecipeSalt(project.RecipeSalt());
		let plan = scope CookPlan();
		driver.Plan(plan, false);
		int failedCooks = 0;
		driver.Db.ForEach(scope [&](record) => { if (record.Failed) failedCooks++; });

		let dangling = JsonValue.MakeArray();
		for (let d in sweep.DanglingRefs)
		{
			let entry = JsonValue.MakeObject();
			entry.Set("from", McpTools.InstanceToJson(d.From));
			entry.Set("to", McpTools.GuidToJson(d.To));
			entry.Set("edge", JsonValue.MakeString(d.Edge));
			dangling.Add(entry);
		}
		// The plugins' content: a guid a plugin's record shares with the project or another plugin
		// (the one that answers named first), and a plugin's asset referring to one neither its own
		// plugin nor one it depends on holds.
		let idClashes = JsonValue.MakeArray();
		for (let duplicate in db.DuplicateIds)
		{
			if (!ContentPluginOf(duplicate.Answering, ?) && !ContentPluginOf(duplicate.Other, ?))
				continue;
			let entry = JsonValue.MakeObject();
			entry.Set("guid", McpTools.GuidToJson(duplicate.Id));
			entry.Set("answering", JsonValue.MakeString(duplicate.Answering));
			entry.Set("other", JsonValue.MakeString(duplicate.Other));
			idClashes.Add(entry);
		}
		let pluginReferences = JsonValue.MakeArray();
		for (let edge in sweep.PluginEdges)
		{
			let target = db.GetInstance(edge.to);
			if (target == null)
				continue; // dangling, said above
			ContentPluginOf(edge.from.GetPath(.. scope .()), let from);
			let toPlugin = ContentPluginOf(target.GetPath(.. scope .()), let to) ? to : StringView();
			if (PluginMayReach(session.Plugins, from, toPlugin))
				continue;
			let entry = JsonValue.MakeObject();
			entry.Set("from", McpTools.InstanceToJson(edge.from));
			entry.Set("to", McpTools.InstanceToJson(target));
			entry.Set("plugin", JsonValue.MakeString(from));
			let reason = scope String();
			if (toPlugin.IsEmpty)
				reason.AppendF("plugin '{}' refers to the project's own asset", from);
			else
				reason.AppendF("plugin '{}' refers to plugin '{}', which it does not depend on", from, toPlugin);
			entry.Set("reason", JsonValue.MakeString(reason));
			pluginReferences.Add(entry);
		}

		let sound = sweep.DanglingRefs.IsEmpty && sweep.Undeserializable.IsEmpty
			&& sweep.UnreadableScenes.IsEmpty && (settingsDangling.Count == 0)
			&& plan.Orphans.IsEmpty && (failedCooks == 0) && (idClashes.Count == 0) && (pluginReferences.Count == 0)
			&& missing.IsEmpty;

		outResult.Set("sound", JsonValue.MakeBool(sound));
		outResult.Set("danglingRefs", dangling);
		outResult.Set("projectSettingsDangling", settingsDangling);
		outResult.Set("missingBehaviors", missingBehaviors);
		outResult.Set("undeserializable", Instances(sweep.Undeserializable));
		outResult.Set("unreadableScenes", Instances(sweep.UnreadableScenes));
		let warnings = JsonValue.MakeArray();
		for (let warning in sweep.Warnings)
		{
			let entry = McpTools.InstanceToJson(warning.Asset);
			entry.Set("message", JsonValue.MakeString(warning.Message));
			warnings.Add(entry);
		}
		outResult.Set("warnings", warnings); // likely mistakes that still cook
		outResult.Set("dirty", JsonValue.MakeNumber((double)plan.Dirty.Count));
		outResult.Set("upToDate", JsonValue.MakeNumber((double)plan.UpToDate));
		outResult.Set("orphans", JsonValue.MakeNumber((double)plan.Orphans.Count));
		outResult.Set("unbuildable", JsonValue.MakeNumber((double)sweep.Unbuildable));
		outResult.Set("failedCooks", JsonValue.MakeNumber((double)failedCooks));
		outResult.Set("pluginIdClashes", idClashes);
		outResult.Set("pluginReferences", pluginReferences);
		return true;
	}

	/// The plugin whose linked content holds the record at `path` (Plugins/<id>/...), into
	/// `outPlugin`; false for one of the project's own.
	private static bool ContentPluginOf(StringView path, out StringView outPlugin)
	{
		outPlugin = default;
		if (!SourcePath.AfterFolder(path, ProjectLayout.PluginContentGroup, let rest) || rest.IsEmpty)
			return false;
		let slash = rest.IndexOf('/');
		if (slash < 0)
			return false;
		outPlugin = StringView(rest, 0, slash);
		return true;
	}

	/// Whether plugin `from`'s assets may refer to plugin `to`'s (empty: the project's own): its
	/// own, and those of the plugins it depends on (by id, or as a provider of a slot it depends
	/// on).
	private static bool PluginMayReach(PluginHost plugins, StringView from, StringView to)
	{
		if (from == to)
			return true;
		let manifest = (plugins != null) ? plugins.Manifest(from) : null;
		let target = (plugins != null) ? plugins.Manifest(to) : null;
		if ((manifest == null) || to.IsEmpty)
			return false;
		for (let dependency in manifest.DependsOn)
		{
			if (!dependency.IsSlot && (dependency.Id == to))
				return true;
			if (dependency.IsSlot && (target != null))
			{
				for (let slot in target.Provides)
					if (slot == dependency.Slot)
						return true;
			}
		}
		return false;
	}

	private static void AppendPluginEdges(Instance from, List<Guid> targets, Sweep sweep)
	{
		if (!ContentPluginOf(from.GetPath(.. scope .()), ?))
			return;
		for (let id in targets)
			if (id.IsSet)
				sweep.PluginEdges.Add((from, id));
	}

	private static JsonValue Instances(List<Instance> instances)
	{
		let array = JsonValue.MakeArray();
		for (let instance in instances)
			array.Add(McpTools.InstanceToJson(instance));
		return array;
	}

	private static void AppendDangling(Instance from, List<Guid> targets, StringView edge,
		ContentDatabase db, Sweep sweep)
	{
		for (let id in targets)
		{
			if (id.IsSet && (db.GetInstance(id) == null))
			{
				let dangling = new Dangling();
				dangling.From = from;
				dangling.To = id;
				dangling.Edge.Set(edge);
				sweep.DanglingRefs.Add(dangling);
			}
		}
	}

	/// Depth first over every source instance's forward edges and deserializability.
	private static void SweepGroup(Group group, ContentDatabase db, BuilderRegistry builders,
		IFileSystem sourcesMount, Sweep sweep)
	{
		for (let instance in group.Instances)
		{
			if (McpTools.IsSceneDocument(instance) || McpTools.IsPrefabDocument(instance))
			{
				let resources = scope List<Guid>();
				let prefabs = scope List<Guid>();
				let behaviors = scope List<BehaviorUse>();
				defer { ClearAndDeleteItems!(behaviors); }
				if (!Sedulous.Editor.Mcp.SceneReferences.Collect(instance, db, resources, prefabs, behaviors))
				{
					sweep.UnreadableScenes.Add(instance);
					continue;
				}
				let path = instance.GetPath(.. scope .());
				for (let use in behaviors)
					sweep.Behaviors.Add(new NamedBehavior(NamedBehaviors.Place(path, use, .. scope .()), use.Key.Language, use.Key.Key));
				AppendDangling(instance, resources, "scene-resource", db, sweep);
				AppendDangling(instance, prefabs, "prefab-instance", db, sweep);
				AppendPluginEdges(instance, resources, sweep);
				AppendPluginEdges(instance, prefabs, sweep);
				continue;
			}
			let builder = builders.FindByTypeName(instance.TypeName);
			if (builder == null)
			{
				sweep.Unbuildable++;
				continue;
			}
			let object = instance.ReadObject();
			defer { if (object != null) delete object; }
			let asset = McpTools.AsAsset(object);
			if (asset == null)
			{
				sweep.Undeserializable.Add(instance);
				continue;
			}
			// What its builder flags (a warning, not a break: the asset cooks).
			let flagged = scope List<String>();
			builder.Warnings(asset, flagged);
			for (let message in flagged)
			{
				let warning = new Warning();
				warning.Asset = instance;
				warning.Message = message; // the sweep's from here
				sweep.Warnings.Add(warning);
			}
			let scanContext = scope AssetBuildContext();
			scanContext.Sources = sourcesMount;
			scanContext.Database = db;
			let deps = scope AssetDependencies();
			builder.ScanDependencies(asset, scanContext, deps);
			AppendDangling(instance, deps.Reads, "reads", db, sweep);
			AppendDangling(instance, deps.References, "references", db, sweep);
			AppendPluginEdges(instance, deps.Reads, sweep);
			AppendPluginEdges(instance, deps.References, sweep);
		}
		for (let child in group.Groups)
			SweepGroup(child, db, builders, sourcesMount, sweep);
	}
}
