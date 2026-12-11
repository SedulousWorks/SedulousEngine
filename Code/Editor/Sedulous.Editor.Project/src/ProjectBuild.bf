using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Runtime;
using Sedulous.Engine.Project;

namespace Sedulous.Editor.Project;

/// A package of the project's (an entry with a path: its game code, a project-local plugin) and
/// the parts its manifest lists, as the project's build links them.
class ProjectPackage
{
	public String Id = new .() ~ delete _;
	/// The package's folder, absolute: Plugins/<Name> under the project.
	public String Directory = new .() ~ delete _;
	/// The folder's name, the prefix of each part's project ("NativeSample.Engine").
	public String Name = new .() ~ delete _;
	public List<PluginPartKind> Parts = new .() ~ delete _;
}

/// A project's own build: the editor and the player linked with the project's packages.
///
/// A Beef library cannot be loaded beside the engine (each carries a runtime of its own), so a
/// package's parts are compiled in. The stock editor and player link the engine's plugins; a
/// project with packages of its own builds <Game>Editor and <Game>Player, each a one-line Main
/// over the stock startup (EditorMain, DesktopPlayerMain) with the parts its role loads as
/// dependencies (the player links only the engine's plugins the project enables, so a game
/// carries no code of a plugin it leaves off: no Jolt without physics) (named without a dot, so no part's project, always <Package>.<Kind>, can take
/// the name, a package named for the game included), in a workspace generated under <project>/.cache/build that names the engine's
/// projects by absolute path into the checkout. So it needs an engine checkout: an editor run
/// from a distribution has no sources to build against, and the build is refused there.
static class ProjectBuild
{
	/// The generated workspace, under the project.
	public const String cBuildDir = ".cache/build";
	public const String cEditorSuffix = "Editor";
	public const String cPlayerSuffix = "Player";
	/// The player an Android app loads, built when a preset exports to Android: the same packages
	/// over the Android startup, linked through the NDK into the library the app's activity loads.
	public const String cAndroidPlayerSuffix = "AndroidPlayer";
	/// The library each executable's Main calls, and its call.
	public const String cEditorStartup = "Sedulous.Editor.Main";
	public const String cPlayerStartup = "Sedulous.Engine.Player.DesktopMain";
	public const String cAndroidPlayerStartup = "Sedulous.Engine.Player.AndroidMain";
	/// The engine's own Android app, which only an Android build has a use for.
	public const String cAndroidEngineApp = "Sedulous.Engine.Player.Android";
	/// The Android player's library, as the app's activity loads it (SDL's libmain.so).
	public const String cAndroidPlayerLibrary = "libmain.so";
	/// The NDK's CMake toolchain file, which marks a folder as an NDK.
	public const String cNdkToolchain = "build/cmake/android.toolchain.cmake";
	/// The stock editor's project, whose post-build steps (naga and tint beside the executable)
	/// the project's editor takes over.
	public const String cStockEditorProject = "Tools/Sedulous.Tools.Editor/BeefProj.toml";

	/// The name the project's build gives its executables and their namespace: the project's
	/// name with only its letters and digits ("Sky Hopper" gives SkyHopper), "Game" in front of
	/// one that would not start with a letter.
	public static void GameName(StringView projectName, String outName)
	{
		outName.Clear();
		for (let c in projectName.RawChars)
		{
			if (c.IsLetterOrDigit && ((uint8)c < 0x80))
				outName.Append(c);
		}
		if (outName.IsEmpty || !outName[0].IsLetter)
			outName.Insert(0, "Game");
	}

	/// The engine checkout an editor's data root is in (<checkout>/Data, beside <checkout>/Code
	/// with the startup libraries in it). False for a data root that is in no checkout.
	public static bool FindCheckout(StringView dataRoot, String outCheckout)
	{
		outCheckout.Clear();
		if (dataRoot.IsEmpty)
			return false;
		// Absolute whatever the editor was started with (`--data-root Data`): the generated
		// workspace names the engine's projects by this path, from a folder of its own.
		let trimmed = System.IO.Path.GetFullPath(dataRoot, .. scope .());
		while (trimmed.EndsWith("/") || trimmed.EndsWith("\\"))
			trimmed.RemoveFromEnd(1);
		if (trimmed.IsEmpty)
			return false;
		let checkout = PathParent(trimmed, .. scope .());
		let code = PathJoin(checkout, "Code", .. scope .());
		if (!FileExists(PathJoin(code, "BeefSpace.toml", .. scope .()))
			|| !FileExists(PathJoin(code, "Editor/Sedulous.Editor.Main/BeefProj.toml", .. scope .()))
			|| !FileExists(PathJoin(code, "Engine/Sedulous.Engine.Player.DesktopMain/BeefProj.toml", .. scope .())))
			return false;
		outCheckout.Set(checkout);
		return true;
	}

	/// The generated workspace's directory.
	public static void Directory(StringView projectDir, String outDir) => PathJoin(projectDir, cBuildDir, outDir);

	/// Where BeefBuild puts the project's editor (or its player) for `config` on this host:
	/// <workspace>/build/<Config>_<Platform>/<Game>Editor/<Game>Editor.
	public static void ExecutablePath(StringView projectDir, StringView gameName, bool editor, StringView config, String outPath)
	{
		let project = scope $"{gameName}{editor ? cEditorSuffix : cPlayerSuffix}";
		let workspace = Directory(projectDir, .. scope .());
		let build = scope $"build/{config}_{BuildLayout.HostPlatformName}/{project}";
		let file = BuildLayout.ExecutableName(project, .. scope .());
		PathJoin(PathJoin(workspace, build, .. scope .()), file, outPath);
	}

