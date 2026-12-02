using System;
using Sedulous.Runtime;
using Sedulous.Script;
using Sedulous.Script.AngelScript;

namespace Sedulous.Script.AngelScript;

/// AngelScript.Engine: the Engine part of the engine's official AngelScript package, loaded by every
/// host whose project enables it. Its load registers the AngelScript backend, so a run whose scripts
/// are AngelScript starts an AngelScript runtime; its unload takes the backend back. A runtime made
/// before keeps running: its owner holds it, and the code stays linked.
[AlwaysInclude]
class AngelScriptEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");

	static this()
	{
		PluginRegistry.Register(new AngelScriptEnginePart());
	}

	public override StringView PluginId => AngelScriptBackend.cLanguage;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		AngelScriptBackend.Register();
	}

	public override void Unload(PluginContext context)
	{
		ScriptBackends.Unregister(AngelScriptBackend.cLanguage);
	}
}
