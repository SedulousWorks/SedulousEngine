using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Engine.Run;
using Sedulous.Input;
using Sedulous.Messaging;
using Sedulous.Resource;
using Sedulous.Run;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Shell;

namespace Sedulous.Engine.Run.Tests;

/// The running game as an object: its scene group, its bus, its input, and the load
/// orchestration it owns.
class ApplicationRunTests
{
	/// A map with one button action bound to one key.
	private static InputMap MakeFireMap(KeyCode key)
	{
		let map = new InputMap();

		let set = new ActionSet();
		set.Name.Set("S");

		let action = new InputAction();
		action.Name.Set("fire");
		action.Kind = .Button;

		var binding = Binding();
		binding.Source = .Key;
		binding.Code = (uint32)key;
		action.Bindings.Add(binding);

		set.Actions.Add(action);
		map.Sets.Add(set);
		return map;
	}

	/// The run clock counts frames whether or not a game script runs: a project with only
	/// scene behaviours is still a run, and a playtest times its input by this clock.
	[Test]
	public static void TheRunClockCountsFramesWithoutAGameScript()
	{
		let instance = scope ApplicationRun();
		Test.Assert(!instance.RunBehaviorRunning);
		for (int i < 5)
			instance.TickScript(1.0f / 60.0f, 1.0f);
		Test.Assert(Math.Abs(instance.RunTime - 5.0 / 60.0) < 1e-6, scope $"{instance.RunTime}");
		instance.ResetRunClock();
		Test.Assert(instance.RunTime == 0);
	}

	/// A per-run service a contribution installs: it counts the frames it was stepped with.
	class StepCounter : IRunService
	{
		public int Frames = 0;
		public float Seconds = 0;

		public void OnRunUpdate(IRun run, float deltaTime)
		{
			Frames++;
			Seconds += deltaTime;
		}
	}

	static void InstallStepCounter(RunBase run) => run.Add(new StepCounter());

	/// A contributed service is installed in every run, live ones included, steps with its frame
	/// (not while paused), and leaves every run with its contribution.
	[Test]
	public static void AContributedServiceIsInEveryRunStepsWithItsFrameAndLeavesWithItsContribution()
	{
		let contributions = RunServiceContributions.Global;
		Test.Assert(contributions.Add(.("nothing", null, => InstallStepCounter)) == 0, "no type: nothing added");
		Test.Assert(contributions.Add(.("nothing", typeof(StepCounter), null)) == 0, "no install: nothing added");

		let before = scope ApplicationRun(); // made before the contribution: installed as it is added
		let token = contributions.Add(.("step_counter", typeof(StepCounter), => InstallStepCounter));
		Test.Assert(token != 0);
		Test.Assert(before.Get<StepCounter>() != null);
		{
			let after = scope ApplicationRun(); // made after: installed as it is made
			Test.Assert(after.Get<StepCounter>() != null);
			after.Start();
			after.TickScript(0.25f, 1.0f); // no game script: its services still step
			after.TickScript(0.25f, 1.0f);
			Test.Assert(after.Get<StepCounter>().Frames == 2);
			Test.Assert(Math.Abs(after.Get<StepCounter>().Seconds - 0.5f) < 1e-6f);
			after.SetPaused(true);
			after.TickScript(0.25f, 1.0f); // paused: not stepped
			Test.Assert(after.Get<StepCounter>().Frames == 2);
		}
		contributions.Remove(token); // the plugin unloading: out of every live run
		Test.Assert(before.Get<StepCounter>() == null);
		let later = scope ApplicationRun();
		Test.Assert(later.Get<StepCounter>() == null);
	}