	/// Where Build Project links the project's Android player for `config`:
	/// <workspace>/build/<Config>_aarch64-linux-android33/<Game>AndroidPlayer/libmain.so, beside the
	/// static archive BeefBuild makes of its program.
	public static void AndroidPlayerPath(StringView projectDir, StringView gameName, StringView config, String outPath)
	{
		let workspace = Directory(projectDir, .. scope .());
		let build = scope $"build/{config}_{BuildLayout.cAndroidBuildPlatform}/{gameName}{cAndroidPlayerSuffix}";
		PathJoin(PathJoin(workspace, build, .. scope .()), cAndroidPlayerLibrary, outPath);
	}

	/// The project's packages: each entry with a path, its manifest read from the folder. A
	/// folder without a manifest of the entry's id, or a part the manifest lists without its
	/// project, is a problem in `outProblems`, and the package is left out.
	public static void Packages(StringView projectDir, ProjectSettings settings, List<ProjectPackage> outPackages, List<String> outProblems)
	{
		for (let entry in settings.Plugins)
		{
			if (entry.Path.IsEmpty)
				continue;
			// Absolute whatever the project was opened by: the generated workspace names each part
			// by this path, and resolves a relative one against its own folder, not the project's.
			let dir = System.IO.Path.GetFullPath(PathJoin(projectDir, entry.Path, .. scope .()), .. scope .());
			let manifest = scope PluginManifest();
			if ((PluginManifest.Load(dir, manifest) case .Err) || (manifest.Id != entry.Id))
			{
				outProblems.Add(new $"plugin '{entry.Id}': '{entry.Path}' holds no Plugin.xml of that id");
				continue;
			}
			let package = new ProjectPackage();
			package.Id.Set(entry.Id);
			package.Directory.Set(dir);
			PathFilename(dir, package.Name);
			bool complete = true;
			for (let part in manifest.Parts)
			{
				if (!(PluginPartKind.Parse(part.Kind) case .Ok(let kind)))
				{
					outProblems.Add(new $"plugin '{entry.Id}': its manifest lists a part of no kind '{part.Kind}'");
					complete = false;
					continue;
				}
				let partProject = PathJoin(dir, scope $"{package.Name}.{part.Kind}/BeefProj.toml", .. scope .());
				if (!FileExists(partProject))
				{
					outProblems.Add(new $"plugin '{entry.Id}': its {part.Kind} part has no project ({package.Name}.{part.Kind}/BeefProj.toml)");
					complete = false;
					continue;
				}
				package.Parts.Add(kind);
			}
			if (complete)
				outPackages.Add(package);
			else
				delete package;
		}
	}

	/// The Engine parts' projects of the engine's own plugins (the checkout's Code/Plugins) that
	/// `settings` enables on this host's platform, sorted, appended: what the project's player links
	/// beside the stock startup. A project's own package is not one of them.
	public static void EnginePluginParts(StringView checkout, ProjectSettings settings, List<String> outParts) =>
		EnginePluginParts(checkout, settings, PluginHost.HostPlatform, outParts);

	/// The same on `platform`: the Android player's are those the project enables on Android64.
	public static void EnginePluginParts(StringView checkout, ProjectSettings settings, StringView platform, List<String> outParts)
	{
		let plugins = PathJoin(checkout, "Code/Plugins", .. scope .());
		if (!DirectoryExists(plugins))
			return;
		let folder = scope String();
		for (let found in System.IO.Directory.Enumerate(plugins))
		{
			folder.Clear();
			found.GetFileName(folder);
			if ((folder == ".") || (folder == ".."))
				continue;
			let manifest = scope PluginManifest();
			if (PluginManifest.Load(PathJoin(plugins, folder, .. scope .()), manifest) case .Err)
				continue;
			let entry = settings.FindPlugin(manifest.Id);
			if ((entry == null) || !entry.Path.IsEmpty || !manifest.HasPart(.Engine))
				continue;
			if (!entry.Platforms.IsEmpty)
			{
				bool here = false;
				for (let named in entry.Platforms)
					here = here || (named == platform);
				if (!here)
					continue;
			}
			if (manifest.FindPlatform(platform) == null)
				continue;
			outParts.Add(new $"{folder}.Engine");
		}
		outParts.Sort(scope (a, b) => a <=> b);
	}

