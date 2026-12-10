using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Content;
using Sedulous.Engine.Project;
using Sedulous.Runtime;
using Sedulous.Scene.Resource;
using Sedulous.Shaders;
using Sedulous.Shaders.Resource;
using Sedulous.VFS;
using Sedulous.VFS.Pak;

namespace Sedulous.Editor.Project;

/// The export driver's helpers: the cooked tree packed with the reachable filter, a scene
/// staged as a binary product, the shader pack cooked into the dist's Data, and the small
/// name helpers.
static class ExportStaging
{
	public const String cSceneStream = "scene";

	/// Whether a packed file's owner is in the reachable set: the instance whose envelope
	/// ("<path>.rasset") or sidecar ("<path>.<stream>.bin" or ".data") the file is. Exact, so
	/// "Rock" never claims the files of a "Rock.2" beside it.
	public static bool FileOwnerReachable(StringView file, HashSet<String> reachablePaths)
	{
		let owner = Sidecars.OwnerPathOf(file, ProjectLayout.CookedAssetExtension);
		return !owner.IsEmpty && reachablePaths.Contains(scope String(owner));
	}

	/// Every file under `folder` of the mount into the pak; `reachablePaths` null packs all.
	/// `excludedPaths`: instances whose files are left out, a stripped copy being staged instead or
	/// the source gone.
	public static bool PackTree(NativeFileSystem mount, StringView folder, PakBuilder pak, ref int fileCount, HashSet<String> reachablePaths,
		HashSet<String> excludedPaths = null)
	{
		let entries = scope List<DirEntry>();
		defer { for (var entry in entries) entry.Dispose(); }
		if (mount.Enumerate(folder, entries) case .Err)
			return folder.IsEmpty;
		for (let entry in entries)
		{
			let path = folder.IsEmpty ? scope:: String(entry.Name) : PathJoin(folder, entry.Name, .. scope:: .());
			if (entry.IsDirectory)
			{
				if (!PackTree(mount, path, pak, ref fileCount, reachablePaths, excludedPaths))
					return false;
				continue;
			}
			if ((reachablePaths != null) && !FileOwnerReachable(path, reachablePaths))
				continue;
			if ((excludedPaths != null) && FileOwnerReachable(path, excludedPaths))
				continue; // replaced by a staged copy
			let stream = mount.Open(path, .Read);
			if (stream == null)
				return false;
			defer delete stream;
			let bytes = scope List<uint8>();
			bytes.Resize((int)stream.Size());
			if ((bytes.Count > 0) && (stream.Read(bytes) != bytes.Count))
				return false;
			pak.Add(path, bytes);
			fileCount++;
		}
		return true;
	}

	/// The staging database's group for an instance's group path, created as needed.
	private static Group StagingGroup(Instance instance, ContentDatabase staging)
	{
		var group = staging.RootGroup;
		for (let part in instance.OwningGroup.GetPath(.. scope .()).Split('/'))
		{
			if (part.IsEmpty)
				continue;
			group = group.CreateGroup(part);
			if (group == null)
				return null;
		}
		return group;
	}

	/// A custom shader's cooked product, staged without its HLSL under the SAME id and path:
	/// the dist's pack carries the shader as bytecode; the entries, lattices and property table
	/// stay, so materials and the runtime still resolve it.
	public static bool StageStrippedShader(Instance product, ContentDatabase staging)
	{
		let object = product.ReadObject();
		defer { if (object != null) delete object; }
		let shader = (object != null) ? Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as ShaderSource : null;
		let group = StagingGroup(product, staging);
		if ((shader == null) || (group == null))
			return false;
		shader.StripSources(); // every program's HLSL
		let staged = group.CreateInstanceWithId(product.Id, product.Name, product.TypeName);
		return (staged != null) && (staged.WriteObject(shader) case .Ok);
	}

	/// The scene's document and stream into the staging database at the same group path,
	/// the stream pre-transcoded when `sceneStreams` has it, else verbatim.
	public static bool StageScene(Instance scene, ContentDatabase staging, Dictionary<Guid, List<uint8>> sceneStreams)
	{
		let group = StagingGroup(scene, staging);
		if (group == null)
			return false;
		let object = scene.ReadObject();
		if (object == null)
			return false;
		defer delete object;
		let staged = group.CreateInstanceWithId(scene.Id, scene.Name, scene.TypeName);
		if ((staged == null) || (staged.WriteObject(object) case .Err))
			return false;
		if ((sceneStreams != null) && sceneStreams.TryGetValue(scene.Id, let pre))
			return staged.WriteData(cSceneStream, pre) case .Ok;
		let stream = scene.ReadData(cSceneStream);
		if (stream == null)
			return true;
		defer delete stream;
		let bytes = scope List<uint8>();
		bytes.Resize((int)stream.Size());
		if ((bytes.Count > 0) && (stream.Read(bytes) != bytes.Count))
			return false;
		return staged.WriteData(cSceneStream, bytes) case .Ok;
	}

