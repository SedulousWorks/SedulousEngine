using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;

namespace Sedulous.Shaders;

/// Precompiles a whole HLSL corpus into a CookedShaderPack.
///
/// The export step that removes the compiler from a shipped build. For each stage file it
/// parses the variant directive, drift lints, enumerates the power set of the declared mask,
/// and emits a blob for every variant and requested format.
///
/// Runs on a development or CI host only. A shipped build just reads the pack.
static class ShaderPackCooker
{
	/// How deep an `#include` chain is followed when expanding for the lint.
	private const uint32 cMaxIncludeDepth = 8;

	/// Fills `pack` from every stage file under the shader directory and each plugin shader
	/// folder.
	///
	/// On any error the pack is left PARTIALLY filled and success is false. That is
	/// deliberate: the caller can inspect what did cook, and a shipped build must refuse a
	/// pack that did not cook clean.
	public static void CookEngineShaders(ShaderCompiler compiler, ShaderCookOptions options,
		CookedShaderPack pack, ShaderCookReport report)
	{
		// The effects' tables, from the includes that declare them.
		CookShaderEffects(options.ShaderDirectory, pack, report);

		let translator = scope WgslTranslator(compiler, options.ScratchDirectory);
		translator.SetValidateWithTint(options.ValidateWgsl);
		ConfigureTools(translator);

		// The engine's folder, then each plugin's, its own folder first on the include path:
		// every variant gathered, then all of them cooked together.
		let cooks = scope ShaderCooks();
		if (!GatherShaderFolder(options.ShaderDirectory, options, cooks, pack, report))
		{
			report.AddError(options.ShaderDirectory, "could not list the shader directory");
			return;
		}
		for (let folder in options.PluginShaderDirectories)
		{
			if (!GatherShaderFolder(folder, options, cooks, pack, report))
				report.AddError(folder, "could not list the plugin shader directory");
		}
		CookVariants(compiler, translator, options, cooks, pack, report);

		report.Success = report.Errors.IsEmpty;
	}

	/// Adds every stage file in `folder` to `cooks`, with `folder` and then the engine's shader
	/// folder on the include path. False when the folder cannot be listed.
	private static bool GatherShaderFolder(StringView folder, ShaderCookOptions options, ShaderCooks cooks,
		CookedShaderPack pack, ShaderCookReport report)
	{
		let files = scope List<String>();
		defer { ClearAndDeleteItems!(files); }

		if (!ListDirectory(folder, scope (name, isDirectory) =>
			{
				if (!isDirectory)
					files.Add(new String(name));
			}))
			return false;

		// The directory yields filesystem order, so it is SORTED here: the pack's entry
		// order, and therefore its bytes, must be reproducible across hosts and runs.
		files.Sort(scope (a, b) => String.Compare(a, b, false));

		StringView[2] ownFolder = .(folder, options.ShaderDirectory);
		let includePaths = Span<StringView>(&ownFolder[0], (folder == options.ShaderDirectory) ? 1 : 2);

		for (let fileName in files)
		{
			ShaderStage stage = .Vertex;
			let stem = scope String();
			if (!ParseStageFile(fileName, ref stage, stem))
				continue; // an .hlsli include, or something that is not a shader

			let source = scope String();
			if (!ReadStageSource(folder, fileName, source))
			{
				report.AddError(fileName, "could not read the source");
				continue;
			}

			// The directive comes from the STAGE FILE, but the lint runs over the include
			// expanded text: the flag conditionals live in the shared .hlsli bodies, and a
			// stage file is often just the directive plus one include.
			let directive = ShaderVariants.ParseVariantDirective(source);
			if (!LintIsClean(includePaths, source, directive.Mask, fileName, report))
				continue;

			report.FilesCooked++;
			// The corpus: a file per stage, each with its `main`.
			GatherShaderStage(stem, stage, source, ShaderCorpus.EntryPoint, directive.Mask, fileName,
				options, includePaths, cooks, pack);
		}
		return true;
	}

