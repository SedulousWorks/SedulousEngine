using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Runtime;
using Sedulous.VFS;
using Sedulous.Engine.Project;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core.Tests;

/// The Android export: a preset checked before anything cooks, the app staged for Gradle with the
/// preset's values, and the whole export through a stand-in for the template's Gradle wrapper.
static class ExportAndroidTests
{
	/// An environment variable set for a scope and put back after it.
	class ScopedVariable
	{
		private String mName = new .() ~ delete _;
		private String mWas = new .() ~ delete _;
		private bool mHad;

		public this(StringView name, StringView value)
		{
			mName.Set(name);
			mHad = Environment.GetEnvironmentVariable(name, mWas) case .Ok;
			Environment.SetEnvironmentVariable(name, value);
		}

		public ~this()
		{
			// Empty, not a default view: Beef hands a null pointer to setenv, which faults.
			Environment.SetEnvironmentVariable(mName, mHad ? StringView(mWas) : "");
		}
	}

	private static void SaveText(StringView dir, StringView name, StringView text)
	{
		let path = PathJoin(dir, name, .. scope .());
		CreateDirectory(PathParent(path, .. scope .()));
		WriteFile(path, .((uint8*)text.Ptr, text.Length)).IgnoreError();
	}

	private static void Scratch(StringView name, String outPath)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), name, outPath);
		RemoveDirectoryRecursive(outPath);
	}

	/// An Android template on disk: the player library, the notices and a Gradle project whose
	/// wrapper (`gradlew`, the given script) stands in for Gradle.
	private static void FakeTemplate(ExportTemplate template, StringView dir, StringView config, StringView gradlew)
	{
		RemoveDirectoryRecursive(dir);
		SaveText(dir, "libmain.so", "ELF");
		SaveText(dir, BuildLayout.cThirdPartyNotices, "notices");
		SaveText(dir, "android/settings.gradle", "// settings");
		SaveText(dir, "android/app/build.gradle", "// app");
		SaveText(dir, "android/gradlew", gradlew);
		template.Id.Set("android-test");
		template.Platform.Set("Android64");
		template.Config.Set(config);
		template.PlayerBinary.Set("libmain.so");
		template.Directory.Set(dir);
		ClearAndDeleteItems(template.Sidecars);
		for (let sidecar in StringView[4](BuildLayout.cThirdPartyNotices, "android/settings.gradle", "android/app/build.gradle", "android/gradlew"))
			template.Sidecars.Add(new String(sidecar));
		Test.Assert(ExportTemplates.SaveManifest(scope NativeFileSystem(dir), template) case .Ok);
	}

	private static bool Has(List<String> arguments, StringView argument)
	{
		for (let given in arguments)
		{
			if (given == argument)
				return true;
		}
		return false;
	}

	[Test]
	public static void AnAndroidPresetIsCheckedBeforeAnythingCooks()
	{
		let fx = scope ExportProjectFixture("scratch_android_check");
		let sdk = Scratch("scratch_android_check_sdk", .. scope .());
		defer RemoveDirectoryRecursive(sdk);
		CreateDirectory(sdk);
		let home = scope ScopedVariable("ANDROID_HOME", sdk);
		Test.Assert(home != null);
		let password = scope ScopedVariable(ExportAndroid.cStorePasswordVariable, "");
		Test.Assert(password != null);

		let preset = scope ExportPreset();
		preset.Name.Set("Android");
		preset.Platform.Set("Android64");
		let why = scope String();
		Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, null, why) && why.Contains("application id"));
		preset.AndroidApplicationId.Set("com.studio.game");
		Test.Assert(ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()), why);

		preset.AndroidIcon.Set("icon.jpg");
		Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()) && why.Contains("not a PNG"));
		preset.AndroidIcon.Set("icon.png");
		Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()) && why.Contains("not in the project"));
		SaveText(fx.ProjectDir, "icon.png", "png");
		Test.Assert(ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()), why);

		// A keystore: there, with its key's alias, and its password in the environment.
		preset.AndroidKeystore.Set("release.jks");
		Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()) && why.Contains("is not there"));
		SaveText(fx.ProjectDir, "release.jks", "keys");
		Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()) && why.Contains("alias"));
		preset.AndroidKeyAlias.Set("upload");
		Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()) && why.Contains(ExportAndroid.cStorePasswordVariable));
		{
			let given = scope ScopedVariable(ExportAndroid.cStorePasswordVariable, "secret");
			Test.Assert(given != null);
			Test.Assert(ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()), why);
		}
		preset.AndroidKeystore.Clear();

		// The SDK Gradle needs.
		{
			let none = scope ScopedVariable("ANDROID_HOME", PathJoin(sdk, "missing", .. scope .()));
			Test.Assert(none != null);
			Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, null, why..Clear()) && why.Contains("ANDROID_HOME"));
		}

		// A template carrying no app project.
		let bare = scope ExportTemplate();
		bare.Id.Set("bare");
		bare.Sidecars.Add(new String(BuildLayout.cThirdPartyNotices));
		Test.Assert(!ExportAndroid.CheckExport(fx.Project, preset, bare, why..Clear()) && why.Contains("no Android app project"));

		// ExportOne refuses such a preset before it cooks: no Cooked-android appears.
		let templates = Scratch("scratch_android_check_templates", .. scope .());
		defer RemoveDirectoryRecursive(templates);
		FakeTemplate(scope ExportTemplate(), PathJoin(templates, "android-test", .. scope .()), "Release", "#!/bin/sh\n");
		fx.Templates.Refresh(templates, fx.ToolDir);
		preset.TemplateId.Set("android-test");
		preset.AndroidApplicationId.Set("game");
		let result = scope ExportResult();
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Err);
		Test.Assert(result.Refusal.Contains("application id"), result.Refusal);
		Test.Assert(!DirectoryExists(PathJoin(fx.ProjectDir, "Cooked-android", .. scope .())));
	}

	[Test]
	public static void AnAndroidAppIsStagedForGradleAndGivenThePresetsValues()
	{
		let fx = scope ExportProjectFixture("scratch_android_stage");
		fx.Project.Settings.Name.Set("Stage Test");
		let templateDir = Scratch("scratch_android_stage_template", .. scope .());
		let contentDir = Scratch("scratch_android_stage_content", .. scope .());
		let dataRoot = Scratch("scratch_android_stage_data", .. scope .());
		defer { RemoveDirectoryRecursive(templateDir); RemoveDirectoryRecursive(contentDir); RemoveDirectoryRecursive(dataRoot); }
		SaveText(fx.ProjectDir, "Branding/icon.png", "png");

		let template = scope ExportTemplate();
		FakeTemplate(template, templateDir, "Release", "#!/bin/sh\n");
		SaveText(contentDir, ProjectLayout.DistContentPak, "pak");
		SaveText(contentDir, ProjectLayout.DistManifestFile, "<root/>");
		SaveText(contentDir, "export-report.txt", "report");
		SaveText(contentDir, "Data/Engine/Shaders/shaders.dpak", "dpak");
		SaveText(dataRoot, "Engine/Fonts/face.ttf", "ttf");
		SaveText(dataRoot, "Engine/Shaders/source.hlsl", "hlsl");

		let preset = scope ExportPreset();
		preset.Name.Set("Phone");
		preset.Platform.Set("Android64");
		preset.AndroidApplicationId.Set("com.studio.stage");
		preset.AndroidVersionCode = 7;
		preset.AndroidVersionName.Set("2.1");
		preset.AndroidIcon.Set("Branding/icon.png");
		preset.OverridesOrientation = true;
		preset.Orientation = .Landscape;
		let work = ExportAndroid.WorkDir(fx.Project, preset, .. scope .());
		Test.Assert(work.EndsWith(".cache/android/Phone"), work);
		Test.Assert(ExportAndroid.StageApp(fx.Project, preset, template, contentDir, dataRoot, work) case .Ok);

		let workFs = scope NativeFileSystem(work);
		Test.Assert(workFs.Exists("project/settings.gradle") && workFs.Exists("project/app/build.gradle") && workFs.Exists("project/gradlew"));
		Test.Assert(workFs.Exists("staged/jniLibs/arm64-v8a/libmain.so"));
		Test.Assert(workFs.Exists(scope $"staged/assets/Game/{ProjectLayout.DistContentPak}") && workFs.Exists(scope $"staged/assets/Game/{ProjectLayout.DistManifestFile}"));
		Test.Assert(!workFs.Exists("staged/assets/Game/export-report.txt"));
		Test.Assert(!DirectoryExists(PathJoin(work, "staged/assets/Game/Data", .. scope .())));
		Test.Assert(workFs.Exists("staged/assets/Data/Engine/Shaders/shaders.dpak"));
		Test.Assert(workFs.Exists("staged/assets/Data/Engine/Fonts/face.ttf"));
		Test.Assert(!workFs.Exists("staged/assets/Data/Engine/Shaders/source.hlsl"), "the pack stands in for them");
		Test.Assert(workFs.Exists(scope $"staged/assets/{BuildLayout.cThirdPartyNotices}"));
		Test.Assert(workFs.Exists("staged/res/mipmap-xxxhdpi/ic_launcher.png"));

		// Gradle's arguments: the preset's values, and a release APK from a release template.
		let arguments = scope List<String>();
		defer { ClearAndDeleteItems!(arguments); }
		ExportAndroid.GradleArguments(fx.Project, preset, template, work, arguments);
		Test.Assert(Has(arguments, "-PsedulousApplicationId=com.studio.stage"));
		Test.Assert(Has(arguments, "-PsedulousVersionCode=7") && Has(arguments, "-PsedulousVersionName=2.1"));
		Test.Assert(Has(arguments, "-PsedulousLabel=Stage Test"), "the project's name when the preset gives none");
		Test.Assert(Has(arguments, "-PsedulousOrientation=userLandscape"));
		Test.Assert(Has(arguments, "assembleRelease") && !Has(arguments, "bundleRelease"));
		Test.Assert(!Has(arguments, "-PsedulousKeyAlias="));
		preset.AndroidPackage = .Both;
		preset.AndroidLabel.Set("Stage");
		preset.AndroidKeystore.Set("keys/release.jks");
		preset.AndroidKeyAlias.Set("upload");
		preset.OverridesOrientation = false;
		ClearAndDeleteItems!(arguments);
		ExportAndroid.GradleArguments(fx.Project, preset, template, work, arguments);
		Test.Assert(Has(arguments, "assembleRelease") && Has(arguments, "bundleRelease"));
		Test.Assert(Has(arguments, "-PsedulousLabel=Stage"));
		Test.Assert(Has(arguments, "-PsedulousOrientation=fullUser"), "the project's: any");
		Test.Assert(Has(arguments, scope $"-PsedulousKeystore={PathJoin(fx.ProjectDir, "keys/release.jks", .. scope .())}"));
		Test.Assert(Has(arguments, "-PsedulousKeyAlias=upload"));
		preset.AndroidPackage = .Bundle;
		let debugTemplate = scope ExportTemplate();
		FakeTemplate(debugTemplate, templateDir, "Debug", "#!/bin/sh\n");
		ClearAndDeleteItems!(arguments);
		ExportAndroid.GradleArguments(fx.Project, preset, debugTemplate, work, arguments);
		Test.Assert(Has(arguments, "bundleDebug") && !Has(arguments, "assembleDebug"));

		// A second staging replaces what the first staged.
		preset.AndroidIcon.Clear();
		Test.Assert(ExportAndroid.StageApp(fx.Project, preset, template, contentDir, dataRoot, work) case .Ok);
		Test.Assert(!workFs.Exists("staged/res/mipmap-xxxhdpi/ic_launcher.png"));
	}

	/// Gradle reads a relative path against its own project folder, so the staged folder and the
	/// keystore would be looked for under it: from a project opened by a relative path (the
	/// command-line exporter's usual way), both reach it absolute.
	[Test]
	public static void AnAndroidAppsPathsReachGradleAbsoluteFromAProjectOpenedByARelativePath()
	{
		let dir = "scratch_android_relative_proj";
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Relative", Span<StringView>(), Span<StringView>()) case .Ok); // no language and no plugin: the fake template has none
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let preset = scope ExportPreset();
		preset.Name.Set("Phone");
		preset.Platform.Set("Android64");
		preset.AndroidKeystore.Set("release.jks");
		preset.AndroidKeyAlias.Set("upload");
		let work = ExportAndroid.WorkDir(project, preset, .. scope .());
		Test.Assert(work.StartsWith(Directory.GetCurrentDirectory(.. scope .())), work);
		let template = scope ExportTemplate();
		template.Config.Set("Release");
		let cwd = Directory.GetCurrentDirectory(.. scope .());
		let arguments = scope List<String>();
		defer { ClearAndDeleteItems!(arguments); }
		ExportAndroid.GradleArguments(project, preset, template, work, arguments);
		int checkedPaths = 0;
		for (let argument in arguments)
		{
			if (argument.StartsWith("-PsedulousStaged=") || argument.StartsWith("-PsedulousKeystore="))
			{
				Test.Assert(argument.Contains(cwd), argument);
				checkedPaths++;
			}
		}
		Test.Assert(checkedPaths == 2);
	}

	/// The editor's Android SDK and JDK stand in for the environment's while set; cleared, what
	/// the process started with comes back, and none started gives none.
	[Test]
	public static void TheEditorsAndroidSdkAndJdkStandInForTheEnvironmentsWhileSet()
	{
		let was = scope ExportToolEnvironment();
		was.ReadCurrent();
		let none = scope EditorExportSettings();
		defer was.Apply(none); // put back as the test found them
		let started = scope ExportToolEnvironment();
		started.AndroidHome.Set("/started/sdk");
		started.HadAndroidHome = true;
		let settings = scope EditorExportSettings();
		settings.AndroidSdk.Set("/chosen/sdk");
		settings.JavaHome.Set("/chosen/jdk");
		started.Apply(settings);
		let now = scope ExportToolEnvironment();
		now.ReadCurrent();
		Test.Assert((now.AndroidHome == "/chosen/sdk") && (now.JavaHome == "/chosen/jdk"));
		settings.AndroidSdk.Clear();
		settings.JavaHome.Clear();
		started.Apply(settings);
		now.ReadCurrent();
		Test.Assert(now.AndroidHome == "/started/sdk");
		Test.Assert(!now.HadJavaHome || now.JavaHome.IsEmpty);
	}