	public static bool IsSceneLike(Instance instance)
		=> (instance.TypeName == McpDocumentNames.cSceneDocument) || (instance.TypeName == McpDocumentNames.cPrefabDocument);

	public static void CollectScenes(Group group, List<Instance> outScenes)
	{
		for (let instance in group.Instances)
			if (IsSceneLike(instance))
				outScenes.Add(instance);
		for (let child in group.Groups)
			CollectScenes(child, outScenes);
	}

	public static void CollectAllInstances(Group group, List<Instance> outInstances)
	{
		for (let instance in group.Instances)
			outInstances.Add(instance);
		for (let child in group.Groups)
			CollectAllInstances(child, outInstances);
	}

	/// Letters, digits, '-', '_' and '.' pass; anything else is '-'; empty is "export".
	public static void SanitizeName(StringView name, String outName)
	{
		outName.Clear();
		for (let c in name)
			outName.Append((c.IsLetterOrDigit || (c == '-') || (c == '_') || (c == '.')) ? c : '-');
		if (outName.IsEmpty)
			outName.Set("export");
	}

	/// The preset's player name or the template's binary, with .exe on a Windows target and
	/// .html on the web.
	public static void PlayerOutputName(StringView platform, StringView playerName, StringView templateBinary, String outName)
	{
		outName.Set(playerName.IsEmpty ? templateBinary : playerName);
		if (platform.StartsWith("Win") && !outName.EndsWith(".exe"))
			outName.Append(".exe");
		// The web player is its page: renamed, it stays a page, or the browser downloads it.
		if (templateBinary.EndsWith(".html") && !outName.EndsWith(".html"))
			outName.Append(".html");
	}

	/// The DXC runtime is omitted from a dist: it renders from the cooked shader pack.
	public static bool IsDxcRuntimeLib(StringView name) => name.Contains("dxcompiler") || name.Contains("dxil");

	public static bool IsWebPlatform(StringView platform) => platform.StartsWith("Web") || platform.StartsWith("Wasm");

	/// WGSL for the web, SPIR-V and DXIL for Windows, SPIR-V elsewhere.
	public static void FormatsForPlatform(StringView platform, List<CookedShaderFormat> outFormats)
	{
		if (IsWebPlatform(platform))
			outFormats.Add(.Wgsl);
		else if (platform.StartsWith("Win"))
		{
			outFormats.Add(.SpirV);
			outFormats.Add(.Dxil);
		}
		else
			outFormats.Add(.SpirV);
	}

	/// The shader folders (<plugin data>/Engine/Shaders) of the plugins `project` enables on
	/// `platform`, which the export's shader pack cooks with the engine's, appended to
	/// `outFolders` (the caller's to delete): a project package's in its folder, an official
	/// plugin's in its package in this tool's checkout, else in the copy an editor distribution
	/// keeps under the data root. A plugin whose manifest is found and does not enable it there is
	/// left out.
	public static void PluginShaderFolders(EditorProject project, StringView dataRoot, StringView platform, List<String> outFolders)
	{
		let listed = scope List<LinkedPluginFolder>();
		defer { ClearAndDeleteItems!(listed); }
		PluginPackages.OwnPackageFolders(listed);
		for (let entry in project.Settings.Plugins)
		{
			let data = scope String();
			if (entry.Path.IsEmpty)
				PluginPackages.FindPluginDataFolder(dataRoot, entry.Id, listed, data);
			else
				PathJoin(PathJoin(project.Directory, entry.Path, .. scope .()), "Data", data);
			let shaderFolder = PathJoin(data, ShaderSystemHost.cShaderFolder, .. scope .());
			if (data.IsEmpty || !DirectoryExists(shaderFolder))
				continue;
			let manifest = scope PluginManifest();
			if ((PluginManifest.Load(PathParent(data, .. scope .()), manifest) case .Ok) && (entry.EnablementOn(manifest, platform) != .Enabled))
				continue;
			outFolders.Add(new .(shaderFolder));
		}
	}