	/// Writes the project's build workspace under `projectDir`: its BeefSpace.toml (the engine's
	/// projects by absolute path into `checkout`, the packages' parts, the executables, the
	/// engine's configs) and <Game>Editor and <Game>Player, and with `android` <Game>AndroidPlayer.
	/// A file whose content is unchanged is left alone, so a build after a generate that changed
	/// nothing rebuilds nothing. Refused, with why in `outError`, for a problem with a package or a
	/// checkout it cannot read.
	public static Result<void, ErrorCode> Generate(StringView projectDir, ProjectSettings settings, StringView checkout, String outError, bool android = false)
	{
		let packages = scope List<ProjectPackage>();
		defer { ClearAndDeleteItems!(packages); }
		let problems = scope List<String>();
		defer { ClearAndDeleteItems!(problems); }
		Packages(projectDir, settings, packages, problems);
		if (!problems.IsEmpty)
		{
			outError.Set(problems[0]);
			return .Err(.InvalidArgument);
		}

		let engineSpace = scope String();
		if (ReadText(PathJoin(checkout, "Code/BeefSpace.toml", .. scope .()), engineSpace) case .Err)
		{
			outError.Set(scope $"no engine workspace in '{checkout}/Code'");
			return .Err(.NotFound);
		}
		let stockEditor = scope String();
		if (ReadText(PathJoin(PathJoin(checkout, "Code", .. scope .()), cStockEditorProject, .. scope .()), stockEditor) case .Err)
		{
			outError.Set(scope $"no stock editor project in '{checkout}/Code'");
			return .Err(.NotFound);
		}

		let game = GameName(settings.Name, .. scope .());
		let workspace = Directory(projectDir, .. scope .());
		let space = scope String();
		if (WorkspaceText(engineSpace, checkout, game, packages, space, android) case .Err)
		{
			outError.Set("the engine workspace's [Projects] is not one `Name = {Path = \"...\"}` a line");
			return .Err(.InvalidArgument);
		}
		let editor = scope String();
		ExecutableProject(game, true, packages, StockEditorConfigs(stockEditor, checkout, .. scope .()), editor);
		let engineParts = scope List<String>();
		defer { ClearAndDeleteItems!(engineParts); }
		EnginePluginParts(checkout, settings, engineParts);
		let player = scope String();
		ExecutableProject(game, false, packages, "", player, engineParts);
		let androidPlayer = scope String();
		if (android)
		{
			let androidParts = scope List<String>();
			defer { ClearAndDeleteItems!(androidParts); }
			EnginePluginParts(checkout, settings, BuildLayout.cAndroidPlatform, androidParts);
			AndroidPlayerProject(game, packages, androidParts, androidPlayer);
		}

		let editorDir = PathJoin(workspace, scope $"{game}{cEditorSuffix}", .. scope .());
		let playerDir = PathJoin(workspace, scope $"{game}{cPlayerSuffix}", .. scope .());
		if ((WriteIfChanged(PathJoin(workspace, "BeefSpace.toml", .. scope .()), space) case .Err)
			|| (WriteIfChanged(PathJoin(editorDir, "BeefProj.toml", .. scope .()), editor) case .Err)
			|| (WriteIfChanged(PathJoin(editorDir, "src/Program.bf", .. scope .()), ProgramText(game, true, .. scope .())) case .Err)
			|| (WriteIfChanged(PathJoin(playerDir, "BeefProj.toml", .. scope .()), player) case .Err)
			|| (WriteIfChanged(PathJoin(playerDir, "src/Program.bf", .. scope .()), ProgramText(game, false, .. scope .())) case .Err))
		{
			outError.Set(scope $"could not write the build workspace in '{workspace}'");
			return .Err(.Internal);
		}
		let androidDir = PathJoin(workspace, scope $"{game}{cAndroidPlayerSuffix}", .. scope .());
		if (android && ((WriteIfChanged(PathJoin(androidDir, "BeefProj.toml", .. scope .()), androidPlayer) case .Err)
			|| (WriteIfChanged(PathJoin(androidDir, "src/Program.bf", .. scope .()), AndroidProgramText(game, .. scope .())) case .Err)))
		{
			outError.Set(scope $"could not write the build workspace in '{workspace}'");
			return .Err(.Internal);
		}
		return .Ok;
	}

	/// The workspace: the engine's [Projects], each path made absolute (less any that is one of the
	/// packages' parts), then the packages' parts and the executables (with `android`, the Android
	/// player too), then every [Configs.*] section of the engine's (its macros, SHIPPING among them,
	/// and its project selections, less any leaving a package's part out). An Android section also
	/// leaves out the editor, the desktop player and the parts a player does not load, as the
	/// engine's leave out its editor: a build for Android compiles the player's tree alone. Every
	/// other section leaves out the Android player, the Android startup and the engine's Android
	/// app, which a desktop build has no use for. The engine's [Workspace] and [WorkspaceFolders]
	/// are its IDE's and stay out.
	public static Result<void> WorkspaceText(StringView engineSpace, StringView checkout, StringView game, List<ProjectPackage> packages, String outText,
		bool android = false)
	{
		let code = Slashed(PathJoin(checkout, "Code", .. scope .()), .. scope .());
		outText.Append("FileVersion = 1\n\n[Workspace]\n");
		outText.AppendF("StartupProject = \"{}{}\"\n\n[Projects]\n", game, cEditorSuffix);
		let configs = scope String();
		let section = scope String();
		// The projects only an Android build has a use for, as the workspace holds them.
		let androidOnly = scope List<String>();
		defer { ClearAndDeleteItems!(androidOnly); }
		if (android)
			androidOnly.Add(new $"{game}{cAndroidPlayerSuffix}");
		for (let rawLine in engineSpace.Split('\n'))
		{
			var line = rawLine;
			line.TrimEnd('\r');
			if (line.StartsWith("["))
			{
				section.Set(line);
				if (section.StartsWith("[Configs."))
					configs.AppendF("\n{}\n", line);
				continue;
			}
			if (section == "[Projects]")
			{
				if (line.IsWhiteSpace)
					continue;
				let marker = line.IndexOf("{Path = \"");
				if ((marker < 0) || !line.EndsWith("\"}"))
					return .Err;
				// A sample's package can be in the engine's workspace too (NativeSample's parts are):
				// the project's own copy of it wins.
				var name = line.Substring(0, marker);
				name.Trim();
				name.TrimEnd('=');
				name.Trim();
				name.Trim('"');
				if (IsPart(packages, name))
					continue;
				if ((name == cAndroidPlayerStartup) || (name == cAndroidEngineApp))
					androidOnly.Add(new .(name));
				let start = marker + 9;
				let path = line.Substring(start, line.Length - 2 - start);
				outText.AppendF("{}{{Path = \"{}/{}\"}}\n", line.Substring(0, marker), code, path);
			}
			else if (section.StartsWith("[Configs.") && !line.IsWhiteSpace)
			{
				// A config leaving a sample's package out of the engine's builds (NativeSample's
				// parts are out of every ShippingRelease) must not leave the project's own out.
				let kept = scope String(line);
				for (let package in packages)
				{
					for (let kind in package.Parts)
					{
						kept.Replace(scope $"\"{package.Name}.{kind}\" = {{Enabled = false}}, ", "");
						kept.Replace(scope $", \"{package.Name}.{kind}\" = {{Enabled = false}}", "");
						kept.Replace(scope $"\"{package.Name}.{kind}\" = {{Enabled = false}}", "");
					}
				}
				if (section.Contains(BuildLayout.cAndroidBuildPlatform) && kept.StartsWith("ConfigSelections = {"))
				{
					let left = scope String();
					left.AppendF("\"{0}{1}\" = {{Enabled = false}}, \"{0}{2}\" = {{Enabled = false}}, ", game, cEditorSuffix, cPlayerSuffix);
					for (let package in packages)
					{
						for (let kind in package.Parts)
						{
							if (!HostRole.Player.Loads(kind))
								left.AppendF("\"{}.{}\" = {{Enabled = false}}, ", package.Name, kind);
						}
					}
					kept.Insert("ConfigSelections = {".Length, left);
					if (kept.EndsWith(", }"))
						kept.Remove(kept.Length - 3, 2);
				}
				else if (kept.StartsWith("ConfigSelections = {"))
				{
					let left = scope String();
					for (let name in androidOnly)
					{
						let disable = scope $"\"{name}\" = {{Enabled = false}}";
						if (!kept.Contains(disable))
							left.AppendF("{}, ", disable);
					}
					kept.Insert("ConfigSelections = {".Length, left);
					if (kept.EndsWith(", }"))
						kept.Remove(kept.Length - 3, 2);
				}
				configs.AppendF("{}\n", kept);
			}
		}
		for (let package in packages)
		{
			for (let kind in package.Parts)
			{
				let partDir = Slashed(PathJoin(package.Directory, scope $"{package.Name}.{kind}", .. scope .()), .. scope .());
				outText.AppendF("\"{}.{}\" = {{Path = \"{}\"}}\n", package.Name, kind, partDir);
			}
		}
		outText.AppendF("\"{0}{1}\" = {{Path = \"{0}{1}\"}}\n", game, cEditorSuffix);
		outText.AppendF("\"{0}{1}\" = {{Path = \"{0}{1}\"}}\n", game, cPlayerSuffix);
		if (android)
			outText.AppendF("\"{0}{1}\" = {{Path = \"{0}{1}\"}}\n", game, cAndroidPlayerSuffix);
		outText.Append(configs);
		return .Ok;
	}

