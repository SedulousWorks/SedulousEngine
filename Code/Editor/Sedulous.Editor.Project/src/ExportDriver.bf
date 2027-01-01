using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Content;
using Sedulous.Engine.Project;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Cook;
using Sedulous.VFS;
using Sedulous.VFS.Pak;
using Sedulous.Runtime;

namespace Sedulous.Editor.Project;

/// The export: a project into a shippable dist. Cook everything, or the reachable closure
/// of the entry points when the preset prunes; stage the scenes as binary products; pack
/// the cooked content, one pak on the desktop and the BC and ASTC siblings on the web; write
/// the dist manifest; cook the shader pack into the dist's Data; stage the resolved
/// template's player and sidecars and the preset's extra files. The project's plugins choose the
/// player (ExportPlugins.ChoosePlayer): its own build's when a package of its own is enabled,
/// refused until Build Project made it for the preset's config, else the template's when it
/// carries every plugin enabled there, else none, and the export is refused saying why. The
/// plugins' deploy files ship beside the player, and their export hooks run over the staged
/// dist. The ONE entry point the
/// editor's Export menu, the CLI and the MCP host share, so a preset produces the same dist
/// whichever surface triggers it.
static class ExportDriver
{
	// ---- the scene streams ----

	/// The scene and prefab TEXT sources under the group, pre-transcoded to the binary wire by
	/// the stager (the editor's SceneStreamStager: main thread only) and keyed by instance for
	/// the export's packer. The map owns its lists. An instance the stager declines (not a
	/// scene, or a failure) is left out; the exporter then stages its source verbatim.
	public static void CollectSceneStreams(Group group, delegate bool(Instance instance, List<uint8> outBytes) stager,
		Dictionary<Guid, List<uint8>> outStreams)
	{
		for (let instance in group.Instances)
		{
			let bytes = new List<uint8>();
			if (stager(instance, bytes))
			{
				if (outStreams.TryGetValue(instance.Id, let old))
					delete old;
				outStreams[instance.Id] = bytes;
			}
			else
			{
				delete bytes;
			}
		}
		for (let child in group.Groups)
			CollectSceneStreams(child, stager, outStreams);
	}

	// ---- the reachable closure ----

	/// The seeds: the manifest's guid fields, the assets named by the settings of the plugins
	/// `plugins` loaded that the project enables on `platform` (none without a host), the Always
	/// Export instances and the members of the Always Export groups, deduplicated by guid. The
	/// caller owns the roots.
	public static void CollectExportRoots(EditorProject project, PluginHost plugins, StringView platform, List<ExportRoot> outRoots)
	{
		let seen = scope HashSet<Guid>();
		void Add(Guid id, ExportRootReason reason)
		{
			if (!id.IsSet || seen.Contains(id))
				return;
			seen.Add(id);
			let root = new ExportRoot();
			root.Id = id;
			root.Reason = reason;
			if (let instance = project.SourceDb.GetInstance(id))
				instance.GetPath(root.Name);
			outRoots.Add(root);
		}
		let settings = project.Settings;
		Add(settings.DefaultSceneId, .DefaultScene);
		// The run behavior ships with the rest of the code (the products of the project's code
		// always ship); what it loads by asset reference is reached from the scenes and the
		// settings below, as for any behavior.
		Add(settings.DefaultInputMapId, .ManifestDefault);
		Add(settings.DefaultUiFontId, .ManifestDefault);
		for (let id in settings.UiFontIds)
			Add(id, .ManifestDefault);
		for (let id in settings.GuiStyleSheetIds)
			Add(id, .ManifestDefault);
		Add(settings.GuiLoadingDocumentId, .ManifestDefault);
		// The quality levels: the project names them, no scene does, so a pruned export keeps
		// them only as seeds.
		for (let id in settings.QualityLevelIds)
			Add(id, .ManifestDefault);
		Add(settings.DefaultQualityId, .ManifestDefault);
		// A plugin's settings live in its entry in the manifest, and the plugin binds what they
		// name at startup just the same (the audio's bus layout, the dialogue's cast). A plugin the
		// project does not enable on the platform is not in the game there, so its assets are not
		// either.
		SettingFields.ForEachPluginAsset(plugins, scope [&] (plugin, key, id) =>
			{
				let entry = settings.FindPlugin(plugin);
				let manifest = plugins.Manifest(plugin);
				if ((entry != null) && (manifest != null) && (entry.EnablementOn(manifest, platform) == .Enabled))
					Add(id, .ManifestDefault);
			});
		for (let id in project.ExportRoots.Instances)
			Add(id, .Flag);
		for (let groupPath in project.ExportRoots.Groups)
		{
			let members = scope List<Guid>();
			ExportRootsFile.CollectGroupInstances(project.SourceDb, groupPath, members);
			for (let id in members)
				Add(id, .Group);
		}
	}

	/// The roots of an export that does not prune, in a project with plugin content: every record
	/// of the project's own (Own), then the export roots, so all of the project's content ships and
	/// a plugin's only where something reaches it. The caller owns the roots.
	public static void ContentRoots(EditorProject project, PluginHost plugins, StringView platform, List<ExportRoot> outRoots)
	{
		let seen = scope HashSet<Guid>();
		let records = scope List<Instance>();
		ExportStaging.CollectAllInstances(project.SourceDb.RootGroup, records);
		for (let record in records)
		{
			let path = record.GetPath(.. scope .());
			if (SourcePath.AfterFolder(path, ProjectLayout.PluginContentGroup, ?))
				continue; // a plugin's: only when reached
			seen.Add(record.Id);
			let root = new ExportRoot();
			root.Id = record.Id;
			root.Name.Set(path);
			root.Reason = .Own;
			outRoots.Add(root);
		}
		let exportRoots = scope List<ExportRoot>();
		CollectExportRoots(project, plugins, platform, exportRoots);
		for (let root in exportRoots)
		{
			if (seen.Add(root.Id))
				outRoots.Add(root);
			else
				delete root;
		}
	}

