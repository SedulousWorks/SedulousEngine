using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Content;
using Sedulous.Geometry;
using Sedulous.Resource;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Engine.Render;
using Sedulous.Engine.Project;
using Sedulous.Runtime;
using Sedulous.Settings;
using Sedulous.VFS;
using Sedulous.VFS.Pak;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Pipeline.Core;

namespace Sedulous.Editor.Core.Tests;

/// A Tooling part that adds an export hook through the service its host offers.
class HookingPart : PluginPart
{
	public override StringView PluginId => "hooked";
	public override PluginPartKind Kind => .Tooling;

	public override void Load(PluginContext context)
	{
		if (let hooks = context.Find<ExportPluginServices>())
			hooks.AddHook("hooked", new (hookContext, outWhy) => true);
	}
}

/// The export driver: a project into a dist the player loads back, the closure pruned and
/// reported or not, the roots seeded, the variants per platform, the player and sidecars
/// staged from the resolved template with the shader pack, symbols when opted in, a foreign
/// engine version warning but exporting, and the names.
static class ExportDriverTests
{
	/// Whether any entry under `folder` of `pak`, read as the pak serves it, holds `needle`.
	private static bool AnEntryHolds(PakFileSystem pak, StringView folder, StringView needle)
	{
		let entries = scope List<DirEntry>();
		defer { for (var entry in ref entries) entry.Dispose(); }
		Test.Assert(pak.Enumerate(folder, entries) case .Ok);
		for (let entry in entries)
		{
			let locator = scope String(folder);
			if (!locator.IsEmpty)
				locator.Append('/');
			locator.Append(entry.Name);
			if (entry.IsDirectory)
			{
				if (AnEntryHolds(pak, locator, needle))
					return true;
				continue;
			}
			let stream = pak.Open(locator, .Read);
			Test.Assert(stream != null);
			defer delete stream;
			let bytes = scope List<uint8>();
			let size = (int)stream.Size();
			let raw = bytes.GrowUninitialized(size);
			Test.Assert(stream.Read(.(raw, size)) == size);
			if (StringView((char8*)raw, size).Contains(needle))
				return true;
		}
		return false;
	}

	private static ContentDatabase OpenDistPak(StringView outputDir, PakFileSystem pak, SerializerFactory factory)
	{
		Test.Assert(pak.IsValid, "the dist pak opens");
		return new ContentDatabase(pak, factory, ProjectLayout.CookedAssetExtension);
	}

	[Test]
	public static void AProjectExportsToADistPakThePlayerLoadsBack()
	{
		let fx = scope ExportProjectFixture("scratch_export_e2e");
		let distDir = PathJoin(fx.OutRoot, "dist", .. scope .());
		// The run behavior by its key (the player binds its class under the id the key makes).
		fx.Project.Settings.RunBehaviorLanguage.Set("angelscript");
		fx.Project.Settings.RunBehaviorClass.Set("Game.as");
		fx.Project.Settings.McpFolders.Add(new .("../Game")); // the authoring machine's: dropped
		let titleFontId = Guid.Create();
		fx.Project.Settings.WindowResizable = false;
		fx.Project.Settings.UiFontIds.Add(titleFontId);
		let sheetId = Guid.Create();
		let guiSplashId = Guid.Create();
		fx.Project.Settings.GuiStyleSheetIds.Add(sheetId);
		fx.Project.Settings.GuiLoadingDocumentId = guiSplashId;
		fx.Project.Settings.RenderWidth = 640;
		fx.Project.Settings.RenderHeight = 360;
		fx.Project.Settings.RenderFit = .IntegerScale;
		fx.Project.Settings.WindowWidth = 1920;
		fx.Project.Settings.WindowHeight = 1080;
		fx.Project.Settings.WindowMode = .Borderless;
		Test.Assert(fx.Project.SaveSettings() case .Ok);

		// The scene pre-transcoded to the binary wire, as the editor's stager does.
		let sceneStreams = scope Dictionary<Guid, List<uint8>>();
		defer { for (let entry in sceneStreams) delete entry.value; }
		{
			let sceneInstance = fx.Project.SourceDb.GetInstance(fx.SceneId);
			let source = sceneInstance.ReadData("scene");
			Test.Assert(source != null);
			defer delete source;
			let scratch = scope Scene("scratch");
			scratch.AddSystem<MeshComponentManager>();
			let bytes = new List<uint8>();
			Test.Assert(SceneTranscode.ToBinary(source, scratch, bytes, true) case .Ok);
			Test.Assert((bytes.Count > 0) && (bytes[0] != (uint8)'<'), "binary, not the XML source");
			sceneStreams[fx.SceneId] = bytes;
		}
		// A scene file left in the staging folder by an export that failed: it was packed too.
		Test.Assert(CreateDirectory(PathJoin(distDir, ".stage-scenes", .. scope .())));
		uint8[1] stale = .(1);
		Test.Assert(WriteFile(PathJoin(distDir, ".stage-scenes/Stale.asset", .. scope .()), stale) case .Ok);
		let stats = scope ExportStats();
		Test.Assert(ExportDriver.ExportProject(fx.Project, distDir, fx.Builders, false, stats, null, sceneStreams) case .Ok);
		Test.Assert(!DirectoryExists(PathJoin(distDir, ".stage-scenes", .. scope .())));
		Test.Assert(stats.Cooked == 2, scope $"{stats.Cooked} cooked");
		Test.Assert(stats.ScenesStaged == 1);
		Test.Assert(stats.FilesPacked >= 3, "products plus the scene envelope and stream");

		// The dist manifest carries the defaults by guid.
		let distRoot = scope NativeFileSystem(distDir);
		let manifest = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(distRoot, manifest, ProjectLayout.DistManifestFile) case .Ok);
		Test.Assert((manifest.DefaultScene == "Scenes/Main") && (manifest.DefaultSceneId == fx.SceneId));
		Test.Assert((manifest.RunBehaviorLanguage == "angelscript") && (manifest.RunBehaviorClass == "Game.as"), "the run behavior is carried by its key");
		Test.Assert(manifest.McpFolders.IsEmpty, "the MCP folders stay with the project");
		// And everything else the player reads: the window, the other fonts, the GUI's sheets and
		// loading screen.
		Test.Assert(!manifest.WindowResizable, "the window");
		Test.Assert((manifest.UiFontIds.Count == 1) && (manifest.UiFontIds[0] == titleFontId), "the other UI fonts");
		Test.Assert((manifest.GuiStyleSheetIds.Count == 1) && (manifest.GuiStyleSheetIds[0] == sheetId), "the GUI's sheets");
		Test.Assert(manifest.GuiLoadingDocumentId == guiSplashId, "the GUI's loading screen");
		Test.Assert((manifest.RenderWidth == 640) && (manifest.RenderHeight == 360) && (manifest.RenderFit == .IntegerScale), "the render resolution");
		Test.Assert((manifest.WindowWidth == 1920) && (manifest.WindowHeight == 1080) && (manifest.WindowMode == .Borderless), "the window");

