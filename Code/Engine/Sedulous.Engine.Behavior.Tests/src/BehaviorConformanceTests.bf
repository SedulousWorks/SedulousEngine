using System;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Engine.Behavior;

namespace Sedulous.Engine.Behavior.Tests;

/// The probe as a native behavior: what the script probe does, in native code.
[NativeBehavior]
class ConformanceProbe : EntityBehavior
{
	[BehaviorProperty]
	public float Step = 1.0f;
	public double Pinged = 0.0;
	public int32 Updates = 0;
	public String Log = new .() ~ delete _;

	public void OnStart() { Log.Append("start;"); }
	public void OnUpdate(float deltaTime) { Updates++; }
	public void OnPing(double amount) { Pinged += amount * Step; }
	public void OnRoundOver(double round) { Log.Append("round;"); }
	public void OnDisable() { Log.Append("disable;"); }
	public void OnEnable() { Log.Append("enable;"); }
}

/// One entity behavior written in every language the engine runs, played through the same scene
/// and read back through the same BehaviorObject, must come out the same. The probe records its
/// lifecycle (enable and start as it goes live, its updates, none while its entity is inactive,
/// disable and enable as its switch goes off and on), a message with a number scaled by a property
/// an entity overrides, and a run bus event its on<Event> handler hears. AngelScript and native
/// code are the columns; a difference between them is a behavior a game would see change with its
/// language.
class BehaviorConformanceTests
{
	/// The probe in AngelScript.
	const String cScriptProbe = """
		class Probe
		{
			[1.0] float step; // a property, which an entity overrides
			double pinged = 0;
			int updates = 0;
			string log = "";
			void onStart() { log += "start;"; }
			void onUpdate(float dt) { updates += 1; }
			void onPing(double amount) { pinged += amount * step; }
			void onRoundOver(double round) { log += "round;"; }
			void onDisable() { log += "disable;"; }
			void onEnable() { log += "enable;"; }
		}
		""";

	/// What a probe came out with.
	struct Outcome
	{
		public String Log;
		public double Pinged;
		public double Updates;
		public bool Faulted;
	}

	/// Plays the scenario with the probe class `probe` made in `play`; the log into `outLog`.
	static Outcome Play(ScriptPlayScene play, BehaviorClass probe, String outLog)
	{
		let e = play.AddBehavior(probe, "probe");
		play.BehaviorOf(e).SetOverride(ScriptPropertyNames.HashOf("step"), .Float(2.0));
		play.Start();
		play.Scene.SetSimulationEnabled(true);
		play.Step(); // it starts and updates
		play.Scripts.Send(e, "Ping", 3.0f);
		play.Step(); // the message: 3 scaled by the overridden step
		play.SceneRun.Events.Publish(StringHash("RoundOver"), ScriptPayloads.Of((int32)7));
		play.Step(); // the bus event
		play.Scene.SetActive(e, false);
		play.Step(); // its entity inactive: suspended, no update and no edge
		play.Scene.SetActive(e, true);
		play.Step(); // active again: updates
		play.BehaviorOf(e).Enabled = false;
		play.Step(); // the behavior switched off: onDisable
		play.BehaviorOf(e).Enabled = true;
		play.Step(); // and on: onEnable, and an update

		var outcome = Outcome();
		outcome.Faulted = play.BehaviorOf(e).Faulted;
		outLog.Append(play.Prop(e, "log").AsString);
		outcome.Log = outLog;
		outcome.Pinged = play.Prop(e, "pinged").AsNumber;
		outcome.Updates = play.Prop(e, "updates").AsNumber;
		play.Stop();
		return outcome;
	}

	/// What every column must come out with.
	static void Check(Outcome outcome)
	{
		Test.Assert(!outcome.Faulted);
		// onEnable as it first goes live, then onStart; the behavior's switch, not its entity's
		// activity, gives onDisable and onEnable.
		Test.Assert(outcome.Log == "enable;start;round;disable;enable;", outcome.Log);
		Test.Assert(Math.Abs(outcome.Pinged - 6.0) < 0.0001, scope $"pinged {outcome.Pinged}"); // 3 * the overridden step, 2
		Test.Assert(Math.Abs(outcome.Updates - 5.0) < 0.0001); // every running frame: not the suspended or switched-off one
	}

	[Test]
	public static void ANativeBehaviorPlaysTheProbe()
	{
		let play = scope ScriptPlayScene();
		StringView[6] handlers = .("onStart", "onUpdate", "onPing", "onRoundOver", "onDisable", "onEnable");
		(StringView name, float value)[1] floats = .(("step", 1.0f));
		let probe = play.NativeClass("Sedulous.Engine.Behavior.Tests.ConformanceProbe", .Entity, handlers, floats);
		Check(Play(play, probe, scope .()));
	}

	[Test]
	public static void AnAngelScriptBehaviorPlaysTheProbeAsTheNativeOneDoes()
	{
		let play = scope ScriptPlayScene();
		let probe = play.Class("Probe", cScriptProbe);
		Check(Play(play, probe, scope .()));
	}
}
