using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Shaders;

namespace Sedulous.Shaders.Tests;

/// Cooking a corpus of HLSL files into a pack.
///
/// The corpus is BUILT here rather than pointed at the engine's, so the tests own exactly
/// what they assert about: a shader added to the engine later cannot quietly change a
/// variant count.
class ShaderPackCookerTests
{
	private static ShaderCompiler MakeCompiler()
	{
		let compiler = new ShaderCompiler();
		if (compiler.Initialize() case .Err)
		{
			delete compiler;
			return null;
		}
		return compiler;
	}

	/// A fresh directory for one test's corpus, emptied first so a previous run cannot leak
	/// files into this one's counts.
	private static void MakeCorpusDirectory(StringView name, String outPath)
	{
		System.IO.Path.GetTempPath(outPath).IgnoreError();
		outPath.AppendF("sedulous_cook_{}", name);
		RemoveDirectoryRecursive(outPath);
		CreateDirectory(outPath);
	}

	private static void WriteShader(StringView directory, StringView fileName, StringView text)
	{
		let path = scope String();
		PathJoin(directory, fileName, path);
		WriteFile(path, .((uint8*)text.Ptr, text.Length)).IgnoreError();
	}

	private static ShaderCookOptions SpirvOnly(StringView directory, StringView scratch,
		Span<CookedShaderFormat> formats)
	{
		var options = ShaderCookOptions();
		options.ShaderDirectory = directory;
		options.ScratchDirectory = scratch;
		options.Formats = formats;
		options.ValidateWgsl = false;
		return options;
	}

	/// A corpus cooks: every stage file becomes its declared variants, and the mask is
	/// recorded so a shipped runtime can canonicalize onto them.
	[Test]
	public static void ACorpusCooksToASpirvPack()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("basic", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }

		// Two declared flags, so four variants.
		WriteShader(corpus, "forward.vs.hlsl", """
			// variants: SKINNED INSTANCED
			float4 main(uint id : SV_VertexID) : SV_Position {
			#ifdef SKINNED
			    return float4(1, 0, 0, 1);
			#elif defined(INSTANCED)
			    return float4(0, 1, 0, 1);
			#else
			    return float4(0, 0, 1, 1);
			#endif
			}
			""");
		// No directive at all, so a single variant.
		WriteShader(corpus, "flat.ps.hlsl", """
			float4 main() : SV_Target0 { return float4(1, 1, 1, 1); }
			""");
		// Shared code, which must be SKIPPED as a stage file.
		WriteShader(corpus, "shared.hlsli", "#define SHARED_THING 1\n");

