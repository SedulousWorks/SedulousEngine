using System;
using Sedulous.Runtime;
using Sedulous.Script;
using Sedulous.Script.AngelScript;

namespace Sedulous.Script.AngelScript.Tests;

/// The angelscript plugin in a host. Its Engine part registers the backend on load and takes it
/// back on unload. The plugin is linked into every host, so its code stays after the unload: a
/// runtime made while it was loaded keeps running its scripts, and only a new run, which asks the
/// registry, finds no AngelScript.
static class AngelScriptPluginTests
{
	private const String cCounter = "double count = 0;\ndouble bump() { count += 1; return count; }\n";

	private static double Bump(ScriptRuntime runtime, StringView module)
	{
		var result = ScriptValue.Nil;
		Test.Assert(runtime.Call(module, "double bump()", default, ref result));
		return result.AsFloat;
	}

	[Test]
	public static void AScriptRunningWhenThePluginUnloadsKeepsRunningANewRunFindsNoAngelScript()
	{
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Player, "0.1.0");
		Test.Assert(host.AddRegistered() case .Ok);
		Test.Assert(!ScriptBackends.Has("angelscript"), "linked, not enabled");

		let report = scope PluginLoadReport();
		host.Load(scope StringView[]("angelscript"), report);
		Test.Assert(report.Loaded.Count == 1);
		Test.Assert(ScriptBackends.Has("angelscript"));
		let runtime = ScriptBackends.Create("angelscript");
		Test.Assert(runtime != null);
		defer delete runtime;
		runtime.Bind(scope ScriptSurface());
		ScriptSection[1] counter = .(.("counter.as", cCounter));
		Test.Assert(runtime.CompileModule("counter", counter));
		Test.Assert(Bump(runtime, "counter") == 1.0);

		host.Unload();
		Test.Assert(!ScriptBackends.Has("angelscript"), "a new run cannot start AngelScript");
		Test.Assert(ScriptBackends.Create("angelscript") == null);
		// The live runtime runs on with its state, and still compiles.
		Test.Assert(Bump(runtime, "counter") == 2.0);
		Test.Assert(runtime.CompileModule("another", counter));
		Test.Assert(Bump(runtime, "another") == 1.0);

		// Loading the plugin again gives the language back.
		let again = scope PluginLoadReport();
		host.Load(scope StringView[]("angelscript"), again);
		Test.Assert(again.Loaded.Count == 1);
		Test.Assert(ScriptBackends.Has("angelscript"));
		host.Unload();
	}
}