	/// The player's rebinding is kept in the run's save and lies over the game's controls the next
	/// run, whether the map is installed before the save opens or after.
	[Test]
	public static void ThePlayersRebindingIsKeptInTheSaveAndLiesOverTheControlsTheNextRun()
	{
		let scratch = "scratch_run_bindings";
		RemoveDirectoryRecursive(scratch);
		defer RemoveDirectoryRecursive(scratch);
		Test.Assert(CreateDirectory(scratch));
		let path = PathJoin(scratch, "game.saves", .. scope String());
		var space = Binding();
		space.Code = (uint32)KeyCode.Space;
		var j = Binding();
		j.Code = (uint32)KeyCode.J;
		let map = scope InputMap();
		{
			let gameplay = new ActionSet();
			gameplay.Name.Set("Gameplay");
			let jump = new InputAction();
			jump.Name.Set("Jump");
			jump.Bindings.Add(space);
			gameplay.Actions.Add(jump);
			map.Sets.Add(gameplay);
		}
		{
			let run = scope ApplicationRun();
			run.SetSavesFolder(path);
			run.SetInputMap(map);
			run.Saves.Global.Values.SetInt("runs", 1);
			Test.Assert(run.Bindings.Set("", "Jump", j));
			Test.Assert(run.Saves.Global.HasChanges);
			Test.Assert(run.Saves.Flush());
		}
		{
			// The map installed before the save opens: the save's bindings apply as it opens.
			let run = scope ApplicationRun();
			run.SetInputMap(map);
			Test.Assert(run.InputRuntime.FindAction("Gameplay", "Jump").Bindings[0].Code == (uint32)KeyCode.Space);
			run.SetSavesFolder(path);
			Test.Assert(run.InputRuntime.FindAction("Gameplay", "Jump").Bindings[0].Code == j.Code);
			Test.Assert(run.Saves.Global.Values.GetInt("runs", 0) == 1, "the values beside them");
		}
	}

	[Test]
	public static void AFreshInstanceIsIdleAndOwnsAUsableGroup()
	{
		let instance = scope ApplicationRun();
		Test.Assert(instance.InstanceTimeScale == 1.0f);

		instance.InstanceTimeScale = 0.5f;
		Test.Assert(instance.InstanceTimeScale == 0.5f);
		Test.Assert(instance.GetScene() == null);
		Test.Assert(!instance.SceneReady);

		Test.Assert(instance.Scenes.SceneCount == 0);
		let level = instance.Scenes.CreateScene("L1");
		Test.Assert(level != null);
		Test.Assert(instance.Scenes.SceneCount == 1);
		Test.Assert(instance.Scenes.CurrentScene === level);
	}

	[Test]
	public static void EachInstancesInputReadsOnlyItsOwnSource()
	{
		// Each instance has its OWN runtime bound to its OWN source, so one surface's keys
		// never reach another's game. The same map and the same key, two sources, and only
		// the one actually holding it fires.
		let a = scope ApplicationRun();
		let b = scope ApplicationRun();

		let sourceA = scope OneKeySource();
		sourceA.Key = .H;
		sourceA.Down = true;

		let sourceB = scope OneKeySource();
		sourceB.Key = .H;
		sourceB.Down = false;

		let mapA = MakeFireMap(.H);
		defer delete mapA;
		let mapB = MakeFireMap(.H);
		defer delete mapB;

		a.SetInputSource(sourceA);
		a.SetInputMap(mapA);
		b.SetInputSource(sourceB);
		b.SetInputMap(mapB);

		a.DriveInput(0.016f, 1.0f);
		b.DriveInput(0.016f, 1.0f);

		Test.Assert(a.InputRuntime.IsDown(a.InputRuntime.Resolve("fire")));
		Test.Assert(!b.InputRuntime.IsDown(b.InputRuntime.Resolve("fire")));

		// And the other way round, so this is isolation rather than an accident of order.
		sourceA.Down = false;
		sourceB.Down = true;

		a.DriveInput(0.016f, 1.0f);
		b.DriveInput(0.016f, 1.0f);

		Test.Assert(!a.InputRuntime.IsDown(a.InputRuntime.Resolve("fire")));
		Test.Assert(b.InputRuntime.IsDown(b.InputRuntime.Resolve("fire")));
	}