	/// Every .hlsli under `shaderDirectory` and its subfolders, as an include names it
	/// ("wind.hlsli", "surface/forward.hlsli"), each folder's files then its folders, each sorted.
	/// Depth limited like the include expansion.
	public static void CollectShaderLibraryFiles(StringView shaderDirectory, StringView relative, uint32 depth,
		List<String> outFiles)
	{
		let folder = scope String(shaderDirectory);
		if (!relative.IsEmpty)
			folder.AppendF("/{}", relative);
		let files = scope List<String>();
		let folders = scope List<String>();
		defer { ClearAndDeleteItems!(files); ClearAndDeleteItems!(folders); }
		ListDirectory(folder, scope (name, isDirectory) =>
			{
				if (isDirectory)
					folders.Add(new String(name));
				else if (name.EndsWith(".hlsli"))
					files.Add(new String(name));
			});
		files.Sort(scope (a, b) => String.Compare(a, b, false));
		folders.Sort(scope (a, b) => String.Compare(a, b, false));
		for (let file in files)
		{
			let path = new String(relative);
			if (!relative.IsEmpty)
				path.Append('/');
			path.Append(file);
			outFiles.Add(path);
		}
		if (depth >= cMaxIncludeDepth)
			return;
		for (let sub in folders)
		{
			let path = scope String(relative);
			if (!relative.IsEmpty)
				path.Append('/');
			path.Append(sub);
			CollectShaderLibraryFiles(shaderDirectory, path, depth + 1, outFiles);
		}
	}

	/// Every effect block the library's includes declare, into `outLibrary`: what the cook
	/// records in the pack, and where a tool with no shader system (the headless MCP host's
	/// material_set_shader) reads the effects' tables from. A malformed block, or two effects
	/// sharing a name or a flag, is left out with an error naming the file and line in
	/// `outErrors` (its strings the list's). False when any is.
	public static bool CollectShaderLibraryEffects(StringView shaderDirectory, ShaderEffectLibrary outLibrary, List<String> outErrors)
	{
		let files = scope List<String>();
		defer { ClearAndDeleteItems!(files); }
		CollectShaderLibraryFiles(shaderDirectory, "", 0, files);
		var ok = true;
		for (let file in files)
		{
			let text = scope String();
			if (!ReadStageSource(shaderDirectory, file, text))
			{
				outErrors.Add(new String()..AppendF("{}: could not read the source", file));
				ok = false;
				continue;
			}
			if (!ShaderProperties.HasEffect(text))
				continue;
			let blocks = scope List<ShaderEffectBlock>();
			defer { ClearAndDeleteItems!(blocks); }
			ShaderProperties.ParseEffects(text, blocks);
			for (let block in blocks)
			{
				if (!block.IsOk)
				{
					for (let error in block.Errors)
						outErrors.Add(new String()..AppendF("{}:{}: {}", file, error.Line, error.Message));
					ok = false;
					continue;
				}
				let error = scope String();
				if (!outLibrary.Add(block.Effect, error))
				{
					outErrors.Add(new String()..AppendF("{}:{}: {}", file, block.FirstLine, error));
					ok = false;
				}
			}
		}
		return ok;
	}

	/// Records every effect block the corpus's includes declare into the pack, so a game reads
	/// the effects' tables without the sources. A malformed block, or two effects sharing a name
	/// or a flag, is a cook error naming the file and line. False when any is.
	public static bool CookShaderEffects(StringView shaderDirectory, CookedShaderPack pack, ShaderCookReport report)
	{
		let library = scope ShaderEffectLibrary();
		var ok = CollectShaderLibraryEffects(shaderDirectory, library, report.Errors);
		for (let effect in library.All)
		{
			// The library refused a second name or flag already, as the pack would.
			let error = scope String();
			if (!pack.AddEffect(effect, error))
			{
				report.AddError(effect.Name, error);
				ok = false;
			}
		}
		return ok;
	}

