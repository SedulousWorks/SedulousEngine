using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Engine.Behavior;

namespace Sedulous.Engine.Behavior.Tests;

/// Authored values: harvested defaults, overrides that win, entity references that
/// resolve, the wire.
static class BehaviorPropertyTests
{
	private const String cMover = """
		class Mover
		{
			[2.0, "How fast"] float speed;
			[3] int lives;
			[true] bool armed;
			["m"] string label;
			[(1, 0, 0, 1)] Color tint;
			[(1, 2, 3)] Float3 offset;
			[null, "Who to follow"] Entity target;
			Entity self;
			Scene@ scene;
			float seen = -1;
			string targetName;
			void onStart() { seen = speed; if (scene !is null && scene.IsValid(target)) targetName = scene.GetEntityName(target); }
		}
		""";

	/// A `replicated` word after the default (and description) marks a property; any other
	/// bare word, or a replicated entity reference, fails the harvest with the reason.
	[Test]
	public static void AReplicatedWordMarksAPropertyAStrayWordOrAReplicatedReferenceFails()
	{
		let play = scope ScriptPlayScene();
		let guest = play.Class("Guest", """
			class Guest
			{
				[0, "What the guest is doing", replicated] int activity;
				[1.5, replicated] float pace;
				[true, "Local only"] bool chatty;
				void onUpdate(float dt) {}
			}
			""");
		Test.Assert(guest.Properties.Count == 3);
		Test.Assert(guest.FindProperty("activity").Replicated);
		Test.Assert(guest.FindProperty("activity").Description == "What the guest is doing");
		Test.Assert(guest.FindProperty("pace").Replicated && (guest.FindProperty("pace").Default.Number == 1.5));
		Test.Assert(!guest.FindProperty("chatty").Replicated);

		bool Refused(StringView source, StringView reason)
		{
			let runtime = play.Host.Scripts.EnsureRuntime(AngelScript.AngelScriptBackend.cLanguage);
			Test.Assert(runtime.Compile("refused", "Guest.as", source));
			let record = scope BehaviorClassSource();
			let problems = scope List<String>();
			defer ClearAndDeleteItems(problems);
			let ok = ScriptHarvest.Harvest(runtime, "refused", "Guest", record, problems);
			runtime.DiscardModule("refused");
			return !ok && (problems.Count == 1) && problems[0].Contains(reason);
		}
		Test.Assert(Refused("class Guest { [0, replicate] int activity; void onUpdate(float dt) {} }", "unknown word 'replicate'"));
		Test.Assert(Refused("class Guest { [null, replicated] Entity partner; void onUpdate(float dt) {} }", "cannot be replicated"));
	}

	[Test]
	public static void HarvestedDefaultsApplyAndOverridesWin()
	{
		let play = scope ScriptPlayScene();
		let mover = play.Class("Mover", cMover);

		// The harvest saw every annotated field and nothing else: not the injected self and
		// scene, not the plain state fields, no lifecycle handler.
		Test.Assert(mover.Properties.Count == 7, scope $"harvested {mover.Properties.Count}");
		Test.Assert((mover.FindProperty("seen") == null) && (mover.FindProperty("targetName") == null), "plain fields are not properties");
		Test.Assert(mover.FindProperty("speed").Description == "How fast");
		Test.Assert(mover.FindProperty("target").Description == "Who to follow");
		Test.Assert(mover.FindProperty("tint").Default.Color.G == 0);
		Test.Assert((mover.FindProperty("self") == null) && (mover.FindProperty("scene") == null));
		Test.Assert(mover.FindProperty("speed").Type == .Float && mover.FindProperty("speed").Default.Number == 2);
		Test.Assert(mover.FindProperty("lives").Type == .Int);
		Test.Assert(mover.FindProperty("label").Type == .String && mover.FindProperty("label").Default.Text == "m");
		Test.Assert(mover.FindProperty("tint").Type == .Color);
		Test.Assert(mover.FindProperty("offset").Type == .Vec3 && mover.FindProperty("offset").Default.Vector.Z == 3);
		Test.Assert(mover.FindProperty("target").Type == .Entity);
		Test.Assert(mover.HasHandler("onStart") && !mover.HasHandler("speed"));

		let e = play.AddBehavior(mover);
		play.BehaviorOf(e).SetOverride(ScriptPropertyNames.HashOf("speed"), .Float(7));
		play.BehaviorOf(e).SetOverride(ScriptPropertyNames.HashOf("label"), .Str(new String("over")));
		play.Start();
		play.Step();
		Test.Assert(play.PropFloat(e, "speed") == 7, "the override");
		Test.Assert(play.PropInt(e, "lives") == 3, "the default");
		Test.Assert(play.Prop(e, "label").AsString == "over");
		Test.Assert(play.PropFloat(e, "seen") == 7, "applied BEFORE onStart");
		Test.Assert(play.Prop(e, "self").AsEntity == e, "self is the entity");
		Test.Assert(play.Prop(e, "self").AsEntityScene === play.Scene, "and knows its scene");
	}