	/// Whether `name` is the project of one of the packages' parts.
	private static bool IsPart(List<ProjectPackage> packages, StringView name)
	{
		for (let package in packages)
		{
			for (let kind in package.Parts)
			{
				if (name == scope $"{package.Name}.{kind}")
					return true;
			}
		}
		return false;
	}

	/// An executable's project: the stock startup, the engine's plugin parts it links
	/// (`engineParts`: the player's, those the project enables; the stock editor startup links them
	/// all) and every part of the project's packages its role loads.
	public static void ExecutableProject(StringView game, bool editor, List<ProjectPackage> packages, StringView configs, String outText,
		List<String> engineParts = null)
	{
		let name = scope $"{game}{editor ? cEditorSuffix : cPlayerSuffix}";
		outText.AppendF("FileVersion = 1\n\n[Project]\nName = \"{}\"\nTargetType = \"BeefGUIApplication\"\n", name);
		outText.AppendF("StartupObject = \"{}.Program\"\n\n[Dependencies]\ncorlib = \"*\"\n", name);
		outText.AppendF("\"{}\" = \"*\"\n", editor ? cEditorStartup : cPlayerStartup);
		if (engineParts != null)
		{
			for (let part in engineParts)
				outText.AppendF("\"{}\" = \"*\"\n", part);
		}
		let role = editor ? HostRole.Editor : HostRole.Player;
		for (let package in packages)
		{
			for (let kind in package.Parts)
			{
				if (role.Loads(kind))
					outText.AppendF("\"{}.{}\" = \"*\"\n", package.Name, kind);
			}
		}
		if (!configs.IsEmpty)
			outText.AppendF("\n{}", configs);
	}

	/// The stock editor's [Configs.*] sections, its post-build steps among them, with the
	/// workspace-relative paths into the checkout made absolute.
	public static void StockEditorConfigs(StringView stockEditor, StringView checkout, String outText)
	{
		let index = stockEditor.IndexOf("\n[Configs.");
		if (index < 0)
			return;
		outText.Append(stockEditor.Substring(index + 1));
		outText.Replace("$(WorkspaceDir)/..", Slashed(checkout, .. scope .()));
	}

	/// The executable's Main: one call into the stock startup.
	public static void ProgramText(StringView game, bool editor, String outText)
	{
		let call = editor ? "Sedulous.Editor.Main.EditorMain.Run" : "Sedulous.Engine.Player.DesktopMain.DesktopPlayerMain.Run";
		outText.AppendF("namespace {}{};\n\nclass Program\n{{\n\tpublic static int Main(System.String[] args) => {}(args);\n}}\n",
			game, editor ? cEditorSuffix : cPlayerSuffix, call);
	}

	/// The Android player's project: the Android startup, the engine's plugin parts the project
	/// enables on Android (`engineParts`) and every part of the project's packages a player loads.
	/// A console application, as the stock Android player is: BeefBuild makes each project a static
	/// archive for Android, and the NDK links them into the app's library.
	public static void AndroidPlayerProject(StringView game, List<ProjectPackage> packages, List<String> engineParts, String outText)
	{
		let name = scope $"{game}{cAndroidPlayerSuffix}";
		outText.AppendF("FileVersion = 1\n\n[Project]\nName = \"{}\"\nTargetType = \"BeefConsoleApplication\"\n", name);
		outText.AppendF("StartupObject = \"{}.Program\"\n\n[Dependencies]\ncorlib = \"*\"\n", name);
		outText.AppendF("\"{}\" = \"*\"\n", cAndroidPlayerStartup);
		for (let part in engineParts)
			outText.AppendF("\"{}\" = \"*\"\n", part);
		for (let package in packages)
		{
			for (let kind in package.Parts)
			{
				if (HostRole.Player.Loads(kind))
					outText.AppendF("\"{}.{}\" = \"*\"\n", package.Name, kind);
			}
		}
	}

