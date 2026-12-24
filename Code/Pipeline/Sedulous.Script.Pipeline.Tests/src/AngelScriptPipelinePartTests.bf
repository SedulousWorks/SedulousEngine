using System;
using Sedulous.Runtime;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Script;
using Sedulous.Script.Pipeline;

namespace Sedulous.Script.Pipeline.Tests;

/// The angelscript plugin's Pipeline part: a tool that loads it can check and cook AngelScript,
/// against the surface the host cooks against, until it unloads.
static class AngelScriptPipelinePartTests
{
	[Test]
	public static void ItsCookComesAgainstTheHostsSurfaceAndLeavesWithThePlugin()
	{
		let surface = scope ScriptSurface();
		let before = ScriptLanguageCooks.CookSurface;
		ScriptLanguageCooks.CookSurface = surface;
		defer { ScriptLanguageCooks.CookSurface = before; }
		ScriptLanguageCooks.Unregister("angelscript"); // from nothing of the plugin's

		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Cook, "0.1.0");
		Test.Assert(host.AddRegistered() case .Ok);
		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("angelscript"), report);
		Test.Assert(report.Loaded.Count == 1);
		Test.Assert(ScriptLanguageCooks.Find("angelscript") != null, "AngelScript cooks");
		Test.Assert(ScriptLanguageCooks.LanguageOf("as", .. scope .()) == "angelscript");

		host.Unload();
		Test.Assert(ScriptLanguageCooks.Find("angelscript") == null);
		Test.Assert(!ScriptBackends.Has("angelscript"), "the Engine part's backend went too");

		// A host with no surface to cook against gets no cook, rather than one that checks nothing.
		ScriptLanguageCooks.CookSurface = null;
		let bare = scope PluginLoadReport();
		host.Load(scope StringView[]("angelscript"), bare);
		Test.Assert(ScriptLanguageCooks.Find("angelscript") == null);
		host.Unload();
	}
}