	[Test]
	public static void AnEntityPropertyResolvesItsGuidToTheLiveHandle()
	{
		let play = scope ScriptPlayScene();
		let mover = play.Class("Mover", cMover);
		let target = play.Scene.CreateEntity("the target");
		let e = play.AddBehavior(mover);
		play.BehaviorOf(e).SetOverride(ScriptPropertyNames.HashOf("target"), .Entity(play.Scene.GetEntityId(target)));
		play.Start();
		play.Step();
		Test.Assert(play.Prop(e, "target").AsEntity == target);
		Test.Assert(play.Prop(e, "targetName").AsString == "the target", "the script reached it through its scene");

		// An unknown guid is the invalid handle, never a stale one.
		let other = play.AddBehavior(mover, "other");
		play.BehaviorOf(other).SetOverride(ScriptPropertyNames.HashOf("target"), .Entity(Guid.Create()));
		play.Step();
		Test.Assert(!play.Prop(other, "target").AsEntity.IsAssigned);
	}

	/// An entity property never set is the invalid handle, applied like any other value: the
	/// script reads it as an entity that names none, and the instance is not reported as
	/// missing the property.
	[Test]
	public static void AnUnsetEntityPropertyIsTheInvalidHandleAppliedWithoutAWarning()
	{
		let ring = scope RingLogger(32, .Warning);
		bool previousOwned = false;
		let previous = DetachGlobalLogger(out previousOwned);
		InitGlobalLogger(ring);

		let play = scope ScriptPlayScene();
		let mover = play.Class("Mover", cMover);
		let e = play.AddBehavior(mover);
		play.Start();
		play.Step();

		bool ringOwned = false;
		DetachGlobalLogger(out ringOwned); // the ring is the test's
		InitGlobalLogger(previous, previousOwned);

		Test.Assert(!play.Prop(e, "target").AsEntity.IsAssigned, "no entity");
		Test.Assert(play.Prop(e, "targetName").AsString.IsEmpty, "the scene says it is not valid");
		for (int i < ring.Count)
		{
			let message = ring.GetMessage(i, .. scope .());
			Test.Assert(!message.Contains("'target'"), message);
		}
	}

	/// A language is a plugin the host loads before a run starts. A run whose behaviors are in a
	/// language with no backend here says so once, naming the plugin to enable, and leaves them
	/// disabled.
	[Test]
	public static void BehaviorsInALanguageWithNoBackendSayOnceWhichPluginIsMissing()
	{
		let ring = scope RingLogger(32, .Warning);
		bool previousOwned = false;
		let previous = DetachGlobalLogger(out previousOwned);
		InitGlobalLogger(ring);

		let play = scope ScriptPlayScene();
		let lost = play.LanguageClass("lostlang", "Lost", scope StringView[]("onUpdate"));
		play.AddBehavior(lost, "first");
		play.AddBehavior(lost, "second");
		play.Start();
		play.Step();
		play.Step();

		bool ringOwned = false;
		DetachGlobalLogger(out ringOwned); // the ring is the test's
		InitGlobalLogger(previous, previousOwned);

		int missing = 0;
		for (int i < ring.Count)
		{
			let message = ring.GetMessage(i, .. scope .());
			if (message.Contains("no script backend for language 'lostlang'"))
			{
				missing++;
				Test.Assert(message.Contains("plugin 'lostlang'"), message);
			}
		}
		Test.Assert(missing == 1, scope $"said {missing} times");
		Test.Assert(!play.Host.Scripts.IsActive, "no runtime: its behaviors stay disabled");
	}

	[Test]
	public static void TheComponentRoundTripsTheWire()
	{
		let play = scope ScriptPlayScene();
		let mover = play.Class("Mover", cMover);
		let e = play.AddBehavior(mover);
		let behavior = play.BehaviorOf(e);
		behavior.SetClass("native", "Game.Mover");
		behavior.UpdateInterval = 0.25f;
		behavior.Enabled = false;
		behavior.SetOverride(ScriptPropertyNames.HashOf("speed"), .Float(7));
		behavior.SetOverride(ScriptPropertyNames.HashOf("label"), .Str(new String("wire")));

		let blob = scope MemoryStream();
		{
			let writer = scope BinarySerializer(blob, .Write);
			SceneSerializer.SerializeScene(writer, play.Scene);
			Test.Assert(writer.IsOk);
		}

		let loaded = scope Scene("loaded");
		BehaviorScene.AddBehaviorSceneManagers(loaded);
		blob.Seek(0, .Begin);
		{
			let reader = scope BinarySerializer(blob, .Read);
			SceneSerializer.SerializeScene(reader, loaded);
			Test.Assert(reader.IsOk);
		}
		let components = loaded.GetSystem<BehaviorComponentManager>();
		Test.Assert(components.ComponentCount == 1);
		AttachedBehavior read = null;
		components.ForEach(scope [&] (component, owner) => { read = component.Behaviors[0]; });
		Test.Assert(read != null);
		Test.Assert((read.ClassKey.Language == "native") && (read.ClassKey.Key == "Game.Mover"));
		Test.Assert(read.BehaviorClass.Id == BehaviorKeys.BehaviorClassId("native", "Game.Mover"), "its class, under the key's id");
		Test.Assert(read.UpdateInterval == 0.25f);
		Test.Assert(!read.Enabled);
		Test.Assert(read.Overrides.Count == 2);
		Test.Assert(read.FindOverride(ScriptPropertyNames.HashOf("speed")).Value.Number == 7);
		Test.Assert(read.FindOverride(ScriptPropertyNames.HashOf("label")).Value.Text == "wire");
		Test.Assert((read.Instance == null) && !read.Started, "runtime state is not on the wire");
	}
}