	/// The Android player's Main: one call into the Android startup.
	public static void AndroidProgramText(StringView game, String outText)
	{
		outText.AppendF("namespace {}{};\n\nclass Program\n{{\n\tpublic static int Main(System.String[] args) => Sedulous.Engine.Player.AndroidMain.AndroidPlayerMain.Run(args);\n}}\n",
			game, cAndroidPlayerSuffix);
	}

	/// The build config a preset's template config names: a Release template is a ShippingRelease
	/// build and a Profile one a Release build (BuildLayout.TemplateConfigFor, inverted); Debug and
	/// Test are themselves.
	public static void BuildConfigFor(StringView presetConfig, String outConfig)
	{
		if (presetConfig.IsEmpty || (presetConfig == "Release"))
			outConfig.Set("ShippingRelease");
		else if (presetConfig == "Profile")
			outConfig.Set("Release");
		else
			outConfig.Set(presetConfig);
	}

	/// The configs Build Project makes the player in: Debug, then each one a preset for this host
	/// exports with, once each in the order the presets name them. The editor is built in Debug.
	public static void PlayerConfigs(ExportPresetSet presets, List<String> outConfigs)
	{
		outConfigs.Add(new .("Debug"));
		for (let preset in presets.Presets)
		{
			if (preset.Platform != BuildLayout.HostPlatformName)
				continue;
			let config = BuildConfigFor(preset.Config, .. scope .());
			bool listed = false;
			for (let existing in outConfigs)
				listed |= existing == config;
			if (!listed)
				outConfigs.Add(new .(config));
		}
	}

	/// The configs Build Project makes the Android player in: each one a preset for Android
	/// exports with, once each in the order the presets name them; none without such a preset.
	public static void AndroidPlayerConfigs(ExportPresetSet presets, List<String> outConfigs)
	{
		for (let preset in presets.Presets)
		{
			if (preset.Platform != BuildLayout.cAndroidPlatform)
				continue;
			let config = BuildConfigFor(preset.Config, .. scope .());
			bool listed = false;
			for (let existing in outConfigs)
				listed |= existing == config;
			if (!listed)
				outConfigs.Add(new .(config));
		}
	}

	/// The Android NDK the Android player is linked with, into `outNdk`: `ndkHome`
	/// (ANDROID_NDK_HOME) when it holds one, else the newest version under `sdk`'s ndk/ folder,
	/// compared by its numbers (27.10 after 27.9); empty when there is none. A folder is an NDK when
	/// it holds the NDK's CMake toolchain file.
	public static void FindAndroidNdk(StringView ndkHome, StringView sdk, String outNdk)
	{
		outNdk.Clear();
		if (!ndkHome.IsEmpty && FileExists(PathJoin(ndkHome, cNdkToolchain, .. scope .())))
		{
			outNdk.Set(ndkHome);
			return;
		}
		if (sdk.IsEmpty)
			return;
		let folder = PathJoin(sdk, "ndk", .. scope .());
		let versions = scope List<String>();
		defer { ClearAndDeleteItems!(versions); }
		ListDirectory(folder, scope [&](name, isDirectory) =>
			{
				if (isDirectory)
					versions.Add(new .(name));
			});
		String best = null;
		for (let version in versions)
		{
			let candidate = PathJoin(folder, version, .. scope .());
			if (FileExists(PathJoin(candidate, cNdkToolchain, .. scope .())) && ((best == null) || NewerVersion(version, best)))
				best = version;
		}
		if (best != null)
			PathJoin(folder, best, outNdk);
	}

	/// The NDK this machine names: ANDROID_NDK_HOME, else the newest under ANDROID_HOME's ndk/.
	public static void FindAndroidNdk(String outNdk)
	{
		let ndkHome = scope String();
		let sdk = scope String();
		Environment.GetEnvironmentVariable("ANDROID_NDK_HOME", ndkHome).IgnoreError();
		Environment.GetEnvironmentVariable("ANDROID_HOME", sdk).IgnoreError();
		FindAndroidNdk(ndkHome, sdk, outNdk);
	}

	/// Whether version `a` is newer than `b`, number by number ("27.10" after "27.9"), the longer
	/// newer when one runs out first.
	private static bool NewerVersion(StringView a, StringView b)
	{
		let left = scope List<uint64>();
		let right = scope List<uint64>();
		VersionNumbers(a, left);
		VersionNumbers(b, right);
		for (int i = 0; (i < left.Count) && (i < right.Count); i++)
		{
			if (left[i] != right[i])
				return left[i] > right[i];
		}
		return left.Count > right.Count;
	}

	private static void VersionNumbers(StringView version, List<uint64> outNumbers)
	{
		for (let part in version.Split('.'))
		{
			uint64 value = 0;
			for (let c in part.RawChars)
			{
				if (c.IsDigit)
					value = value * 10 + (uint64)(c - '0');
			}
			outNumbers.Add(value);
		}
	}

	/// Whether the project enables a package of its own (an entry with a path).
	public static bool HasPackages(ProjectSettings settings)
	{
		for (let entry in settings.Plugins)
		{
			if (!entry.Path.IsEmpty)
				return true;
		}
		return false;
	}

