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

	/// An editor registers its creators as it starts, before a project's plugins load, so the
	/// language's plugin adds File > New's entries for its scripts as it loads (through the
	/// pipeline's plugin services) and takes them back as it unloads.
	[Test]
	public static void FileNewsScriptEntriesArriveAndLeaveWithThePlugin()
	{
		let surface = scope ScriptSurface();
		let before = ScriptLanguageCooks.CookSurface;
		ScriptLanguageCooks.CookSurface = surface;
		defer { ScriptLanguageCooks.CookSurface = before; }
		ScriptLanguageCooks.Unregister("angelscript");

		let creators = scope AssetCreatorRegistry();
		let services = scope PipelinePluginServices(.(null, null, creators));
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Editor, "0.1.0");
		Test.Assert(services.Attach(host));
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert(ScriptEntries(creators) == 0);

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("angelscript"), report);
		Test.Assert(report.Loaded.Count == 1);
		Test.Assert(ScriptEntries(creators) == 3, "an entity, a scene and a run behavior");
		Test.Assert(creators.FindByLabel("angelscript Entity Behavior") != null);

		host.Unload();
		Test.Assert(ScriptEntries(creators) == 0);

		// A language with no cook has no starter to seed: no entries.
		let none = scope System.Collections.List<AssetCreator>();
		ScriptCreators.CreatorsFor("lostlang", none);
		Test.Assert(none.IsEmpty);
	}

	private static int ScriptEntries(AssetCreatorRegistry creators)
	{
		int count = 0;
		for (let creator in creators)
		{
			if (creator.TypeName == typeof(ScriptClassAsset).GetFullName(.. scope .()))
				count++;
		}
		return count;
	}
}
