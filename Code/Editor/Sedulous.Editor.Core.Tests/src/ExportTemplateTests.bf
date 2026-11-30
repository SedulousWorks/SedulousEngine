using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.VFS;
using Sedulous.Engine.Project;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Runtime;

namespace Sedulous.Editor.Core.Tests;

/// The export presets, templates and roots: the files round trip and refuse another data
/// version, the host synthesizes from a player directory, the registry resolves by id, by
/// platform and config with the host as the fallback, bundles create, import and remove,
/// and the roots set toggles idempotently.
static class ExportTemplateTests
{
	private static void Scratch(StringView name, String outPath)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), name, outPath);
		RemoveDirectoryRecursive(outPath);
		CreateDirectory(outPath);
	}

	private static void SaveText(StringView dir, StringView name, StringView text)
	{
		let path = PathJoin(dir, name, .. scope .());
		CreateDirectory(PathParent(path, .. scope .()));
		WriteFile(path, .((uint8*)text.Ptr, text.Length)).IgnoreError();
	}

	private static void ForeignPlatform(String outName) => outName.Set((BuildLayout.HostPlatformName == "Win64") ? "Linux64" : "Win64");

	[Test]
	public static void ThePresetSetRoundTripsThroughExportPresetsXml()
	{
		let dir = Scratch("scratch_presets", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let root = scope NativeFileSystem(dir);
		let absent = scope ExportPresetSet();
		Test.Assert(ExportPresetsFile.Load(root, absent) case .Err(.NotFound));

		let defaults = scope ExportPresetSet();
		ExportPresetsFile.Defaults(defaults);
		Test.Assert((defaults.Presets.Count == 1) && (defaults.Presets[0].Platform == BuildLayout.HostPlatformName) && defaults.Presets[0].TemplateId.IsEmpty);

		let written = scope ExportPresetSet();
		let a = new ExportPreset();
		a.Name.Set("Linux Desktop");
		a.Platform.Set("Linux64");
		a.OutputSubdir.Set("Linux64");
		let b = new ExportPreset();
		b.Name.Set("Windows Desktop");
		b.Platform.Set("Win64");
		b.Config.Set("Debug");
		b.StageSymbols = true;
		b.PruneToReachable = true;
		b.TemplateId.Set("sedulous-win64-0.1.0");
		b.PlayerName.Set("MyGame.exe");
		b.OutputSubdir.Set("Win64");
		b.AdditionalFiles.Add(new String("icon.ico"));
		b.AdditionalFiles.Add(new String("config.xml"));
		b.OverridesOrientation = true;
		b.Orientation = .Landscape;
		b.IncludeShaderSource = true;
		let c = new ExportPreset();
		c.Name.Set("Android");
		c.Platform.Set("Android64");
		c.AndroidApplicationId.Set("com.studio.game");
		c.AndroidVersionCode = 12;
		c.AndroidVersionName.Set("1.2");
		c.AndroidLabel.Set("The Game");
		c.AndroidIcon.Set("Branding/icon.png");
		c.AndroidPackage = .Both;
		c.AndroidKeystore.Set("/keys/release.jks");
		c.AndroidKeyAlias.Set("upload");
		written.Presets.Add(a);
		written.Presets.Add(b);
		written.Presets.Add(c);
		Test.Assert(ExportPresetsFile.Save(root, written) case .Ok);

		let loaded = scope ExportPresetSet();
		Test.Assert(ExportPresetsFile.Load(root, loaded) case .Ok);
		Test.Assert(loaded.Presets.Count == 3);
		// The Android fields' defaults.
		Test.Assert((loaded.Presets[0].AndroidVersionCode == 1) && (loaded.Presets[0].AndroidVersionName == "1.0") && (loaded.Presets[0].AndroidPackage == .Apk));
		Test.Assert((loaded.Presets[0].Name == "Linux Desktop") && loaded.Presets[0].TemplateId.IsEmpty && loaded.Presets[0].PlayerName.IsEmpty && !loaded.Presets[0].PruneToReachable);
		let win = loaded.Find("Windows Desktop");
		Test.Assert(win != null);
		Test.Assert((win.Platform == "Win64") && (win.Config == "Debug") && win.StageSymbols && win.PruneToReachable);
		Test.Assert((win.TemplateId == "sedulous-win64-0.1.0") && (win.PlayerName == "MyGame.exe"));
		Test.Assert((win.AdditionalFiles.Count == 2) && (win.AdditionalFiles[0] == "icon.ico") && (win.AdditionalFiles[1] == "config.xml"));
		Test.Assert(win.OverridesOrientation && (win.Orientation == .Landscape));
		Test.Assert(!loaded.Presets[0].OverridesOrientation && (loaded.Presets[0].Orientation == .Any));
		Test.Assert(win.IncludeShaderSource, "keeping shader source round trips");
		Test.Assert(!loaded.Presets[0].IncludeShaderSource, "no shader source by default");
		Test.Assert(loaded.Find("nope") == null);
		let android = loaded.Find("Android");
		Test.Assert(android != null);
		Test.Assert((android.AndroidApplicationId == "com.studio.game") && (android.AndroidVersionCode == 12) && (android.AndroidVersionName == "1.2"));
		Test.Assert((android.AndroidLabel == "The Game") && (android.AndroidIcon == "Branding/icon.png") && (android.AndroidPackage == .Both));
		Test.Assert((android.AndroidKeystore == "/keys/release.jks") && (android.AndroidKeyAlias == "upload"));
		// A copy carries them too.
		let copy = scope ExportPreset();
		android.CopyTo(copy);
		Test.Assert((copy.AndroidApplicationId == "com.studio.game") && (copy.AndroidVersionCode == 12) && (copy.AndroidPackage == .Both) && (copy.AndroidKeyAlias == "upload"));
	}

	[Test]
	public static void AnAndroidApplicationIdIsTwoOrMorePartsOfLettersDigitsAndUnderscores()
	{
		let why = scope String();
		Test.Assert(ExportPreset.CheckAndroidApplicationId("com.studio.game", why) && why.IsEmpty);
		Test.Assert(ExportPreset.CheckAndroidApplicationId("org.my_studio.Game2", why));
		Test.Assert(!ExportPreset.CheckAndroidApplicationId("", why..Clear()) && !why.IsEmpty);
		Test.Assert(!ExportPreset.CheckAndroidApplicationId("game", why..Clear())); // one part
		Test.Assert(!ExportPreset.CheckAndroidApplicationId("com..game", why..Clear())); // an empty part
		Test.Assert(!ExportPreset.CheckAndroidApplicationId("com.studio.", why..Clear())); // a trailing dot
		Test.Assert(!ExportPreset.CheckAndroidApplicationId("com.2studio", why..Clear())); // a part's first is a digit
		Test.Assert(!ExportPreset.CheckAndroidApplicationId("com.my-studio", why..Clear())); // '-'
	}

	/// A preset describes its fields through reflection, each labelled, the sizes with their
	/// range: the MCP preset tools set them through it.
	[Test]
	public static void APresetDescribesItsFieldsThroughReflection()
	{
		let fields = scope List<System.Reflection.FieldInfo>();
		SettingFields.Of(typeof(ExportPreset), fields);
		let keys = scope String();
		for (let field in fields)
		{
			if (!keys.IsEmpty)
				keys.Append(",");
			SettingFields.Key(field, keys);
			Test.Assert(!SettingFields.Setting(field).Value.Label.IsEmpty);
			if (field.Name == "AdditionalFiles")
				Test.Assert(SettingFields.KindOf(field, let kind) && (kind == .TextList));
			if (field.Name == "RenderWidth")
			{
				SettingFields.CountRange(field, let least, let most);
				Test.Assert((least == 0) && (most == 16384));
			}
			if (field.Name == "WindowHeight")
			{
				SettingFields.CountRange(field, let least, let most);
				Test.Assert((least == 1) && (most == 16384));
			}
		}
		Test.Assert(keys == "name,platform,templateId,playerName,outputSubdir,additionalFiles,config,stageSymbols,kind,pruneToReachable,overridesRender,renderWidth,renderHeight,renderFit,overridesWindow,windowWidth,windowHeight,windowMode,windowResizable,presentMode,overridesOrientation,orientation,includeShaderSource,qualityLevelId,androidApplicationId,androidVersionCode,androidVersionName,androidLabel,androidIcon,androidPackage,androidKeystore,androidKeyAlias", keys);
		// The Android app's fields are an Android64 preset's alone; the others are every platform's.
		for (let field in fields)
		{
			let only = field.GetCustomAttribute<PresetPlatformAttribute>();
			if (field.Name.StartsWith("Android"))
				Test.Assert((only case .Ok(let attribute)) && (attribute.Platform == "Android64"), scope $"{field.Name}");
			else
				Test.Assert(only case .Err, scope $"{field.Name}");
		}
	}

	[Test]
	public static void AnotherDataVersionIsRefusedNotDefaulted()
	{
		let dir = Scratch("scratch_presets_v1", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let root = scope NativeFileSystem(dir);
		// A file saved at the current version, its version rewritten: the envelope refuses.
		let written = scope ExportPresetSet();
		let preset = new ExportPreset();
		preset.Name.Set("Legacy");
		written.Presets.Add(preset);
		Test.Assert(ExportPresetsFile.Save(root, written) case .Ok);
		let bytes = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(dir, ExportPresetsFile.cFileName, .. scope .()), bytes) case .Ok);
		let text = scope String(StringView((char8*)bytes.Ptr, bytes.Count));
		let marker = "<u32 name=\"version\">";
		let at = text.IndexOf(marker);
		Test.Assert(at >= 0);
		let close = text.IndexOf('<', at + marker.Length);
		text.Remove(at + marker.Length, close - (at + marker.Length));
		text.Insert(at + marker.Length, "1");
		SaveText(dir, ExportPresetsFile.cFileName, text);
		let loaded = scope ExportPresetSet();
		Test.Assert(ExportPresetsFile.Load(root, loaded) case .Err);
		// The same for a template manifest.
		let template = scope ExportTemplate();
		template.Id.Set("sample-legacy");
		Test.Assert(ExportTemplates.SaveManifest(root, template) case .Ok);
		bytes.Clear();
		Test.Assert(ReadFile(PathJoin(dir, ExportTemplates.cManifestFile, .. scope .()), bytes) case .Ok);
		text.Set(StringView((char8*)bytes.Ptr, bytes.Count));
		let at2 = text.IndexOf(marker);
		let close2 = text.IndexOf('<', at2 + marker.Length);
		text.Remove(at2 + marker.Length, close2 - (at2 + marker.Length));
		text.Insert(at2 + marker.Length, "1");
		SaveText(dir, ExportTemplates.cManifestFile, text);
		Test.Assert(ExportTemplates.LoadManifest(root, scope ExportTemplate()) case .Err);
	}

	[Test]
	public static void TemplateXmlRoundTripsAndTheHostSynthesizesFromThePlayerDirectory()
	{
		let dir = Scratch("scratch_template", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let root = scope NativeFileSystem(dir);
		let t = scope ExportTemplate();
		t.Id.Set("sedulous-win64-release-0.1.0");
		t.Name.Set("Windows Desktop Release 0.1.0");
		t.Platform.Set("Win64");
		t.Config.Set("Release");
		t.Compiler.Set("Beef");
		t.EngineVersion.Set("0.1.0");
		t.PlayerBinary.Set("Sedulous.Engine.Player.Desktop.exe");
		t.Sidecars.Add(new String("SDL3.dll"));
		t.Sidecars.Add(new String("dxcompiler.dll"));
		t.Symbols.Add(new String("Sedulous.Engine.Player.Desktop.pdb"));
		Test.Assert(ExportTemplates.SaveManifest(root, t) case .Ok);
		let loaded = scope ExportTemplate();
		Test.Assert(ExportTemplates.LoadManifest(root, loaded) case .Ok);
		Test.Assert((loaded.Id == "sedulous-win64-release-0.1.0") && (loaded.Platform == "Win64") && (loaded.Config == "Release") && (loaded.Compiler == "Beef"));
		Test.Assert(loaded.PlayerBinary == "Sedulous.Engine.Player.Desktop.exe");
		Test.Assert((loaded.Sidecars.Count == 2) && (loaded.Sidecars[0] == "SDL3.dll") && (loaded.Sidecars[1] == "dxcompiler.dll"));
		Test.Assert((loaded.Symbols.Count == 1) && (loaded.Symbols[0] == "Sedulous.Engine.Player.Desktop.pdb"));
		Test.Assert(loaded.Directory.IsEmpty && !loaded.IsHost, "the runtime fields are not serialized");

		// The host: the shared libraries beside the player are its sidecars; nothing else is,
		// and not the shader compiler, which is the editor's (the player renders from the pack).
		SaveText(dir, "libjoltc.so", "so\n");
		SaveText(dir, "libdxcompiler.so", "so\n");
		SaveText(dir, "libSDL3.so.0", "so\n");
		SaveText(dir, "libdxil.so", "so\n");
		SaveText(dir, "libBeefRT.a", "a\n");
		SaveText(dir, "build.dat", "x\n");
		let host = scope ExportTemplate();
		ExportTemplates.SynthesizeHost(dir, host);
		Test.Assert(host.IsHost && (host.Platform == BuildLayout.HostPlatformName) && (host.Config == BuildLayout.BuildConfigName));
		Test.Assert(host.Id == scope $"host-{BuildLayout.HostPlatformName}-{BuildLayout.BuildConfigName}");
		Test.Assert(host.PlayerBinary == BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .()));
		Test.Assert(host.Directory == dir);
		// A library carried by its soname counts too.
		Test.Assert((host.Sidecars.Count == 2) && (host.Sidecars[0] == "libSDL3.so.0") && (host.Sidecars[1] == "libjoltc.so"), scope $"{host.Sidecars.Count} sidecars");

		// The third-party notices beside the player go with it too.
		SaveText(dir, BuildLayout.cThirdPartyNotices, "notices\n");
		let noticed = scope ExportTemplate();
		ExportTemplates.SynthesizeHost(dir, noticed);
		Test.Assert((noticed.Sidecars.Count == 3) && (noticed.Sidecars[2] == BuildLayout.cThirdPartyNotices), scope $"{noticed.Sidecars.Count} sidecars");
	}

	/// A player's --plugins lines are the plugins it links; anything else it prints (an older
	/// player's version) is none.
	[Test]
	public static void APlayersPluginLinesAreItsPluginsAndNothingElseIs()
	{
		let plugins = scope List<TemplatePlugin>();
		defer { ClearAndDeleteItems!(plugins); }
		ExportTemplates.ParsePlugins("imgui|0.1.0\nnativesample|0.2.0\r\nPlayer 0.1.0-beta (local build)\n\n", plugins);
		Test.Assert((plugins.Count == 2) && (plugins[0].Id == "imgui") && (plugins[0].Version == "0.1.0"));
		Test.Assert((plugins[1].Id == "nativesample") && (plugins[1].Version == "0.2.0"), "a CR is not part of it");
	}