	/// The first `name` (with the host's executable suffix) in the directories of `searchPath`,
	/// a PATH value. False when none holds it.
	public static bool FindOnPath(StringView searchPath, StringView name, String outPath)
	{
		let file = BuildLayout.ExecutableName(name, .. scope .());
#if BF_PLATFORM_WINDOWS
		let separator = ';';
#else
		let separator = ':';
#endif
		for (let dir in searchPath.Split(separator))
		{
			if (dir.IsEmpty)
				continue;
			let candidate = PathJoin(dir, file, .. scope .());
			if (FileExists(candidate))
			{
				outPath.Set(candidate);
				return true;
			}
		}
		return false;
	}

	/// BeefBuild, found on PATH only.
	public static bool FindBeefBuild(String outPath)
	{
		let searchPath = scope String();
		if (Environment.GetEnvironmentVariable("PATH", searchPath) case .Err)
			return false;
		return FindOnPath(searchPath, "BeefBuild", outPath);
	}

	/// The project's player for `config`, when it is built and newer than every file of the
	/// project's packages: what an export of a project with packages ships (with `android`, the
	/// library the Android app loads). NotFound for a player never built, InvalidArgument for one
	/// older than a file of a package.
	public static Result<void, ErrorCode> FreshPlayer(StringView projectDir, ProjectSettings settings, StringView config, String outPath, bool android = false)
	{
		let game = GameName(settings.Name, .. scope .());
		if (android)
			AndroidPlayerPath(projectDir, game, config, outPath..Clear());
		else
			ExecutablePath(projectDir, game, false, config, outPath);
		if (!FileStat(outPath, let size, let built))
			return .Err(.NotFound);
		for (let entry in settings.Plugins)
		{
			if (entry.Path.IsEmpty)
				continue;
			if (NewestFile(PathJoin(projectDir, entry.Path, .. scope .())) > built)
				return .Err(.InvalidArgument);
		}
		return .Ok;
	}

	/// The newest modification time of any file under `dir`, nought for none.
	private static int64 NewestFile(StringView dir)
	{
		int64 newest = 0;
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		let directories = scope List<String>();
		defer { ClearAndDeleteItems!(directories); }
		ListDirectory(dir, scope [&](name, isDirectory) =>
			{
				if (isDirectory)
					directories.Add(new .(name));
				else
					names.Add(new .(name));
			});
		for (let name in names)
		{
			if (FileStat(PathJoin(dir, name, .. scope .()), let size, let ticks) && (ticks > newest))
				newest = ticks;
		}
		for (let sub in directories)
			newest = Math.Max(newest, NewestFile(PathJoin(dir, sub, .. scope .())));
		return newest;
	}

	/// The first executable a build of `game` should have made and has not, in `outPath`: the
	/// editor in Debug, then the player in each of `playerConfigs`, then the Android player in each
	/// of `androidConfigs`. False when all are there.
	public static bool FindUnbuilt(StringView projectDir, StringView game, List<String> playerConfigs, String outPath, List<String> androidConfigs = null)
	{
		ExecutablePath(projectDir, game, true, "Debug", outPath..Clear());
		if (!FileExists(outPath))
			return true;
		for (let config in playerConfigs)
		{
			ExecutablePath(projectDir, game, false, config, outPath..Clear());
			if (!FileExists(outPath))
				return true;
		}
		if (androidConfigs != null)
		{
			for (let config in androidConfigs)
			{
				AndroidPlayerPath(projectDir, game, config, outPath..Clear());
				if (!FileExists(outPath))
					return true;
			}
		}
		outPath.Clear();
		return false;
	}

	/// Build Project: generates the workspace, then runs BeefBuild over it once per executable
	/// and config (the editor in Debug, the player in PlayerConfigs, and the Android player in
	/// AndroidPlayerConfigs, each linked through the NDK into the app's library), one at a time,
	/// each run's output to the log. Refused, with why in `outError`, outside an engine checkout
	/// (`dataRoot` is in none), for a project with no package of its own, without BeefBuild on
	/// PATH, for an Android preset without the Android NDK (before anything builds), at the first
	/// run that fails, or when a run said it built and an executable is not there.
	/// Blocking: run it on the build lane.
	///
	/// Each step is logged, and the end is the line "Build Project: built": it runs for minutes
	/// (the first one compiles the engine beside the packages), and someone reading the log, or
	/// a caller driving the editor over MCP, has nothing else to tell a running build from a
	/// finished one.
	public static Result<void, ErrorCode> Build(StringView projectDir, ProjectSettings settings, ExportPresetSet presets, StringView dataRoot, String outError)
	{
		let checkout = scope String();
		if (!FindCheckout(dataRoot, checkout))
		{
			outError.Set(scope $"a project's build needs an engine checkout, and '{dataRoot}' is in none");
			return .Err(.NotSupported);
		}
		if (!HasPackages(settings))
		{
			outError.Set("the project has no package of its own (Add Native Code makes one)");
			return .Err(.NotFound);
		}
		let androidConfigs = scope List<String>();
		defer { ClearAndDeleteItems!(androidConfigs); }
		AndroidPlayerConfigs(presets, androidConfigs);
		let ndk = scope String();
		if (!androidConfigs.IsEmpty)
		{
			FindAndroidNdk(ndk);
			if (ndk.IsEmpty)
			{
				outError.Set(scope $"a preset exports to Android, and the game's player for the app is built with the Android NDK: {cNdkAdvice}");
				return .Err(.NotFound);
			}
		}
		let beefBuild = scope String();
		if (!FindBeefBuild(beefBuild))
		{
			outError.Set("BeefBuild is not on PATH");
			return .Err(.NotFound);
		}
		if (Generate(projectDir, settings, checkout, outError, !androidConfigs.IsEmpty) case .Err(let err))
			return .Err(err);

		let game = GameName(settings.Name, .. scope .());
		let configs = scope List<String>();
		defer { ClearAndDeleteItems!(configs); }
		PlayerConfigs(presets, configs);
		let workspace = Directory(projectDir, .. scope .());
		GlobalLog(.Information, "Build Project: generated the workspace in '{}' (the first build compiles the engine too)", workspace);
		if (RunBeefBuild(beefBuild, workspace, scope $"{game}{cEditorSuffix}", "Debug", outError) case .Err(let editorErr))
			return .Err(editorErr);
		for (let config in configs)
		{
			if (RunBeefBuild(beefBuild, workspace, scope $"{game}{cPlayerSuffix}", config, outError) case .Err(let playerErr))
				return .Err(playerErr);
		}
		for (let config in androidConfigs)
		{
			let program = scope $"{game}{cAndroidPlayerSuffix}";
			if (RunBeefBuild(beefBuild, workspace, program, config, outError, BuildLayout.cAndroidBuildPlatform) case .Err(let androidErr))
				return .Err(androidErr);
			if (LinkAndroidPlayer(checkout, ndk, projectDir, game, config, outError) case .Err(let linkErr))
				return .Err(linkErr);
		}
		// BeefBuild's exit alone is not the word on it: a run can end well with nothing built
		// (a project it did not find), so the executables themselves are checked.
		let unbuilt = scope String();
		if (FindUnbuilt(projectDir, game, configs, unbuilt, androidConfigs))
		{
			outError.Set(scope $"BeefBuild ended without building '{unbuilt}'");
			return .Err(.NotFound);
		}
		GlobalLog(.Information, "Build Project: built - Project > Open With This Build runs it");
		return .Ok;
	}