#if BF_PLATFORM_LINUX
	[CLink]
	private static extern int32 chmod(char8* path, uint32 mode);

	/// The whole export with a stand-in for Gradle: a wrapper that makes the APK where Gradle puts
	/// it and writes down the arguments it had.
	[Test]
	public static void AnAndroidPresetExportsItsAppThroughTheTemplatesGradleWrapper()
	{
		let fx = scope ExportProjectFixture("scratch_android_export");
		fx.Project.Settings.Name.Set("Sky Test");
		Test.Assert(fx.Project.SaveSettings() case .Ok);
		let sdk = Scratch("scratch_android_export_sdk", .. scope .());
		let templates = Scratch("scratch_android_export_templates", .. scope .());
		defer { RemoveDirectoryRecursive(sdk); RemoveDirectoryRecursive(templates); }
		CreateDirectory(sdk);
		let home = scope ScopedVariable("ANDROID_HOME", sdk);
		Test.Assert(home != null);

		let bundle = PathJoin(templates, "android-test", .. scope .());
		FakeTemplate(scope ExportTemplate(), bundle, "Release", """
			#!/bin/sh
			for a in "$@"; do case "$a" in -PsedulousStaged=*) staged="${a#-PsedulousStaged=}";; esac; done
			mkdir -p "$staged/gradle/app/outputs/apk/release"
			echo apk > "$staged/gradle/app/outputs/apk/release/app-release.apk"
			printf '%s\\n' "$@" > "$staged/gradle-arguments.txt"

			""");
		Test.Assert(chmod(PathJoin(bundle, "android/gradlew", .. scope .()).CStr(), 493) == 0); // 0755
		fx.Templates.Refresh(templates, fx.ToolDir);

		let preset = scope ExportPreset();
		preset.Name.Set("Phone");
		preset.Platform.Set("Android64");
		preset.OutputSubdir.Set("android");
		preset.TemplateId.Set("android-test");
		preset.AndroidApplicationId.Set("com.studio.sky");
		let result = scope ExportResult();
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Ok, result.Refusal);

		// The dist is the app; the game went inside it.
		let dist = scope NativeFileSystem(result.OutputDir);
		Test.Assert(dist.Exists("Sky-Test.apk"));
		Test.Assert(!dist.Exists(ProjectLayout.DistContentPak) && !dist.Exists("libmain.so"));
		let work = ExportAndroid.WorkDir(fx.Project, preset, .. scope .());
		let workFs = scope NativeFileSystem(work);
		Test.Assert(workFs.Exists(scope $"staged/assets/Game/{ProjectLayout.DistContentPak}") && workFs.Exists(scope $"staged/assets/Game/{ProjectLayout.DistManifestFile}"));
		Test.Assert(workFs.Exists("staged/assets/Data/Engine/Shaders/shaders.dpak"));
		let said = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(work, "staged/gradle-arguments.txt", .. scope .()), said) case .Ok);
		let arguments = StringView((char8*)said.Ptr, said.Count);
		Test.Assert(arguments.Contains("-PsedulousApplicationId=com.studio.sky") && arguments.Contains("assembleRelease") && arguments.Contains("--no-daemon"));
	}

	/// A game with a package of its own exports to Android natively: the app carries the player
	/// Build Project linked for it (the library for the preset's config, newer than every file of
	/// its packages) with the libraries beside it, and never its debug copy, whatever engine plugins
	/// the template carries. A template preset is told to export natively, and an unbuilt player
	/// refuses the export before it cooks.
	[Test]
	public static void AGamesOwnAndroidPlayerGoesInTheAppWithTheLibrariesBesideIt()
	{
		let fx = scope ExportProjectFixture("scratch_android_own_player");
		fx.Project.Settings.Name.Set("Own Test");
		let entry = new EnabledPlugin();
		entry.Id.Set("owngame");
		entry.Path.Set("Plugins/OwnGame");
		fx.Project.Settings.Plugins.Add(entry);
		Test.Assert(fx.Project.SaveSettings() case .Ok);
		{
			let package = scope PluginManifest();
			package.Id.Set("owngame");
			package.Version.Set("0.1.0");
			package.EngineVersion.Set("0.1");
			let platform = new PluginPlatform();
			platform.Platform.Set("Android64");
			package.Platforms.Add(platform);
			Test.Assert(Directory.CreateDirectory(PathJoin(fx.ProjectDir, "Plugins/OwnGame", .. scope .())) case .Ok);
			SaveText(fx.ProjectDir, "Plugins/OwnGame/Plugin.xml", package.Write(.. scope .()));
		}
		let sdk = Scratch("scratch_android_own_sdk", .. scope .());
		let templates = Scratch("scratch_android_own_templates", .. scope .());
		defer { RemoveDirectoryRecursive(sdk); RemoveDirectoryRecursive(templates); }
		CreateDirectory(sdk);
		let home = scope ScopedVariable("ANDROID_HOME", sdk);
		Test.Assert(home != null);
		let bundle = PathJoin(templates, "android-test", .. scope .());
		FakeTemplate(scope ExportTemplate(), bundle, "Release", """
			#!/bin/sh
			for a in "$@"; do case "$a" in -PsedulousStaged=*) staged="${a#-PsedulousStaged=}";; esac; done
			mkdir -p "$staged/gradle/app/outputs/apk/release"
			echo apk > "$staged/gradle/app/outputs/apk/release/app-release.apk"

			""");
		Test.Assert(chmod(PathJoin(bundle, "android/gradlew", .. scope .()).CStr(), 493) == 0); // 0755
		fx.Templates.Refresh(templates, fx.ToolDir);

		let preset = scope ExportPreset();
		preset.Name.Set("Phone");
		preset.Platform.Set("Android64");
		preset.OutputSubdir.Set("android");
		preset.TemplateId.Set("android-test");
		preset.AndroidApplicationId.Set("com.studio.own");
		let dataRoot = ExportProjectFixture.DataRoot(.. scope .());
		let template = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, template) case .Err(.InvalidArgument));
		Test.Assert(template.Refusal.Contains("make 'Phone' a native export"), template.Refusal);
		// An engine plugin the template does not carry: the game's own player is built from the
		// checkout's package, so a native export reads its manifest there and asks nothing of the
		// template.
		let particles = new EnabledPlugin();
		particles.Id.Set("particles");
		fx.Project.Settings.Plugins.Add(particles);
		Test.Assert(fx.Templates.FindById("android-test").FindPlugin("particles") == null);
		preset.Kind = .Native;
		let never = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, never) case .Err(.NotFound));
		Test.Assert(never.Refusal.Contains("own Android player for ShippingRelease is not built: Build Project first"), never.Refusal);
		Test.Assert(!DirectoryExists(PathJoin(fx.ProjectDir, "Cooked-android", .. scope .())), "refused before it cooks");

		// What Build Project leaves beside the library: a library it links, its debug copy and the
		// program's archive.
		System.Threading.Thread.Sleep(50);
		let player = ProjectBuild.AndroidPlayerPath(fx.ProjectDir, "OwnTest", "ShippingRelease", .. scope .());
		let built = PathParent(player, .. scope .());
		Test.Assert(Directory.CreateDirectory(built) case .Ok);
		SaveText(built, "libmain.so", "OWN");
		SaveText(built, "libextra.so", "EXTRA");
		SaveText(built, "libmain.so.debug", "DEBUG");
		SaveText(built, "OwnTestAndroidPlayer.a", "AR");
		let result = scope ExportResult();
		Test.Assert(ExportDriver.ExportOne(fx.Project, preset, fx.Templates, fx.Builders, fx.OutRoot, dataRoot, false, result) case .Ok, result.Refusal);
		Test.Assert(FileExists(PathJoin(result.OutputDir, "Own-Test.apk", .. scope .())));
		let libraries = PathJoin(ExportAndroid.WorkDir(fx.Project, preset, .. scope .()), "staged/jniLibs/arm64-v8a", .. scope .());
		let staged = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(libraries, "libmain.so", .. scope .()), staged) case .Ok);
		Test.Assert(StringView((char8*)staged.Ptr, staged.Count) == "OWN", "the game's player, not the template's");
		Test.Assert(FileExists(PathJoin(libraries, "libextra.so", .. scope .())), "a library beside it goes with it");
		Test.Assert(!FileExists(PathJoin(libraries, "libmain.so.debug", .. scope .())) && !FileExists(PathJoin(libraries, "OwnTestAndroidPlayer.a", .. scope .())));
	}
#endif
}