	/// Cooks one shader stage into the pack: records its lattice and entry point, then emits
	/// every declared variant in every requested format. What the corpus cook does per stage
	/// file, and what an export does per stage of a project's shader (its expanded source,
	/// VSMain and PSMain). `sourceName` names the source in errors. False, the errors in the
	/// report, when any variant fails.
	public static bool CookShaderStage(ShaderCompiler compiler, WgslTranslator translator, StringView name,
		ShaderStage stage, StringView source, StringView entryPoint, ShaderFlags mask, StringView sourceName,
		ShaderCookOptions options, Span<StringView> includePaths, CookedShaderPack pack, ShaderCookReport report)
	{
		let cooks = scope ShaderCooks();
		GatherShaderStage(name, stage, source, entryPoint, mask, sourceName, options, includePaths, cooks, pack);
		return CookVariants(compiler, translator, options, cooks, pack, report);
	}

	/// Records a stage in the pack and adds a cook for each of its variants in each format.
	public static void GatherShaderStage(StringView name, ShaderStage stage, StringView source, StringView entryPoint,
		ShaderFlags mask, StringView sourceName, ShaderCookOptions options, Span<StringView> includePaths,
		ShaderCooks cooks, CookedShaderPack pack)
	{
		// Recorded so a shipped runtime canonicalizes onto the cooked lattice, which is what
		// makes development and a shipped build behave the same, and its modules run the
		// stage's function.
		pack.AddDeclaredMask(name, stage, mask);
		pack.AddEntryPoint(name, stage, entryPoint);

		let shared = new StageCook();
		shared.Name.Set(name);
		shared.Stage = stage;
		shared.Source.Set(source);
		shared.EntryPoint.Set(entryPoint);
		shared.SourceName.Set(sourceName);
		for (let folder in includePaths)
			shared.IncludePaths.Add(new String(folder));
		cooks.Stages.Add(shared);

		let variants = scope List<ShaderFlags>();
		ShaderVariants.EnumerateVariants(mask, variants);
		for (let flags in variants)
		{
			for (let format in options.Formats)
			{
				let cook = new VariantCook();
				cook.StageIndex = cooks.Stages.Count - 1;
				cook.Flags = flags;
				cook.Format = format;
				cooks.Variants.Add(cook);
			}
		}
	}

	/// Cooks the gathered variants across threads, then puts them in the pack in the order they
	/// were gathered, so its bytes and its errors are the same however many threads cooked them.
	/// A DXC compiler serves one thread at a time, so each worker has its own, with a translator
	/// over it; the calling thread uses those given. False when any variant failed, each with its
	/// error in the report.
	public static bool CookVariants(ShaderCompiler compiler, WgslTranslator translator, ShaderCookOptions options,
		ShaderCooks cooks, CookedShaderPack pack, ShaderCookReport report)
	{
		let count = (int32)cooks.Variants.Count;
		let threads = (options.Threads != 0) ? (int32)options.Threads : JobSystem.LogicalCoreCount();
		if (threads <= 1 || count <= 1)
		{
			for (let cook in cooks.Variants)
				CookOne(compiler, translator, options, cooks.Stages[cook.StageIndex], cook);
		}
		else
		{
			let jobs = scope JobSystem(threads - 1);
			// A worker's compiler is made on its first variant; one that could not be made stays
			// null and marked tried, and that worker's variants fail with the reason.
			let compilers = scope List<ShaderCompiler>();
			let translators = scope List<WgslTranslator>();
			let tried = scope List<bool>();
			for (int32 i < jobs.WorkerCount)
			{
				compilers.Add(null);
				translators.Add(null);
				tried.Add(false);
			}
			defer
			{
				// The translators borrow the compilers, so they go first.
				for (let worker in translators)
					delete worker;
				for (let worker in compilers)
					delete worker;
			}

			jobs.ParallelFor(count, scope (i) =>
				{
					let cook = cooks.Variants[i];
					let stage = cooks.Stages[cook.StageIndex];
					let slot = jobs.CurrentSlot;
					if (slot == jobs.WorkerCount)
					{
						CookOne(compiler, translator, options, stage, cook);
						return;
					}
					if (!tried[slot])
					{
						tried[slot] = true;
						let made = new ShaderCompiler();
						if (made.Initialize() case .Err)
						{
							delete made;
						}
						else
						{
							compilers[slot] = made;
							translators[slot] = translator.Over(made);
						}
					}
					if (compilers[slot] == null)
					{
						cook.Error.Set("the DXC compiler is unavailable");
						return;
					}
					CookOne(compilers[slot], translators[slot], options, stage, cook);
				}, 1);
		}

		var ok = true;
		for (let cook in cooks.Variants)
		{
			let stage = cooks.Stages[cook.StageIndex];
			if (!cook.Success)
			{
				report.AddError(stage.SourceName, cook.Error);
				ok = false;
				continue;
			}
			pack.Add(stage.Name, stage.Stage, cook.Flags, cook.Format, .(cook.Blob.Ptr, cook.Blob.Count));
			report.VariantsCooked++;
		}
		return ok;
	}