	/// One BeefBuild run over the workspace for `platform` (BeefBuild's name; empty: this host's),
	/// its output to the log line by line.
	private static Result<void, ErrorCode> RunBeefBuild(StringView beefBuild, StringView workspace, StringView project, StringView config, String outError,
		StringView platform = "")
	{
		GlobalLog(.Information, "Build Project: {} ({})", project, config);
		let workspaceArg = scope $"-workspace={workspace}";
		let configArg = scope $"-config={config}";
		let platformArg = scope $"-platform={platform.IsEmpty ? BuildLayout.HostPlatformName : platform}";
		let projectArg = scope $"-project={project}";
		let result = scope ProcessResult();
		Process.Run(beefBuild, scope StringView[](workspaceArg, configArg, platformArg, projectArg), result);
		for (let line in result.Output.Split('\n'))
		{
			if (!line.IsWhiteSpace)
				GlobalLog(.Information, "Build Project: {}", line);
		}
		if (result.ExitCode != 0)
		{
			outError.Set(scope $"BeefBuild failed building {project} ({config}), exit {result.ExitCode}");
			return .Err(.Internal);
		}
		return .Ok;
	}

	/// Links the Android player BeefBuild compiled for `config` into the library the app loads, as
	/// the stock player's is linked: the native entry (the program's native/AndroidMain.c, which
	/// hands SDL's activity to Beef's main), SDL whole, the program's archive first, then every other
	/// archive of the build and the engine's native libraries for Android in one group, and Beef's
	/// runtime. The library keeps its debug information beside it (libmain.so.debug, which a
	/// symbolizer reads) and libmain.so is the stripped copy an app carries.
	public static Result<void, ErrorCode> LinkAndroidPlayer(StringView checkout, StringView ndk, StringView projectDir, StringView game, StringView config,
		String outError)
	{
		let platform = BuildLayout.cAndroidBuildPlatform;
		let tools = PathJoin(ndk, cNdkTools, .. scope .());
		let clang = PathJoin(tools, scope $"{platform}-clang{cNdkScriptSuffix}", .. scope .());
		let clangxx = PathJoin(tools, scope $"{platform}-clang++{cNdkScriptSuffix}", .. scope .());
		let strip = PathJoin(tools, BuildLayout.ExecutableName("llvm-strip", .. scope .()), .. scope .());
		let deps = PathJoin(checkout, "Dependencies", .. scope .());
		let build = PathJoin(Directory(projectDir, .. scope .()), scope $"build/{config}_{platform}", .. scope .());
		let program = scope $"{game}{cAndroidPlayerSuffix}";
		let programDir = PathJoin(build, program, .. scope .());
		let start = PathJoin(programDir, scope $"{program}.a", .. scope .());
		if (!FileExists(start))
		{
			outError.Set(scope $"BeefBuild ended without building '{start}'");
			return .Err(.NotFound);
		}
		GlobalLog(.Information, "Build Project: linking {} ({}) with the NDK in '{}'", cAndroidPlayerLibrary, config, ndk);

		let entry = PathJoin(programDir, "AndroidMain.o", .. scope .());
		let source = PathJoin(checkout, "Code/Engine/Sedulous.Engine.Player.Android/native/AndroidMain.c", .. scope .());
		let sdlInclude = scope $"-I{deps}/SDL3-Beef/SDL/include";
		if (RunTool(clang, scope StringView[]("-c", "-fPIC", sdlInclude, source, "-o", entry), "compiling the native entry", outError) case .Err(let compileErr))
			return .Err(compileErr);

		let archives = scope List<String>();
		defer { ClearAndDeleteItems!(archives); }
		CollectArchives(build, archives);
		let ownArchives = scope List<String>();
		defer { ClearAndDeleteItems!(ownArchives); }
		for (let archive in archives)
		{
			if (archive != start)
				ownArchives.Add(new .(archive));
		}
		let native = scope List<String>();
		defer { ClearAndDeleteItems!(native); }
		let libraries = scope List<String>();
		defer { ClearAndDeleteItems!(libraries); }
		ListDirectory(deps, scope [&](name, isDirectory) =>
			{
				if (isDirectory && (name != "SDL3-Beef") && (name != "BeefRT-Android"))
					libraries.Add(new .(name));
			});
		libraries.Sort(scope (a, b) => a <=> b);
		for (let library in libraries)
			CollectArchives(PathJoin(deps, scope $"{library}/dist/Release-Android64", .. scope .()), native);

		let full = scope $"{programDir}/{cAndroidPlayerLibrary}.debug";
		let args = scope List<StringView>();
		args.Add("-shared");
		args.Add("-o");
		args.Add(full);
		args.Add(entry);
		args.Add("-Wl,--whole-archive");
		args.Add(scope:: $"{deps}/SDL3-Beef/dist/Release-Android64/libSDL3.a");
		args.Add("-Wl,--no-whole-archive");
		args.Add(start);
		args.Add("-Wl,--start-group");
		for (let archive in ownArchives)
			args.Add(archive);
		for (let archive in native)
			args.Add(archive);
		args.Add(scope:: $"{deps}/BeefRT-Android/dist/Release-Android64/libBeefRT.a");
		args.Add("-Wl,--end-group");
		for (let flag in StringView[?]("-static-libstdc++", "-landroid", "-llog", "-lm", "-ldl", "-lGLESv2", "-lEGL", "-lOpenSLES", "-laaudio",
			"-pthread", "-Wl,--no-undefined"))
			args.Add(flag);
		if (RunTool(clangxx, args, "linking the player", outError) case .Err(let linkErr))
			return .Err(linkErr);
		let library = PathJoin(programDir, cAndroidPlayerLibrary, .. scope .());
		if (RunTool(strip, scope StringView[]("--strip-debug", "-o", library, full), "stripping the player", outError) case .Err(let stripErr))
			return .Err(stripErr);
		return .Ok;
	}