	/// The seeds and everything a scene or prefab among them references, transitively.
	public static void ExpandReachableRoots(EditorProject project, List<ExportRoot> seeds, SceneReferenceScanner scanner, List<Guid> outRoots)
	{
		let seen = scope HashSet<Guid>();
		let queue = scope List<Guid>();
		void Push(Guid id)
		{
			if (!id.IsSet || seen.Contains(id))
				return;
			seen.Add(id);
			outRoots.Add(id);
			queue.Add(id);
		}
		for (let root in seeds)
			Push(root.Id);
		int head = 0;
		while (head < queue.Count)
		{
			let id = queue[head++];
			let instance = project.SourceDb.GetInstance(id);
			if ((instance == null) || !ExportStaging.IsSceneLike(instance) || (scanner == null))
				continue;
			let refs = scope SceneReferences();
			scanner(instance, project.SourceDb, refs);
			for (let g in refs.Resources)
				Push(g);
			for (let g in refs.Prefabs)
				Push(g);
		}
	}

	/// Plans the closure of `planRoots` and, when `cook`, cooks it; `outReachable` is the
	/// plan's reachable set either way.
	public static Result<void, ErrorCode> CookReachable(EditorProject project, BuilderRegistry builders, Span<Guid> planRoots,
		bool cook, bool rebuild, ExportStats stats, List<Guid> outReachable, ExportProgress onProgress = null)
	{
		let sourcesMount = scope NativeFileSystem(project.SourcesRoot(.. scope .()));
		project.LinkSourceFolders(sourcesMount);
		let cacheMount = scope NativeFileSystem(project.CacheRoot(.. scope .()));
		let jobs = scope JobSystem();
		let driver = scope CookDriver(project.SourceDb, project.CookedDb, builders, sourcesMount, cacheMount, jobs);
		let code = project.ListCode(.. scope .());
		// The code ships whole, and no scene reaches it as an asset (a behavior is named by its
		// key), so its records are roots of the plan too.
		let roots = scope List<Guid>(planRoots.Length + code.Count);
		roots.AddRange(planRoots);
		for (let record in code)
			roots.Add(record.Id);
		driver.SetCode(code);
		driver.SetRecipeSalt(project.RecipeSalt());
		let plan = scope CookPlan();
		driver.PlanFor(roots, plan, rebuild);
		outReachable.AddRange(plan.Reachable);
		// Whether it cooks or only plans (the editor's job, after its own cook): an asset the game
		// uses that does not read would ship missing.
		if (plan.Unreadable > 0)
		{
			GlobalLog(.Error, "Export: aborting - {} asset(s) the game uses did not read, so they cannot cook (the Cook lines above name them)", plan.Unreadable);
			return .Err(.InvalidArgument);
		}
		if (cook)
		{
			let progress = scope CookProgress();
			progress.OnItem = new [=onProgress](done, total, path, ok) => { ReportCookStep(onProgress, done, total, path); };
			defer delete progress.OnItem;
			let cookStats = scope CookStats();
			driver.Execute(plan, cookStats, progress);
			stats.Cooked = cookStats.Cooked;
			stats.CookFailed = cookStats.Failed;
			if (cookStats.Failed > 0)
			{
				GlobalLog(.Error, "Export: aborting - the cook has {} failure(s)", cookStats.Failed);
				return .Err(.Internal);
			}
		}
		return .Ok;
	}

	/// The cook occupies 0.05..0.60 of the export.
	private static void ReportCookStep(ExportProgress onProgress, int done, int total, StringView path)
	{
		if (onProgress == null)
			return;
		let fraction = (total > 0) ? 0.05f + ((float)done / (float)total) * 0.55f : 0.6f;
		onProgress(scope $"Cooking {path}", fraction);
	}

	// ---- variants ----

	/// The desktop's single pak from the host database; a web build's BC and ASTC siblings
	/// and an Android build's one ASTC pak from their own per target databases.
	public static void VariantsForPlatform(EditorProject project, StringView platform, List<ContentVariant> outVariants)
	{
		if (ExportStaging.IsWebPlatform(platform))
		{
			for (let key in scope String[]("bc", "astc"))
			{
				let variant = new ContentVariant();
				variant.Key.Set(key);
				variant.PakName.Set(scope $"Content-{key}.pak");
				variant.CookedDir.Set(scope $"{project.Directory}/Cooked-web-{key}");
				variant.TargetId.Set(scope $"web-{key}");
				outVariants.Add(variant);
			}
		}
		else if (ExportAndroid.IsAndroidPlatform(platform))
		{
			// One pak, its textures ASTC (Android's GPUs do not read BC), cooked into a sibling
			// of the host Cooked/ as Sedulous.Tools.Cook --target android does.
			let variant = new ContentVariant();
			variant.Key.Set("android");
			variant.PakName.Set(ProjectLayout.DistContentPak);
			variant.CookedDir.Set(scope $"{project.Directory}/Cooked-android");
			variant.TargetId.Set("android");
			outVariants.Add(variant);
		}
		else
		{
			let variant = new ContentVariant();
			variant.PakName.Set(ProjectLayout.DistContentPak);
			PathJoin(project.Directory, ProjectLayout.CookedDir, variant.CookedDir);
			outVariants.Add(variant);
		}
	}

