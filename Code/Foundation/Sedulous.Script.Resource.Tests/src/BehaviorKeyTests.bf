using System;
using Sedulous.Script.Resource;

namespace Sedulous.Script.Resource.Tests;

/// A behavior's id is made from its language and key, the same everywhere.
static class BehaviorKeyTests
{
	[Test]
	public static void ABehaviorsIdIsMadeFromItsLanguageAndKeyTheSameEverywhere()
	{
		let coin = BehaviorKeys.BehaviorClassId("angelscript", "Scripts/Coin.as");
		Test.Assert(coin != Guid.Empty);
		Test.Assert(BehaviorKeys.BehaviorClassId("angelscript", "Scripts/Coin.as") == coin);
		// A renamed file, another language or another kind of key is another behavior.
		Test.Assert(BehaviorKeys.BehaviorClassId("angelscript", "Scripts/Gem.as") != coin);
		Test.Assert(BehaviorKeys.BehaviorClassId("native", "Scripts/Coin.as") != coin);
		// An assembly's id is made in its own space: a folder named as a class is not that class.
		Test.Assert(BehaviorKeys.ScriptAssemblyId("angelscript", "Holdout") != BehaviorKeys.BehaviorClassId("angelscript", "Holdout"));
		Test.Assert(BehaviorKeys.ScriptAssemblyId("angelscript", "Holdout") == BehaviorKeys.ScriptAssemblyId("angelscript", "Holdout"));
		// The spaces are the ones every build makes ids in.
		Test.Assert(BehaviorKeys.cBehaviorClassSpace == Guid.Parse("a3aa98c0-f2fd-48bd-a62b-44603eaef091").Value);
		Test.Assert(BehaviorKeys.cScriptAssemblySpace == Guid.Parse("041cd815-6878-4f8e-afa6-4eee1508eb1a").Value);
	}

	/// A behavior key names its class's id, and an empty one names none.
	[Test]
	public static void ABehaviorKeyNamesItsClassesIdAndAnEmptyOneNamesNone()
	{
		let coin = scope BehaviorClassKey("angelscript", "Scripts/Coin.as");
		Test.Assert(!coin.IsEmpty);
		Test.Assert(coin.Id == BehaviorKeys.BehaviorClassId("angelscript", "Scripts/Coin.as"));
		Test.Assert(scope BehaviorClassKey().IsEmpty);
		Test.Assert(scope BehaviorClassKey().Id == Guid.Empty);
		Test.Assert(coin == scope BehaviorClassKey("angelscript", "Scripts/Coin.as"));
		Test.Assert(coin != scope BehaviorClassKey("angelscript", "Scripts/Gem.as"));
		let copied = scope BehaviorClassKey()..CopyFrom(coin);
		Test.Assert(copied == coin);
	}
}