	[Test]
	public static void AScriptedTimelineDrivesOnlyItsOwnInstancesActions()
	{
		// A playtest's timeline through the project's map, as a player's keys would go: the
		// scripted instance's action follows the timeline, the other instance never sees it.
		let a = scope ApplicationRun();
		let b = scope ApplicationRun();
		let scripted = scope ScriptedInputSource();
		let idle = scope OneKeySource();
		idle.Key = .H;
		let mapA = MakeFireMap(.H);
		defer delete mapA;
		let mapB = MakeFireMap(.H);
		defer delete mapB;
		a.SetInputSource(scripted);
		a.SetInputMap(mapA);
		b.SetInputSource(idle);
		b.SetInputMap(mapB);

		// Names are the enums' own, any case.
		KeyCode key;
		Test.Assert(ScriptedInputSource.ParseKey("h", out key) && (key == .H));
		Test.Assert(ScriptedInputSource.ParseKey("Space", out key) && (key == .Space));
		Test.Assert(ScriptedInputSource.ParseKey("leftshift", out key) && (key == .LeftShift));
		Test.Assert(!ScriptedInputSource.ParseKey("Hyper", out key));
		GamepadAxis axis;
		Test.Assert(ScriptedInputSource.ParsePadAxis("LeftX", out axis) && (axis == .LeftX));

		var down = ScriptedInput();
		down.Kind = .Key;
		down.Key = .H;
		down.Down = true;
		down.At = 0.1;
		var up = down;
		up.Down = false;
		up.At = 0.3;
		Test.Assert(scripted.Add(up)); // out of order on purpose: the timeline sorts
		Test.Assert(scripted.Add(down));
		var badPad = ScriptedInput();
		badPad.Kind = .PadAxis;
		badPad.Gamepad = ScriptedInputSource.cMaxGamepads;
		Test.Assert(!scripted.Add(badPad));

		let fireA = a.InputRuntime.Resolve("fire");
		let fireB = b.InputRuntime.Resolve("fire");
		scripted.Advance(0.05);
		a.DriveInput(0.016f, 1.0f);
		b.DriveInput(0.016f, 1.0f);
		Test.Assert(!a.InputRuntime.IsDown(fireA), "not yet");
		scripted.Advance(0.12);
		a.DriveInput(0.016f, 1.0f);
		b.DriveInput(0.016f, 1.0f);
		Test.Assert(a.InputRuntime.IsDown(fireA));
		Test.Assert(a.InputRuntime.WasPressed(fireA));
		Test.Assert(scripted.Events.Length == 1 && (scripted.Events[0].Kind == .KeyDown));
		Test.Assert(!b.InputRuntime.IsDown(fireB), "the other instance never sees the timeline");
		scripted.Advance(0.2);
		a.DriveInput(0.016f, 1.0f);
		Test.Assert(a.InputRuntime.IsDown(fireA) && !a.InputRuntime.WasPressed(fireA), "held, no new edge");
		scripted.Advance(0.31);
		a.DriveInput(0.016f, 1.0f);
		Test.Assert(!a.InputRuntime.IsDown(fireA));
		Test.Assert(scripted.Finished);

		// A press and its release inside one frame still reads as a press.
		let quick = scope ScriptedInputSource();
		var tap = down;
		tap.At = 0.01;
		var untap = up;
		untap.At = 0.02;
		quick.Add(tap);
		quick.Add(untap);
		quick.Advance(0.025); // both inside one frame
		Test.Assert(quick.Keyboard.IsKeyPressed(.H) && quick.Keyboard.IsKeyReleased(.H) && !quick.Keyboard.IsKeyDown(.H));
		Test.Assert(quick.Events.Length == 2);

		// A run that ends holding a key lets go of it.
		let held = scope ScriptedInputSource();
		held.Add(down);
		held.Advance(1.0);
		Test.Assert(held.Keyboard.IsKeyDown(.H));
		held.ReleaseAll();
		Test.Assert(!held.Keyboard.IsKeyDown(.H) && held.Keyboard.IsKeyReleased(.H));
		Test.Assert(held.Events.Length == 1 && (held.Events[0].Kind == .KeyUp));
	}

	/// A ApplicationRun is its IRun: its scenes are on the run's own bus,
	/// and what it owns is reached through the run.
	[Test]
	public static void TheInstanceIsAnIRunItsScenesOnTheRunsBusItsServicesThroughTheRun()
	{
		let instance = scope ApplicationRun();
		IRun run = instance;
		Test.Assert(run.Id != 0);
		Test.Assert(run.State == .Idle);
		let level = instance.Scenes.CreateScene("L1");
		Test.Assert(level != null);
		Test.Assert(level.Events === run.Events, "one bus: the run's");
		Test.Assert((Object)level.Run === (Object)run);

		Test.Assert(RunServices.Get<ApplicationRun>(run) === instance);
		Test.Assert(RunServices.Get<NetworkController>(run) === instance.Network);
		Test.Assert(RunServices.Get<ActionRuntime>(run) === instance.InputRuntime);
		Test.Assert(RunServices.Get<RunSaves>(run) === instance.Saves);
		Test.Assert(RunServices.Get<Sedulous.Engine.Behavior.BehaviorRunHost>(run) === instance.RunHost);
		Test.Assert(RunServices.Get<Sedulous.Http.Script.HttpFacade>(run) === instance.Http);

		instance.Start();
		instance.SetPaused(true);
		Test.Assert(run.State == .Paused);
		instance.Stop();
		Test.Assert(run.State == .Idle);
	}