	/// Cooks every keyed variant's target database beside the host's, the invariant
	/// products carried forward; the desktop's host database already IS its variant.
	public static Result<void, ErrorCode> CookVariantTargets(EditorProject project, BuilderRegistry builders, List<ContentVariant> variants,
		bool rebuild, ExportProgress onProgress = null)
	{
		let cacheMount = scope NativeFileSystem(project.CacheRoot(.. scope .()));
		let hostRecords = scope CookDb();
		hostRecords.Load(cacheMount);
		let sourcesMount = scope NativeFileSystem(project.SourcesRoot(.. scope .()));
		project.LinkSourceFolders(sourcesMount);
		let jobs = scope JobSystem();
		int failed = 0;
		for (let variant in variants)
		{
			if (variant.Key.IsEmpty)
				continue;
			if (onProgress != null)
				onProgress(scope $"Cooking variant {variant.Key}", 0.6f);
			// The variant's cook target resolves to its capability profile (ASTC or BC).
			let targetId = variant.TargetId;
			let cacheDir = PathJoin(project.CacheRoot(.. scope .()), targetId, .. scope .());
			CreateDirectory(variant.CookedDir);
			CreateDirectory(cacheDir);
			let targetCookedMount = scope NativeFileSystem(variant.CookedDir);
			let targetCacheMount = scope NativeFileSystem(cacheDir);
			SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
			let targetDb = scope ContentDatabase(targetCookedMount, binary, ProjectLayout.CookedAssetExtension);
			let stats = scope CookStats();
			CookDriver.CookForTarget(project.SourceDb, targetDb, project.CookedDb, hostRecords, builders,
				sourcesMount, targetCacheMount, CookTarget.For(targetId), stats, jobs, rebuild, null, project.ListCode(.. scope .()),
				project.RecipeSalt());
			failed += stats.Failed;
			GlobalLog(.Information, "Export: variant '{}' cooked {}, copied forward {}, failed {}", variant.Key, stats.Cooked, stats.CopiedForward, stats.Failed);
		}
		return (failed == 0) ? .Ok : .Err(.Internal);
	}

	// ---- content ----