#if BF_PLATFORM_LINUX
	/// A created template records the plugins its player links (asked with --plugins) and carries
	/// each one's Plugin.xml and deploy files for its platform under plugins/<id>/; a player from
	/// before the flag answers its version, and the template lists none.
	[Test]
	public static void ACreatedTemplateRecordsItsPlayersPluginsAndCarriesTheirFiles()
	{
		let basePath = Scratch("scratch_plugintmpl", .. scope .());
		let outFolder = Scratch("scratch_plugintmpl_bundle", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(outFolder); }
		let buildDir = PathJoin(PathJoin(basePath, scope $"Release_{BuildLayout.HostPlatformName}", .. scope .()), BuildLayout.cPlayerBaseName, .. scope .());
		CreateDirectory(buildDir);
		let player = PathJoin(buildDir, BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .()), .. scope .());
		SaveText(buildDir, BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .()),
			"#!/bin/sh\nif [ \"$1\" = \"--plugins\" ]; then echo 'imgui|0.1.0'; else echo 'Player 0.1.0'; fi\n");
		let result = scope ProcessResult();
		Sedulous.Core.Process.Run("/bin/chmod", scope StringView[]("+x", player), result);
		Test.Assert(result.ExitCode == 0);

		// The package: its manifest deploys a library on this platform.
		let packages = PathJoin(basePath, "Plugins", .. scope .());
		let manifest = scope PluginManifest();
		manifest.Id.Set("imgui");
		manifest.Version.Set("0.1.0");
		manifest.EngineVersion.Set("0.1");
		let platform = new PluginPlatform();
		platform.Platform.Set(BuildLayout.HostPlatformName);
		platform.Deploy.Add(new .("libimgui_extra.so"));
		manifest.Platforms.Add(platform);
		SaveText(PathJoin(packages, "Imgui", .. scope .()), "Plugin.xml", manifest.Write(.. scope .()));
		SaveText(PathJoin(packages, "Imgui", .. scope .()), "libimgui_extra.so", "so\n");

		var identity = TemplateIdentity();
		identity.PluginsRoot = packages;
		let createdDir = scope String();
		Test.Assert(ExportTemplates.Create(buildDir, outFolder, .ExportFolder, null, createdDir, identity) case .Ok);
		let made = scope ExportTemplate();
		Test.Assert(ExportTemplates.LoadManifest(scope NativeFileSystem(createdDir), made) case .Ok);
		Test.Assert((made.Plugins.Count == 1) && (made.Plugins[0].Id == "imgui") && (made.Plugins[0].Version == "0.1.0"));
		Test.Assert(made.FindPlugin("imgui") != null);
		Test.Assert(FileExists(PathJoin(createdDir, "plugins/imgui/Plugin.xml", .. scope .())));
		Test.Assert(FileExists(PathJoin(createdDir, "plugins/imgui/libimgui_extra.so", .. scope .())), "its deploy file");

		// The host template beside a build lists them too.
		let host = scope ExportTemplate();
		ExportTemplates.SynthesizeHost(buildDir, host);
		Test.Assert((host.Plugins.Count == 1) && (host.Plugins[0].Id == "imgui"));

		// A player from before --plugins answers its version: no plugins, and nothing started.
		SaveText(buildDir, BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .()), "#!/bin/sh\necho 'Player 0.0.9'\n");
		let older = scope List<TemplatePlugin>();
		defer { ClearAndDeleteItems!(older); }
		ExportTemplates.ReadPlayerPlugins(player, older);
		Test.Assert(older.IsEmpty);
	}