	/// A WGSL translator for a cook: its intermediates under `scratchDirectory`, tint per
	/// `validate`, and the vendored binaries beside the executable. The caller owns it.
	public static WgslTranslator CreateTranslator(ShaderCompiler compiler, StringView scratchDirectory, bool validate)
	{
		let translator = new WgslTranslator(compiler, scratchDirectory);
		translator.SetValidateWithTint(validate);
		ConfigureTools(translator);
		return translator;
	}

	/// Points the translator at the vendored binaries beside the executable.
	///
	/// A host with no binary for its platform leaves the path empty, and the translator
	/// reports the tool missing rather than pretending to have translated.
	private static void ConfigureTools(WgslTranslator translator)
	{
		let root = scope String();
		GetExecutableDirectory(root);
		if (root.IsEmpty)
			return;

		let naga = scope String();
		PathJoin(root, ToolRelativePath("naga", .. scope String()), naga);
		if (FileExists(naga))
			translator.SetNagaPath(naga);

		let tint = scope String();
		PathJoin(root, ToolRelativePath("tint", .. scope String()), tint);
		if (FileExists(tint))
			translator.SetTintPath(tint);
	}

	private static void ToolRelativePath(StringView tool, String outPath)
	{
#if BF_PLATFORM_WINDOWS
		outPath.AppendF("{}.exe", tool);
#else
		outPath.Append(tool);
#endif
	}

	private static bool ReadStageSource(StringView shaderDirectory, StringView fileName,
		String outSource)
	{
		let path = scope String();
		PathJoin(shaderDirectory, fileName, path);

		let bytes = scope List<uint8>();
		if (ReadFile(path, bytes) case .Err)
			return false;
		outSource.Append(StringView((char8*)bytes.Ptr, bytes.Count));
		return true;
	}

	/// Runs the drift lint over the include expanded source, reporting every undeclared flag.
	private static bool LintIsClean(Span<StringView> includeDirectories, StringView source,
		ShaderFlags declared, StringView fileName, ShaderCookReport report)
	{
		let expanded = scope String();
		let visited = scope List<String>();
		defer { ClearAndDeleteItems!(visited); }
		AppendExpandedSource(includeDirectories, source, 0, visited, expanded);

		let undeclared = scope List<StringView>();
		ShaderVariants.FindUndeclaredFlagUses(expanded, declared, undeclared);
		if (undeclared.IsEmpty)
			return true;

		let message = scope String("uses undeclared variant flag(s):");
		for (let flag in undeclared)
		{
			message.Append(" ");
			message.Append(flag);
		}
		message.Append(" (add them to the // variants: directive)");
		report.AddError(fileName, message);
		return false;
	}