	/// Stages the scenes, packs each variant's cooked tree with them, writes the dist
	/// manifest, and with a reachable set prunes and reports. `sceneStreams` pre-transcoded
	/// scene bytes by guid, null for verbatim. The project's custom shaders are recorded in
	/// `stats` for the shader pack step and staged without their HLSL unless
	/// `includeShaderSource`.
	public static Result<void, ErrorCode> ExportContent(EditorProject project, StringView outDir, ExportStats stats,
		ExportProgress onProgress, Dictionary<Guid, List<uint8>> sceneStreams, HashSet<Guid> reachable,
		List<ExportRoot> roots, PruningReport outReport, List<ContentVariant> variants, bool includeShaderSource = false)
	{
		if (onProgress != null)
			onProgress("Staging scenes...", 0.65f);
		if (!CreateDirectory(outDir))
			return .Err(.NotSupported);
		// The staging folder is this export's alone: what an export that failed left in it (a crash,
		// say) would be packed with these scenes, so it starts empty, and it goes on every way out.
		let stagingDir = PathJoin(outDir, ".stage-scenes", .. scope .());
		RemoveDirectoryRecursive(stagingDir);
		CreateDirectory(stagingDir);
		defer RemoveDirectoryRecursive(stagingDir);
		let stagingMount = scope NativeFileSystem(stagingDir);
		let droppedScenes = scope List<String>();
		defer { ClearAndDeleteItems(droppedScenes); }
		// Cooked products whose files are not packed: a shader replaced by a staged, stripped copy,
		// and a product whose source is gone (a plugin turned off, before a cook swept it), which
		// does not ship though a reference to it is kept as written.
		let leftOut = scope HashSet<String>();
		defer { for (let path in leftOut) delete path; }
		// The code ships whole: every product cooked from the project's code, whatever names it,
		// as every class of an assembly is in it. Nothing in the content names these products'
		// sources.
		let code = scope HashSet<Guid>();
		{
			let records = project.ListCode(.. scope .());
			defer { ClearAndDeleteItems!(records); }
			for (let record in records)
				code.Add(record.Id);
		}
		{
			SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
			let staging = scope ContentDatabase(stagingMount, binary, ProjectLayout.CookedAssetExtension);
			let scenes = scope List<Instance>();
			ExportStaging.CollectScenes(project.SourceDb.RootGroup, scenes);
			int staged = 0;
			for (let scene in scenes)
			{
				if ((reachable != null) && !reachable.Contains(scene.Id))
				{
					droppedScenes.Add(scene.GetPath(.. new String()));
					continue;
				}
				if (!ExportStaging.StageScene(scene, staging, sceneStreams))
				{
					GlobalLog(.Error, "Export: failed to stage scene '{}'", scene.GetPath(.. scope .()));
					return .Err(.Internal);
				}
				staged++;
			}
			stats.ScenesStaged = staged;

			// The project's custom shaders the dist ships: recorded for the shader pack step,
			// which cooks them to bytecode; staged without their HLSL unless the preset keeps it
			// (the project's own Cooked/ keeps its source for the editor, so a copy is staged).
			let shaderType = typeof(Sedulous.Shaders.Resource.ShaderSource).GetFullName(.. scope .());
			let products = scope List<Instance>();
			ExportStaging.CollectAllInstances(project.CookedDb.RootGroup, products);
			for (let product in products)
			{
				if (!code.Contains(product.Id) && (project.SourceDb.GetInstance(product.Id) == null))
				{
					leftOut.Add(product.GetPath(.. new String()));
					continue;
				}
				if ((product.TypeName != shaderType) || ((reachable != null) && !reachable.Contains(product.Id)))
					continue;
				stats.Shaders.Add(product.Id);
				if (includeShaderSource)
					continue;
				if (!ExportStaging.StageStrippedShader(product, staging))
				{
					GlobalLog(.Error, "Export: failed to stage shader '{}'", product.GetPath(.. scope .()));
					return .Err(.Internal);
				}
				leftOut.Add(product.GetPath(.. new String()));
			}
		}

		HashSet<String> reachablePaths = null;
		defer { if (reachablePaths != null) DeleteContainerAndItems!(reachablePaths); }
		int keptProducts = 0;
		let droppedProducts = scope List<String>();
		defer { ClearAndDeleteItems(droppedProducts); }
		if (reachable != null)
		{
			reachablePaths = new HashSet<String>();
			let cooked = scope List<Instance>();
			ExportStaging.CollectAllInstances(project.CookedDb.RootGroup, cooked);
			for (let product in cooked)
			{
				if (code.Contains(product.Id) || (reachable.Contains(product.Id) && (project.SourceDb.GetInstance(product.Id) != null)))
				{
					reachablePaths.Add(product.GetPath(.. new String()));
					keptProducts++;
				}
			}
			let sources = scope List<Instance>();
			ExportStaging.CollectAllInstances(project.SourceDb.RootGroup, sources);
			for (let source in sources)
				if (!ExportStaging.IsSceneLike(source) && !reachable.Contains(source.Id))
					droppedProducts.Add(source.GetPath(.. new String()));
		}

		if (onProgress != null)
			onProgress("Packing content...", 0.78f);
		let effective = scope List<ContentVariant>();
		bool ownVariants = false;
		if (variants.IsEmpty)
		{
			VariantsForPlatform(project, BuildLayout.HostPlatformName, effective);
			ownVariants = true;
		}
		else
			effective.AddRange(variants);
		defer { if (ownVariants) ClearAndDeleteItems(effective); }
		for (let variant in effective)
		{
			let pak = scope PakBuilder();
			let cookedMount = scope NativeFileSystem(variant.CookedDir);
			if (!ExportStaging.PackTree(cookedMount, "", pak, ref stats.FilesPacked, reachablePaths, leftOut)
				|| !ExportStaging.PackTree(stagingMount, "", pak, ref stats.FilesPacked, null))
			{
				GlobalLog(.Error, "Export: packing failed for variant '{}'", variant.PakName);
				return .Err(.Internal);
			}
			if (pak.Write(PathJoin(outDir, variant.PakName, .. scope .())) case .Err)
			{
				GlobalLog(.Error, "Export: failed to write '{}'", variant.PakName);
				return .Err(.Internal);
			}
		}

		if (onProgress != null)
			onProgress("Writing manifest...", 0.9f);
		{
			let outMount = scope NativeFileSystem(outDir);
			// Every setting, through the settings' own serialization: a hand-kept copy missed the
			// loading screen and the MSAA once already. A preset overriding the display or the
			// quality level rewrites it after (ApplyPresetOverrides).
			let dist = scope ProjectSettings();
			if (ProjectManifest.Copy(project.Settings, dist) case .Err)
			{
				GlobalLog(.Error, "Export: failed to copy the project settings into the dist manifest");
				return .Err(.Internal);
			}
			ClearAndDeleteItems!(dist.McpFolders); // the authoring machine's folders: nothing a player reads
			if (ProjectManifest.Save(outMount, dist, ProjectLayout.DistManifestFile) case .Err)
			{
				GlobalLog(.Error, "Export: failed to write the dist manifest");
				return .Err(.Internal);
			}
		}

		if (reachable != null)
		{
			let report = scope PruningReport();
			report.Pruned = true;
			if (roots != null)
				for (let root in roots)
					report.Roots.Add(root.Clone());
			report.KeptCount = stats.ScenesStaged + keptProducts;
			for (let dropped in droppedScenes)
				report.Dropped.Add(new String(dropped));
			for (let dropped in droppedProducts)
				report.Dropped.Add(new String(dropped));
			let text = report.Format(.. scope .());
			GlobalLog(.Information, "Export: pruned dist: {} kept, {} dropped ({} root(s))", report.KeptCount, report.Dropped.Count, report.Roots.Count);
			WriteFile(PathJoin(outDir, "export-report.txt", .. scope .()), .((uint8*)text.Ptr, text.Length)).IgnoreError();
			if (outReport != null)
				report.CopyTo(outReport);
		}
		return .Ok;
	}