#endif

	[Test]
	public static void TheRegistryResolvesByIdByPlatformAndFallsBackToTheHost()
	{
		let rootDir = Scratch("scratch_templates_root", .. scope .());
		let hostDir = Scratch("scratch_host_playerdir", .. scope .());
		defer { RemoveDirectoryRecursive(rootDir); RemoveDirectoryRecursive(hostDir); }
		let foreignPlatform = ForeignPlatform(.. scope .());
		let rootFs = scope NativeFileSystem(rootDir);
		let foreign = scope ExportTemplate();
		foreign.Id.Set("sedulous-foreign-0.1.0");
		foreign.Platform.Set(foreignPlatform);
		foreign.PlayerBinary.Set("Sedulous.Engine.Player.Desktop");
		CreateDirectory(PathJoin(rootDir, "foreign-template", .. scope .()));
		Test.Assert(ExportTemplates.SaveManifest(rootFs, foreign, "foreign-template/template.xml") case .Ok);

		let registry = scope TemplateRegistry();
		registry.Refresh(rootDir, hostDir);
		Test.Assert(registry.Count == 2, "the imported foreign plus the synthesized host");
		let byId = registry.FindById("sedulous-foreign-0.1.0");
		Test.Assert((byId != null) && (byId.Directory == PathJoin(rootDir, "foreign-template", .. scope .())));
		Test.Assert(registry.FindBy(foreignPlatform, "Release") == byId);
		Test.Assert(registry.FindBy(foreignPlatform, "") == byId, "an empty config is Release");
		let host = registry.FindBy(BuildLayout.HostPlatformName, BuildLayout.BuildConfigName);
		Test.Assert((host != null) && host.IsHost);
		let preset = scope ExportPreset();
		preset.Platform.Set(foreignPlatform);
		Test.Assert(registry.Resolve(preset) == byId, "a blank template id resolves by platform and config");
		preset.TemplateId.Set("sedulous-foreign-0.1.0");
		Test.Assert(registry.Resolve(preset) == byId);
		let none = scope ExportPreset();
		none.Platform.Set("Nonexistent64");
		Test.Assert(registry.Resolve(none) == null);
	}

	[Test]
	public static void AnImportedTemplateOutRanksTheHostForTheHostPlatform()
	{
		let rootDir = Scratch("scratch_templates_hostwin", .. scope .());
		let hostDir = Scratch("scratch_host_playerdir2", .. scope .());
		defer { RemoveDirectoryRecursive(rootDir); RemoveDirectoryRecursive(hostDir); }
		let rootFs = scope NativeFileSystem(rootDir);
		let imported = scope ExportTemplate();
		imported.Id.Set("sedulous-host-import");
		imported.Platform.Set(BuildLayout.HostPlatformName);
		imported.Config.Set(BuildLayout.BuildConfigName);
		imported.PlayerBinary.Set("Sedulous.Engine.Player.Desktop");
		CreateDirectory(PathJoin(rootDir, "host-template", .. scope .()));
		Test.Assert(ExportTemplates.SaveManifest(rootFs, imported, "host-template/template.xml") case .Ok);
		let registry = scope TemplateRegistry();
		registry.Refresh(rootDir, hostDir);
		Test.Assert(registry.Count == 2);
		let byPlatform = registry.FindBy(BuildLayout.HostPlatformName, BuildLayout.BuildConfigName);
		Test.Assert((byPlatform != null) && !byPlatform.IsHost && (byPlatform.Id == "sedulous-host-import"));
		let host = registry.FindById(scope $"host-{BuildLayout.HostPlatformName}-{BuildLayout.BuildConfigName}");
		Test.Assert((host != null) && host.IsHost);
	}

	[Test]
	public static void ImportInstallsABundleTheRegistryThenResolvesAndRemoveDropsIt()
	{
		let src = Scratch("scratch_tmpl_src", .. scope .());
		let root = Scratch("scratch_tmpl_root2", .. scope .());
		defer { RemoveDirectoryRecursive(src); RemoveDirectoryRecursive(root); }
		let srcFs = scope NativeFileSystem(src);
		let t = scope ExportTemplate();
		t.Id.Set("sedulous-win64-import");
		t.Platform.Set("Win64");
		t.PlayerBinary.Set("Sedulous.Engine.Player.Desktop.exe");
		t.Sidecars.Add(new String("SDL3.dll"));
		Test.Assert(ExportTemplates.SaveManifest(srcFs, t) case .Ok);
		SaveText(src, "Sedulous.Engine.Player.Desktop.exe", "exe\n");
		SaveText(src, "SDL3.dll", "dll\n");
		let importedId = scope String();
		Test.Assert(ExportTemplates.Import(src, root, importedId) case .Ok);
		Test.Assert(importedId == "sedulous-win64-import");
		let registry = scope TemplateRegistry();
		registry.Refresh(root, src);
		let found = registry.FindById("sedulous-win64-import");
		Test.Assert((found != null) && (found.Platform == "Win64") && (found.Sidecars.Count == 1) && (found.Sidecars[0] == "SDL3.dll"));
		Test.Assert(found.Directory == PathJoin(root, "sedulous-win64-import", .. scope .()));
		Test.Assert(FileExists(PathJoin(found.Directory, "SDL3.dll", .. scope .())), "the bundle's files came along");
		let empty = Scratch("scratch_tmpl_empty", .. scope .());
		defer RemoveDirectoryRecursive(empty);
		Test.Assert(ExportTemplates.Import(empty, root) case .Err);

		// Remove deletes the bundle; the registry then drops it.
		Test.Assert(ExportTemplates.Remove(root, "sedulous-win64-import") case .Ok);
		Test.Assert(ExportTemplates.Remove(root, "sedulous-win64-import") case .Err(.NotFound));
		Test.Assert(ExportTemplates.Remove(root, "") case .Err(.InvalidArgument));
		registry.Refresh(root, src);
		Test.Assert(registry.FindById("sedulous-win64-import") == null);
	}

	/// A created template may take an identity of its own: a second bundle for one platform
	/// (the Steam Deck build) sits beside the canonical one instead of replacing it.
	[Test]
	public static void ACreatedTemplateMayTakeAnIdNameAndNotesOfItsOwn()
	{
		let basePath = Scratch("scratch_identitytmpl", .. scope .());
		let root = Scratch("scratch_identitytmpl_root", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(root); }
		let buildDir = PathJoin(PathJoin(basePath, scope $"Release_{BuildLayout.HostPlatformName}", .. scope .()), BuildLayout.cPlayerBaseName, .. scope .());
		CreateDirectory(buildDir);
		SaveText(buildDir, BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .()), "#!player\n");

		let canonicalId = scope String();
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, canonicalId) case .Ok);
		var identity = TemplateIdentity();
		identity.Id = "sedulous-steamdeck-release-test";
		identity.Name = "Steam Deck test";
		identity.Notes = "built for an older glibc";
		identity.Icon = "handheld";
		let deckId = scope String();
		let deckDir = scope String();
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, deckId, deckDir, identity) case .Ok);

		Test.Assert(deckId == "sedulous-steamdeck-release-test");
		Test.Assert(DirectoryExists(PathJoin(root, canonicalId, .. scope .())), "the canonical bundle stays");
		Test.Assert(deckDir == PathJoin(root, deckId, .. scope .()));
		let manifest = scope ExportTemplate();
		Test.Assert(ExportTemplates.LoadManifest(scope NativeFileSystem(deckDir), manifest) case .Ok);
		Test.Assert((manifest.Id == deckId) && (manifest.Name == "Steam Deck test") && (manifest.Notes == "built for an older glibc"));
		Test.Assert(manifest.Platform == BuildLayout.HostPlatformName, "the platform is still read off the build");
	}

	/// A template carries its own icon (icon.svg, named by its manifest), which the editor shows
	/// it by: its platform's built-in one unless its maker names another (the Deck build's
	/// `handheld`) or gives an .svg; an unknown name or a missing .svg refuses the template before
	/// anything is written. The host template, and a manifest from before icons, show the
	/// platform's built-in icon.
	[Test]
	public static void ACreatedTemplateCarriesItsIconThePlatformsUnlessOneIsNamed()
	{
		let basePath = Scratch("scratch_icontmpl", .. scope .());
		let outFolder = Scratch("scratch_icontmpl_bundle", .. scope .());
		let root = Scratch("scratch_icontmpl_root", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(outFolder); RemoveDirectoryRecursive(root); }
		let buildDir = PathJoin(PathJoin(basePath, scope $"Release_{BuildLayout.HostPlatformName}", .. scope .()), BuildLayout.cPlayerBaseName, .. scope .());
		CreateDirectory(buildDir);
		SaveText(buildDir, BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .()), "#!player\n");

		// The icon the bundle's manifest names, as the editor reads it.
		void BundledIcon(String outSvg)
		{
			let manifest = scope ExportTemplate();
			Test.Assert(ExportTemplates.LoadManifest(scope NativeFileSystem(outFolder), manifest) case .Ok);
			Test.Assert(manifest.Icon == TemplateIcons.cIconFile);
			manifest.Directory.Set(outFolder);
			TemplateIcons.SvgFor(manifest, outSvg);
		}

		// No icon named: the platform's built-in one, in the bundle and named by the manifest.
		Test.Assert(ExportTemplates.Create(buildDir, outFolder, .ExportFolder) case .Ok);
		let platformIcon = TemplateIcons.BuiltInSvg(TemplateIcons.DefaultName(BuildLayout.HostPlatformName));
		Test.Assert(!platformIcon.IsEmpty);
		Test.Assert(BundledIcon(.. scope .()) == platformIcon);

		// Each export platform's own icon; a platform not among them gets the plain desktop.
		Test.Assert(TemplateIcons.DefaultName("Android64") == "phone");
		Test.Assert(TemplateIcons.DefaultName("Web") == "web");
		Test.Assert(TemplateIcons.DefaultName("Mac64") == "desktop");
		Test.Assert(ExportPlatform.List(.. scope .()) == "Linux64, Win64, Web, Android64");

		// A built-in one by name: the Deck build's handheld.
		var identity = TemplateIdentity();
		identity.Icon = "handheld";
		Test.Assert(ExportTemplates.Create(buildDir, outFolder, .ExportFolder, null, null, identity) case .Ok);
		Test.Assert(BundledIcon(.. scope .()) == TemplateIcons.BuiltInSvg("handheld"));

		// An .svg of the maker's own, copied in.
		let own = "<svg viewBox=\"0 0 24 24\"><circle cx=\"12\" cy=\"12\" r=\"9\"/></svg>";
		SaveText(buildDir, "own.svg", own);
		identity.Icon = PathJoin(buildDir, "own.svg", .. scope .());
		Test.Assert(ExportTemplates.Create(buildDir, outFolder, .ExportFolder, null, null, identity) case .Ok);
		let got = BundledIcon(.. scope .());
		Test.Assert(got == own, got);

		// An unknown name, or an .svg that is not there, refuses the template, and refuses it
		// before an installed bundle of that id is replaced.
		let installedId = scope String();
		let installedDir = scope String();
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, installedId, installedDir) case .Ok);
		identity.Icon = "toaster";
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, null, null, identity) case .Err(.InvalidArgument));
		identity.Icon = "/nowhere/at/all.svg";
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, null, null, identity) case .Err(.NotFound));
		Test.Assert(FileExists(PathJoin(installedDir, TemplateIcons.cIconFile, .. scope .())), "the installed bundle stays whole");

		// The host template (no bundle icon) and an unreadable icon show the platform's built-in one.
		let host = scope ExportTemplate();
		host.Platform.Set("Web");
		host.IsHost = true;
		Test.Assert(TemplateIcons.SvgFor(host, .. scope .()) == TemplateIcons.BuiltInSvg("web"));
		host.Icon.Set("gone.svg");
		host.Directory.Set(outFolder);
		Test.Assert(TemplateIcons.SvgFor(host, .. scope .()) == TemplateIcons.BuiltInSvg("web"));
	}

	/// Installing an id replaces its bundle whole: a sidecar the new build no longer has does
	/// not linger to ship with every export. An import replaces it too, except a bundle
	/// re-imported from where it is installed, which is its own source.
	[Test]
	public static void ReinstallingATemplateReplacesItsBundleWhole()
	{
		let basePath = Scratch("scratch_reinstalltmpl", .. scope .());
		let root = Scratch("scratch_reinstalltmpl_root", .. scope .());
		let copy = Scratch("scratch_reinstalltmpl_copy", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(root); RemoveDirectoryRecursive(copy); }
		let buildDir = PathJoin(PathJoin(basePath, scope $"Release_{BuildLayout.HostPlatformName}", .. scope .()), BuildLayout.cPlayerBaseName, .. scope .());
		CreateDirectory(buildDir);
		let playerName = BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .());
		SaveText(buildDir, playerName, "#!player\n");
		SaveText(buildDir, "libkept.so", "kept\n");
		SaveText(buildDir, "libstale.so", "stale\n");

		let id = scope String();
		let dir = scope String();
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, id, dir) case .Ok);
		Test.Assert(FileExists(PathJoin(dir, "libstale.so", .. scope .())));

		// The next build drops a library: the reinstall drops it too.
		File.Delete(PathJoin(buildDir, "libstale.so", .. scope .())).IgnoreError();
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, id, dir) case .Ok);
		Test.Assert(!FileExists(PathJoin(dir, "libstale.so", .. scope .())), "the stale sidecar is gone");
		Test.Assert(FileExists(PathJoin(dir, "libkept.so", .. scope .())));

		// An import over an installed bundle replaces it the same way.
		SaveText(dir, "leftover.txt", "x\n");
		Test.Assert(ExportTemplates.Create(buildDir, copy, .ExportFolder) case .Ok);
		Test.Assert(ExportTemplates.Import(copy, root) case .Ok);
		Test.Assert(!FileExists(PathJoin(dir, "leftover.txt", .. scope .())), "the import replaced the bundle");

		// Re-importing a bundle from where it is installed keeps it: it is its own source.
		Test.Assert(ExportTemplates.Import(dir, root) case .Ok);
		Test.Assert(FileExists(PathJoin(dir, playerName, .. scope .())) && FileExists(PathJoin(dir, "template.xml", .. scope .())));
	}

	[Test]
	public static void CreatePackagesABuildDirectoryAndTheRegistryThenResolvesIt()
	{
		let basePath = Scratch("scratch_createtmpl", .. scope .());
		let root = Scratch("scratch_createtmpl_root", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(root); }
		// A Beef build directory: <build>/ShippingRelease_<Platform>/<Player>/, the shipping
		// build that is the Release template.
		let buildDir = PathJoin(PathJoin(basePath, scope $"ShippingRelease_{BuildLayout.HostPlatformName}", .. scope .()), BuildLayout.cPlayerBaseName, .. scope .());
		CreateDirectory(buildDir);
		let playerName = BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .());
		SaveText(buildDir, playerName, "#!player\n");
