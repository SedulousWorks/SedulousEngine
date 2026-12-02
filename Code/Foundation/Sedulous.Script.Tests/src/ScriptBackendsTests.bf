using System;
using Sedulous.Script;

namespace Sedulous.Script.Tests;

/// A language's backend comes and goes with the plugin that registers it.
static class ScriptBackendsTests
{
	private static ScriptRuntime NoRuntime() => null;

	/// Registered, the language is there with its tooling; taken back, both go, and taking it again
	/// finds nothing.
	[Test]
	public static void ABackendCanBeRegisteredAndTakenBackAsALanguagePluginLoadsAndUnloads()
	{
		ScriptBackends.Register("unregistertest", => NoRuntime, new ScriptEditorTooling("test.urt"));
		Test.Assert(ScriptBackends.Has("unregistertest"));
		Test.Assert(ScriptBackends.EditorTooling("unregistertest") != null);

		Test.Assert(ScriptBackends.Unregister("unregistertest"));
		Test.Assert(!ScriptBackends.Has("unregistertest"));
		Test.Assert(ScriptBackends.EditorTooling("unregistertest") == null);
		Test.Assert(!ScriptBackends.Unregister("unregistertest"), "nothing left to take");
	}
}