	/// The whole project cooked, the variants cooked, and the content exported.
	public static Result<void, ErrorCode> ExportProject(EditorProject project, StringView outDir, BuilderRegistry builders, bool rebuild,
		ExportStats outStats = null, ExportProgress onProgress = null, Dictionary<Guid, List<uint8>> sceneStreams = null,
		List<ContentVariant> variants = null, bool includeShaderSource = false)
	{
		let stats = scope ExportStats();
		defer { if (outStats != null) stats.CopyTo(outStats); }
		if (onProgress != null)
			onProgress("Cooking content...", 0.05f);
		{
			let sourcesMount = scope NativeFileSystem(project.SourcesRoot(.. scope .()));
			project.LinkSourceFolders(sourcesMount);
			let cacheMount = scope NativeFileSystem(project.CacheRoot(.. scope .()));
			let jobs = scope JobSystem();
			let driver = scope CookDriver(project.SourceDb, project.CookedDb, builders, sourcesMount, cacheMount, jobs);
			driver.SetCode(project.ListCode(.. scope .()));
			driver.SetRecipeSalt(project.RecipeSalt());
			let plan = scope CookPlan();
			driver.Plan(plan, rebuild);
			let progress = scope CookProgress();
			progress.OnItem = new [=onProgress](done, total, path, ok) => { ReportCookStep(onProgress, done, total, path); };
			defer delete progress.OnItem;
			let cookStats = scope CookStats();
			driver.Execute(plan, cookStats, progress);
			stats.Cooked = cookStats.Cooked;
			stats.CookFailed = cookStats.Failed;
			if (cookStats.Failed > 0)
			{
				GlobalLog(.Error, "Export: aborting - the cook has {} failure(s)", cookStats.Failed);
				return .Err(.Internal);
			}
		}
		let effective = scope List<ContentVariant>();
		if (variants != null)
			effective.AddRange(variants);
		if (!effective.IsEmpty && (CookVariantTargets(project, builders, effective, rebuild, onProgress) case .Err))
		{
			GlobalLog(.Error, "Export: aborting - a variant cook failed");
			return .Err(.Internal);
		}
		return ExportContent(project, outDir, stats, onProgress, sceneStreams, null, null, null, effective, includeShaderSource);
	}

	// ---- one preset ----

	/// Why a preset may not export with the project's quality levels (its level is not one of
	/// them), appended to `outRefusal`; nothing when it may.
	public static void PresetQualityRefusal(ProjectSettings settings, ExportPreset preset, String outRefusal)
	{
		if (!preset.QualityLevelId.IsSet || settings.IsQualityLevel(preset.QualityLevelId))
			return;
		outRefusal.AppendF("preset '{}' starts at a quality level the project does not list ({}): add it to the project's quality levels, or pick one of them",
			preset.Name, preset.QualityLevelId);
	}

	/// A preset's own render resolution, window, orientation or quality level, over what the
	/// project's dist manifest says: the platform's values ship in its player.xml, the preset's
	/// level as the dist's default. Nothing to do when it overrides none; InvalidArgument when its
	/// level is not one of the project's.
	public static Result<void, ErrorCode> ApplyPresetOverrides(StringView outDir, ExportPreset preset)
	{
		if (!preset.OverridesRender && !preset.OverridesWindow && !preset.OverridesOrientation && !preset.QualityLevelId.IsSet)
			return .Ok;
		let mount = scope NativeFileSystem(outDir);
		let dist = scope ProjectSettings();
		if (ProjectManifest.Load(mount, dist, ProjectLayout.DistManifestFile) case .Err(let error))
		{
			GlobalLog(.Error, "Export: the dist manifest did not read back for the preset's overrides");
			return .Err(error);
		}
		if (preset.OverridesRender)
		{
			dist.RenderWidth = preset.RenderWidth;
			dist.RenderHeight = preset.RenderHeight;
			dist.RenderFit = preset.RenderFit;
		}
		if (preset.OverridesWindow)
		{
			dist.WindowWidth = preset.WindowWidth;
			dist.WindowHeight = preset.WindowHeight;
			dist.WindowMode = preset.WindowMode;
			dist.WindowResizable = preset.WindowResizable;
			dist.PresentMode = preset.PresentMode;
		}
		if (preset.OverridesOrientation)
			dist.Orientation = preset.Orientation;
		if (preset.QualityLevelId.IsSet)
		{
			let refusal = PresetQualityRefusal(dist, preset, .. scope .());
			if (!refusal.IsEmpty)
			{
				GlobalLog(.Error, "Export: {}", refusal);
				return .Err(.InvalidArgument);
			}
			dist.DefaultQualityId = preset.QualityLevelId;
		}
		if (ProjectManifest.Save(mount, dist, ProjectLayout.DistManifestFile) case .Err(let saveError))
		{
			GlobalLog(.Error, "Export: failed to write the preset's overrides into the dist manifest");
			return .Err(saveError);
		}
		return .Ok;
	}