	/// Cooks the engine shader corpus under the data root, with the plugins' shader folders
	/// `pluginShaderFolders` (PluginShaderFolders), and the project's custom shaders the
	/// dist ships (`projectShaders`, their cooked ShaderSource products in `cooked`), into
	/// <dist>/Data/Engine/Shaders/shaders.dpak, and writes the data root marker beside it, so the
	/// shipped player finds its data the way every executable does and renders with no compiler.
	public static Result<void, ErrorCode> StageShaderPack(StringView outputDir, StringView dataRoot, StringView platform,
		ContentDatabase cooked, Span<Guid> projectShaders, Span<String> pluginShaderFolders, out int outVariants)
	{
		outVariants = 0;
		let shaderDir = DataPath(dataRoot, ShaderSystemHost.cShaderFolder, .. scope .());
		if (!DirectoryExists(shaderDir))
		{
			GlobalLog(.Error, "Export: cannot cook shaders: no '{}' under the data root '{}'", ShaderSystemHost.cShaderFolder, dataRoot);
			return .Err(.NotFound);
		}
		let compiler = scope ShaderCompiler();
		if (compiler.Initialize() case .Err)
		{
			GlobalLog(.Error, "Export: cannot cook shaders: the DXC compiler is unavailable");
			return .Err(.Internal);
		}
		let formats = scope List<CookedShaderFormat>();
		FormatsForPlatform(platform, formats);
		var options = ShaderCookOptions();
		options.ShaderDirectory = shaderDir;
		let pluginViews = scope List<StringView>();
		for (let folder in pluginShaderFolders)
			pluginViews.Add(folder);
		options.PluginShaderDirectories = pluginViews;
		options.ScratchDirectory = outputDir;
		options.Formats = formats;
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, options, pack, report);

		// The project's shaders: each stage under its entry point and lattice, every variant,
		// with the engine library on the include path (what their cook compiled against).
		if (!projectShaders.IsEmpty)
		{
			StringView[1] includePaths = .(shaderDir);
			let translator = ShaderPackCooker.CreateTranslator(compiler, outputDir, options.ValidateWgsl);
			defer delete translator;
			for (let id in projectShaders)
			{
				let product = (cooked != null) ? cooked.GetInstance(id) : null;
				let object = (product != null) ? product.ReadObject() : null;
				defer { if (object != null) delete object; }
				let source = (object != null) ? Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as ShaderSource : null;
				if (source == null)
				{
					report.AddError("a custom shader", "its cooked product is missing");
					continue;
				}
				// Each program's stages under their entry points and lattices (a surface shader's
				// depth and pick beside its main one).
				let sourceName = scope $"{source.Name}.hlsl";
				let programs = scope List<ShaderProgram>();
				defer { ClearAndDeleteItems!(programs); }
				source.GetPrograms(programs);
				for (let program in programs)
				{
					ShaderPackCooker.CookShaderStage(compiler, translator, program.Name, .Vertex, program.VertexSource,
						program.VertexEntryPoint, program.VertexVariantMask, sourceName, options, includePaths, pack, report);
					ShaderPackCooker.CookShaderStage(compiler, translator, program.Name, .Fragment, program.FragmentSource,
						program.FragmentEntryPoint, program.FragmentVariantMask, sourceName, options, includePaths, pack, report);
				}
			}
			report.Success = report.Errors.IsEmpty;
		}
		for (let error in report.Errors)
			GlobalLog(.Error, "Export: shader cook: {}", error);
		if (!report.Success)
			return .Err(.Internal);
		let distData = PathJoin(outputDir, "Data", .. scope .());
		let packPath = PathJoin(distData, ShaderSystemHost.cShaderPackPath, .. scope .());
		if (!CreateDirectory(PathParent(packPath, .. scope .())))
		{
			GlobalLog(.Error, "Export: could not create '{}'", PathParent(packPath, .. scope .()));
			return .Err(.Internal);
		}
		let output = scope FileStream(packPath, .Write);
		if (!output.IsValid || (pack.Write(output) case .Err))
		{
			GlobalLog(.Error, "Export: could not write '{}'", packPath);
			return .Err(.Internal);
		}
		let marker = "# Data root marker (Sedulous.VFS FindDataRoot). Staged by the export.\nversion: 1\n";
		if (WriteFile(PathJoin(distData, cDataRootMarker, .. scope .()), .((uint8*)marker.Ptr, marker.Length)) case .Err)
		{
			GlobalLog(.Error, "Export: could not write the data root marker");
			return .Err(.Internal);
		}
		outVariants = pack.Count;
		return .Ok;
	}
}
