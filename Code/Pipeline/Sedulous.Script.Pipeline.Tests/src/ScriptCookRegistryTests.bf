using System;
using System.Collections;
using Sedulous.Script.Pipeline;

namespace Sedulous.Script.Pipeline.Tests;

/// A language's cooks come and go with the plugin that registers them.
static class ScriptCookRegistryTests
{
	private static bool Lists(StringView language)
	{
		let languages = scope List<String>();
		defer { ClearAndDeleteItems!(languages); }
		ScriptLanguageCooks.CollectLanguages(languages);
		for (let id in languages)
			if (id == language)
				return true;
		return false;
	}

	/// A language's class cook is listed while registered and taken back with its plugin, its
	/// file extension with it.
	[Test]
	public static void ALanguagesCookIsListedWhileRegisteredAndTakenBackWithItsPlugin()
	{
		ScriptLanguageCooks.Register("idletest", "idt", new StandInClassCook());
		Test.Assert(ScriptLanguageCooks.Find("idletest") != null);
		Test.Assert(Lists("idletest"));
		Test.Assert(ScriptLanguageCooks.LanguageOf("idt", .. scope .()) == "idletest");

		Test.Assert(ScriptLanguageCooks.Unregister("idletest"));
		Test.Assert(ScriptLanguageCooks.Find("idletest") == null);
		Test.Assert(!Lists("idletest"));
		Test.Assert(ScriptLanguageCooks.LanguageOf("idt", .. scope .()).IsEmpty);
		Test.Assert(!ScriptLanguageCooks.Unregister("idletest"), "nothing left to take");
	}

	/// A language's project build is taken back the same way.
	[Test]
	public static void ALanguagesProjectBuildIsTakenBackWithItsPlugin()
	{
		ScriptAssemblyCooks.Register("idletest", new StandInAssemblyCook());
		Test.Assert(ScriptAssemblyCooks.Find("idletest") != null);
		Test.Assert(ScriptAssemblyCooks.Unregister("idletest"));
		Test.Assert(ScriptAssemblyCooks.Find("idletest") == null);
		Test.Assert(!ScriptAssemblyCooks.Unregister("idletest"));
	}
}