	/// Exports one preset into <outRoot>/<subdir>: the template resolved, the content cooked
	/// and packed, whole or pruned to the closure when the preset asks and a scanner or a
	/// precomputed root set is at hand, the shader pack cooked from `dataRoot`, the player,
	/// the sidecars, the symbols when opted in, and the extra files staged.
	/// `contentOnly` stages what the game reads and no player: the content pak(s), player.xml and
	/// the shader pack, with no template needed (an Android app's assets, which its own build
	/// packs beside the player library).
	public static Result<void, ErrorCode> ExportOne(EditorProject project, ExportPreset preset, TemplateRegistry templates,
		BuilderRegistry builders, StringView outRoot, StringView dataRoot, bool rebuild, ExportResult outResult = null,
		ExportProgress onProgress = null, bool cook = true, Dictionary<Guid, List<uint8>> sceneStreams = null,
		SceneReferenceScanner scanner = null, List<Guid> precomputedReachableRoots = null, ExportPluginServices hooks = null,
		PluginHost plugins = null, bool contentOnly = false, List<Guid> contentReach = null)
	{
		let template = contentOnly ? null : templates.Resolve(preset);
		if ((template == null) && !contentOnly)
		{
			GlobalLog(.Error, "Export: no export template for preset '{}' (platform '{}') - import one", preset.Name, preset.Platform);
			return .Err(.NotFound);
		}
		let result = scope ExportResult();
		defer
		{
			if (outResult != null)
			{
				result.Content.CopyTo(outResult.Content);
				outResult.FilesStaged = result.FilesStaged;
				outResult.OutputDir.Set(result.OutputDir);
				outResult.EngineVersionWarning.Set(result.EngineVersionWarning);
				result.Pruning.CopyTo(outResult.Pruning);
				outResult.PlayerReason.Set(result.PlayerReason);
				outResult.Refusal.Set(result.Refusal);
			}
		}
		if ((template != null) && !template.EngineVersion.IsEmpty && (template.EngineVersion != EngineVersion.String))
		{
			GlobalLog(.Warning, "Export: template '{}' was built against engine {} but this build is {} - exporting anyway", template.Id, template.EngineVersion, EngineVersion.String);
			result.EngineVersionWarning.AppendF("Template '{}' targets engine {} (this build is {}).", template.Id, template.EngineVersion, EngineVersion.String);
		}
		// A preset starts at one of the project's quality levels, or the export would ship a level
		// the game's options menu does not know: refused before any cook.
		PresetQualityRefusal(project.Settings, preset, result.Refusal);
		if (!result.Refusal.IsEmpty)
		{
			GlobalLog(.Error, "Export: {}", result.Refusal);
			return .Err(.InvalidArgument);
		}
		// The player this dist runs, and whether the project's plugins let the export go ahead.
		let choice = scope PlayerChoice();
		if (template != null)
			ExportPlugins.ChoosePlayer(project, template, preset.Platform, choice, preset.Kind == .Native,
				ExportPlugins.EnginePackages(dataRoot, .. scope .()));
		// The preset says which kind of export it is: a template export ships the template's player,
		// so a project that needs its own is refused and told so; a native export always ships the
		// game's own, which is built for the host's platform, and for Android (an app's library).
		if (choice.Refusal.IsEmpty && (preset.Kind == .Template) && choice.OwnPlayer)
			choice.Refusal.AppendF("{}, so the game needs its own player: make '{}' a native export", choice.Reason, preset.Name);
		if (choice.Refusal.IsEmpty && (preset.Kind == .Native) && !contentOnly)
		{
			if ((preset.Platform != BuildLayout.HostPlatformName) && !ExportAndroid.IsAndroidPlatform(preset.Platform))
				choice.Refusal.AppendF("a native export ships the game's own player, which is built for {} and Android alone", BuildLayout.HostPlatformName);
			else if (!choice.OwnPlayer)
			{
				choice.OwnPlayer = true;
				choice.Reason.Set("the preset is a native export");
			}
		}
		if (!choice.Refusal.IsEmpty)
		{
			GlobalLog(.Error, "Export: preset '{}': {}", preset.Name, choice.Refusal);
			result.Refusal.Set(choice.Refusal);
			return .Err(.InvalidArgument);
		}
		// An Android app: what its preset gives the app and what its build needs, before any cook.
		// The game's own player is the library Build Project links for the app.
		let android = ExportAndroid.IsAndroidPlatform(preset.Platform) && !contentOnly;
		if (android)
		{
			ExportAndroid.CheckExport(project, preset, template, result.Refusal);
			if (!result.Refusal.IsEmpty)
			{
				GlobalLog(.Error, "Export: preset '{}': {}", preset.Name, result.Refusal);
				return .Err(.InvalidArgument);
			}
		}
		// A package of the project's is compiled into the project's own player, so that player
		// ships, built for the preset's config and newer than every file of the packages; the
		// template still gives the sidecars.
		let ownPlayer = scope String();
		if (choice.OwnPlayer)
		{
			let config = ProjectBuild.BuildConfigFor(preset.Config, .. scope .());
			if (ProjectBuild.FreshPlayer(project.Directory, project.Settings, config, ownPlayer, android) case .Err(let err))
			{
				result.Refusal.AppendF("the project's own {}player for {} is {}: Build Project first", android ? "Android " : "", config,
					(err == .NotFound) ? "not built" : "older than the project's packages");
				GlobalLog(.Error, "Export: preset '{}': {}", preset.Name, result.Refusal);
				return .Err(err);
			}
		}
		if (template != null)
		{
			result.PlayerReason.Set(choice.Reason);
			GlobalLog(.Information, "Export: preset '{}': {} player ({})", preset.Name, choice.OwnPlayer ? "the project's own" : "the template's", choice.Reason);
		}
		// The project's scripts against what the platform has of its plugins (as `plugins` loaded
		// them), before anything cooks: a script cooks once and ships to every platform.
		ExportPlugins.CheckScriptsOn(project, plugins, preset.Platform, result.Refusal);
		if (!result.Refusal.IsEmpty)
		{
			GlobalLog(.Error, "Export: preset '{}': {}", preset.Name, result.Refusal);
			return .Err(.InvalidArgument);
		}
		// Every behavior the project names is one its code provides: a missing one would leave its
		// entity doing nothing in the game. Run where the scenes can be read here (a host that reads
		// them on its own thread checks before it starts the export).
		if (scanner != null)
		{
			let missing = scope List<MissingBehavior>();
			defer { ClearAndDeleteItems!(missing); }
			NamedBehaviors.Check(project, plugins, scanner, missing);
			if (!missing.IsEmpty)
			{
				result.Refusal.Append("the project names behaviors its code does not provide:");
				for (let entry in missing)
					NamedBehaviors.Describe(entry, result.Refusal..Append("\n  "));
				GlobalLog(.Error, "Export: preset '{}': {}", preset.Name, result.Refusal);
				return .Err(.InvalidArgument);
			}
		}
		let subdir = preset.OutputSubdir.IsEmpty ? ExportStaging.SanitizeName(preset.Name, .. scope :: .()) : StringView(preset.OutputSubdir);
		PathJoin(outRoot, subdir, result.OutputDir);
		CreateDirectory(result.OutputDir);
		// An Android app carries the game inside it, so its content is exported into the app's work
		// folder (fresh each time) and the dist gets the app.
		let workDir = scope String();
		let contentDir = scope String(result.OutputDir);
		if (android)
		{
			ExportAndroid.WorkDir(project, preset, workDir);
			PathJoin(workDir, "content", contentDir..Clear());
			if (DirectoryExists(contentDir))
				RemoveDirectoryRecursive(contentDir);
			if (!CreateDirectory(contentDir))
				return .Err(.Internal);
		}

		var prune = preset.PruneToReachable;
		if (prune && (scanner == null) && (precomputedReachableRoots == null))
		{
			GlobalLog(.Warning, "Export: preset '{}' requests pruning but no scene-reference scanner or precomputed root set was supplied - exporting everything", preset.Name);
			prune = false;
		}
		// A project with plugin content ships, when it does not prune, all of its own content and a
		// plugin's only where something reaches it (or it is flagged): the same reach, from every
		// record of its own. Without the scenes' references (no scanner, nothing found for it)
		// nothing is dropped, and that is said.
		var reachPlugins = !prune && !project.PluginLinks.IsEmpty;
		if (reachPlugins && (scanner == null) && (contentReach == null))
		{
			GlobalLog(.Warning, "Export: preset '{}': the plugins' content ships whole - no scene-reference scanner or reach was supplied to leave out what the game does not use", preset.Name);
			reachPlugins = false;
		}
		let variants = scope List<ContentVariant>();
		defer { ClearAndDeleteItems(variants); }
		VariantsForPlatform(project, preset.Platform, variants);

		Result<void, ErrorCode> contentStatus = .Ok;
		if (prune || reachPlugins)
		{
			let seeds = scope List<ExportRoot>();
			defer { ClearAndDeleteItems(seeds); }
			if (prune)
				CollectExportRoots(project, plugins, preset.Platform, seeds);
			else
				ContentRoots(project, plugins, preset.Platform, seeds);
			let precomputed = prune ? precomputedReachableRoots : contentReach;
			let planRoots = scope List<Guid>();
			if (precomputed != null)
				planRoots.AddRange(precomputed);
			else
				ExpandReachableRoots(project, seeds, scanner, planRoots);
			let reachableList = scope List<Guid>();
			contentStatus = CookReachable(project, builders, planRoots, cook, rebuild, result.Content, reachableList, onProgress);
			if (contentStatus case .Ok)
				contentStatus = CookVariantTargets(project, builders, variants, rebuild, onProgress);
			if (contentStatus case .Ok)
			{
				let reachable = scope HashSet<Guid>();
				for (let g in reachableList)
					reachable.Add(g);
				contentStatus = ExportContent(project, contentDir, result.Content, onProgress, sceneStreams, reachable, prune ? seeds : null,
					prune ? result.Pruning : null, variants, preset.IncludeShaderSource);
			}
		}
		else if (cook)
		{
			contentStatus = ExportProject(project, contentDir, builders, rebuild, result.Content, onProgress, sceneStreams, variants, preset.IncludeShaderSource);
		}
		else
		{
			contentStatus = CookVariantTargets(project, builders, variants, rebuild, onProgress);
			if (contentStatus case .Ok)
				contentStatus = ExportContent(project, contentDir, result.Content, onProgress, sceneStreams, null, null, null, variants, preset.IncludeShaderSource);
		}
		if (contentStatus case .Err)
			return .Err(.Internal);
		if (ApplyPresetOverrides(contentDir, preset) case .Err)
			return .Err(.Internal);
		// The shaders of the plugins the project enables on the platform cook into the pack.
		let pluginShaders = scope List<String>();
		defer { ClearAndDeleteItems!(pluginShaders); }
		ExportStaging.PluginShaderFolders(project, dataRoot, preset.Platform, pluginShaders);

		if (contentOnly)
		{
			// What the game reads and no player: the shader pack beside the content, and done.
			if (ExportStaging.StageShaderPack(result.OutputDir, dataRoot, preset.Platform, project.CookedDb, result.Content.Shaders,
				pluginShaders, let shaderVariants) case .Err)
				return .Err(.Internal);
			result.FilesStaged += 2; // the pack and the marker
			GlobalLog(.Information, "Export: preset '{}': content only, at '{}' ({} shader variants)", preset.Name, result.OutputDir, shaderVariants);
			return .Ok;
		}

		if (android)
		{
			if (onProgress != null)
				onProgress("Cooking shaders...", 0.88f);
			if (ExportStaging.StageShaderPack(contentDir, dataRoot, preset.Platform, project.CookedDb, result.Content.Shaders,
				pluginShaders, let shaderVariants) case .Err)
				return .Err(.Internal);
			GlobalLog(.Information, "Export: the app's shader pack has {} variants", shaderVariants);
			if (onProgress != null)
				onProgress("Staging the Android app...", 0.9f);
			if (ExportAndroid.StageApp(project, preset, template, contentDir, dataRoot, workDir, ownPlayer) case .Err(let staged))
				return .Err(staged);
			if (onProgress != null)
				onProgress("Building the Android app with Gradle (this can take a while)...", 0.92f);
			if (ExportAndroid.BuildApp(project, preset, template, workDir, result.OutputDir, result) case .Err(let built))
				return .Err(built);
			// The pruning report beside the app, where a desktop dist has it.
			let report = PathJoin(contentDir, "export-report.txt", .. scope .());
			if (FileExists(report))
				ExportTemplates.CopyFile(contentDir, "export-report.txt", result.OutputDir, "export-report.txt");
			return Finish(project, preset, hooks, result, onProgress);
		}

		if (onProgress != null)
			onProgress("Staging player...", 0.93f);
		let outName = ExportStaging.PlayerOutputName(preset.Platform, preset.PlayerName, template.PlayerBinary, .. scope .());
		if (!ownPlayer.IsEmpty)
		{
			if (!ExportTemplates.CopyFile(PathParent(ownPlayer, .. scope .()), PathFilename(ownPlayer, .. scope .()), result.OutputDir, outName))
			{
				GlobalLog(.Error, "Export: failed to stage the project's own player '{}'", ownPlayer);
				return .Err(.Internal);
			}
		}
		else if (!ExportTemplates.CopyFile(template.Directory, template.PlayerBinary, result.OutputDir, outName))
		{
			GlobalLog(.Error, "Export: failed to stage player '{}' from {}", template.PlayerBinary, template.Id);
			return .Err(.Internal);
		}
		result.FilesStaged++;

		if (onProgress != null)
			onProgress("Cooking shaders...", 0.95f);
		{
			if (ExportStaging.StageShaderPack(result.OutputDir, dataRoot, preset.Platform, project.CookedDb, result.Content.Shaders,
				pluginShaders, let shaderVariants) case .Err)
				return .Err(.Internal);
			result.FilesStaged += 2;
			GlobalLog(.Information, "Export: staged Data/{} ({} variants)", Sedulous.Shaders.ShaderSystemHost.cShaderPackPath, shaderVariants);
		}

		if ((onProgress != null) && !template.Sidecars.IsEmpty)
			onProgress("Staging runtime libs...", 0.96f);
		for (let sidecar in template.Sidecars)
		{
			if (ExportStaging.IsDxcRuntimeLib(sidecar))
			{
				GlobalLog(.Information, "Export: omitting DXC sidecar '{}' (dist renders from the cooked shader pack)", sidecar);
				continue;
			}
			if (ExportTemplates.CopyFile(template.Directory, sidecar, result.OutputDir, sidecar))
				result.FilesStaged++;
			else
				GlobalLog(.Warning, "Export: sidecar '{}' not found in template '{}'", sidecar, template.Id);
		}
		if (preset.StageSymbols)
		{
			for (let symbol in template.Symbols)
			{
				if (ExportTemplates.CopyFile(template.Directory, symbol, result.OutputDir, symbol))
					result.FilesStaged++;
				else
					GlobalLog(.Warning, "Export: symbol file '{}' not found in template '{}'", symbol, template.Id);
			}
		}
		// The deploy files of the plugins the project enables on this platform, beside the player.
		if (!ExportPlugins.StageDeployFiles(project, template, choice, preset.Platform, result.OutputDir, ref result.FilesStaged))
		{
			result.Refusal.Set("a plugin's deploy file is missing (see the log)");
			return .Err(.NotFound);
		}
		return Finish(project, preset, hooks, result, onProgress);
	}