		CookedShaderFormat[1] formats = .(.SpirV);
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler,
			SpirvOnly(corpus, corpus, formats), pack, report);

		Test.Assert(report.Success, "the corpus cooked clean");
		Test.Assert(report.Errors.IsEmpty);
		Test.Assert(report.FilesCooked == 2, "the .hlsli was not treated as a stage");
		// Four variants for the vertex shader plus one for the fragment shader.
		Test.Assert(report.VariantsCooked == 5);
		Test.Assert(pack.Count == 5);

		// Every declared variant is present and distinct from the others.
		Test.Assert(pack.Find("forward", .Vertex, .None, .SpirV) case .Ok(let none));
		Test.Assert(pack.Find("forward", .Vertex, .Skinned, .SpirV) case .Ok(let skinned));
		Test.Assert(pack.Find("forward", .Vertex, .Instanced, .SpirV) case .Ok);
		Test.Assert(pack.Find("forward", .Vertex, .Skinned | .Instanced, .SpirV) case .Ok);
		// The defines really reached the compile, so the branches differ.
		Test.Assert(none.Length != skinned.Length || !SameBytes(none, skinned),
			"the variants are not the same blob");

		Test.Assert(pack.Find("flat", .Fragment, .None, .SpirV) case .Ok);
		// Every corpus stage records the corpus's entry point, `main`.
		Test.Assert(pack.EntryPoint("forward", .Vertex) == ShaderCorpus.EntryPoint);
		Test.Assert(pack.EntryPoint("flat", .Fragment) == ShaderCorpus.EntryPoint);

		// The mask is what a shipped runtime canonicalizes with.
		Test.Assert(pack.DeclaredMask("forward", .Vertex)
			== (ShaderFlags.Skinned | ShaderFlags.Instanced));
		Test.Assert(pack.DeclaredMask("flat", .Fragment) == .None);
	}

	private static bool SameBytes(Span<uint8> a, Span<uint8> b)
	{
		if (a.Length != b.Length)
			return false;
		for (int i < a.Length)
		{
			if (a[i] != b[i])
				return false;
		}
		return true;
	}

	/// A stage that branches on a flag it did not declare FAILS the cook. Canonicalization
	/// would strip that flag in a shipped build and the visuals would silently be wrong.
	[Test]
	public static void TheDriftLintFailsAnUndeclaredFlag()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("drift", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }

		WriteShader(corpus, "drifty.ps.hlsl", """
			// variants: SKINNED
			float4 main() : SV_Target0 {
			#ifdef GBUFFER
			    return float4(1, 0, 0, 1);
			#endif
			    return float4(0, 0, 0, 1);
			}
			""");

		CookedShaderFormat[1] formats = .(.SpirV);
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler,
			SpirvOnly(corpus, corpus, formats), pack, report);

		Test.Assert(!report.Success, "the cook failed");
		Test.Assert(report.Errors.Count == 1);
		Test.Assert(report.Errors[0].Contains("GBUFFER"), "and named the offending flag");
		Test.Assert(report.Errors[0].Contains("drifty.ps.hlsl"), "and the file");
		// The stage is skipped entirely rather than cooked with a stripped flag.
		Test.Assert(pack.Count == 0);
	}

	/// The lint sees THROUGH an include: a stage file is often just a directive and one
	/// include, and the conditionals live in the .hlsli.
	[Test]
	public static void TheDriftLintSeesThroughAnInclude()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("include", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }

		// The stage file's own text is clean. Only the include is not.
		WriteShader(corpus, "viainclude.ps.hlsl", """
			// variants: SKINNED
			#include "body.hlsli"
			""");
		WriteShader(corpus, "body.hlsli", """
			float4 main() : SV_Target0 {
			#ifdef EMISSIVE
			    return float4(1, 1, 0, 1);
			#endif
			    return float4(0, 0, 0, 1);
			}
			""");

		CookedShaderFormat[1] formats = .(.SpirV);
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler,
			SpirvOnly(corpus, corpus, formats), pack, report);

		Test.Assert(!report.Success, "linting only the stage file would have passed this");
		Test.Assert(report.Errors.Count == 1);
		Test.Assert(report.Errors[0].Contains("EMISSIVE"));
	}

	/// The same corpus cooked twice produces the same bytes, which a build that caches on a
	/// pack's hash depends on.
	[Test]
	public static void TheCookIsReproducible()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("repro", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }

		// Several files, so the directory listing order has a chance to differ between runs
		// and the sort has something to do.
		WriteShader(corpus, "zeta.vs.hlsl",
			"float4 main() : SV_Position { return float4(0, 0, 0, 1); }\n");
		WriteShader(corpus, "alpha.ps.hlsl", "float4 main() : SV_Target0 { return 0; }\n");
		WriteShader(corpus, "middle.cs.hlsl", """
			RWStructuredBuffer<uint> Out : register(u0);
			[numthreads(1,1,1)] void main(uint3 id : SV_DispatchThreadID) { Out[id.x] = 1; }
			""");

		CookedShaderFormat[1] formats = .(.SpirV);

		let first = scope CookedShaderPack();
		let firstReport = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, SpirvOnly(corpus, corpus, formats),
			first, firstReport);
		Test.Assert(firstReport.Success);

		let second = scope CookedShaderPack();
		let secondReport = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, SpirvOnly(corpus, corpus, formats),
			second, secondReport);
		Test.Assert(secondReport.Success);

		let firstBytes = scope MemoryStream();
		let secondBytes = scope MemoryStream();
		Test.Assert(first.Write(firstBytes) case .Ok);
		Test.Assert(second.Write(secondBytes) case .Ok);

		Test.Assert(firstBytes.Bytes.Length == secondBytes.Bytes.Length,
			"the two packs are the same size");
		Test.Assert(SameBytes(firstBytes.Bytes, secondBytes.Bytes),
			"and byte for byte identical");
	}

	/// A shader DXC refuses is reported with its diagnostic, and the rest of the corpus still
	/// cooks: one broken shader must not hide the others.
	[Test]
	public static void ABrokenShaderDoesNotStopTheCook()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("broken", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }

		WriteShader(corpus, "good.ps.hlsl", "float4 main() : SV_Target0 { return 0; }\n");
		WriteShader(corpus, "broken.ps.hlsl", "this is not valid hlsl @#$\n");

		CookedShaderFormat[1] formats = .(.SpirV);
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, SpirvOnly(corpus, corpus, formats),
			pack, report);

		Test.Assert(!report.Success, "the cook is not clean");
		Test.Assert(report.Errors.Count == 1);
		Test.Assert(report.Errors[0].Contains("broken.ps.hlsl"), "the error names the file");
		// The good one still made it, so the report is a list of what to fix rather than a
		// stop at the first problem.
		Test.Assert(pack.Find("good", .Fragment, .None, .SpirV) case .Ok);
	}

	/// A directory that does not exist is reported rather than treated as an empty corpus,
	/// which would cook a silently empty pack.
	[Test]
	public static void AMissingDirectoryIsReported()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		CookedShaderFormat[1] formats = .(.SpirV);
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler,
			SpirvOnly("/no/such/shader/directory", "/tmp", formats), pack, report);

		Test.Assert(!report.Success);
		Test.Assert(report.Errors.Count == 1);
		Test.Assert(pack.IsEmpty);
	}

	/// The file name convention: the stem is the shader name and the double extension is the
	/// stage, and anything else is not a stage file.
	[Test]
	public static void StageFileNamesAreParsed()
	{
		ShaderStage stage = .Compute;
		let stem = scope String();

		Test.Assert(ShaderPackCooker.ParseStageFile("tonemap.ps.hlsl", ref stage, stem));
		Test.Assert(stage == .Fragment);
		Test.Assert(stem == "tonemap");

		Test.Assert(ShaderPackCooker.ParseStageFile("skin.vs.hlsl", ref stage, stem));
		Test.Assert(stage == .Vertex);
		Test.Assert(stem == "skin");

		Test.Assert(ShaderPackCooker.ParseStageFile("blur.cs.hlsl", ref stage, stem));
		Test.Assert(stage == .Compute);
		Test.Assert(stem == "blur");

		// Shared code, not a stage.
		Test.Assert(!ShaderPackCooker.ParseStageFile("common.hlsli", ref stage, stem));
		Test.Assert(!ShaderPackCooker.ParseStageFile("notes.txt", ref stage, stem));
		// A missing stage marker is not a stage file either.
		Test.Assert(!ShaderPackCooker.ParseStageFile("plain.hlsl", ref stage, stem));
		// An empty stem has no name to key on.
		Test.Assert(!ShaderPackCooker.ParseStageFile(".ps.hlsl", ref stage, stem));
	}

	/// The corpus's effect blocks, in its includes and its subfolders' (the surface templates
	/// live in one), are stored in the pack, and a stage reading one cooks.
	[Test]
	public static void TheCorpussEffectBlocksAreStoredInThePackAndAStageReadingOneCooks()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("effects", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }
		let surface = PathJoin(corpus, "surface", .. scope String());
		CreateDirectory(surface);
		WriteShader(corpus, "fx_wind.hlsli", ShaderEffectCompileTests.cWindEffect);
		WriteShader(surface, "fx_fade.hlsli", "effect Fade : DITHER\n{\n    float Amount = 1 (gate);\n}\n");
		WriteShader(corpus, "fxsway.vs.hlsl", """
			// variants: WIND
			#include "fx_wind.hlsli"
			float4 main(uint id : SV_VertexID) : SV_Position {
			#ifdef WIND
			    return float4(Wind.Strength, Wind.Speed, Wind.Height, 1);
			#else
			    return float4(0, 0, 0, 1);
			#endif
			}
			""");

		CookedShaderFormat[1] formats = .(.SpirV);
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, SpirvOnly(corpus, corpus, formats), pack, report);
		for (let error in report.Errors)
			Console.WriteLine(error);
		Test.Assert(report.Success);
		Test.Assert(report.VariantsCooked == 2, "None and WIND");
		Test.Assert(pack.Find("fxsway", .Vertex, .Wind, .SpirV) case .Ok);

		Test.Assert(pack.Effects.Count == 2);
		let wind = pack.Effects.Find("Wind");
		Test.Assert(wind != null);
		Test.Assert(wind.Flag == .Wind);
		Test.Assert(wind.GateIndex == 0);
		Test.Assert(wind.UniformSize == 16);
		Test.Assert(wind.Properties.Count == 3);
		Test.Assert((wind.Properties[2].Name == "Height") && (wind.Properties[2].Offset == 8));
		Test.Assert(pack.Effects.ForFlag(.Dither) === pack.Effects.Find("Fade"));
	}

	/// Two effects with one name or one flag, or a malformed one, fail the cook naming the file
	/// and line; the pack keeps the first.
	[Test]
	public static void TwoEffectsWithOneNameOrOneFlagOrAMalformedOneFailTheCook()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("effects_dup", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }
		WriteShader(corpus, "a.hlsli", ShaderEffectCompileTests.cWindEffect);
		WriteShader(corpus, "b.hlsli", "effect Gust : WIND\n{\n    float Amount = 1 (gate);\n}\n");
		WriteShader(corpus, "c.hlsli", ShaderEffectCompileTests.cBadEffect);

		CookedShaderFormat[1] formats = .(.SpirV);
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, SpirvOnly(corpus, corpus, formats), pack, report);
		Test.Assert(!report.Success);
		var sharedFlag = false;
		var badLine = false;
		for (let error in report.Errors)
		{
			sharedFlag = sharedFlag || (error.Contains("b.hlsli:1") && error.Contains("share a variant flag"));
			badLine = badLine || error.Contains("c.hlsli:3: ");
		}
		Test.Assert(sharedFlag);
		Test.Assert(badLine);
		Test.Assert(pack.Effects.Count == 1, "the first Wind only");
	}

	/// What a tool with no shader system reads the effects' tables from (the headless host's
	/// material_set_shader): the library's effects, no compiler needed, each refused one an error
	/// naming its file and line, the first of a name or flag kept.
	[Test]
	public static void TheLibrarysEffectsAreCollectedWithoutACompiler()
	{
		let corpus = MakeCorpusDirectory("effects_collect", .. scope String());
		defer { RemoveDirectoryRecursive(corpus); }
		WriteShader(corpus, "a.hlsli", ShaderEffectCompileTests.cWindEffect);
		WriteShader(corpus, "b.hlsli", "effect Gust : WIND\n{\n    float Amount = 1 (gate);\n}\n");

		let library = scope ShaderEffectLibrary();
		let errors = scope List<String>();
		defer { ClearAndDeleteItems!(errors); }
		Test.Assert(!ShaderPackCooker.CollectShaderLibraryEffects(corpus, library, errors));
		Test.Assert(library.Count == 1);
		Test.Assert(library.Find("Wind") != null);
		Test.Assert(errors.Count == 1);
		Test.Assert(errors[0].Contains("b.hlsli:1"), errors[0]);
	}

	/// A plugin package carries its shaders in its own folder; they cook into the pack beside the
	/// engine's, under their own names, and include the engine's library as well as their own files.
	[Test]
	public static void APluginsShaderFolderCooksBesideTheEnginesIncludingFromBoth()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let engine = MakeCorpusDirectory("plugin_engine", .. scope String());
		let plugin = MakeCorpusDirectory("plugin_lamp", .. scope String());
		defer { RemoveDirectoryRecursive(engine); RemoveDirectoryRecursive(plugin); }
		WriteShader(engine, "shade.hlsli", "float4 Shade(float4 c) { return c * 0.5; }\n");
		WriteShader(engine, "plain.ps.hlsl", "#include \"shade.hlsli\"\nfloat4 main() : SV_Target0 { return Shade(float4(1,1,1,1)); }\n");
		WriteShader(plugin, "glow.hlsli", "float4 Glow(float4 c) { return c + 0.25; }\n");
		WriteShader(plugin, "lamp.ps.hlsl",
			"#include \"shade.hlsli\"\n#include \"glow.hlsli\"\nfloat4 main() : SV_Target0 { return Glow(Shade(float4(1,0,0,1))); }\n");

		CookedShaderFormat[1] formats = .(.SpirV);
		StringView[1] plugins = .(plugin);
		var options = SpirvOnly(engine, engine, formats);
		options.PluginShaderDirectories = plugins;
		let pack = scope CookedShaderPack();
		let report = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, options, pack, report);
		for (let error in report.Errors)
			Console.WriteLine(scope $"cook error: {error}");
		Test.Assert(report.Success);
		Test.Assert(report.FilesCooked == 2);
		Test.Assert(pack.Find("plain", .Fragment, .None, .SpirV) case .Ok);
		Test.Assert(pack.Find("lamp", .Fragment, .None, .SpirV) case .Ok);

		// Without the plugin's folder its shader is not in the pack.
		options.PluginShaderDirectories = default;
		let engineOnly = scope CookedShaderPack();
		let engineReport = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, options, engineOnly, engineReport);
		Test.Assert(engineReport.Success);
		Test.Assert(engineOnly.Find("lamp", .Fragment, .None, .SpirV) case .Err);
	}

	/// However many threads cook, the pack's bytes and the errors are the same, in the same order.
	[Test]
	public static void HoweverManyThreadsCookThePackAndTheErrorsAreTheSame()
	{
		let compiler = MakeCompiler();
		if (compiler == null) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		defer delete compiler;

		let corpus = MakeCorpusDirectory("threads", .. scope String());
		defer RemoveDirectoryRecursive(corpus);
		for (int i < 6)
		{
			let text = scope String();
			text.Append("// variants: SKINNED INSTANCED\n",
				"float4 main(uint id : SV_VertexID) : SV_Position\n{\n    float w = 0;\n",
				"#ifdef SKINNED\n    w += 2;\n#endif\n#ifdef INSTANCED\n    w += 1;\n#endif\n");
			text.AppendF("    return float4(id, {}, w, 1);\n}}\n", i);
			WriteShader(corpus, scope $"stage{i}.vs.hlsl", text);
		}
		// A shader whose every variant fails, gathered before the good ones.
		WriteShader(corpus, "broken.vs.hlsl",
			"// variants: SKINNED INSTANCED\n#if defined(SKINNED) || defined(INSTANCED)\n#endif\nnot hlsl @#$\n");

		CookedShaderFormat[3] formats = .(.SpirV, .Dxil, .Wgsl);
		var options = SpirvOnly(corpus, corpus, formats);

		options.Threads = 1;
		let onePack = scope CookedShaderPack();
		let one = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, options, onePack, one);
		let oneBytes = scope MemoryStream();
		Test.Assert(onePack.Write(oneBytes) case .Ok);

		options.Threads = 9;
		let manyPack = scope CookedShaderPack();
		let many = scope ShaderCookReport();
		ShaderPackCooker.CookEngineShaders(compiler, options, manyPack, many);
		let manyBytes = scope MemoryStream();
		Test.Assert(manyPack.Write(manyBytes) case .Ok);

		// Two formats at least cook wherever DXC is (WGSL wants its tool too).
		Test.Assert(one.VariantsCooked >= 48);
		Test.Assert(one.Errors.Count >= 12);
		Test.Assert(many.VariantsCooked == one.VariantsCooked);
		Test.Assert(many.Errors.Count == one.Errors.Count);
		for (int i < Math.Min(one.Errors.Count, many.Errors.Count))
			Test.Assert(many.Errors[i] == one.Errors[i]);
		Test.Assert(manyBytes.Bytes.Length == oneBytes.Bytes.Length);
		Test.Assert(Internal.MemCmp(manyBytes.Bytes.Ptr, oneBytes.Bytes.Ptr, oneBytes.Bytes.Length) == 0);
	}
}