		// The pak, read as the player reads it: the scene by guid and by path, its stream
		// binary, its mesh resolving through the factory to the 2.0 cube.
		let pak = scope PakFileSystem(PathJoin(distDir, ProjectLayout.DistContentPak, .. scope .()));
		Test.Assert(!pak.Exists("Stale.asset"), "staging starts empty: only this export's scenes ship");
		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let db = OpenDistPak(distDir, pak, binary);
		defer delete db;
		let packedScene = db.GetInstance(manifest.DefaultSceneId);
		Test.Assert((packedScene != null) && (packedScene.Id == fx.SceneId));
		Test.Assert(db.GetInstanceByPath(manifest.DefaultScene) == packedScene);
		{
			let packed = packedScene.ReadData("scene");
			Test.Assert(packed != null);
			defer delete packed;
			uint8[1] first = .(0);
			Test.Assert(packed.Read(first) == 1);
			Test.Assert(first[0] != (uint8)'<');
		}
		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();
		Test.Assert(SceneStorage.LoadScene(packedScene, scene) case .Ok);
		let resources = scope ResourceManager(db);
		let staticMeshes = scope StaticMeshFactory();
		let skinnedMeshes = scope SkinnedMeshFactory();
		GeometryResources.AddFactories(resources, staticMeshes, skinnedMeshes);
		SceneResolve.ResolveSceneResources(scene, resources);
		MeshComponent* component = null;
		meshes.ForEach(scope [&](c, owner) => { component = c; });
		Test.Assert(component != null);
		Test.Assert(component.Mesh.Id == fx.ReferencedMeshId);
		let mesh = component.Mesh.Get;
		Test.Assert(mesh != null, "the mesh resolved from the pak");
		Test.Assert(Math.Abs(mesh.Bounds.Max.X - 1.0f) < 1e-4f, "the 2.0 cube");
	}

	[Test]
	public static void ExportOneStagesThePlayerSidecarsAndShaderPackBesideTheContent()
	{
		let fx = scope ExportProjectFixture("scratch_export_one");
		let preset = ExportProjectFixture.HostPreset("Host", "host");
		defer delete preset;
		preset.AdditionalFiles.Add(new String("Project.xml"));
		let result = scope ExportResult();
		let steps = scope List<String>();
		defer { ClearAndDeleteItems(steps); }
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result,
			scope [&](step, fraction) => { steps.Add(new String(step)); }) case .Ok);
		Test.Assert(result.OutputDir == PathJoin(fx.OutRoot, "host", .. scope .()));
		let dist = scope NativeFileSystem(result.OutputDir);
		Test.Assert(dist.Exists(BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .())), "the player staged");
		Test.Assert(dist.Exists("libfoo.so"), "the sidecar staged");
		Test.Assert(dist.Exists(ProjectLayout.DistContentPak) && dist.Exists(ProjectLayout.DistManifestFile));
		Test.Assert(dist.Exists("Project.xml"), "the additional file staged by its base name");
		Test.Assert(dist.Exists("Data/Engine/Shaders/shaders.dpak") && dist.Exists("Data/.dataroot"), "the shader pack and the data root marker");
		Test.Assert(!dist.Exists(".stage-scenes"), "the staging directory removed");
		Test.Assert(result.FilesStaged == 5, scope $"{result.FilesStaged} staged");
		Test.Assert(result.Content.Cooked == 2);
		Test.Assert(result.EngineVersionWarning.IsEmpty);
		Test.Assert(!result.Pruning.Pruned);
		Test.Assert((steps.Count > 0) && (steps[steps.Count - 1] == "Done"));
	}

	[Test]
	public static void ExportOneWithContentOnlyStagesTheContentAndTheShaderPackNeedingNoTemplate()
	{
		let fx = scope ExportProjectFixture("scratch_export_content_only");
		let preset = ExportProjectFixture.HostPreset("Android", "android");
		defer delete preset;
		preset.Platform.Set("Android64");
		let noTemplates = scope TemplateRegistry(); // a content export needs none
		let result = scope ExportResult();
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, noTemplates, fx.Builders, fx.OutRoot, dataRoot, false, result,
			null, true, null, null, null, null, null, true) case .Ok);

		// What the game reads, and no player: the platform's one pak, the settings and the shader pack.
		let dist = scope NativeFileSystem(result.OutputDir);
		Test.Assert(dist.Exists(ProjectLayout.DistContentPak) && dist.Exists(ProjectLayout.DistManifestFile));
		Test.Assert(dist.Exists("Data/Engine/Shaders/shaders.dpak"));
		Test.Assert(!dist.Exists(BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .())), "no player");
		Test.Assert(result.PlayerReason.IsEmpty);
		// Its content is cooked for the platform's target, beside the host's Cooked/.
		Test.Assert(DirectoryExists(PathJoin(fx.ProjectDir, "Cooked-android", .. scope .())));

		// Without contentOnly the same preset needs a template, and there is none.
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, noTemplates, fx.Builders, fx.OutRoot, dataRoot, false) case .Err);
	}

	[Test]
	public static void APrunedDistKeepsTheClosureDropsTheRestAndReportsBoth()
	{
		let fx = scope ExportProjectFixture("scratch_export_prune");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let pruned = ExportProjectFixture.HostPreset("Pruned", "pruned");
		defer delete pruned;
		pruned.PruneToReachable = true;
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, pruned, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result, null, true, null, fx.Scanner) case .Ok);
		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		{
			let pak = scope PakFileSystem(PathJoin(result.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
			let db = OpenDistPak(result.OutputDir, pak, binary);
			defer delete db;
			Test.Assert(db.GetInstance(fx.SceneId) != null, "the scene staged");
			Test.Assert(db.GetInstance(fx.ReferencedMeshId) != null, "the referenced mesh kept");
			Test.Assert(db.GetInstance(fx.UnreferencedMeshId) == null, "the unreferenced mesh pruned");
		}
		Test.Assert(result.Pruning.Pruned);
		Test.Assert((result.Pruning.Roots.Count == 1) && (result.Pruning.Roots[0].Reason == .DefaultScene) && (result.Pruning.Roots[0].Id == fx.SceneId));
		bool droppedDead = false;
		for (let dropped in result.Pruning.Dropped)
			if (dropped == "Meshes/Unreferenced")
				droppedDead = true;
		Test.Assert(droppedDead);
		Test.Assert(FileExists(PathJoin(result.OutputDir, "export-report.txt", .. scope .())), "the report beside the dist");

		// Not pruning ships the unreferenced mesh too, and writes no report.
		let full = ExportProjectFixture.HostPreset("Full", "full");
		defer delete full;
		let fullResult = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, full, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, fullResult, null, true, null, fx.Scanner) case .Ok);
		{
			let pak = scope PakFileSystem(PathJoin(fullResult.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
			let db = OpenDistPak(fullResult.OutputDir, pak, binary);
			defer delete db;
			Test.Assert((db.GetInstance(fx.ReferencedMeshId) != null) && (db.GetInstance(fx.UnreferencedMeshId) != null));
		}
		Test.Assert(!fullResult.Pruning.Pruned);
		Test.Assert(!FileExists(PathJoin(fullResult.OutputDir, "export-report.txt", .. scope .())));

		// Pruning requested with no scanner and no precomputed set exports everything, with
		// a warning.
		let blind = ExportProjectFixture.HostPreset("Blind", "blind");
		defer delete blind;
		blind.PruneToReachable = true;
		let blindResult = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, blind, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, blindResult) case .Ok);
		Test.Assert(!blindResult.Pruning.Pruned);
	}

	[Test]
	public static void CollectExportRootsSeedsTheManifestFlagsAndGroupMembersDeduped()
	{
		let fx = scope ExportProjectFixture("scratch_export_roots");
		fx.Project.ExportRoots.SetInstance(fx.UnreferencedMeshId, true);
		fx.Project.ExportRoots.SetInstance(fx.SceneId, true); // also the default scene: deduped
		fx.Project.ExportRoots.SetGroup("Meshes", true);
		let roots = scope List<ExportRoot>();
		defer { ClearAndDeleteItems(roots); }
		ExportDriver.CollectExportRoots(fx.Project, null, "Linux64", roots);
		Test.Assert(roots.Count == 3, scope $"{roots.Count} roots");
		Test.Assert((roots[0].Id == fx.SceneId) && (roots[0].Reason == .DefaultScene) && (roots[0].Name == "Scenes/Main"), "the default scene first, its flag deduped");
		Test.Assert((roots[1].Id == fx.UnreferencedMeshId) && (roots[1].Reason == .Flag));
		Test.Assert((roots[2].Id == fx.ReferencedMeshId) && (roots[2].Reason == .Group), "the group member the flag did not already name");

		// The closure from the seeds through the scanner.
		let seeds = scope List<ExportRoot>();
		defer { ClearAndDeleteItems(seeds); }
		let sceneRoot = new ExportRoot();
		sceneRoot.Id = fx.SceneId;
		seeds.Add(sceneRoot);
		let reachable = scope List<Guid>();
		ExportDriver.ExpandReachableRoots(fx.Project, seeds, fx.Scanner, reachable);
		Test.Assert((reachable.Count == 2) && (reachable[0] == fx.SceneId) && (reachable[1] == fx.ReferencedMeshId));

		// A group subtree enumerates, not its siblings.
		let members = scope List<Guid>();
		ExportRootsFile.CollectGroupInstances(fx.Project.SourceDb, "Meshes", members);
		Test.Assert((members.Count == 2) && !members.Contains(fx.SceneId));
		members.Clear();
		ExportRootsFile.CollectGroupInstances(fx.Project.SourceDb, "NoSuchGroup", members);
		Test.Assert(members.IsEmpty);
	}

	/// The engine GUI's sheets and its loading screen are the manifest's too: an export carries
	/// what they name, as it does the UI's fonts and loading screen.
	[Test]
	public static void CollectExportRootsSeedsTheGuisSheetsAndItsLoadingScreen()
	{
		let fx = scope ExportProjectFixture("scratch_export_gui_roots");
		fx.Project.Settings.GuiStyleSheetIds.Add(fx.UnreferencedMeshId);
		fx.Project.Settings.GuiLoadingDocumentId = fx.ReferencedMeshId;
		let roots = scope List<ExportRoot>();
		defer { ClearAndDeleteItems(roots); }
		ExportDriver.CollectExportRoots(fx.Project, null, "Linux64", roots);
		Test.Assert(roots.Count == 3, scope $"{roots.Count} roots");
		Test.Assert((roots[1].Id == fx.UnreferencedMeshId) && (roots[1].Reason == .ManifestDefault), "a sheet");
		Test.Assert((roots[2].Id == fx.ReferencedMeshId) && (roots[2].Reason == .ManifestDefault), "the GUI's loading screen");
	}

	/// An asset only a plugin's settings name is a root when the export has the plugin loaded and
	/// the project enables it on the export's platform, so a pruned dist carries it.
	[Test]
	public static void CollectExportRootsSeedsTheAssetsALoadedPluginsSettingsName()
	{
		let fx = scope ExportProjectFixture("scratch_export_roots_plugin");
		let entry = new EnabledPlugin();
		entry.Id.Set("chime");
		entry.Platforms.Add(new .("Linux64"));
		fx.Project.Settings.Plugins.Add(entry);

		let manifest = scope PluginManifest();
		manifest.Id.Set("chime");
		manifest.Version.Set("0.1.0");
		manifest.EngineVersion.Set("0.1");
		let part = new PluginManifestPart();
		part.Kind.Set("Engine");
		manifest.Parts.Add(part);
		for (let platform in StringView[?]("Linux64", "Web"))
		{
			let supported = new PluginPlatform();
			supported.Platform.Set(platform);
			manifest.Platforms.Add(supported);
		}
		let xml = manifest.Write(.. scope .());
		let chime = scope ChimePart();
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Export, "0.1.0", "Linux64");
		Test.Assert(host.AddLinked(xml, scope PluginPart[](chime)) case .Ok);
		host.Load((Span<EnabledPlugin>)fx.Project.Settings.Plugins, scope .());
		Test.Assert(chime.Settings != null);
		chime.Settings.ToneId = fx.UnreferencedMeshId;
		defer host.Unload();

		let roots = scope List<ExportRoot>();
		defer { ClearAndDeleteItems(roots); }
		ExportDriver.CollectExportRoots(fx.Project, host, "Linux64", roots);
		bool seeded = false;
		for (let root in roots)
			seeded |= (root.Id == fx.UnreferencedMeshId) && (root.Reason == .ManifestDefault);
		Test.Assert(seeded, "the asset the plugin's setting names");

		// Not on a platform the project does not enable the plugin on, nor without a host.
		for (let other in StringView[?]("Web", "Linux64"))
		{
			ClearAndDeleteItems(roots);
			ExportDriver.CollectExportRoots(fx.Project, (other == "Web") ? host : null, other, roots);
			for (let root in roots)
				Test.Assert(root.Id != fx.UnreferencedMeshId, scope String(other));
		}
	}

	/// The quality levels are the manifest's: no scene names them, so a pruned export keeps them
	/// as seeds, the default once.
	[Test]
	public static void CollectExportRootsSeedsTheQualityLevels()
	{
		let fx = scope ExportProjectFixture("scratch_export_quality_roots");
		fx.Project.Settings.QualityLevelIds.Add(fx.UnreferencedMeshId);
		fx.Project.Settings.QualityLevelIds.Add(fx.ReferencedMeshId);
		fx.Project.Settings.DefaultQualityId = fx.ReferencedMeshId;
		let roots = scope List<ExportRoot>();
		defer { ClearAndDeleteItems(roots); }
		ExportDriver.CollectExportRoots(fx.Project, null, "Linux64", roots);
		Test.Assert(roots.Count == 3, scope $"{roots.Count} roots");
		Test.Assert((roots[1].Id == fx.UnreferencedMeshId) && (roots[1].Reason == .ManifestDefault), "the first level");
		Test.Assert((roots[2].Id == fx.ReferencedMeshId) && (roots[2].Reason == .ManifestDefault), "the second, the default not again");
	}

	[Test]
	public static void VariantsForPlatformDesktopSinglePakWebBcAndAstcSiblings()
	{
		let fx = scope ExportProjectFixture("scratch_export_variants");
		let desktop = scope List<ContentVariant>();
		defer { ClearAndDeleteItems(desktop); }
		ExportDriver.VariantsForPlatform(fx.Project, "Linux64", desktop);
		Test.Assert((desktop.Count == 1) && desktop[0].Key.IsEmpty && (desktop[0].PakName == "Content.pak"));
		Test.Assert(desktop[0].CookedDir == PathJoin(fx.ProjectDir, ProjectLayout.CookedDir, .. scope .()));
		let web = scope List<ContentVariant>();
		defer { ClearAndDeleteItems(web); }
		ExportDriver.VariantsForPlatform(fx.Project, "Web", web);
		Test.Assert(web.Count == 2);
		Test.Assert((web[0].Key == "bc") && (web[0].PakName == "Content-bc.pak") && web[0].CookedDir.EndsWith("Cooked-web-bc"));
		Test.Assert((web[1].Key == "astc") && (web[1].PakName == "Content-astc.pak") && web[1].CookedDir.EndsWith("Cooked-web-astc"));
		Test.Assert((web[0].TargetId == "web-bc") && (web[1].TargetId == "web-astc"));
		// Android: one Content.pak, cooked for the "android" target (ASTC) into a sibling Cooked-android/.
		let android = scope List<ContentVariant>();
		defer { ClearAndDeleteItems(android); }
		ExportDriver.VariantsForPlatform(fx.Project, "Android64", android);
		Test.Assert(android.Count == 1);
		Test.Assert((android[0].Key == "android") && (android[0].PakName == "Content.pak") && android[0].CookedDir.EndsWith("Cooked-android"));
		Test.Assert(android[0].TargetId == "android");
		Test.Assert(CookTarget.For("android").Astc && !CookTarget.For("android").Bc);
	}

	[Test]
	public static void AForeignEngineVersionWarnsButExportsAndSymbolsStageOnlyWhenOptedIn()
	{
		let fx = scope ExportProjectFixture("scratch_export_foreign");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		// An imported template for the host platform, another engine, with a symbol file.
		let templatesRoot = PathJoin(fx.OutRoot, "templates", .. scope .());
		let bundle = PathJoin(templatesRoot, "sedulous-old", .. scope .());
		CreateDirectory(bundle);
		let template = scope ExportTemplate();
		template.Id.Set("sedulous-old");
		template.Platform.Set(BuildLayout.HostPlatformName);
		template.Config.Set(BuildLayout.BuildConfigName);
		template.EngineVersion.Set("0.0.1");
		template.PlayerBinary.Set("OldPlayer");
		template.Sidecars.Add(new String("libold.so"));
		template.Symbols.Add(new String("OldPlayer.dbg"));
		Test.Assert(ExportTemplates.SaveManifest(scope NativeFileSystem(bundle), template) case .Ok);
		for (let name in scope String[]("OldPlayer", "libold.so", "OldPlayer.dbg"))
		{
			let text = "x\n";
			WriteFile(PathJoin(bundle, name, .. scope .()), .((uint8*)text.Ptr, text.Length)).IgnoreError();
		}
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);

		let stripped = ExportProjectFixture.HostPreset("Stripped", "stripped");
		defer delete stripped;
		stripped.TemplateId.Set("sedulous-old");
		stripped.PlayerName.Set("MyGame");
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, stripped, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Ok);
		Test.Assert(result.EngineVersionWarning.Contains("0.0.1") && result.EngineVersionWarning.Contains(EngineVersion.String));
		let dist = scope NativeFileSystem(result.OutputDir);
		Test.Assert(dist.Exists("MyGame"), "the preset's player name");
		Test.Assert(dist.Exists("libold.so") && !dist.Exists("OldPlayer.dbg"), "sidecars yes, symbols no");

		let withSymbols = ExportProjectFixture.HostPreset("Symbols", "symbols");
		defer delete withSymbols;
		withSymbols.TemplateId.Set("sedulous-old");
		withSymbols.StageSymbols = true;
		let symbolResult = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, withSymbols, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, symbolResult) case .Ok);
		Test.Assert(FileExists(PathJoin(symbolResult.OutputDir, "OldPlayer.dbg", .. scope .())));

		// No template for the platform: refused before anything is written.
		let nowhere = ExportProjectFixture.HostPreset("Nowhere", "nowhere");
		defer delete nowhere;
		nowhere.Platform.Set("Nonexistent64");
		Test.Assert(ExportDriver.ExportOne(fx.Project, nowhere, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false) case .Err(.NotFound));
	}

	/// A project with a package of its own exports natively, shipping its own player: the
	/// project's build for the preset's config, newer than every file of its packages, the template
	/// giving the rest. A template export of it is refused and told to export natively.
	/// Never built, or older than a package's file, the export is refused before anything is
	/// written: Build Project first.
	[Test]
	public static void AProjectWithAPackageShipsItsOwnBuildsPlayerOrIsRefused()
	{
		let fx = scope ExportProjectFixture("scratch_export_own_player");
		let preset = ExportProjectFixture.HostPreset("Host", "host");
		defer delete preset;
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let entry = new EnabledPlugin();
		entry.Id.Set("export");
		entry.Path.Set("Plugins/Export");
		fx.Project.Settings.Plugins.Add(entry);
		let source = PathJoin(fx.ProjectDir, "Plugins/Export/Plugin.xml", .. scope .());
		CreateDirectory(PathJoin(fx.ProjectDir, "Plugins", .. scope .()));
		CreateDirectory(PathJoin(fx.ProjectDir, "Plugins/Export", .. scope .()));
		let manifest = scope String();
		{
			let package = scope PluginManifest();
			package.Id.Set("export");
			package.Version.Set("0.1.0");
			package.EngineVersion.Set("0.1");
			let platform = new PluginPlatform();
			platform.Platform.Set(BuildLayout.HostPlatformName);
			package.Platforms.Add(platform);
			Test.Assert(package.Write(manifest) case .Ok);
		}
		Test.Assert(WriteFile(source, .((uint8*)manifest.Ptr, manifest.Length)) case .Ok);

		// A template export never ships the game's own player: refused, and told to export natively
		// (it used to switch to the project's player unasked).
		let template = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, template) case .Err(.InvalidArgument));
		Test.Assert(template.Refusal.Contains("needs its own player"), template.Refusal);
		Test.Assert(template.Refusal.Contains("make 'Host' a native export"), template.Refusal);
		preset.Kind = .Native;

		let never = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, never) case .Err(.NotFound), "never built");
		Test.Assert(never.Refusal.Contains("Build Project first"), never.Refusal);
		Test.Assert(!DirectoryExists(PathJoin(fx.OutRoot, "host", .. scope .())), "refused before anything is written");

		// Past the file system's timestamp step, so the player is newer than the package.
		System.Threading.Thread.Sleep(50);
		let player = ProjectBuild.ExecutablePath(fx.ProjectDir, "Export", false, "ShippingRelease", .. scope .());
		let built = "#!own\n";
		let buildDir = PathParent(player, .. scope .());
		CreateDirectory(PathJoin(fx.ProjectDir, ".cache", .. scope .()));
		CreateDirectory(PathJoin(fx.ProjectDir, ".cache/build", .. scope .()));
		CreateDirectory(PathJoin(fx.ProjectDir, ".cache/build/build", .. scope .()));
		CreateDirectory(PathParent(buildDir, .. scope .()));
		CreateDirectory(buildDir);
		Test.Assert(WriteFile(player, .((uint8*)built.Ptr, built.Length)) case .Ok);
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Ok);
		let staged = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(result.OutputDir, BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .()), .. scope .()), staged) case .Ok);
		Test.Assert(StringView((char8*)staged.Ptr, staged.Count) == built, "the project's player, not the template's");
		Test.Assert(FileExists(PathJoin(result.OutputDir, "libfoo.so", .. scope .())), "the template's sidecars still");
		Test.Assert(result.PlayerReason.Contains("own package 'export'"), result.PlayerReason);

		System.Threading.Thread.Sleep(50);
		Test.Assert(WriteFile(source, .((uint8*)manifest.Ptr, manifest.Length)) case .Ok);
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false) case .Err(.InvalidArgument), "a package changed since");
	}

	/// A template of the host's platform carrying the plugin `id` (the meter plugin unless named) at
	/// `listed`, its files under plugins/<id>/ at `carried` (the manifest's version), its deploy file
	/// beside it; installed under `templatesRoot` as "meter-template".
	private static void MeterTemplate(StringView templatesRoot, StringView listed, StringView carried, bool supportsHost = true, StringView id = "meter")
	{
		let dir = PathJoin(templatesRoot, "meter-template", .. scope .());
		RemoveDirectoryRecursive(dir);
		CreateDirectory(templatesRoot);
		CreateDirectory(dir);
		let template = scope ExportTemplate();
		template.Id.Set("meter-template");
		template.Platform.Set(BuildLayout.HostPlatformName);
		template.Config.Set("Release");
		template.EngineVersion.Set(EngineVersion.String);
		BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, template.PlayerBinary);
		let plugin = new TemplatePlugin();
		plugin.Id.Set(id);
		plugin.Version.Set(listed);
		template.Plugins.Add(plugin);
		Test.Assert(ExportTemplates.SaveManifest(scope NativeFileSystem(dir), template) case .Ok);
		let player = "#!meter player\n";
		Test.Assert(WriteFile(PathJoin(dir, template.PlayerBinary, .. scope .()), .((uint8*)player.Ptr, player.Length)) case .Ok);
		let manifest = scope PluginManifest();
		manifest.Id.Set(id);
		manifest.Version.Set(carried);
		manifest.EngineVersion.Set("0.1");
		let platform = new PluginPlatform();
		platform.Platform.Set(supportsHost ? BuildLayout.HostPlatformName : "Web");
		platform.Deploy.Add(new .("libmeter.so"));
		manifest.Platforms.Add(platform);
		let files = PathJoin(PathJoin(dir, "plugins", .. scope .()), id, .. scope .());
		CreateDirectory(PathJoin(dir, "plugins", .. scope .()));
		CreateDirectory(files);
		let xml = manifest.Write(.. scope .());
		Test.Assert(WriteFile(PathJoin(files, "Plugin.xml", .. scope .()), .((uint8*)xml.Ptr, xml.Length)) case .Ok);
		let lib = "so\n";
		Test.Assert(WriteFile(PathJoin(files, "libmeter.so", .. scope .()), .((uint8*)lib.Ptr, lib.Length)) case .Ok);
	}

	/// The template's player runs a dist when the template carries every plugin the project enables
	/// on the preset's platform at a version at least its manifest's, their deploy files beside it;
	/// otherwise the export is refused before anything is written, naming why: a plugin the
	/// template lacks or carries older, one enabled where it is not supported. A plugin not enabled
	/// on the platform asks nothing.
	[Test]
	public static void ATemplateCarryingTheProjectsPluginsRunsItsDistAndOneLackingThemIsRefused()
	{
		let fx = scope ExportProjectFixture("scratch_export_plugins");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let templatesRoot = PathJoin(fx.ToolDir, "templates", .. scope .());
		let preset = ExportProjectFixture.HostPreset("Host", "host");
		defer delete preset;
		preset.TemplateId.Set("meter-template");
		let entry = new EnabledPlugin();
		entry.Id.Set("meter");
		fx.Project.Settings.Plugins.Add(entry);

		MeterTemplate(templatesRoot, "1.2.0", "1.0.0");
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Ok, result.Refusal);
		Test.Assert(result.PlayerReason.Contains("carries every plugin"), result.PlayerReason);
		Test.Assert(FileExists(PathJoin(result.OutputDir, "libmeter.so", .. scope .())), "its deploy file beside the player");

		// Older than the plugin's manifest.
		MeterTemplate(templatesRoot, "0.9.0", "1.0.0");
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);
		let older = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, older) case .Err(.InvalidArgument));
		Test.Assert(older.Refusal.Contains("carries plugin 'meter' 0.9.0, older than 1.0.0"), older.Refusal);

		// Enabled here, which the plugin does not support.
		MeterTemplate(templatesRoot, "1.0.0", "1.0.0", false);
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);
		entry.Platforms.Add(new .(BuildLayout.HostPlatformName));
		let unsupported = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, unsupported) case .Err(.InvalidArgument));
		Test.Assert(unsupported.Refusal.Contains("which it does not support"), unsupported.Refusal);
		// Not enabled on this platform: nothing asked, nothing deployed.
		ClearAndDeleteItems!(entry.Platforms);
		entry.Platforms.Add(new .("Web"));
		let elsewhere = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, elsewhere) case .Ok, elsewhere.Refusal);

		// A template that does not carry it.
		ClearAndDeleteItems!(entry.Platforms);
		preset.TemplateId.Clear();
		fx.Templates.Refresh("", fx.ToolDir);
		let lacking = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, lacking) case .Err(.InvalidArgument));
		Test.Assert(lacking.Refusal.Contains("plugin 'meter'"), lacking.Refusal);
	}

	/// A script runs only where its language's plugin is enabled: an export to a platform where the
	/// project does not enable it is refused, naming the script; one in a language that is no
	/// official plugin is not the export's to judge.
	[Test]
	public static void AScriptInALanguageTheProjectDoesNotEnableOnThePlatformIsRefused()
	{
		let fx = scope ExportProjectFixture("scratch_export_script_language");
		Sedulous.Script.Pipeline.ScriptPipeline.RegisterAll();
		// The script's language, its cook registered as the angelscript plugin registers it (this
		// host loads no plugins): a file in it under Code/ is code.
		AngelScript.AngelScriptCook.Register(Sedulous.Script.Pipeline.ScriptLanguageCooks.CookSurface);
		let templatesRoot = PathJoin(fx.ToolDir, "templates", .. scope .());
		MeterTemplate(templatesRoot, "1.0.0", "1.0.0", true, "angelscript");
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);
		let template = fx.Templates.FindById("meter-template");
		Test.Assert(template != null);
		// A script under Code/: code, as the export's checks find it.
		let code = fx.Project.CodeRoot(.. scope .());
		Test.Assert(CreateDirectory(code));
		let source = "class Mover {}\n";
		Test.Assert(WriteFile(PathJoin(code, "Mover.as", .. scope .()), .((uint8*)source.Ptr, source.Length)) case .Ok);
		let host = BuildLayout.HostPlatformName;

		let refused = scope PlayerChoice();
		ExportPlugins.ChoosePlayer(fx.Project, template, host, refused);
		Test.Assert(refused.Refusal == scope $"script 'Code/Mover.as' is written in angelscript, and the project does not enable plugin 'angelscript' on {host}", refused.Refusal);

		// Enabled on another platform only: still not here.
		let entry = new EnabledPlugin();
		entry.Id.Set("angelscript");
		entry.Platforms.Add(new .("Web"));
		fx.Project.Settings.Plugins.Add(entry);
		let elsewhere = scope PlayerChoice();
		ExportPlugins.ChoosePlayer(fx.Project, template, host, elsewhere);
		Test.Assert(elsewhere.Refusal.Contains("does not enable plugin 'angelscript'"), elsewhere.Refusal);

		// Enabled here: the template's player runs it.
		ClearAndDeleteItems!(entry.Platforms);
		let here = scope PlayerChoice();
		ExportPlugins.ChoosePlayer(fx.Project, template, host, here);
		Test.Assert(here.Refusal.IsEmpty, here.Refusal);
		Test.Assert(here.Reason.Contains("carries every plugin"), here.Reason);

		// A language no official plugin brings: not refused for it.
		fx.Project.Settings.Plugins.Remove(entry);
		delete entry;
		Sedulous.Script.Pipeline.ScriptLanguageCooks.Register("adopted", "ad", new AdoptedLanguageCook());
		Test.Assert(File.Delete(PathJoin(code, "Mover.as", .. scope .())) case .Ok);
		Test.Assert(WriteFile(PathJoin(code, "Mover.ad", .. scope .()), .((uint8*)source.Ptr, source.Length)) case .Ok);
		let other = scope PlayerChoice();
		ExportPlugins.ChoosePlayer(fx.Project, template, host, other);
		Test.Assert(other.Refusal.IsEmpty, other.Refusal);
	}

	/// A plugin's export hooks run over the staged dist, in order, the dist there to read; one that
	/// fails fails the export with its name and reason.
	[Test]
	public static void ThePluginsExportHooksRunOverTheStagedDistAndAFailureFailsTheExport()
	{
		let fx = scope ExportProjectFixture("scratch_export_hooks");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let preset = ExportProjectFixture.HostPreset("Host", "host");
		defer delete preset;
		let hooks = scope ExportPluginServices();
		let seen = scope String();
		Test.Assert(hooks.AddHook("probe", new [&] (context, outWhy) =>
			{
				seen.Set(context.OutputDir);
				return FileExists(PathJoin(context.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
			}));
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result,
			null, true, null, null, null, hooks) case .Ok, result.Refusal);
		Test.Assert(seen == result.OutputDir, "run over the staged dist");
		Test.Assert(!hooks.AddHook("none", null));
		Test.Assert(hooks.AddHook("refuser", new (context, outWhy) => { outWhy.Set("no signing key"); return false; }));
		let failed = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, failed,
			null, true, null, null, null, hooks) case .Err(.Internal));
		Test.Assert(failed.Refusal == "export hook refuser: no signing key", failed.Refusal);
	}

	/// A Tooling part's hooks leave with its plugin: the service records them against the part's
	/// load, and the host's unload reverses them.
	[Test]
	public static void APluginsExportHooksLeaveWithIt()
	{
		let hooks = scope ExportPluginServices();
		let subsystems = scope Sedulous.Runtime.SubsystemManager();
		let host = scope PluginHost(subsystems, .Export, EngineVersion.String);
		Test.Assert(hooks.Attach(host));
		let manifest = scope PluginManifest();
		manifest.Id.Set("hooked");
		manifest.Version.Set("1.0.0");
		manifest.EngineVersion.Set(EngineVersion.String);
		let part = new PluginManifestPart();
		part.Kind.Set("Tooling");
		manifest.Parts.Add(part);
		let platform = new PluginPlatform();
		platform.Platform.Set(PluginHost.HostPlatform);
		manifest.Platforms.Add(platform);
		let hooking = scope HookingPart();
		Test.Assert(host.AddLinked(manifest.Write(.. scope .()), scope PluginPart[](hooking)) case .Ok);
		host.Load(scope StringView[]("hooked"), scope .());
		Test.Assert(hooks.Count == 1);
		host.Unload();
		Test.Assert(hooks.Count == 0);
	}

	[Test]
	public static void ExportAllRunsEveryPresetAndFailsWhenOneDoes()
	{
		let fx = scope ExportProjectFixture("scratch_export_all");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let presets = scope List<ExportPreset>();
		defer { ClearAndDeleteItems(presets); }
		presets.Add(ExportProjectFixture.HostPreset("A", "a"));
		presets.Add(ExportProjectFixture.HostPreset("B", "b"));
		let steps = scope List<String>();
		defer { ClearAndDeleteItems(steps); }
		Test.Assert(ExportDriver.ExportAll(fx.Project, presets, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false,
			scope [&](step, fraction) => { steps.Add(new String(step)); }) case .Ok);
		Test.Assert(DirectoryExists(PathJoin(fx.OutRoot, "a", .. scope .())) && DirectoryExists(PathJoin(fx.OutRoot, "b", .. scope .())));
		Test.Assert(steps[0].StartsWith("A: "), "the progress scoped to the preset");
		let broken = ExportProjectFixture.HostPreset("C", "c");
		broken.Platform.Set("Nonexistent64");
		presets.Add(broken);
		Test.Assert(ExportDriver.ExportAll(fx.Project, presets, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false) case .Err);
	}

	[Test]
	public static void TheNamesAreTargetPlatformAwareAndFilesystemSafe()
	{
		Test.Assert(ExportStaging.PlayerOutputName("Win64", "", "Sedulous.Player.Desktop.exe", .. scope .()) == "Sedulous.Player.Desktop.exe");
		Test.Assert(ExportStaging.PlayerOutputName("Win64", "MyGame", "Player.exe", .. scope .()) == "MyGame.exe", "a Windows target gets .exe");
		Test.Assert(ExportStaging.PlayerOutputName("Linux64", "MyGame", "Player", .. scope .()) == "MyGame");
		// The web player is its page: a renamed one keeps .html, or the browser downloads it.
		Test.Assert(ExportStaging.PlayerOutputName("Web", "SkyHopper", "Sedulous.Player.Web.html", .. scope .()) == "SkyHopper.html");
		Test.Assert(ExportStaging.PlayerOutputName("Web", "SkyHopper.html", "Sedulous.Player.Web.html", .. scope .()) == "SkyHopper.html");
		Test.Assert(ExportStaging.PlayerOutputName("Web", "", "Sedulous.Player.Web.html", .. scope .()) == "Sedulous.Player.Web.html");
		Test.Assert(ExportStaging.SanitizeName("My Game: v2!", .. scope .()) == "My-Game--v2-");
		Test.Assert(ExportStaging.SanitizeName("", .. scope .()) == "export");
		Test.Assert(ExportStaging.IsDxcRuntimeLib("libdxcompiler.so") && ExportStaging.IsDxcRuntimeLib("dxil.dll") && !ExportStaging.IsDxcRuntimeLib("SDL3.dll"));
		let formats = scope List<Sedulous.Shaders.CookedShaderFormat>();
		ExportStaging.FormatsForPlatform("Web", formats);
		Test.Assert((formats.Count == 1) && (formats[0] == .Wgsl));
		formats.Clear();
		ExportStaging.FormatsForPlatform("Win64", formats);
		Test.Assert((formats.Count == 2) && (formats[0] == .SpirV) && (formats[1] == .Dxil));
		formats.Clear();
		ExportStaging.FormatsForPlatform("Linux64", formats);
		Test.Assert((formats.Count == 1) && (formats[0] == .SpirV));
	}

	[Test]
	public static void PrecomputedReachableRootsPruneLikeAnInlineScanner()
	{
		// The editor's main thread path: the scan happens up front and the background export
		// job takes the set, no live scanner.
		let fx = scope ExportProjectFixture("scratch_export_precomputed");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let seeds = scope List<ExportRoot>();
		defer { ClearAndDeleteItems(seeds); }
		ExportDriver.CollectExportRoots(fx.Project, null, "Linux64", seeds);
		let reachable = scope List<Guid>();
		ExportDriver.ExpandReachableRoots(fx.Project, seeds, fx.Scanner, reachable);
		Test.Assert(reachable.Count >= 2, "the scene and its mesh at least");
		let preset = ExportProjectFixture.HostPreset("Pruned", "pruned");
		defer delete preset;
		preset.PruneToReachable = true;
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result, null, true, null, null, reachable) case .Ok);
		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let pak = scope PakFileSystem(PathJoin(result.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
		let db = OpenDistPak(result.OutputDir, pak, binary);
		defer delete db;
		Test.Assert((db.GetInstance(fx.SceneId) != null) && (db.GetInstance(fx.ReferencedMeshId) != null));
		Test.Assert(db.GetInstance(fx.UnreferencedMeshId) == null, "pruned through the precomputed set");
		Test.Assert(result.Pruning.Pruned);
	}

	[Test]
	public static void PruningKeepsASceneToPrefabToAssetChain()
	{
		let fx = scope ExportProjectFixture("scratch_export_prefab_chain");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		// A prefab whose body carries a mesh of its own, spawned into the scene.
		let meshInPrefab = ExportProjectFixture.AuthorMesh(fx.Project.SourceDb.RootGroup.GetGroup("Meshes"), "InPrefab");
		let prefabs = fx.Project.SourceDb.RootGroup.CreateGroup("Prefabs");
		let prefabInstance = prefabs.CreateInstance("Barrel", McpDocumentNames.cPrefabDocument);
		{
			let doc = scope PrefabDocument();
			doc.Name.Set("Barrel");
			Test.Assert(prefabInstance.WriteObject(doc) case .Ok);
			let author = scope Scene("Barrel");
			author.AddSystem<MeshComponentManager>();
			let e = author.CreateEntity("Body");
			author.GetSystem<MeshComponentManager>().Add(e).Mesh.SetId(meshInPrefab);
			let payload = scope Sedulous.Core.IO.MemoryStream();
			Test.Assert(PrefabCapture.Capture(author, e, payload) case .Ok);
			Test.Assert(prefabInstance.WriteData("scene", payload.Bytes, .Text) case .Ok);
		}
		{
			let sceneInstance = fx.Project.SourceDb.GetInstance(fx.SceneId);
			let scene = scope Scene("Main");
			scene.AddSystem<MeshComponentManager>();
			let payload = prefabInstance.ReadData("scene");
			Test.Assert(payload != null);
			defer delete payload;
			let spawned = PrefabSpawn.Spawn(scene, payload, prefabInstance.Id);
			Test.Assert(spawned.IsAssigned && (scene.PrefabInstanceCount == 1));
			Test.Assert(SceneStorage.SaveScene(scene, sceneInstance) case .Ok);
		}
		let preset = ExportProjectFixture.HostPreset("Pruned", "pruned");
		defer delete preset;
		preset.PruneToReachable = true;
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result, null, true, null, fx.Scanner) case .Ok);
		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let pak = scope PakFileSystem(PathJoin(result.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
		let db = OpenDistPak(result.OutputDir, pak, binary);
		defer delete db;
		Test.Assert(db.GetInstance(fx.SceneId) != null);
		Test.Assert(db.GetInstance(prefabInstance.Id) != null, "the prefab the scene instantiates");
		Test.Assert(db.GetInstance(meshInPrefab) != null, "the mesh the prefab's body references");
		Test.Assert(db.GetInstance(fx.UnreferencedMeshId) == null);
	}

	[Test]
	public static void TheDesktopPakIsByteIdenticalWithASiblingTargetDatabasePresent()
	{
		// A materialised per target database, Cooked-web-astc/, is a SIBLING of Cooked/: the
		// desktop pack must never walk into it.
		let fx = scope ExportProjectFixture("scratch_export_byteident");
		let distA = PathJoin(fx.OutRoot, "a", .. scope .());
		let distB = PathJoin(fx.OutRoot, "b", .. scope .());
		Test.Assert(ExportDriver.ExportProject(fx.Project, distA, fx.Builders, false) case .Ok);
		let sibling = PathJoin(fx.ProjectDir, "Cooked-web-astc", .. scope .());
		CreateDirectory(sibling);
		let junk = "NOT DESKTOP CONTENT";
		Test.Assert(WriteFile(PathJoin(sibling, "junk.rasset", .. scope .()), .((uint8*)junk.Ptr, junk.Length)) case .Ok);
		Test.Assert(ExportDriver.ExportProject(fx.Project, distB, fx.Builders, false) case .Ok);
		let a = scope List<uint8>();
		let b = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(distA, ProjectLayout.DistContentPak, .. scope .()), a) case .Ok);
		Test.Assert(ReadFile(PathJoin(distB, ProjectLayout.DistContentPak, .. scope .()), b) case .Ok);
		Test.Assert((a.Count == b.Count) && (a.Count > 0));
		Test.Assert(Internal.MemCmp(a.Ptr, b.Ptr, a.Count) == 0, "byte identical");
	}

	[Test]
	public static void ARunBehaviorUnderCodeCooksIntoTheDistPakAndBindsLikeThePlayer()
	{
		let fx = scope ExportProjectFixture("scratch_export_script");
		Sedulous.Pipeline.Registration.PipelineRegistration.RegisterPipelineTypes();
		defer Sedulous.Pipeline.Registration.PipelineRegistration.Teardown();
		// The script's language, its cook registered as the angelscript plugin registers it (this
		// host loads no plugins).
		AngelScript.AngelScriptCook.Register(Sedulous.Script.Pipeline.ScriptLanguageCooks.CookSurface);
		let source = "class Game : RunBehavior\n{\n\tvoid onStart() {}\n\tvoid onUpdate(float dt) {}\n}\n";
		// The game script under Code/: code, named by its path within it.
		let code = fx.Project.CodeRoot(.. scope .());
		Test.Assert(CreateDirectory(code));
		Test.Assert(WriteFile(PathJoin(code, "Game.as", .. scope .()), .((uint8*)source.Ptr, source.Length)) case .Ok);
		fx.Project.Settings.RunBehaviorLanguage.Set("angelscript");
		fx.Project.Settings.RunBehaviorClass.Set("Game.as");
		Test.Assert(fx.Project.SaveSettings() case .Ok);
		fx.Builders.Register(new Sedulous.Script.Pipeline.ScriptClassBuilder());

		let distDir = PathJoin(fx.OutRoot, "dist", .. scope .());
		let stats = scope ExportStats();
		Test.Assert(ExportDriver.ExportProject(fx.Project, distDir, fx.Builders, false, stats) case .Ok);
		Test.Assert((stats.Cooked == 3) && (stats.CookFailed == 0), scope $"{stats.Cooked} cooked, {stats.CookFailed} failed");
		// The player's path: the manifest names the run behavior by its key, the pak holds its
		// class under the id the key makes.
		let distRoot = scope NativeFileSystem(distDir);
		let manifest = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(distRoot, manifest, ProjectLayout.DistManifestFile) case .Ok);
		Test.Assert((manifest.RunBehaviorLanguage == "angelscript") && (manifest.RunBehaviorClass == "Game.as"));
		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let pak = scope PakFileSystem(PathJoin(distDir, ProjectLayout.DistContentPak, .. scope .()));
		let db = OpenDistPak(distDir, pak, binary);
		defer delete db;
		let product = db.ReadObject(Sedulous.Script.Resource.BehaviorKeys.BehaviorClassId(manifest.RunBehaviorLanguage, manifest.RunBehaviorClass));
		Test.Assert(product != null, "the script class is in the pak by its key's id");
		defer delete product;
		let record = Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(product)) as Sedulous.Script.Resource.BehaviorClassSource;
		Test.Assert((record != null) && (record.ClassName == "Game") && (record.Language == "angelscript"));
	}

	/// A pruned export cooks the project's code whole, as it ships it, though no scene reaches it
	/// as an asset: from a clean cache the run behavior's class is in the dist's pak.
	[Test]
	public static void APrunedExportCooksAndShipsTheCodeNoSceneReaches()
	{
		let fx = scope ExportProjectFixture("scratch_export_pruned_code");
		Sedulous.Pipeline.Registration.PipelineRegistration.RegisterPipelineTypes();
		defer Sedulous.Pipeline.Registration.PipelineRegistration.Teardown();
		AngelScript.AngelScriptCook.Register(Sedulous.Script.Pipeline.ScriptLanguageCooks.CookSurface);
		let source = "class Game : RunBehavior\n{\n\tvoid onStart() {}\n\tvoid onUpdate(float dt) {}\n}\n";
		let code = fx.Project.CodeRoot(.. scope .());
		Test.Assert(CreateDirectory(code));
		Test.Assert(WriteFile(PathJoin(code, "Game.as", .. scope .()), .((uint8*)source.Ptr, source.Length)) case .Ok);
		let entry = new EnabledPlugin();
		entry.Id.Set("angelscript");
		fx.Project.Settings.Plugins.Add(entry);
		fx.Project.Settings.RunBehaviorLanguage.Set("angelscript");
		fx.Project.Settings.RunBehaviorClass.Set("Game.as");
		Test.Assert(fx.Project.SaveSettings() case .Ok);
		fx.Builders.Register(new Sedulous.Script.Pipeline.ScriptClassBuilder());

		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let pruned = ExportProjectFixture.HostPreset("Pruned", "pruned");
		defer delete pruned;
		pruned.PruneToReachable = true;
		// A player that runs the script's language.
		let templatesRoot = PathJoin(fx.ToolDir, "templates", .. scope .());
		MeterTemplate(templatesRoot, "1.0.0", "1.0.0", true, "angelscript");
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);
		pruned.TemplateId.Set("meter-template");
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, pruned, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result, null, true, null, fx.Scanner) case .Ok, result.Refusal);
		Test.Assert(result.Pruning.Pruned);
		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let pak = scope PakFileSystem(PathJoin(result.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
		let db = OpenDistPak(result.OutputDir, pak, binary);
		defer delete db;
		Test.Assert(db.GetInstance(fx.UnreferencedMeshId) == null, "still pruned");
		let product = db.ReadObject(Sedulous.Script.Resource.BehaviorKeys.BehaviorClassId("angelscript", "Game.as"));
		Test.Assert(product != null, "the code cooked and shipped");
		delete product;
	}

	/// A preset's own render resolution replaces the project's in its dist, and leaves the
	/// window it does not override as the project had it.
	[Test]
	public static void APresetsDisplayOverridesTheProjectsInItsDist()
	{
		let dir = "scratch_export_display";
		RemoveDirectoryRecursive(dir);
		Test.Assert(CreateDirectory(dir));
		defer RemoveDirectoryRecursive(dir);
		{
			let project = scope ProjectSettings();
			project.RenderWidth = 1280;
			project.RenderHeight = 720;
			project.WindowWidth = 1600;
			project.WindowHeight = 900;
			Test.Assert(ProjectManifest.Save(scope NativeFileSystem(dir), project, ProjectLayout.DistManifestFile) case .Ok);
		}

		let preset = scope ExportPreset();
		Test.Assert(ExportDriver.ApplyPresetOverrides(dir, preset) case .Ok, "overriding nothing changes nothing");
		preset.OverridesRender = true;
		preset.RenderWidth = 1280;
		preset.RenderHeight = 800;
		preset.RenderFit = .Crop;
		preset.WindowMode = .Fullscreen; // not overridden, so not applied
		preset.PresentMode = .Immediate;
		Test.Assert(ExportDriver.ApplyPresetOverrides(dir, preset) case .Ok);

		let dist = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(scope NativeFileSystem(dir), dist, ProjectLayout.DistManifestFile) case .Ok);
		Test.Assert((dist.RenderWidth == 1280) && (dist.RenderHeight == 800) && (dist.RenderFit == .Crop), "the preset's render resolution");
		Test.Assert((dist.WindowWidth == 1600) && (dist.WindowHeight == 900) && (dist.WindowMode == .Windowed), "the project's window");
		Test.Assert(dist.Orientation == .Any, "not overridden: the project's");
		Test.Assert(dist.PresentMode == .Vsync, "the project's present mode, with its window");

		// And the orientation: a phone-facing preset holds the game landscape.
		preset.OverridesRender = false;
		preset.OverridesOrientation = true;
		preset.Orientation = .Landscape;
		Test.Assert(ExportDriver.ApplyPresetOverrides(dir, preset) case .Ok);
		let turned = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(scope NativeFileSystem(dir), turned, ProjectLayout.DistManifestFile) case .Ok);
		Test.Assert(turned.Orientation == .Landscape, "the preset's orientation");
		Test.Assert(turned.RenderHeight == 800, "the render size applied before stays");

		// A handheld's own window, uncapped: its present mode with it.
		preset.OverridesOrientation = false;
		preset.OverridesWindow = true;
		preset.WindowMode = .Windowed;
		Test.Assert(ExportDriver.ApplyPresetOverrides(dir, preset) case .Ok);
		let handheld = scope ProjectSettings();
		Test.Assert(ProjectManifest.Load(scope NativeFileSystem(dir), handheld, ProjectLayout.DistManifestFile) case .Ok);
		Test.Assert(handheld.PresentMode == .Immediate, "the preset's present mode");
	}

	/// A preset's quality level becomes the dist's default, the level its player starts at; it
	/// must be one of the project's levels, or the export refuses it.
	[Test]
	public static void APresetsQualityLevelIsTheDistsDefaultWhenTheProjectListsIt()
	{
		let dir = "scratch_export_preset_quality";
		RemoveDirectoryRecursive(dir);
		Test.Assert(CreateDirectory(dir));
		defer RemoveDirectoryRecursive(dir);
		let root = scope NativeFileSystem(dir);
		let low = Guid.Create();
		let high = Guid.Create();
		let project = scope ProjectSettings();
		project.QualityLevelIds.Add(low);
		project.QualityLevelIds.Add(high);
		project.DefaultQualityId = high;
		void WriteDist()
		{
			Test.Assert(ProjectManifest.Save(root, project, ProjectLayout.DistManifestFile) case .Ok);
		}
		void ReadDist(ProjectSettings dist)
		{
			Test.Assert(ProjectManifest.Load(root, dist, ProjectLayout.DistManifestFile) case .Ok);
		}

		// No level of its own: the project's default ships.
		WriteDist();
		let desktop = scope ExportPreset();
		desktop.Name.Set("Desktop");
		Test.Assert(ExportDriver.PresetQualityRefusal(project, desktop, .. scope .()).IsEmpty);
		Test.Assert(ExportDriver.ApplyPresetOverrides(dir, desktop) case .Ok);
		{
			let dist = scope ProjectSettings();
			ReadDist(dist);
			Test.Assert(dist.DefaultQualityId == high);
		}

		// A phone's own level: the dist starts there, with the project's list unchanged.
		let phone = scope ExportPreset();
		phone.Name.Set("Phone");
		phone.QualityLevelId = low;
		Test.Assert(ExportDriver.PresetQualityRefusal(project, phone, .. scope .()).IsEmpty);
		Test.Assert(ExportDriver.ApplyPresetOverrides(dir, phone) case .Ok);
		{
			let dist = scope ProjectSettings();
			ReadDist(dist);
			Test.Assert(dist.DefaultQualityId == low, "the preset's level");
			Test.Assert(dist.QualityLevelIds.Count == 2, "the list unchanged");
		}

		// A level the project does not list is refused, and the dist is left as it was.
		WriteDist();
		let stray = scope ExportPreset();
		stray.Name.Set("Stray");
		stray.QualityLevelId = Guid.Create();
		Test.Assert(ExportDriver.PresetQualityRefusal(project, stray, .. scope .()).Contains("Stray"));
		Test.Assert(ExportDriver.ApplyPresetOverrides(dir, stray) case .Err(.InvalidArgument));
		{
			let dist = scope ProjectSettings();
			ReadDist(dist);
			Test.Assert(dist.DefaultQualityId == high, "the dist as it was");
		}

		// The level round-trips through export_presets.xml.
		let written = scope ExportPresetSet();
		let saved = new ExportPreset();
		phone.CopyTo(saved);
		written.Presets.Add(saved);
		Test.Assert(ExportPresetsFile.Save(root, written) case .Ok);
		let loaded = scope ExportPresetSet();
		Test.Assert(ExportPresetsFile.Load(root, loaded) case .Ok);
		Test.Assert((loaded.Presets.Count == 1) && (loaded.Presets[0].QualityLevelId == low));
	}

	[Test]
	public static void AWebPresetStagesTheBrowserPlayerAndAWgslShaderPack()
	{
		// The whole web path: a Web preset, the imported Web template, the BC and ASTC
		// variant cooks, the two paks, and a WGSL only shader pack under Data.
		let fx = scope ExportProjectFixture("scratch_export_web");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let distSrc = PathJoin(fx.OutRoot, "webdist", .. scope .());
		CreateDirectory(distSrc);
		let page = scope $"{BuildLayout.cWebPlayerBaseName}.html";
		for (let name in scope String[](page, scope $"{BuildLayout.cWebPlayerBaseName}.js", scope $"{BuildLayout.cWebPlayerBaseName}.wasm"))
		{
			let text = "web\n";
			WriteFile(PathJoin(distSrc, name, .. scope .()), .((uint8*)text.Ptr, text.Length)).IgnoreError();
		}
		let templatesRoot = PathJoin(fx.OutRoot, "templates", .. scope .());
		Test.Assert(ExportTemplates.Create(distSrc, templatesRoot, .Install) case .Ok);
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);

		let preset = scope ExportPreset();
		preset.Name.Set("Web Build");
		preset.Platform.Set("Web");
		preset.OutputSubdir.Set("web");
		let result = scope ExportResult();
		let exported = ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result);
		Test.Assert(exported case .Ok, scope $"the web export: {exported}; the WGSL cook needs naga and tint beside the test executable");
		if (exported case .Err)
			return; // nothing below exists to read
		let dist = scope NativeFileSystem(result.OutputDir);
		Test.Assert(dist.Exists(page) && dist.Exists(scope $"{BuildLayout.cWebPlayerBaseName}.js") && dist.Exists(scope $"{BuildLayout.cWebPlayerBaseName}.wasm"), "the browser player trio");
		Test.Assert(dist.Exists("Content-bc.pak") && dist.Exists("Content-astc.pak") && !dist.Exists("Content.pak"), "the two web paks, no desktop one");
		Test.Assert(dist.Exists(ProjectLayout.DistManifestFile) && dist.Exists("Data/.dataroot") && dist.Exists("Data/Engine/Shaders/shaders.dpak"));
		let packStream = dist.Open("Data/Engine/Shaders/shaders.dpak", .Read);
		Test.Assert(packStream != null);
		defer delete packStream;
		let pack = scope Sedulous.Shaders.CookedShaderPack();
		Test.Assert(pack.Read(packStream) case .Ok);
		Test.Assert(pack.Find("tonemap", .Fragment, .None, .Wgsl) case .Ok, "WGSL for the browser");
		Test.Assert(pack.Find("tonemap", .Fragment, .None, .SpirV) case .Err, "and nothing the browser cannot use");
	}

	/// A distortion surface ships to the browser: its forward program, the offset template, cooks
	/// to WGSL, whose rules on where a texture is sampled are the strictest. It has no G-buffer
	/// variant: it never draws there.
	[Test]
	public static void ADistortionSurfaceCooksToWgslForTheWeb()
	{
		{
			let probe = scope Sedulous.Shaders.ShaderCompiler();
			if (probe.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let fx = scope ExportProjectFixture("scratch_export_distortion");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Sedulous.Shaders.Pipeline.ShadersPipeline.RegisterAll();
		Sedulous.Shaders.Resource.ShaderResources.RegisterAll();
		{
			let sources = scope NativeFileSystem(fx.Project.SourcesRoot(.. scope .()));
			let text = """
				// surface: distortion
				properties
				{
				    float   DistortionStrength = 0.2;
				    Texture Noise;
				    Sampler MainSampler;
				}
				void Surface(SurfaceInput input, inout SurfaceOutput surface) {
				    surface.distortion = Noise.Sample(MainSampler, input.uv + Time() * 0.2).rg * 2.0 - 1.0;
				}
				""";
			Test.Assert(sources.Save("shimmer.hlsl", .((uint8*)text.Ptr, text.Length)) case .Ok);
			let asset = scope Sedulous.Shaders.Pipeline.ShaderAsset();
			Sedulous.Shaders.Pipeline.ShaderImporter.Import("shimmer", "shimmer.hlsl", asset);
			let instance = fx.Project.SourceDb.RootGroup.CreateInstance("shimmer", typeof(Sedulous.Shaders.Pipeline.ShaderAsset).GetFullName(.. scope .()));
			Test.Assert((instance != null) && (instance.WriteObject(asset) case .Ok));
		}
		fx.Builders.Register(new Sedulous.Shaders.Pipeline.ShaderAssetBuilder(dataRoot));

		// An installed Web template, as the web export test has.
		let distSrc = PathJoin(fx.OutRoot, "webdist", .. scope .());
		CreateDirectory(distSrc);
		for (let name in scope String[](scope $"{BuildLayout.cWebPlayerBaseName}.html", scope $"{BuildLayout.cWebPlayerBaseName}.js", scope $"{BuildLayout.cWebPlayerBaseName}.wasm"))
		{
			let text = "web\n";
			WriteFile(PathJoin(distSrc, name, .. scope .()), .((uint8*)text.Ptr, text.Length)).IgnoreError();
		}
		let templatesRoot = PathJoin(fx.OutRoot, "templates", .. scope .());
		Test.Assert(ExportTemplates.Create(distSrc, templatesRoot, .Install) case .Ok);
		fx.Templates.Refresh(templatesRoot, fx.ToolDir);

		let preset = scope ExportPreset();
		preset.Name.Set("Web Build");
		preset.Platform.Set("Web");
		preset.OutputSubdir.Set("web");
		let result = scope ExportResult();
		let exported = ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result);
		Test.Assert(exported case .Ok, scope $"the web export: {exported}; the WGSL cook needs naga and tint beside the test executable");
		if (exported case .Err)
			return; // nothing below exists to read
		Test.Assert(result.Content.CookFailed == 0);

		let packStream = scope NativeFileSystem(result.OutputDir).Open("Data/Engine/Shaders/shaders.dpak", .Read);
		Test.Assert(packStream != null);
		defer delete packStream;
		let pack = scope Sedulous.Shaders.CookedShaderPack();
		Test.Assert(pack.Read(packStream) case .Ok);
		Test.Assert(pack.Find("shimmer", .Fragment, .NoMotion, .Wgsl) case .Ok, "the offset template in WGSL");
		Test.Assert(pack.Find("shimmer", .Fragment, .GBuffer, .Wgsl) case .Err, "no G-buffer variant");
	}

	/// A surface shader is three programs: the dist's pack holds the depth and pick programs'
	/// variants beside the forward one's, and the dist's product keeps none of their HLSL.
	[Test]
	public static void ASurfaceShaderShipsItsDepthAndPickProgramsInTheDistPack()
	{
		{
			let probe = scope Sedulous.Shaders.ShaderCompiler();
			if (probe.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let fx = scope ExportProjectFixture("scratch_export_surface");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Sedulous.Shaders.Pipeline.ShadersPipeline.RegisterAll();
		Sedulous.Shaders.Resource.ShaderResources.RegisterAll();
		{
			let sources = scope NativeFileSystem(fx.Project.SourcesRoot(.. scope .()));
			let text = """
				// surface: lit
				properties
				{
				    float Height = 0.2;
				}
				void Surface(SurfaceInput input, inout SurfaceOutput surface) {
				    surface.albedo = float3(0.1, 0.4, 0.8);
				}
				void Vertex(inout VertexInput v) {
				    v.position.y += sin(v.position.x + Time()) * Height;
				}
				""";
			Test.Assert(sources.Save("waves.hlsl", .((uint8*)text.Ptr, text.Length)) case .Ok);
			let asset = scope Sedulous.Shaders.Pipeline.ShaderAsset();
			Sedulous.Shaders.Pipeline.ShaderImporter.Import("waves", "waves.hlsl", asset);
			let instance = fx.Project.SourceDb.RootGroup.CreateInstance("waves", typeof(Sedulous.Shaders.Pipeline.ShaderAsset).GetFullName(.. scope .()));
			Test.Assert((instance != null) && (instance.WriteObject(asset) case .Ok));
		}
		fx.Builders.Register(new Sedulous.Shaders.Pipeline.ShaderAssetBuilder(dataRoot));

		let preset = ExportProjectFixture.HostPreset("dist", "dist");
		defer delete preset;
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Ok);
		Test.Assert(result.Content.CookFailed == 0);

		let packStream = scope NativeFileSystem(result.OutputDir).Open("Data/Engine/Shaders/shaders.dpak", .Read);
		Test.Assert(packStream != null);
		defer delete packStream;
		let pack = scope Sedulous.Shaders.CookedShaderPack();
		Test.Assert(pack.Read(packStream) case .Ok);
		Test.Assert(pack.Find("waves", .Fragment, .GBuffer, .SpirV) case .Ok);
		Test.Assert(pack.Find("waves.depth", .Vertex, .Instanced, .SpirV) case .Ok);
		Test.Assert(pack.Find("waves.depth", .Fragment, .AlphaTest, .SpirV) case .Ok);
		Test.Assert(pack.Find("waves.pick", .Vertex, .Skinned, .SpirV) case .Ok);

		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		let pak = scope PakFileSystem(PathJoin(result.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
		let db = OpenDistPak(result.OutputDir, pak, binary);
		defer delete db;
		let product = db.GetInstanceByPath("waves");
		Test.Assert(product != null);
		let object = Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(product.ReadObject()));
		defer delete object;
		let source = object as Sedulous.Shaders.Resource.ShaderSource;
		Test.Assert(source != null);
		Test.Assert(source.DepthProgramsAlways, "it moves its vertices");
		let programs = scope List<Sedulous.Shaders.Resource.ShaderProgram>();
		defer { ClearAndDeleteItems!(programs); }
		source.GetPrograms(programs);
		Test.Assert(programs.Count == 3);
		for (let program in programs)
			Test.Assert(program.VertexSource.IsEmpty && program.FragmentSource.IsEmpty, "no HLSL in the dist");
	}

	/// A project's custom shader ships as bytecode: the export cooks both its stages, every
	/// declared variant under its entry point, into the dist's shader pack beside the engine's,
	/// so a compiler free player draws it; the dist's product carries no HLSL unless the preset
	/// keeps it.
	[Test]
	public static void ACustomShaderShipsAsBytecodeInTheDistPackItsSourceLeftOut()
	{
		{
			let probe = scope Sedulous.Shaders.ShaderCompiler();
			if (probe.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let fx = scope ExportProjectFixture("scratch_export_shader");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Sedulous.Shaders.Pipeline.ShadersPipeline.RegisterAll();
		Sedulous.Shaders.Resource.ShaderResources.RegisterAll();
		{
			let sources = scope NativeFileSystem(fx.Project.SourcesRoot(.. scope .()));
			let text = """
				// variants(fragment): GBUFFER
				properties
				{
				    Color Tint = (1, 0.5, 0);
				}
				float4 VSMain(uint id : SV_VertexID) : SV_Position {
				    return float4(0, 0, 0, 1);
				}
				float4 PSMain() : SV_Target0 { return Tint; }
				""";
			Test.Assert(sources.Save("glow.hlsl", .((uint8*)text.Ptr, text.Length)) case .Ok);
			let asset = scope Sedulous.Shaders.Pipeline.ShaderAsset();
			Sedulous.Shaders.Pipeline.ShaderImporter.Import("glow", "glow.hlsl", asset);
			let instance = fx.Project.SourceDb.RootGroup.CreateInstance("glow", typeof(Sedulous.Shaders.Pipeline.ShaderAsset).GetFullName(.. scope .()));
			Test.Assert((instance != null) && (instance.WriteObject(asset) case .Ok));
		}
		fx.Builders.Register(new Sedulous.Shaders.Pipeline.ShaderAssetBuilder(dataRoot));

		String ExportWith(bool includeSource, StringView subdir)
		{
			let preset = ExportProjectFixture.HostPreset(subdir, subdir);
			defer delete preset;
			preset.IncludeShaderSource = includeSource;
			let result = scope ExportResult();
			Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Ok);
			Test.Assert(result.Content.CookFailed == 0);
			Test.Assert(result.Content.Shaders.Count == 1);
			return new String(result.OutputDir);
		}

		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		// Whether the dist's pak holds the shader's HLSL anywhere, in any entry: a reader finds
		// the stripped copy, but the original product must not ship beside it either. Entries are
		// read as the pak serves them, since a compressed one does not hold the text as it is.
		bool PakHasSource(StringView distDir)
		{
			let pak = scope PakFileSystem(PathJoin(distDir, ProjectLayout.DistContentPak, .. scope .()));
			Test.Assert(pak.IsValid);
			return AnEntryHolds(pak, "", "return Tint;");
		}
		Sedulous.Shaders.Resource.ShaderSource ReadGlow(StringView distDir)
		{
			let pak = scope PakFileSystem(PathJoin(distDir, ProjectLayout.DistContentPak, .. scope .()));
			let db = OpenDistPak(distDir, pak, binary);
			defer delete db;
			let product = db.GetInstanceByPath("glow");
			Test.Assert(product != null);
			let object = product.ReadObject();
			return Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as Sedulous.Shaders.Resource.ShaderSource;
		}

		// The default: bytecode only.
		let stripped = ExportWith(false, "stripped");
		defer delete stripped;
		{
			let packStream = scope NativeFileSystem(stripped).Open("Data/Engine/Shaders/shaders.dpak", .Read);
			Test.Assert(packStream != null);
			defer delete packStream;
			let pack = scope Sedulous.Shaders.CookedShaderPack();
			Test.Assert(pack.Read(packStream) case .Ok);
			Test.Assert(pack.EntryPoint("glow", .Vertex) == "VSMain");
			Test.Assert(pack.EntryPoint("glow", .Fragment) == "PSMain");
			Test.Assert(pack.Find("glow", .Fragment, .GBuffer, .SpirV) case .Ok);
			Test.Assert(pack.Find("glow", .Fragment, .None, .SpirV) case .Ok);
			Test.Assert(pack.Find("forward", .Fragment, .None, .SpirV) case .Ok, "the engine's");

			let source = ReadGlow(stripped);
			Test.Assert(source != null);
			defer delete source;
			Test.Assert(source.VertexSource.IsEmpty && source.FragmentSource.IsEmpty, "no HLSL in the dist");
			Test.Assert(source.FragmentEntryPoint == "PSMain", "the rest of the product stays");
			Test.Assert(source.FragmentVariantMask == (uint32)Sedulous.Shaders.ShaderFlags.GBuffer);
			Test.Assert(source.PropertyNames.Count == 1);
			Test.Assert(!PakHasSource(stripped), "the original product does not ship beside the stripped one");
		}
		// The project's own product keeps its source: the editor compiles from it.
		{
			let object = fx.Project.CookedDb.GetInstanceByPath("glow").ReadObject();
			let source = Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as Sedulous.Shaders.Resource.ShaderSource;
			Test.Assert(source != null);
			defer delete source;
			Test.Assert(!source.FragmentSource.IsEmpty);
		}

		// The preset keeps the source.
		let kept = ExportWith(true, "kept");
		defer delete kept;
		{
			let source = ReadGlow(kept);
			Test.Assert(source != null);
			defer delete source;
			Test.Assert(!source.FragmentSource.IsEmpty);
			Test.Assert(PakHasSource(kept));
		}
	}

	[Test]
	public static void CollectSceneStreamsKeysWhatTheStagerAcceptsWalkingNestedGroups()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_scene_streams", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Streams", Span<StringView>(), Span<StringView>()) case .Ok); // no language and no plugin: the fake template has none
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let root = project.SourceDb.RootGroup;
		let top = root.CreateInstance("Top", McpDocumentNames.cSceneDocument);
		let nested = root.CreateGroup("nested");
		let deep = nested.CreateInstance("Deep", McpDocumentNames.cSceneDocument);
		nested.CreateInstance("NotAScene", McpDocumentNames.cSceneDocument);

		// The stager decides: anything named "NotAScene" is declined and stays out of the map.
		let streams = scope Dictionary<Guid, List<uint8>>();
		defer { for (let entry in streams) delete entry.value; }
		ExportDriver.CollectSceneStreams(root, scope (instance, outBytes) =>
			{
				if (instance.Name == "NotAScene")
					return false;
				outBytes.Add((uint8)instance.Name.Length);
				return true;
			}, streams);
		Test.Assert(streams.Count == 2);
		Test.Assert(streams.ContainsKey(top.Id));
		Test.Assert(streams.ContainsKey(deep.Id));
		Test.Assert(streams[deep.Id].Count == 1);
	}

	[Test]
	public static void APrunedOrStrippedAssetsFilesAreItsOwnNeverADottedNeighbours()
	{
		let paths = scope HashSet<String>();
		paths.Add("Models/Rock");
		Test.Assert(ExportStaging.FileOwnerReachable("Models/Rock.rasset", paths));
		Test.Assert(ExportStaging.FileOwnerReachable("Models/Rock.geometry.bin", paths));
		// "Rock.2" is another asset: reaching (or stripping) "Rock" says nothing about it.
		Test.Assert(!ExportStaging.FileOwnerReachable("Models/Rock.2.rasset", paths));
		Test.Assert(!ExportStaging.FileOwnerReachable("Models/Rock.2.geometry.bin", paths));
		Test.Assert(!ExportStaging.FileOwnerReachable("Models/RockBig.rasset", paths));
		Test.Assert(!ExportStaging.FileOwnerReachable("Models/Rock.notes.txt", paths));
	}

	/// An asset the game uses whose source does not read stops the export, whether it cooks or
	/// only plans (the editor cooks before its export job, which only plans).
	[Test]
	public static void AnAssetTheGameUsesWhoseSourceDoesNotReadStopsTheExport()
	{
		let fx = scope ExportProjectFixture("scratch_export_unreadable");
		let bad = ExportProjectFixture.AuthorMesh(fx.Project.SourceDb.RootGroup.GetGroup("Meshes"), "Bad");
		let junk = "<this is not a mesh";
		let envelope = fx.Project.SourceDb.GetInstance(bad).EnvelopePath(.. scope .());
		Test.Assert((fx.Project.SourceDb.Mount as IWritableFileSystem).Save(envelope, .((uint8*)junk.Ptr, junk.Length)) case .Ok);

		let stats = scope ExportStats();
		let reachable = scope List<Guid>();
		var good = fx.ReferencedMeshId;
		Test.Assert(ExportDriver.CookReachable(fx.Project, fx.Builders, .(&good, 1), true, false, stats, reachable) case .Ok);
		var badId = bad;
		Test.Assert(ExportDriver.CookReachable(fx.Project, fx.Builders, .(&badId, 1), true, false, stats, reachable) case .Err);
		Test.Assert(ExportDriver.CookReachable(fx.Project, fx.Builders, .(&badId, 1), false, false, stats, reachable) case .Err);
	}

	/// A plugin's content ships only where the game reaches it, whether or not the preset prunes:
	/// the project's scene refers to the plugin's glass, so it ships and the plugin's spare does
	/// not, until it is flagged Always Export; with the plugin off nothing of it ships, the
	/// reference kept as written.
	[Test]
	public static void APluginsContentShipsWhereTheProjectsReachesItOrItIsFlaggedAndNotWhenThePluginIsOff()
	{
		let fx = scope ExportProjectFixture("scratch_export_plugin_content");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Test.Assert(CreateDirectory(PathJoin(fx.ProjectDir, "Plugins/Lamp/Content", .. scope .())));
		fx.Project.Settings.EnablePlugin("lamp").Path.Set("Plugins/Lamp");
		Test.Assert(fx.Project.SaveSettings() case .Ok);
		fx.Project.RelinkPluginContent(scope ContentChanges());

		let root = fx.Project.SourceDb.RootGroup;
		var plugins = root.GetGroup("Plugins");
		if (plugins == null)
			plugins = root.CreateGroup("Plugins");
		var lamp = plugins.GetGroup("lamp");
		if (lamp == null)
			lamp = plugins.CreateGroup("lamp");
		let glass = ExportProjectFixture.AuthorMesh(lamp, "glass");
		let spare = ExportProjectFixture.AuthorMesh(lamp, "spare");
		Test.Assert(FileExists(PathJoin(fx.ProjectDir, scope $"Plugins/Lamp/Content/glass.{ProjectLayout.SourceAssetExtension}", .. scope .())));
		{
			// The project's scene refers to the plugin's glass too.
			let scene = scope Scene("Main");
			scene.AddSystem<MeshComponentManager>();
			let meshes = scene.GetSystem<MeshComponentManager>();
			meshes.Add(scene.CreateEntity("Box")).Mesh.SetId(fx.ReferencedMeshId);
			meshes.Add(scene.CreateEntity("Lamp")).Mesh.SetId(glass);
			Test.Assert(SceneStorage.SaveScene(scene, fx.Project.SourceDb.GetInstance(fx.SceneId)) case .Ok);
		}

		let preset = ExportProjectFixture.HostPreset("Host", "host");
		defer delete preset;
		SerializerFactory binary = scope (stream, mode) => new BinarySerializerContext(stream, mode);
		bool Shipped(StringView path, bool cook = true, bool prune = false)
		{
			preset.PruneToReachable = prune;
			defer { preset.PruneToReachable = false; }
			let result = scope ExportResult();
			// The content alone: the project's own package needs no player here.
			Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result, null, cook, null,
				fx.Scanner, null, null, null, true) case .Ok);
			let pak = scope PakFileSystem(PathJoin(result.OutputDir, ProjectLayout.DistContentPak, .. scope .()));
			let db = OpenDistPak(result.OutputDir, pak, binary);
			defer delete db;
			return db.GetInstanceByPath(path) != null;
		}
		Test.Assert(Shipped("Meshes/Unreferenced"), "the project's own ships whole");
		Test.Assert(Shipped("Plugins/lamp/glass"));
		Test.Assert(!Shipped("Plugins/lamp/spare"));

		// Flagged Always Export, it ships though nothing reaches it.
		fx.Project.ExportRoots.SetInstance(spare, true);
		Test.Assert(Shipped("Plugins/lamp/spare"));
		fx.Project.ExportRoots.SetInstance(spare, false);

		// The plugin off: its content is gone, the project's asset still ships, its reference kept.
		Test.Assert(fx.Project.Settings.DisablePlugin("lamp"));
		fx.Project.RelinkPluginContent(scope ContentChanges());
		Test.Assert(fx.Project.SourceDb.GetInstance(glass) == null);
		// Its product is still among the cooked until a cook sweeps it: an export that does not cook
		// (the editor's, after its cook service) leaves it out, pruning or not, flagged or not.
		Test.Assert(fx.Project.CookedDb.GetInstance(glass) != null);
		Test.Assert(!Shipped("Plugins/lamp/glass", false));
		fx.Project.ExportRoots.SetInstance(glass, true);
		Test.Assert(!Shipped("Plugins/lamp/glass", false, true));
		fx.Project.ExportRoots.SetInstance(glass, false);
		Test.Assert(Shipped("Meshes/Referenced"));
		Test.Assert(!Shipped("Plugins/lamp/glass"));
	}

	/// A plugin carries its shaders in its package; the export's shader pack takes those of the
	/// plugins the project enables on the preset's platform, and none of a plugin it leaves off
	/// there.
	[Test]
	public static void TheShaderPackTakesTheShadersOfThePluginsEnabledOnThePlatform()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_export_plugin_shaders", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Lamps", Span<StringView>(), Span<StringView>()) case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;

		// A project package, Plugins/Lamp, with a shader folder, made for the host platform alone.
		let package = PathJoin(dir, "Plugins/Lamp", .. scope .());
		Test.Assert(CreateDirectory(PathJoin(package, "Data/Engine/Shaders", .. scope .())));
		let manifest = scope PluginManifest();
		manifest.Id.Set("lamp");
		manifest.Version.Set("1.0.0");
		manifest.EngineVersion.Set(EngineVersion.String);
		let part = new PluginManifestPart();
		part.Kind.Set("Engine");
		manifest.Parts.Add(part);
		let platform = new PluginPlatform();
		platform.Platform.Set(PluginHost.HostPlatform);
		manifest.Platforms.Add(platform);
		Test.Assert(File.WriteAllText(PathJoin(package, PluginManifest.cFileName, .. scope .()), manifest.Write(.. scope .())) case .Ok);

		let entry = new EnabledPlugin();
		entry.Id.Set("lamp");
		entry.Path.Set("Plugins/Lamp");
		project.Settings.Plugins.Add(entry);

		let host = scope List<String>();
		defer { ClearAndDeleteItems!(host); }
		ExportStaging.PluginShaderFolders(project, "", PluginHost.HostPlatform, host);
		Test.Assert(host.Count == 1);
		Test.Assert(host[0] == PathJoin(package, "Data/Engine/Shaders", .. scope .()), host[0]);
		let web = scope List<String>();
		defer { ClearAndDeleteItems!(web); }
		ExportStaging.PluginShaderFolders(project, "", "Web", web);
		Test.Assert(web.IsEmpty, "the plugin is not made for it");

		ClearAndDeleteItems!(project.Settings.Plugins);
		let none = scope List<String>();
		defer { ClearAndDeleteItems!(none); }
		ExportStaging.PluginShaderFolders(project, "", PluginHost.HostPlatform, none);
		Test.Assert(none.IsEmpty, "not enabled");
	}
}

/// A plugin's settings naming an asset, as the audio's name its bus layout.
[Reflect(.All)]
class ChimeSettings : ISerializable
{
	[Setting("Tone", "MeshAsset", "(none)", "Chime")]
	public Guid ToneId = .();

	public void Serialize(ISerializer ar)
	{
		SerializeValue(ar, "toneId", ref ToneId);
	}
}

/// The chime plugin's part, which reads its settings as it loads.
class ChimePart : PluginPart
{
	public ChimeSettings Settings;

	public override StringView PluginId => "chime";
	public override PluginPartKind Kind => .Engine;
	public override void Load(PluginContext context) { Settings = context.Settings<ChimeSettings>(); }
	public override void Unload(PluginContext context) { Settings = null; }
}