	/// The dist's last steps, whichever player it runs: the preset's extra files, then the
	/// project's plugins' export hooks.
	private static Result<void, ErrorCode> Finish(EditorProject project, ExportPreset preset, ExportPluginServices hooks,
		ExportResult result, ExportProgress onProgress)
	{
		for (let extra in preset.AdditionalFiles)
		{
			if (ExportTemplates.CopyFile(project.Directory, extra, result.OutputDir, PathFilename(extra, .. scope .())))
				result.FilesStaged++;
			else
				GlobalLog(.Warning, "Export: additional file '{}' not found", extra);
		}
		// The project's plugins' export hooks, over the staged dist.
		if ((hooks != null) && (hooks.Count > 0))
		{
			if (onProgress != null)
				onProgress("Running the plugins' export hooks...", 0.99f);
			var context = ExportHookContext();
			context.Project = project;
			context.Preset = preset;
			context.OutputDir = result.OutputDir;
			let failure = scope String();
			if (!hooks.Run(context, failure))
			{
				result.Refusal.AppendF("export hook {}", failure);
				GlobalLog(.Error, "Export: preset '{}': {}", preset.Name, result.Refusal);
				return .Err(.Internal);
			}
		}
		if (onProgress != null)
			onProgress("Done", 1.0f);
		return .Ok;
	}