	/// Inlines `#include "file"` against the include folders, the first that holds it, so the
	/// lint sees the .hlsli bodies.
	///
	/// Linting only a stage file's own text would pass a cook that silently strips a used
	/// flag, because the conditionals usually live in the include. Quote includes only, since
	/// the corpus has no angle includes, depth limited and de-duplicated. An unreadable
	/// include is skipped rather than reported: DXC reports it properly during the real
	/// compile, and duplicating that here would report it once per variant.
	private static void AppendExpandedSource(Span<StringView> includeDirectories, StringView source,
		uint32 depth, List<String> visited, String outExpanded)
	{
		let length = source.Length;
		let data = source.Ptr;

		int lineStart = 0;
		while (lineStart <= length)
		{
			int lineEnd = lineStart;
			while ((lineEnd < length) && (data[lineEnd] != '\n'))
				lineEnd++;

			let line = source.Substring(lineStart, lineEnd - lineStart);
			if (!TryExpandInclude(includeDirectories, line, depth, visited, outExpanded))
			{
				outExpanded.Append(line);
				outExpanded.Append("\n");
			}

			if (lineEnd >= length)
				break;
			lineStart = lineEnd + 1;
		}
	}

	/// Whether the line was an include this consumed, expanded or already seen.
	private static bool TryExpandInclude(Span<StringView> includeDirectories, StringView line,
		uint32 depth, List<String> visited, String outExpanded)
	{
		if (depth >= cMaxIncludeDepth)
			return false;

		int at = 0;
		while ((at < line.Length) && ((line[at] == ' ') || (line[at] == '\t')))
			at++;
		let trimmed = line.Substring(at);
		if (!trimmed.StartsWith("#include"))
			return false;

		let firstQuote = trimmed.IndexOf('"');
		if (firstQuote < 0)
			return false;
		let closeQuote = trimmed.IndexOf('"', firstQuote + 1);
		if (closeQuote < 0)
			return false;

		let includeName = trimmed.Substring(firstQuote + 1, closeQuote - firstQuote - 1);
		for (let seen in visited)
		{
			// Already inlined once: consume the line rather than re-scanning, so a diamond
			// include does not multiply the lint's work or report a flag twice.
			if (seen == includeName)
				return true;
		}
		visited.Add(new String(includeName));

		let bytes = scope List<uint8>();
		bool read = false;
		for (let directory in includeDirectories)
		{
			let path = scope String();
			PathJoin(directory, includeName, path);
			bytes.Clear();
			if (ReadFile(path, bytes) case .Ok)
			{
				read = true;
				break;
			}
		}
		if (!read)
			return false;

		AppendExpandedSource(includeDirectories, StringView((char8*)bytes.Ptr, bytes.Count),
			depth + 1, visited, outExpanded);
		return true;
	}

	// ---- shaders that name their entry points (an RHI sample's) ----

	/// The stage an `// entry:` line names: "vertex", "fragment", "compute", "mesh", "task",
	/// "raygen", "closesthit", "anyhit", "miss", "intersection" or "callable". False for any
	/// other.
	public static bool ParseShaderStageName(StringView name, out ShaderStage outStage)
	{
		outStage = .Vertex;
		switch (name)
		{
		case "vertex": outStage = .Vertex;
		case "fragment": outStage = .Fragment;
		case "compute": outStage = .Compute;
		case "mesh": outStage = .Mesh;
		case "task": outStage = .Task;
		case "raygen": outStage = .RayGen;
		case "closesthit": outStage = .ClosestHit;
		case "anyhit": outStage = .AnyHit;
		case "miss": outStage = .Miss;
		case "intersection": outStage = .Intersection;
		case "callable": outStage = .Callable;
		default: return false;
		}
		return true;
	}

	/// The `// entry:` and `// model:` lines of `source` into `outDirectives`. False, with
	/// `outError`, for a line it cannot read (an unknown stage). A source with no entry line
	/// names none, and its Entries stay empty.
	///
	/// It compiles with CompileOptions.Direct, as it does when it is compiled as it runs, so a
	/// cooked module is the one compiled.
	public static bool ParseEntryDirectives(StringView source, ShaderEntryDirectives outDirectives, String outError)
	{
		const String cEntryTag = "// entry:";
		const String cModelTag = "// model:";
		for (var line in source.Split('\n'))
		{
			line.Trim();
			if (line.StartsWith(cEntryTag))
			{
				var rest = line.Substring(cEntryTag.Length);
				rest.Trim();
				var space = rest.IndexOf(' ');
				if (space < 0)
					space = rest.Length;
				if (!ParseShaderStageName(rest.Substring(0, space), let stage))
				{
					outError.Clear();
					outError.AppendF("unknown stage in '{}'", line);
					return false;
				}
				var entry = rest.Substring(space);
				entry.Trim();
				let directive = new ShaderEntryDirective();
				directive.Stage = stage;
				directive.Entry.Set(entry);
				outDirectives.Entries.Add(directive);
			}
			else if (line.StartsWith(cModelTag))
			{
				var model = line.Substring(cModelTag.Length);
				model.Trim();
				outDirectives.ShaderModel.Set(model);
			}
		}
		return true;
	}