#if !BF_PLATFORM_WINDOWS
		chmod(PathJoin(buildDir, playerName, .. scope .()).CStr(), 493); // 0755, as a build leaves it
#endif
		SaveText(buildDir, "libfoo.so", "foo\n");
		SaveText(buildDir, "libBeefRT.a", "not a sidecar\n");
		let createdId = scope String();
		let createdDir = scope String();
		Test.Assert(ExportTemplates.Create(buildDir, root, .Install, createdId, createdDir) case .Ok);
		let expectedId = scope $"sedulous-{scope String(BuildLayout.HostPlatformName)..ToLower()}-release-{EngineVersion.String}";
		Test.Assert(createdId == expectedId, scope $"{createdId}");
		Test.Assert(createdDir == PathJoin(root, createdId, .. scope .()));
		Test.Assert(FileExists(PathJoin(createdDir, "template.xml", .. scope .())) && FileExists(PathJoin(createdDir, playerName, .. scope .())) && FileExists(PathJoin(createdDir, "libfoo.so", .. scope .())));
		Test.Assert(!FileExists(PathJoin(createdDir, "libBeefRT.a", .. scope .())), "the static archive is not a sidecar");
#if !BF_PLATFORM_WINDOWS
		Test.Assert(access(PathJoin(createdDir, playerName, .. scope .()).CStr(), 1) == 0, "the player is still executable in the template");
		Test.Assert(access(PathJoin(createdDir, "libfoo.so", .. scope .()).CStr(), 1) != 0, "and nothing became executable that was not");