	/// Every preset in turn; Ok only when all succeeded.
	public static Result<void, ErrorCode> ExportAll(EditorProject project, List<ExportPreset> presets, TemplateRegistry templates,
		BuilderRegistry builders, StringView outRoot, StringView dataRoot, bool rebuild, ExportProgress onProgress = null,
		bool cook = true, Dictionary<Guid, List<uint8>> sceneStreams = null, SceneReferenceScanner scanner = null,
		List<Guid> precomputedReachableRoots = null, ExportPluginServices hooks = null, PluginHost plugins = null,
		List<Guid> contentReach = null)
	{
		int ok = 0;
		let n = presets.Count;
		for (int i < n)
		{
			let preset = presets[i];
			let index = i;
			ExportProgress scoped = scope [&](step, fraction) =>
				{
					if (onProgress != null)
						onProgress(scope $"{preset.Name}: {step}", ((float)index + fraction) / (float)n);
				};
			let result = scope ExportResult();
			if (ExportOne(project, preset, templates, builders, outRoot, dataRoot, rebuild, result, scoped, cook, sceneStreams, scanner,
				precomputedReachableRoots, hooks, plugins, false, contentReach) case .Ok)
			{
				ok++;
				GlobalLog(.Information, "Export: exported '{}' -> {} ({} files staged)", preset.Name, result.OutputDir, result.FilesStaged);
			}
			else
			{
				GlobalLog(.Error, "Export: preset '{}' failed{}", preset.Name, result.Refusal.IsEmpty ? "" : scope $": {result.Refusal}");
			}
		}
		return (ok == n) ? .Ok : .Err(.Internal);
	}
}