	/// The pack's name for one entry: the file, relative to the folder cooked
	/// ("Sample001_Triangle/Shader.hlsl"), and the entry ("VSMain"), as
	/// "Sample001_Triangle/Shader.hlsl:VSMain".
	public static void EntryShaderName(StringView file, StringView entry, String outName)
	{
		outName.AppendF("{}:{}", file, entry);
	}

	/// Every .hlsl under `shaderDirectory` and its subfolders, relative to it
	/// ("Sample004_Compute/Compute.hlsl"), each folder's files then its folders, each sorted, so
	/// the pack's order, and its bytes, are the same on every host.
	public static void CollectEntryShaderFiles(StringView shaderDirectory, StringView relative, List<String> outFiles)
	{
		let folder = scope String(shaderDirectory);
		if (!relative.IsEmpty)
			folder.AppendF("/{}", relative);
		let files = scope List<String>();
		let folders = scope List<String>();
		defer { ClearAndDeleteItems!(files); ClearAndDeleteItems!(folders); }
		ListDirectory(folder, scope (name, isDirectory) =>
			{
				if (isDirectory)
					folders.Add(new String(name));
				else if (name.EndsWith(".hlsl"))
					files.Add(new String(name));
			});
		files.Sort(scope (a, b) => String.Compare(a, b, false));
		folders.Sort(scope (a, b) => String.Compare(a, b, false));
		for (let file in files)
		{
			let path = new String(relative);
			if (!relative.IsEmpty)
				path.Append('/');
			path.Append(file);
			outFiles.Add(path);
		}
		for (let sub in folders)
		{
			let path = scope String(relative);
			if (!relative.IsEmpty)
				path.Append('/');
			path.Append(sub);
			CollectEntryShaderFiles(shaderDirectory, path, outFiles);
		}
	}

	/// Fills `pack` with every entry the .hlsl files under the folder name, each under its
	/// EntryShaderName, in every requested format. A file that names no entry is left out.
	///
	/// As with the corpus cook, an error leaves the pack partly filled and Success false.
	public static void CookEntryShaders(ShaderCompiler compiler, ShaderEntryCookOptions options,
		CookedShaderPack pack, ShaderCookReport report)
	{
		let files = scope List<String>();
		defer { ClearAndDeleteItems!(files); }
		CollectEntryShaderFiles(options.ShaderDirectory, "", files);

		for (let file in files)
		{
			let source = scope String();
			if (!ReadStageSource(options.ShaderDirectory, file, source))
			{
				report.AddError(file, "could not read the source");
				continue;
			}
			let directives = scope ShaderEntryDirectives();
			let error = scope String();
			if (!ParseEntryDirectives(source, directives, error))
			{
				report.AddError(file, error);
				continue;
			}
			if (directives.Entries.IsEmpty)
				continue;

			report.FilesCooked++;
			for (let directive in directives.Entries)
			{
				let name = EntryShaderName(file, directive.Entry, .. scope String());
				for (let format in options.Formats)
				{
					if (format == .Wgsl)
					{
						report.AddError(file, "WGSL is not cooked for entry shaders");
						continue;
					}
					let target = (format == .Dxil) ? ShaderTarget.DXIL : ShaderTarget.SPIRV;
					var compileOptions = CompileOptions.Direct(target, directives.ShaderModel);
					compileOptions.SourceName = file;

					var compiled = compiler.Compile(.((uint8*)source.Ptr, source.Length), directive.Stage,
						directive.Entry, target, compileOptions);
					defer compiled.Dispose();
					if (!compiled.Success)
					{
						report.AddError(name, compiled.Messages.IsEmpty ? "the DXC compile failed" : compiled.Messages);
						continue;
					}
					pack.Add(name, directive.Stage, .None, format, compiled.Bytecode);
					pack.AddEntryPoint(name, directive.Stage, directive.Entry);
					report.VariantsCooked++;
				}
			}
		}

		report.Success = report.Errors.IsEmpty;
	}