#endif
		let manifest = scope ExportTemplate();
		Test.Assert(ExportTemplates.LoadManifest(scope NativeFileSystem(createdDir), manifest) case .Ok);
		Test.Assert((manifest.Config == "Release") && (manifest.Compiler == "Beef") && (manifest.Platform == BuildLayout.HostPlatformName));
		Test.Assert((manifest.Sidecars.Count == 1) && (manifest.Sidecars[0] == "libfoo.so"));
		let registry = scope TemplateRegistry();
		registry.Refresh(root, basePath);
		let found = registry.FindById(createdId);
		Test.Assert((found != null) && !found.IsHost && (found.Config == "Release"));
		Test.Assert(registry.FindBy(BuildLayout.HostPlatformName, "Release") == found);

		// A plain Release build carries the profiler: the Profile template, beside it.
		let profileBuild = PathJoin(PathJoin(basePath, scope $"Release_{BuildLayout.HostPlatformName}", .. scope .()), BuildLayout.cPlayerBaseName, .. scope .());
		CreateDirectory(profileBuild);
		SaveText(profileBuild, playerName, "#!player\n");
		let profileId = scope String();
		Test.Assert(ExportTemplates.Create(profileBuild, root, .Install, profileId) case .Ok);
		Test.Assert(profileId == scope $"sedulous-{scope String(BuildLayout.HostPlatformName)..ToLower()}-profile-{EngineVersion.String}", scope $"{profileId}");
		registry.Refresh(root, basePath);
		Test.Assert(registry.FindBy(BuildLayout.HostPlatformName, "Release") == registry.FindById(createdId), "the shipping one is still the Release template");
	}

	[Test]
	public static void CreateExportFolderModeWritesASelfContainedBundle()
	{
		let basePath = Scratch("scratch_createtmpl_out", .. scope .());
		let outFolder = Scratch("scratch_createtmpl_bundle", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(outFolder); }
		let buildDir = PathJoin(PathJoin(basePath, scope $"Debug_{BuildLayout.HostPlatformName}", .. scope .()), BuildLayout.cPlayerBaseName, .. scope .());
		CreateDirectory(buildDir);
		let playerName = BuildLayout.ExecutableName(BuildLayout.cPlayerBaseName, .. scope .());
		SaveText(buildDir, playerName, "#!player\n");
		let createdId = scope String();
		let createdDir = scope String();
		Test.Assert(ExportTemplates.Create(buildDir, outFolder, .ExportFolder, createdId, createdDir) case .Ok);
		Test.Assert(createdDir == outFolder);
		Test.Assert(FileExists(PathJoin(outFolder, "template.xml", .. scope .())) && FileExists(PathJoin(outFolder, playerName, .. scope .())));
		let manifest = scope ExportTemplate();
		Test.Assert(ExportTemplates.LoadManifest(scope NativeFileSystem(outFolder), manifest) case .Ok);
		Test.Assert(manifest.Config == "Debug", "from the build directory's name");
		let emptyBuild = PathJoin(basePath, "empty", .. scope .());
		CreateDirectory(emptyBuild);
		Test.Assert(ExportTemplates.Create(emptyBuild, outFolder, .ExportFolder) case .Err(.NotFound), "no player, no template");
	}

	[Test]
	public static void CreateRecognisesAWebBuildDirectory()
	{
		let basePath = Scratch("scratch_createtmpl_web", .. scope .());
		let root = Scratch("scratch_createtmpl_web_root", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(root); }
		// The web player lands in its project's dist/: the page, the script and the module.
		let distDir = PathJoin(basePath, "dist", .. scope .());
		CreateDirectory(distDir);
		let page = scope $"{BuildLayout.cWebPlayerBaseName}.html";
		SaveText(distDir, page, "<html></html>\n");
		SaveText(distDir, scope $"{BuildLayout.cWebPlayerBaseName}.js", "js\n");
		SaveText(distDir, scope $"{BuildLayout.cWebPlayerBaseName}.wasm", "wasm\n");
		SaveText(distDir, "serve.py", "print()\n");
		SaveText(distDir, BuildLayout.cWebLogoName, "<svg/>\n");
		SaveText(distDir, BuildLayout.cThirdPartyNotices, "notices\n");
		let createdId = scope String();
		let createdDir = scope String();
		Test.Assert(ExportTemplates.Create(distDir, root, .Install, createdId, createdDir) case .Ok);
		Test.Assert(createdId == scope $"sedulous-web-release-{EngineVersion.String}", scope $"{createdId}");
		// The profiling build writes beside it, to dist-profile: the Profile template.
		let profileDist = PathJoin(basePath, BuildLayout.cWebProfileDist, .. scope .());
		CreateDirectory(profileDist);
		SaveText(profileDist, page, "<html></html>\n");
		SaveText(profileDist, scope $"{BuildLayout.cWebPlayerBaseName}.js", "js\n");
		SaveText(profileDist, scope $"{BuildLayout.cWebPlayerBaseName}.wasm", "wasm\n");
		let profileId = scope String();
		Test.Assert(ExportTemplates.Create(profileDist, root, .Install, profileId) case .Ok);
		Test.Assert(profileId == scope $"sedulous-web-profile-{EngineVersion.String}", scope $"{profileId}");
		let manifest = scope ExportTemplate();
		Test.Assert(ExportTemplates.LoadManifest(scope NativeFileSystem(createdDir), manifest) case .Ok);
		Test.Assert((manifest.Platform == "Web") && (manifest.PlayerBinary == page) && (manifest.Compiler == "Emscripten"));
		Test.Assert(manifest.Sidecars.Count == 5, scope $"{manifest.Sidecars.Count} web parts");
		Test.Assert(FileExists(PathJoin(createdDir, BuildLayout.cThirdPartyNotices, .. scope .())), "the third-party notices ship with it");
		Test.Assert(FileExists(PathJoin(createdDir, "serve.py", .. scope .())), "the export's server ships with the page");
		Test.Assert(FileExists(PathJoin(createdDir, BuildLayout.cWebLogoName, .. scope .())), "and the loading card's logo");
		Test.Assert(FileExists(PathJoin(createdDir, scope $"{BuildLayout.cWebPlayerBaseName}.wasm", .. scope .())));
	}

	/// An Android build's player folder (Tools/android-app.sh --template stages it beside the build):
	/// the library the app loads and the app's Gradle project, its files in folders of their own.
	[Test]
	public static void CreateRecognisesAnAndroidPlayerFolder()
	{
		let basePath = Scratch("scratch_createtmpl_android", .. scope .());
		let root = Scratch("scratch_createtmpl_android_root", .. scope .());
		defer { RemoveDirectoryRecursive(basePath); RemoveDirectoryRecursive(root); }
		// The build directory names the config, and its Beef platform is Android's.
		let playerDir = PathJoin(PathJoin(basePath, scope $"ShippingRelease_{BuildLayout.cAndroidBuildPlatform}", .. scope .()), "AndroidPlayer", .. scope .());
		CreateDirectory(playerDir);
		let config = scope String();
		let platform = scope String();
		BuildLayout.ParseBuildDirectory(playerDir, config, platform);
		Test.Assert((config == "ShippingRelease") && (platform == "Android64"), scope $"{config} {platform}");

		SaveText(playerDir, "libmain.so", "elf\n");
		SaveText(playerDir, BuildLayout.cThirdPartyNotices, "notices\n");
		let project = PathJoin(playerDir, BuildLayout.cAndroidProjectFolder, .. scope .());
		CreateDirectory(PathJoin(project, "app/src/main", .. scope .()));
		CreateDirectory(PathJoin(project, "sdl-java/org/libsdl/app", .. scope .()));
		SaveText(project, "settings.gradle", "settings\n");
		SaveText(project, "app/build.gradle", "app\n");
		SaveText(project, "app/src/main/AndroidManifest.xml", "<manifest/>\n");
		SaveText(project, "sdl-java/org/libsdl/app/SDLActivity.java", "class SDLActivity {}\n");

		let createdId = scope String();
		let createdDir = scope String();
		Test.Assert(ExportTemplates.Create(playerDir, root, .Install, createdId, createdDir) case .Ok);
		Test.Assert(createdId == scope $"sedulous-android64-release-{EngineVersion.String}", scope $"{createdId}");
		let manifest = scope ExportTemplate();
		Test.Assert(ExportTemplates.LoadManifest(scope NativeFileSystem(createdDir), manifest) case .Ok);
		Test.Assert((manifest.Platform == "Android64") && (manifest.PlayerBinary == "libmain.so") && (manifest.Config == "Release"));
		Test.Assert(manifest.Sidecars.Count == 5, scope $"{manifest.Sidecars.Count} parts");
		Test.Assert(manifest.Sidecars.Contains("android/sdl-java/org/libsdl/app/SDLActivity.java"));
		Test.Assert(FileExists(PathJoin(createdDir, "android/app/src/main/AndroidManifest.xml", .. scope .())), "a part in folders of its own");
		Test.Assert(FileExists(PathJoin(createdDir, "libmain.so", .. scope .())));
		Test.Assert(FileExists(PathJoin(createdDir, BuildLayout.cThirdPartyNotices, .. scope .())));
		Test.Assert(TemplateIcons.SvgFor(manifest, .. scope .()) == TemplateIcons.BuiltInSvg("phone"), "the phone's icon");

		// The player each platform's build makes of a base name.
		Test.Assert(ExportPlatform.PlayerFile("Android64", "main", .. scope .()) == "libmain.so");
		Test.Assert(ExportPlatform.PlayerFile("Win64", "Player", .. scope .()) == "Player.exe");
		Test.Assert(ExportPlatform.PlayerFile("Mac64", "Player", .. scope .()) == "Player");
	}

	[Test]
	public static void FindByResolvesExactAndFallsBackPreferringRelease()
	{
		let rootDir = Scratch("scratch_findby_root", .. scope .());
		let hostDir = Scratch("scratch_findby_host", .. scope .());
		defer { RemoveDirectoryRecursive(rootDir); RemoveDirectoryRecursive(hostDir); }
		let platform = ForeignPlatform(.. scope .());
		let rootFs = scope NativeFileSystem(rootDir);
		for (let (id, config, subdir) in scope (StringView, StringView, StringView)[](("sedulous-dbg", "Debug", "dbg"), ("sedulous-rel", "Release", "rel")))
		{
			let t = scope ExportTemplate();
			t.Id.Set(id);
			t.Platform.Set(platform);
			t.Config.Set(config);
			t.PlayerBinary.Set("Sedulous.Engine.Player.Desktop");
			CreateDirectory(PathJoin(rootDir, subdir, .. scope .()));
			Test.Assert(ExportTemplates.SaveManifest(rootFs, t, PathJoin(subdir, "template.xml", .. scope .())) case .Ok);
		}
		let registry = scope TemplateRegistry();
		registry.Refresh(rootDir, hostDir);
		let dbg = registry.FindById("sedulous-dbg");
		let rel = registry.FindById("sedulous-rel");
		Test.Assert((dbg != null) && (rel != null));
		Test.Assert(registry.FindBy(platform, "Debug") == dbg);
		Test.Assert(registry.FindBy(platform, "Release") == rel);
		Test.Assert(registry.FindBy(platform, "Test") == rel, "no exact match: Release preferred");
		Test.Assert(registry.FindBy(platform, "") == rel);
		let preset = scope ExportPreset();
		preset.Platform.Set(platform);
		preset.Config.Set("Debug");
		Test.Assert(registry.Resolve(preset) == dbg);
	}

	[Test]
	public static void ResolveRootPrefersAnExplicitOverride()
	{
		Test.Assert(ExportTemplates.ResolveRoot("/explicit/templates", .. scope .()) == "/explicit/templates");
		let resolved = ExportTemplates.ResolveRoot("", .. scope .());
		Test.Assert(!resolved.IsEmpty, "the environment or the user data default");
	}

	[Test]
	public static void EngineMatchesFlagsAMismatchAndPassesHostAndUnstamped()
	{
		let host = scope ExportTemplate();
		ExportTemplates.SynthesizeHost(Directory.GetCurrentDirectory(.. scope .()), host);
		Test.Assert(ExportTemplates.EngineMatches(host));
		let unstamped = scope ExportTemplate();
		Test.Assert(ExportTemplates.EngineMatches(unstamped));
		let foreign = scope ExportTemplate();
		foreign.EngineVersion.Set("9.9.9");
		Test.Assert(!ExportTemplates.EngineMatches(foreign));
	}

	[Test]
	public static void EditorExportSettingsRoundTripsThroughTheStore()
	{
		EditorSerializables.RegisterAll();
		let dir = Scratch("scratch_export_settings", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let fs = scope NativeFileSystem(dir);
		let store = scope Sedulous.Settings.Settings();
		store.Section<EditorExportSettings>().TemplatesRoot.Set("/shared/templates");
		Test.Assert(EditorSettingsStore.Save(fs, store) case .Ok);
		let loaded = scope Sedulous.Settings.Settings();
		Test.Assert(EditorSettingsStore.Load(fs, loaded) case .Ok);
		Test.Assert(loaded.Find<EditorExportSettings>().TemplatesRoot == "/shared/templates");
	}

	[Test]
	public static void ThePresetsControllerLoadsDefaultsEditsWithUniqueNamesAndSaves()
	{
		let dir = Scratch("scratch_presets_controller", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let fs = scope NativeFileSystem(dir);
		let controller = scope ExportPresetsController();
		controller.Load(fs);
		Test.Assert(controller.Count == 1, "no file: the host default");
		let preset = scope ExportPreset();
		preset.Name.Set("Steam");
		preset.Platform.Set("Win64");
		let index = controller.Add(preset);
		Test.Assert((index == 1) && (controller.At(1).Name == "Steam"));
		Test.Assert(controller.Add(preset) == 2);
		Test.Assert(controller.At(2).Name == "Steam Copy");
		Test.Assert(controller.Duplicate(1) == 3);
		Test.Assert(controller.At(3).Name == "Steam Copy 2");
		preset.Name.Set("Steam");
		controller.Update(1, preset);
		Test.Assert(controller.At(1).Name == "Steam", "its own name is not taken by itself");
		controller.Update(2, preset);
		Test.Assert(controller.At(2).Name == "Steam Copy", "taken by index 1");
		controller.Remove(3);
		Test.Assert(controller.Count == 3);
		Test.Assert(controller.Save(fs) case .Ok);
		let reloaded = scope ExportPresetsController();
		reloaded.Load(fs);
		Test.Assert((reloaded.Count == 3) && (reloaded.At(2).Name == "Steam Copy"));
	}

	[Test]
	public static void UnreadablePresetsAreSetAsideBeforeTheDefaultsAreSavedNeverWrittenOver()
	{
		let dir = Scratch("scratch_presets_damaged", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let fs = scope NativeFileSystem(dir);
		let damaged = "<presets><preset name=\"Web\"";
		Test.Assert(fs.Save(ExportPresetsFile.cFileName, .((uint8*)damaged.Ptr, damaged.Length)) case .Ok);

		let controller = scope ExportPresetsController();
		controller.Load(fs);
		Test.Assert(controller.Count == 1, "the defaults, so the panel has something to show");
		Test.Assert(controller.LoadProblem.Contains("export_presets.xml.unreadable"));
		let aside = scope String(ExportPresetsFile.cFileName)..Append(".unreadable");
		let kept = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(dir, aside, .. scope .()), kept) case .Ok);
		Test.Assert(kept.Count == damaged.Length);

		// Saving now writes the presets file afresh; the damaged one stays beside it.
		Test.Assert(controller.Save(fs) case .Ok);
		let reloaded = scope ExportPresetsController();
		reloaded.Load(fs);
		Test.Assert(reloaded.LoadProblem.IsEmpty);
		Test.Assert(fs.Exists(aside));
	}

	[Test]
	public static void UnreadableEditorSettingsAreSetAsideBeforeAnythingSavesOverThem()
	{
		EditorSerializables.RegisterAll();
		let dir = Scratch("scratch_editor_settings_damaged", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let fs = scope NativeFileSystem(dir);
		let damaged = "<settings><sections";
		Test.Assert(fs.Save(EditorSettingsStore.cFileName, .((uint8*)damaged.Ptr, damaged.Length)) case .Ok);

		let store = scope Sedulous.Settings.Settings();
		let loaded = EditorSettingsStore.Load(fs, store);
		Test.Assert(loaded case .Err);
		Test.Assert(!(loaded case .Err(.NotFound)));
		Test.Assert(!fs.Exists(EditorSettingsStore.cFileName));
		Test.Assert(fs.Exists(scope String(EditorSettingsStore.cFileName)..Append(".unreadable")));
	}

	/// A load that could not set an unreadable file aside left it in place, and the next save replaced
	/// it with the defaults: the recent projects and every other section it held, gone.
	[Test]
	public static void ASettingsFileThatDoesNotReadIsNotSavedOver()
	{
		EditorSerializables.RegisterAll();
		let dir = Scratch("scratch_editor_settings_unreadable", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let fs = scope NativeFileSystem(dir);
		let junk = "<not settings";
		Test.Assert(fs.Save(EditorSettingsStore.cFileName, .((uint8*)junk.Ptr, junk.Length)) case .Ok);
		let store = scope Sedulous.Settings.Settings();
		Test.Assert(EditorSettingsStore.Save(fs, store) case .Err(.AlreadyExists));
		let kept = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(dir, EditorSettingsStore.cFileName, .. scope .()), kept) case .Ok);
		Test.Assert(kept.Count == junk.Length);
	}

	[Test]
	public static void RemovingATemplateDeletesTheFolderItsManifestNamesNeverAPathFromItsId()
	{
		let root = Scratch("scratch_templates_remove_safe", .. scope .());
		let victim = Scratch("scratch_templates_victim", .. scope .());
		defer { RemoveDirectoryRecursive(root); RemoveDirectoryRecursive(victim); }
		SaveText(victim, "f.txt", "keep");

		// An id that is a path out of the root names no template there: nothing is deleted.
		Test.Assert(ExportTemplates.Remove(root, "../scratch_templates_victim") case .Err(.NotFound));
		Test.Assert(FileExists(PathJoin(victim, "f.txt", .. scope .())));

		// A template whose folder was renamed by hand is still the one removed by its id.
		let rootFs = scope NativeFileSystem(root);
		let t = scope ExportTemplate();
		t.Id.Set("web-release");
		t.Platform.Set("Web");
		Test.Assert(ExportTemplates.SaveManifest(rootFs, t, "renamed-by-hand/template.xml") case .Ok);
		Test.Assert(ExportTemplates.Remove(root, "web-release") case .Ok);
		Test.Assert(!DirectoryExists(PathJoin(root, "renamed-by-hand", .. scope .())));
	}

	[Test]
	public static void ImportingATemplateWhoseIdIsAPathIsRefused()
	{
		let src = Scratch("scratch_templates_import_src", .. scope .());
		let root = Scratch("scratch_templates_import_root", .. scope .());
		defer { RemoveDirectoryRecursive(src); RemoveDirectoryRecursive(root); }
		let srcFs = scope NativeFileSystem(src);
		let t = scope ExportTemplate();
		t.Id.Set("../escaped");
		t.Platform.Set("Web");
		Test.Assert(ExportTemplates.SaveManifest(srcFs, t) case .Ok);
		Test.Assert(ExportTemplates.Import(src, root) case .Err(.InvalidArgument));
		Test.Assert(!DirectoryExists(PathJoin(root, "../escaped", .. scope .())));
	}

	[Test]
	public static void RootsMembershipTogglesIdempotentlyAndRoundTripsThroughXml()
	{
		let dir = Scratch("scratch_export_roots", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let roots = scope ExportRootsSet();
		Test.Assert(roots.IsEmpty);
		let a = Guid.Parse("00000000-0000-0000-0000-00000000000a").Get();
		Test.Assert(roots.SetInstance(a, true) && roots.HasInstance(a));
		Test.Assert(roots.SetInstance(a, true) && (roots.Instances.Count == 1), "idempotent");
		Test.Assert(!roots.ToggleInstance(a) && !roots.HasInstance(a));
		Test.Assert(roots.ToggleInstance(a));
		Test.Assert(roots.SetGroup("levels/hub", true) && roots.HasGroup("levels/hub"));
		Test.Assert(roots.SetGroup("levels/hub", true) && (roots.Groups.Count == 1));
		Test.Assert(!roots.ToggleGroup("levels/hub") && !roots.HasGroup("levels/hub"));
		roots.SetGroup("levels/hub", true);
		let fs = scope NativeFileSystem(dir);
		Test.Assert(ExportRootsFile.Save(fs, roots) case .Ok);
		let loaded = scope ExportRootsSet();
		Test.Assert(ExportRootsFile.Load(fs, loaded) case .Ok);
		Test.Assert(loaded.HasInstance(a) && loaded.HasGroup("levels/hub") && (loaded.Instances.Count == 1));
		Test.Assert(ExportRootsFile.Load(fs, scope ExportRootsSet(), "missing.xml") case .Err(.NotFound));
	}

#if !BF_PLATFORM_WINDOWS
	[CLink]
	private static extern int32 access(char8* path, int32 mode);

	[CLink]
	private static extern int32 chmod(char8* path, uint32 mode);
#endif
}