	/// The NDK's compilers, under the NDK: the host's prebuilt LLVM.
#if BF_PLATFORM_WINDOWS
	private const String cNdkTools = "toolchains/llvm/prebuilt/windows-x86_64/bin";
	private const String cNdkScriptSuffix = ".cmd";
#elif BF_PLATFORM_MACOS
	private const String cNdkTools = "toolchains/llvm/prebuilt/darwin-x86_64/bin";
	private const String cNdkScriptSuffix = "";
#else
	private const String cNdkTools = "toolchains/llvm/prebuilt/linux-x86_64/bin";
	private const String cNdkScriptSuffix = "";
#endif

	/// What a refusal for a missing NDK tells the user to do.
	public const String cNdkAdvice = "install it with the SDK Manager (under the Android SDK's ndk/ folder) or set ANDROID_NDK_HOME";

	/// Every static archive (.a) under `dir`, sorted by path, appended.
	private static void CollectArchives(StringView dir, List<String> outArchives)
	{
		let found = scope List<String>();
		defer { ClearAndDeleteItems!(found); }
		CollectArchivesUnder(dir, found);
		found.Sort(scope (a, b) => a <=> b);
		for (let archive in found)
			outArchives.Add(new .(archive));
	}

	private static void CollectArchivesUnder(StringView dir, List<String> outArchives)
	{
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		let directories = scope List<String>();
		defer { ClearAndDeleteItems!(directories); }
		ListDirectory(dir, scope [&](name, isDirectory) =>
			{
				if (isDirectory)
					directories.Add(new .(name));
				else if (name.EndsWith(".a"))
					names.Add(new .(name));
			});
		for (let name in names)
			outArchives.Add(PathJoin(dir, name, .. new .()));
		for (let sub in directories)
			CollectArchivesUnder(PathJoin(dir, sub, .. scope .()), outArchives);
	}

	/// Runs one of the NDK's tools, its output to the log; refused with what it was doing.
	private static Result<void, ErrorCode> RunTool(StringView tool, Span<StringView> arguments, StringView doing, String outError)
	{
		let result = scope ProcessResult();
		Process.Run(tool, arguments, result);
		for (let line in result.Output.Split('\n'))
		{
			if (!line.IsWhiteSpace)
				GlobalLog(.Information, "Build Project: {}", line);
		}
		if (result.ExitCode != 0)
		{
			outError.Set(scope $"the NDK failed {doing} ({tool}), exit {result.ExitCode}");
			return .Err(.Internal);
		}
		return .Ok;
	}

	/// A path with forward slashes, as the workspace and project files take one on every host.
	private static void Slashed(StringView path, String outPath)
	{
		outPath.Set(path);
		outPath.Replace('\\', '/');
	}

	private static Result<void> ReadText(StringView path, String outText)
	{
		let bytes = scope List<uint8>();
		if (ReadFile(path, bytes) case .Err)
			return .Err;
		outText.Append(StringView((char8*)bytes.Ptr, bytes.Count));
		return .Ok;
	}

	/// Writes `text` unless the file holds it already, making the folders on the way.
	private static Result<void> WriteIfChanged(StringView path, StringView text)
	{
		let existing = scope String();
		if ((ReadText(path, existing) case .Ok) && (existing == text))
			return .Ok;
		if (!MakeDirectories(PathParent(path, .. scope .())))
			return .Err;
		if (WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Err)
			return .Err;
		return .Ok;
	}

	private static bool MakeDirectories(StringView dir)
	{
		if (dir.IsEmpty || DirectoryExists(dir))
			return true;
		if (!MakeDirectories(PathParent(dir, .. scope .())))
			return false;
		return CreateDirectory(dir) || DirectoryExists(dir);
	}
}