	/// "<stem>.<vs|ps|cs>.hlsl" to a stage and a stem; false for anything else.
	///
	/// Matches the file provider's naming, so a cooked name and a development name agree.
	public static bool ParseStageFile(StringView fileName, ref ShaderStage outStage,
		String outStem)
	{
		StringView suffix;
		if (fileName.EndsWith(".vs.hlsl"))
		{
			outStage = .Vertex;
			suffix = ".vs.hlsl";
		}
		else if (fileName.EndsWith(".ps.hlsl"))
		{
			outStage = .Fragment;
			suffix = ".ps.hlsl";
		}
		else if (fileName.EndsWith(".cs.hlsl"))
		{
			outStage = .Compute;
			suffix = ".cs.hlsl";
		}
		else
		{
			return false;
		}

		let stem = fileName.Substring(0, fileName.Length - suffix.Length);
		if (stem.IsEmpty)
			return false;
		outStem.Set(stem);
		return true;
	}

	/// Compiles or translates one variant: its blob, or why there is none.
	private static void CookOne(ShaderCompiler compiler, WgslTranslator translator, ShaderCookOptions options,
		StageCook stage, VariantCook cook)
	{
		let source = StringView(stage.Source);
		let includeViews = scope List<StringView>();
		for (let folder in stage.IncludePaths)
			includeViews.Add(folder);
		let includePaths = Span<StringView>(includeViews.Ptr, includeViews.Count);

		if (cook.Format == .Wgsl)
		{
			let translated = scope WgslCookResult();
			translator.Translate(source, stage.Stage, stage.EntryPoint, cook.Flags, includePaths, translated);
			if (!translated.Success)
			{
				cook.Error.Set(translated.Error);
				return;
			}
			Keep(cook, .((uint8*)translated.Wgsl.Ptr, translated.Wgsl.Length));
			return;
		}

		let defines = scope List<ShaderDefine>();
		ShaderFlagNames.AppendDefines(cook.Flags, defines);

		var compileOptions = CompileOptions();
		compileOptions.ShaderModel = "6_0";
		compileOptions.OptimizationLevel = 3;
		compileOptions.Defines = defines;
		compileOptions.IncludePaths = includePaths;
		compileOptions.PreserveInterface = ShaderVariants.ParsePreserveInterfaceDirective(source);
		compileOptions.SourceName = stage.SourceName;

		ShaderTarget target = .SPIRV;
		if (cook.Format == .SpirV)
		{
			compileOptions.SpirvTargetEnvironment = options.SpirvTargetEnvironment;
			compileOptions.BindingShifts = BindingShifts.Standard;
			compileOptions.BindingShiftSets = 4;
		}
		else
		{
			target = .DXIL;
		}

		var compiled = compiler.Compile(.((uint8*)source.Ptr, source.Length), stage.Stage, stage.EntryPoint,
			target, compileOptions);
		defer compiled.Dispose();

		if (!compiled.Success)
		{
			cook.Error.Set(String.IsNullOrEmpty(compiled.Messages) ? "the DXC compile failed" : compiled.Messages);
			return;
		}
		Keep(cook, compiled.Bytecode);
	}

	private static void Keep(VariantCook cook, Span<uint8> blob)
	{
		cook.Blob.Clear();
		if (!blob.IsEmpty)
			cook.Blob.AddRange(blob);
		cook.Success = true;
	}
}
