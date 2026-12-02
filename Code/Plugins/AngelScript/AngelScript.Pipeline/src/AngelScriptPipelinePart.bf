using Sedulous.Script;
using System;
using Sedulous.Core.Logging;
using System.Collections;
using Sedulous.Runtime;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Script.Pipeline;

namespace AngelScript;

/// AngelScript.Pipeline: the Pipeline part of the engine's official AngelScript package, the part
/// the editor and the command-line tools load. Its load registers the AngelScript cook against the
/// surface the host cooks against, so AngelScript scripts check, cook and start from a template, and
/// adds File > New's AngelScript entries; its unload takes them back.
[AlwaysInclude]
class AngelScriptPipelinePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	static this()
	{
		PluginRegistry.Register(new AngelScriptPipelinePart());
	}

	public override StringView PluginId => AngelScriptBackend.cLanguage;
	public override PluginPartKind Kind => .Pipeline;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		let surface = ScriptLanguageCooks.CookSurface;
		if (surface == null)
		{
			GlobalLog(.Warning, "AngelScript: this host has no script surface to cook against; AngelScript scripts do not cook here");
			return;
		}
		AngelScriptCook.Register(surface);
		// File > New's entries for the language, where the host offers its pipeline registries:
		// recorded, so the unload takes them out again. A host registers its creators as it
		// starts, before a project's plugins load.
		if (let services = context.Find<PipelinePluginServices>())
		{
			let creators = scope List<AssetCreator>();
			ScriptCreators.CreatorsFor(AngelScriptBackend.cLanguage, creators);
			for (let creator in creators)
				services.AddCreator(creator);
		}
	}

	public override void Unload(PluginContext context)
	{
		ScriptLanguageCooks.Unregister(AngelScriptBackend.cLanguage);
	}
}
