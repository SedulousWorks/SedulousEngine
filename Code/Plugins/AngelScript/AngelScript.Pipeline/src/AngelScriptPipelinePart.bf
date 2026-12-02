using System;
using Sedulous.Core.Logging;
using Sedulous.Runtime;
using Sedulous.Script.Pipeline;

namespace Sedulous.Script.AngelScript.Pipeline;

/// AngelScript.Pipeline: the Pipeline part of the engine's official AngelScript package, the part
/// the editor and the command-line tools load. Its load registers the AngelScript cook against the
/// surface the host cooks against, so AngelScript scripts check, cook and start from a template; its
/// unload takes the cook back.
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
	}

	public override void Unload(PluginContext context)
	{
		ScriptLanguageCooks.Unregister(AngelScriptBackend.cLanguage);
	}
}