	[Test]
	public static void TheRunBusDefersDeliversInOrderAndStaysPerInstance()
	{
		let instance = scope ApplicationRun();
		let bus = instance.Events;

		let order = scope List<int32>();
		var received = 0;

		bus.Subscribe(StringHash("Ping"), scope [&] (payload) =>
			{
				order.Add(1);
				received = payload.Get<int32>();
			});
		bus.Subscribe(StringHash("Ping"), scope [&] (payload) =>
			{
				order.Add(2);
			});

		bus.Publish(StringHash("Ping"), Variant.Create<int32>(42));
		// Nothing fires before the drain: delivery is DEFERRED.
		Test.Assert(order.IsEmpty);

		instance.DrainRunEvents();
		Test.Assert(order.Count == 2);
		Test.Assert(order[0] == 1);
		Test.Assert(order[1] == 2);
		Test.Assert(received == 42);

		// A handler's own publish lands within the SAME drain.
		var cascaded = false;
		bus.Subscribe(StringHash("First"), scope [&] (payload) =>
			{
				bus.Publish(StringHash("Second"), Variant());
			});
		bus.Subscribe(StringHash("Second"), scope [&] (payload) =>
			{
				cascaded = true;
			});

		bus.Publish(StringHash("First"), Variant());
		instance.DrainRunEvents();
		Test.Assert(cascaded);

		// Two instances own INDEPENDENT buses.
		let other = scope ApplicationRun();
		var hitsA = 0;
		var hitsB = 0;

		instance.Events.Subscribe(StringHash("Only"), scope [&] (payload) => { hitsA++; });
		other.Events.Subscribe(StringHash("Only"), scope [&] (payload) => { hitsB++; });

		instance.Events.Publish(StringHash("Only"), Variant());
		instance.DrainRunEvents();
		other.DrainRunEvents();

		Test.Assert(hitsA == 1);
		Test.Assert(hitsB == 0);
	}

	[Test]
	public static void CreatedScenesShareTheRunBus()
	{
		// Every scene the instance creates is in its run and so uses the run bus: a scene's
		// events and the run's are one object. A subscriber in one scene hears an emit from
		// another with no relay at all, delivered exactly once by the instance's drain: the
		// scenes never drain it themselves.
		let instance = scope ApplicationRun();
		let a = instance.CreateScene("A");
		let b = instance.CreateScene("B");
		Test.Assert(a != null);
		Test.Assert(b != null);
		Test.Assert(a.Events === instance.Events);
		Test.Assert(b.Events === instance.Events);

		var hits = 0;
		a.Events.Subscribe(StringHash("Ping"), scope [&] (payload) => { hits++; });
		b.Events.Publish(StringHash("Ping"), Variant());

		// Ticking the scenes must not deliver it.
		a.Update(0.016f);
		b.Update(0.016f);
		Test.Assert(hits == 0);

		instance.DrainRunEvents();
		Test.Assert(hits == 1);
	}

	[Test]
	public static void ClearScenesResetsTheGroupTimeScale()
	{
		let instance = scope ApplicationRun();
		instance.Scenes.CreateScene("L1");

		// A game paused and then stopped: the group survives the stop on a persistent
		// instance, so a run scoped scale must not leak into the next play.
		instance.Scenes.TimeScale = 0.0f;
		Test.Assert(instance.Scenes.TimeScale == 0.0f);

		instance.ClearScenes();
		Test.Assert(instance.Scenes.SceneCount == 0);
		Test.Assert(instance.Scenes.TimeScale == 1.0f);
	}

	/// An instance IS its scenes' run: the scenes it creates and the ones it adopts carry it
	/// as their run key, which is what run scoped systems (audio) group them by.
	[Test]
	public static void AnInstanceIsItsScenesRun()
	{
		let instance = scope ApplicationRun();
		let created = instance.CreateScene("Created");
		Test.Assert(created.Run === instance);

		let adopted = scope Scene("Adopted");
		Test.Assert(adopted.Run == null);
		instance.SetScene(adopted);
		Test.Assert(adopted.Run === instance);
		Test.Assert(adopted.Events === instance.Events, "and its bus with it");
		instance.SetScene(created); // not left holding the scoped scene
	}
}
