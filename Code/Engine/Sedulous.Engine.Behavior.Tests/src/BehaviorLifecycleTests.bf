using System;
using Sedulous.Core;
using Sedulous.Run;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Script;
using AngelScript;
using Sedulous.Script.Resource;
using Sedulous.Engine.Scene;
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Composition;

namespace Sedulous.Engine.Behavior.Tests;

/// The behaviour lifecycle: the deferred start, the active edges, the enable edges,
/// destroy, faults, reload, throttling.
static class BehaviorLifecycleTests
{
	private const String cCounter = """
		class Counter
		{
			int starts = 0;
			int updates = 0;
			int enables = 0;
			int disables = 0;
			int destroys = 0;
			float total = 0;
			void onStart() { starts++; }
			void onUpdate(float dt) { updates++; total += dt; }
			void onEnable() { enables++; }
			void onDisable() { disables++; }
			void onDestroy() { destroys++; }
		}
		""";

	[Test]
	public static void OnStartOnceDeferredToTheFirstSimulatedTick()
	{
		let play = scope ScriptPlayScene();
		let counter = play.Class("Counter", cCounter);
		let e = play.AddBehavior(counter);

		Test.Assert(play.BehaviorOf(e).Instance == null, "nothing before the scene starts");
		play.Start();
		Test.Assert(play.BehaviorOf(e).Instance == null, "nothing on start either: the first TICK instantiates");
		play.Step();
		Test.Assert(play.BehaviorOf(e).Instance != null);
		Test.Assert(play.PropInt(e, "starts") == 1);
		Test.Assert(play.PropInt(e, "enables") == 1, "enable precedes start");
		Test.Assert(play.PropInt(e, "updates") == 1, "and the first update follows in the same tick");
		play.Step(3);
		Test.Assert(play.PropInt(e, "starts") == 1);
		Test.Assert(play.PropInt(e, "updates") == 4);
		Test.Assert(Math.Abs(play.PropFloat(e, "total") - 4.0f / 60.0f) < 1e-4f, "dt delivered");
	}

	/// onFixedUpdate was reserved for entity behaviours but never called. It now reaches each
	/// started behaviour every fixed step, after its onStart, and not while its entity is inactive.
	[Test]
	public static void AStartedBehaviourGetsOnFixedUpdateEachFixedStepWhileItsEntityIsActive()
	{
		let play = scope ScriptPlayScene();
		let mover = play.AddBehavior(play.Class("Mover", """
			class Mover
			{
				int starts = 0;
				int fixedSteps = 0;
				float last = 0.0f;
				void onStart() { starts++; }
				void onFixedUpdate(float dt) { fixedSteps++; last = dt; }
			}
			"""), "mover");
		play.Start();
		play.Scene.FixedUpdate(1.0f / 50.0f);
		Test.Assert(play.PropInt(mover, "fixedSteps") == 0, "not before its onStart");
		play.Step();
		Test.Assert(play.PropInt(mover, "starts") == 1);
		play.Scene.FixedUpdate(1.0f / 50.0f);
		play.Scene.FixedUpdate(1.0f / 50.0f);
		Test.Assert(play.PropInt(mover, "fixedSteps") == 2);
		Test.Assert(Math.Abs(play.PropFloat(mover, "last") - (1.0f / 50.0f)) < 0.0001f, "the fixed step's dt");

		play.Scene.SetActive(mover, false);
		play.Scene.FixedUpdate(1.0f / 50.0f);
		Test.Assert(play.PropInt(mover, "fixedSteps") == 2, "not while its entity is inactive");
		play.Scene.SetActive(mover, true);
		play.Scene.FixedUpdate(1.0f / 50.0f);
		Test.Assert(play.PropInt(mover, "fixedSteps") == 3);
	}

	[Test]
	public static void AnInactiveEntityFreezesItsBehaviours()
	{
		let play = scope ScriptPlayScene();
		let counter = play.Class("Counter", cCounter);
		let e = play.AddBehavior(counter);
		play.Scene.SetActive(e, false);
		play.Start();
		play.Step(2);
		Test.Assert(play.BehaviorOf(e).Instance == null, "starts inactive: never instantiated");

		play.Scene.SetActive(e, true);
		play.Step();
		Test.Assert((play.PropInt(e, "starts") == 1) && (play.PropInt(e, "updates") == 1), "activation starts it");

		play.Scene.SetActive(e, false);
		play.Step(3);
		Test.Assert(play.PropInt(e, "updates") == 1, "deactivation freezes updates");
		Test.Assert((play.PropInt(e, "disables") == 0) && (play.PropInt(e, "destroys") == 0), "with NO lifecycle events");
		play.Scene.SetActive(e, true);
		play.Step();
		Test.Assert((play.PropInt(e, "updates") == 2) && (play.PropInt(e, "starts") == 1), "resumes, no second start");
	}

	[Test]
	public static void EnableEdgesDispatchAndDisabledSkipsTheTick()
	{
		let play = scope ScriptPlayScene();
		let counter = play.Class("Counter", cCounter);
		let e = play.AddBehavior(counter);
		play.Start();
		play.Step();
		Test.Assert(play.PropInt(e, "enables") == 1);

		play.BehaviorOf(e).Enabled = false;
		play.Step(2);
		Test.Assert(play.PropInt(e, "disables") == 1);
		Test.Assert(play.PropInt(e, "updates") == 1, "a disabled behaviour is not ticked");

		play.BehaviorOf(e).Enabled = true;
		play.Step();
		Test.Assert((play.PropInt(e, "enables") == 2) && (play.PropInt(e, "updates") == 2));
		Test.Assert(play.PropInt(e, "starts") == 1, "re-enabling is not a restart");
	}

	[Test]
	public static void OnDestroyFiresOnEntityDestroyAndOnSceneStop()
	{
		let play = scope ScriptPlayScene();
		let counter = play.Class("Counter", cCounter);
		let a = play.AddBehavior(counter, "a");
		let b = play.AddBehavior(counter, "b");
		play.Start();
		play.Step();
		Test.Assert(play.Scripts.InstanceCount == 2);

		// The destroy releases the instance, which is gone, so the count is what says so:
		// the released object is not touched again.
		play.Scene.DestroyEntity(b);
		Test.Assert(play.Scripts.InstanceCount == 1, "released with its entity");

		// Stop: the survivor's onDestroy fires and its instance goes.
		let aInstance = play.BehaviorOf(a).Instance;
		Test.Assert(aInstance != null);
		play.Stop();
		Test.Assert(play.BehaviorOf(a).Instance == null);
		Test.Assert(play.Scripts.InstanceCount == 0);
		Test.Assert(!play.BehaviorOf(a).Started);

		// A restart builds afresh, and starts again.
		play.Start();
		play.Step();
		Test.Assert(play.PropInt(a, "starts") == 1, "a fresh instance starts once");
	}

	[Test]
	public static void AFaultingBehaviourIsDisabledAndSiblingsKeepRunning()
	{
		let play = scope ScriptPlayScene();
		let counter = play.Class("Counter", cCounter);
		let faulty = play.Class("Faulty", """
			class Faulty
			{
				int updates = 0;
				void onUpdate(float dt) { updates++; int[] a; a[3] = 1; }
			}
			""");
		let e = play.Scene.CreateEntity("e");
		play.Attach(e, faulty);
		play.Attach(e, counter);
		play.Start();
		play.Step(3);
		let first = play.BehaviorOf(e, 0);
		Test.Assert(first.Faulted, "the fault disabled it");
		var v = ScriptValue.Nil;
		play.Runtime.GetProperty(first.Instance, "updates", ref v);
		Test.Assert(v.AsInt == 1, "it ran once, faulted, and was not ticked again");
		let second = play.BehaviorOf(e, 1);
		play.Runtime.GetProperty(second.Instance, "updates", ref v);
		Test.Assert(v.AsInt == 3, "the sibling kept running");
	}

	/// A class first used after others started builds the run's next module generation, and
	/// the behaviours built from the earlier one keep reading their globals: the earlier
	/// module stays until the run's teardown.
	[Test]
	public static void AnEarlierGenerationKeepsItsGlobalsWhenALaterClassLoads()
	{
		let play = scope ScriptPlayScene();
		let reader = play.Class("Reader", """
			Float3 kOffset = Float3(1, 2, 3);
			class Reader
			{
				float seen = 0;
				void onUpdate(float dt) { seen = kOffset.Y; }
			}
			""");
		let first = play.AddBehavior(reader, "first");
		play.Start();
		play.Step();
		Test.Assert(play.PropFloat(first, "seen") == 2.0f, "the global read on the first generation");
		let generation = play.Host.Scripts.Generation;

		// A class the run has not loaded yet: its first use builds the next generation.
		let latecomer = play.Class("Latecomer", """
			class Latecomer
			{
				int updates = 0;
				void onUpdate(float dt) { updates++; }
			}
			""");
		let late = play.AddBehavior(latecomer, "late");
		play.Step(2);
		Test.Assert(play.Host.Scripts.Generation > generation, "the latecomer built a new generation");
		Test.Assert(play.Prop(late, "updates").AsInt >= 1, "and runs");
		Test.Assert(!play.BehaviorOf(first).Faulted, "the earlier behaviour still reads its global");
		Test.Assert(play.PropFloat(first, "seen") == 2.0f);
	}

	/// An entity never assigned has no scene: IsValid answers false for it, where it failed the
	/// handler ("the entity has no scene"), so a behaviour checking a lazily found entity each
	/// frame (Snowline's board, its rider's mesh) was disabled on its first update.
	[Test]
	public static void AnUnassignedEntityIsNotValidAndTheHandlerRunsOn()
	{
		let play = scope ScriptPlayScene();
		let probe = play.Class("Probe", """
			class Probe
			{
				Entity self;
				private Entity m_later;
				bool unassigned = true;
				bool made = true;
				bool real = false;
				int updates = 0;
				void onUpdate(float dt)
				{
					unassigned = m_later.IsValid();
					made = Entity().IsValid();
					real = self.IsValid();
					updates++;
				}
			}
			""");
		let e = play.AddBehavior(probe, "probe");
		play.Start();
		play.Step(2);
		Test.Assert(!play.BehaviorOf(e).Faulted, "the handler ran on");
		Test.Assert(play.PropInt(e, "updates") == 2);
		Test.Assert(!play.Prop(e, "unassigned").AsBool && !play.Prop(e, "made").AsBool, "no scene: not valid");
		Test.Assert(play.Prop(e, "real").AsBool, "a live entity still is");
	}

	/// A world position read inside onUpdate is this frame's: a behaviour that moves a parent
	/// reads the child's new world position at once, where it read last frame's from the cache.
	[Test]
	public static void AWorldPositionReadInOnUpdateIsThisFrames()
	{
		let play = scope ScriptPlayScene();
		let parent = play.Scene.CreateEntity("Parent");
		let child = play.Scene.CreateEntity("Child");
		play.Scene.SetParent(child, parent);
		play.Scene.SetLocalPosition(child, .(5.0f, 0.0f, 0.0f));
		let mover = play.Class("Mover", """
			class Mover
			{
				Scene@ scene;
				float seen = 0;
				void onUpdate(float dt)
				{
					Entity p = scene.FindEntityByName("Parent");
					Entity c = scene.FindEntityByName("Child");
					p.SetLocalPosition(Float3(20, 0, 0));
					seen = c.GetWorldPosition().X;
				}
			}
			""");
		let e = play.AddBehavior(mover, "mover");
		play.Start();
		play.Step();
		Test.Assert(Math.Abs(play.PropFloat(e, "seen") - 25.0f) < 0.01f, scope $"the child's fresh world position, read {play.PropFloat(e, "seen")}");
	}

	/// A child's turn in the world is its parent's after its own, scale aside, and its scale
	/// theirs times its own: a guard's lantern, a child tipped down, aims where the guard's turn
	/// and its own send it.
	[Test]
	public static void WorldRotationComposesTheAncestorsTurnsAndWorldScaleTheirScales()
	{
		let play = scope ScriptPlayScene();
		let parent = play.Scene.CreateEntity("Parent");
		let child = play.Scene.CreateEntity("Child");
		play.Scene.SetParent(child, parent);
		play.Scene.SetLocalTransform(parent, .(.(0, 0, 0), Quaternion.FromAxisAngle(.(0, 1, 0), 1.2f), .(2, 2, 2)));
		play.Scene.SetLocalTransform(child, .(.(0, 0, 0), Quaternion.FromAxisAngle(.(1, 0, 0), -0.4f), .(1.5f, 1.5f, 1.5f)));
		let reader = play.Class("Reader", """
			class Reader
			{
				Scene@ scene;
				bool turned = false;
				bool composed = false;
				bool scaled = false;
				bool deadIsIdentity = false;
				void onUpdate(float dt)
				{
					Entity p = scene.FindEntityByName("Parent");
					Entity c = scene.FindEntityByName("Child");
					Float3 f = Float3(0.0f, 0.0f, -1.0f);
					Float3 world = RotateVector(c.GetWorldRotation(), f);
					Float3 own = RotateVector(p.GetLocalTransform().Rotation, RotateVector(c.GetLocalTransform().Rotation, f));
					Float3 d = world - own;
					turned = world.Z > -0.99f;
					composed = Dot(d, d) < 1e-8f;
					Float3 s = c.GetWorldScale();
					scaled = (s.X > 2.999f) && (s.X < 3.001f) && (s.Y > 2.999f) && (s.Z < 3.001f);
					Float3 none = RotateVector(scene.GetWorldRotation(Entity()), f);
					deadIsIdentity = (none.Z < -0.999f) && (scene.GetWorldScale(Entity()).X == 1.0f);
				}
			}
			""");
		let e = play.AddBehavior(reader, "reader");
		play.Start();
		play.Step();
		Test.Assert(play.Prop(e, "turned").AsBool, "the child is turned in the world");
		Test.Assert(play.Prop(e, "composed").AsBool, "its world turn is its parent's after its own");
		Test.Assert(play.Prop(e, "scaled").AsBool, "its world scale is theirs multiplied");
		Test.Assert(play.Prop(e, "deadIsIdentity").AsBool, "an invalid entity reads identity and one");
	}

	/// A class that fails to load fails no class after it: each new class rebuilt every class
	/// into one module, so one that failed stayed in the list and failed every class after it.
	[Test]
	public static void AClassThatFailsToLoadFailsNoClassAfterIt()
	{
		let play = scope ScriptPlayScene();
		let good = play.Class("Good", "class Good { int n = 1; }", "Good.as");
		// Made by hand: the bed's Class compiles it to harvest it, which this one cannot.
		let broken = scope BehaviorClass();
		broken.Language.Set(AngelScriptBackend.cLanguage);
		broken.ClassName.Set("Broken");
		broken.Kind = .Entity;
		broken.SourceName.Set("Broken.as");
		broken.Source.Set("class Broken { void f() { this does not compile } }");
		let later = play.Class("Later", "class Later { int n = 3; }", "Later.as");
		Test.Assert(play.Host.Instantiate(good, .Entity) != null);
		Test.Assert(play.Host.Instantiate(broken, .Entity) == null);
		Test.Assert(play.Host.Instantiate(later, .Entity) != null, "a class after the broken one loads");
		Test.Assert(play.Host.Instantiate(good, .Entity) != null, "and one before it still does");
		Test.Assert(play.Host.Scripts.ModuleOf("Broken").IsEmpty, "the broken class is not kept");
		Test.Assert(play.Host.Scripts.ModuleOf("Good") != play.Host.Scripts.ModuleOf("Later"), "each in its own module");
	}

	/// A class compiled from source loads the files it includes beside it, as the cook compiled
	/// it, and an edit to one of them alone loads it again.
	[Test]
	public static void AClassLoadsWithTheFilesItIncludes()
	{
		let play = scope ScriptPlayScene();
		let tripler = scope BehaviorClass();
		tripler.Language.Set(AngelScriptBackend.cLanguage);
		tripler.ClassName.Set("Tripler");
		tripler.Kind = .Entity;
		tripler.SourceName.Set("Scripts/Tripler.as");
		tripler.Source.Set("#include \"Lib.as\"\nclass Tripler { int get() { return thrice(2); } }\n");
		let lib = new ScriptIncludedSource();
		lib.Path.Set("Scripts/Lib.as");
		lib.Source.Set("int thrice(int x) { return x * 3; }\n");
		tripler.Includes.Add(lib);

		let made = play.Host.Instantiate(tripler, .Entity);
		Test.Assert(made != null);
		var r = ScriptValue.Nil;
		Test.Assert(play.Host.Scripts.Runtime.Invoke(made, "get", default, ref r) && (r.AsInt == 6));

		let generation = play.Host.Scripts.Generation;
		lib.Source.Set("int thrice(int x) { return x * 30; }\n");
		let again = play.Host.Instantiate(tripler, .Entity);
		Test.Assert(again != null);
		Test.Assert(play.Host.Scripts.Generation > generation, "the edited include loaded again");
		Test.Assert(play.Host.Scripts.Runtime.Invoke(again, "get", default, ref r) && (r.AsInt == 60));
	}

	/// A reload's previous module stays while an instance made before it reads its globals, and
	/// goes once nothing runs its code: every reload left one loaded until the run ended.
	[Test]
	public static void AReplacedClassModuleGoesOnceNothingRunsIt()
	{
		let play = scope ScriptPlayScene();
		let v1 = play.Class("Keeper", "int kSeen = 1;\nclass Keeper { int read() { return kSeen; } }");
		let old = play.Host.Instantiate(v1, .Entity);
		let v2 = play.Class("Keeper", "int kSeen = 2;\nclass Keeper { int read() { return kSeen; } }");
		let fresh = play.Host.Instantiate(v2, .Entity);
		Test.Assert((old != null) && (fresh != null));
		Test.Assert(play.Host.Scripts.ReplacedModuleCount == 1, "kept: the old instance reads its module's globals");
		var r = ScriptValue.Nil;
		Test.Assert(play.Host.Scripts.Runtime.Invoke(old, "read", default, ref r) && (r.AsInt == 1));
		Test.Assert(play.Host.Scripts.Runtime.Invoke(fresh, "read", default, ref r) && (r.AsInt == 2));

		play.Host.Scripts.Runtime.Release(old);
		play.Host.Advance(0.0f);
		Test.Assert(play.Host.Scripts.ReplacedModuleCount == 0, "gone once nothing runs it");
		Test.Assert(play.Host.Scripts.Runtime.Invoke(fresh, "read", default, ref r) && (r.AsInt == 2));
	}

	[Test]
	public static void AReloadRebuildsTheInstanceAndReappliesOverrides()
	{
		let play = scope ScriptPlayScene();
		let v1 = play.Class("Mover", "class Mover { [1.0] float speed; int version = 1; int starts = 0; void onStart() { starts++; } }");
		let e = play.AddBehavior(v1);
		play.BehaviorOf(e).SetOverride(ScriptPropertyNames.HashOf("speed"), .Float(9));
		play.Start();
		play.Step();
		Test.Assert((play.PropFloat(e, "speed") == 9) && (play.PropInt(e, "version") == 1));

		// The product behind the reference swaps: a hot reload.
		let v2 = play.Class("Mover", "class Mover { [1.0] float speed; int version = 2; int starts = 0; void onStart() { starts++; } }");
		play.BehaviorOf(e).BehaviorClass.SetDirect(v2);
		play.Step();
		Test.Assert(play.PropInt(e, "version") == 2, "the new class");
		Test.Assert(play.PropFloat(e, "speed") == 9, "the override re-applied");
		Test.Assert(play.PropInt(e, "starts") == 1, "a fresh instance started once");
		Test.Assert(play.Host.Scripts.Generation == 2, "v1, v2: one generation per change");
	}

	[Test]
	public static void UpdateIntervalThrottlesAndDeliversTheAccumulatedDt()
	{
		let play = scope ScriptPlayScene();
		let counter = play.Class("Counter", cCounter);
		let e = play.AddBehavior(counter);
		play.BehaviorOf(e).UpdateInterval = 0.1f;
		play.Start();
		// 60 ticks of 1/60: onUpdate every 6 ticks, ten times, each with ~0.1 banked.
		play.Step(60);
		let updates = play.PropInt(e, "updates");
		Test.Assert((updates >= 9) && (updates <= 10), scope $"got {updates}");
		Test.Assert(Math.Abs(play.PropFloat(e, "total") - 1.0f) < 0.02f, "the accumulated time adds up to the whole second");
	}

	/// The run host outlives the class products it compiled: a hot reload frees a product,
	/// and the next class loaded through the same host must not read it (an editor's game
	/// instance keeps its host across plays, and a cook between two plays frees the classes
	/// of the first). A reload's new source is what compiles.
	[Test]
	public static void ARunHostOutlivesTheClassProductsItCompiled()
	{
		let play = scope ScriptPlayScene();
		let first = play.Class("Walker", "class Walker { Entity self; Scene@ scene; int steps = 1; }", "Walker.as");
		Test.Assert(play.Host.Scripts.EnsureClassLoaded(first));
		play.Free(first);

		let other = play.Class("Runner", "class Runner { Entity self; Scene@ scene; }", "Runner.as");
		Test.Assert(play.Host.Scripts.EnsureClassLoaded(other), "a new class loads past a freed product");

		let rebuilt = play.Class("Walker", "class Walker { Entity self; Scene@ scene; int steps = 2; }", "Walker.as");
		let walker = play.Host.Instantiate(rebuilt, .Entity);
		Test.Assert(walker != null);
		var steps = ScriptValue.Nil;
		Test.Assert(play.Host.Scripts.Runtime.GetProperty(walker, "steps", ref steps));
		Test.Assert(steps.AsInt == 2, "the rebuilt source compiled");
		play.Host.Scripts.Runtime.Release(walker);
	}

	/// A run host goes when nothing pins it: a stopped scene with no game script holding the
	/// host leaves nothing, so the next play starts from a fresh runtime (its globals and its
	/// random numbers new), where before a second play in the same tab carried the first one's
	/// over. A game script's hold keeps the host through a stop until it is released.
	[Test]
	public static void ARunHostIsTornDownWhenNothingPinsItSoEachPlayStartsFresh()
	{
		let subsystem = scope BehaviorSubsystem();
		let play = scope ScriptPlayScene();
		// Wired as the subsystem wires a composed scene and an application run's host.
		subsystem.OnSystemsReady(play.Scene);
		play.Scripts.SetRunHost(play.Host);
		play.Host.TeardownCheck = new (h) => { subsystem.MaybeTeardownRunHost(h); };

		let starter = play.Class("Starter", """
			int gStarts = 0;
			class Starter
			{
				int seen = 0;
				void onStart() { seen = ++gStarts; }
			}
			""");
		let entity = play.AddBehavior(starter, "starter");
		play.Start();
		play.Step();
		Test.Assert(play.PropInt(entity, "seen") == 1);
		let firstRoll = play.Host.Random.IntRange(0, 1000000);

		// Nothing pins the host: the stop tears it down.
		play.Stop();
		Test.Assert(!play.Host.Scripts.IsActive, "the host went with the run");

		// The next play: a fresh module, so the global starts over, and so do the numbers.
		play.Start();
		play.Step();
		Test.Assert(play.PropInt(entity, "seen") == 1, "a second play does not see the first one's globals");
		Test.Assert(play.Host.Random.IntRange(0, 1000000) == firstRoll, "the random numbers start over");

		// A game script's hold keeps the host through a stop; releasing it lets the host go.
		play.Host.HasGameScriptHold = true;
		play.Stop();
		Test.Assert(play.Host.Scripts.IsActive, "held by the game script");
		play.Host.HasGameScriptHold = false;
		play.Host.CheckTeardown();
		Test.Assert(!play.Host.Scripts.IsActive, "released, it goes");
	}

	/// A run host's Advance is its scripts' clock, called once a frame by whoever owns the host:
	/// with no runtime (a run whose game has no scripts) it moves nothing and makes none; with one,
	/// it moves the waits of its coroutines, which the scene's own ticks do not.
	[Test]
	public static void ARunHostsAdvanceIsItsScriptsClockWithARuntimeOrNone()
	{
		let bare = scope BehaviorRunHost();
		bare.Advance(0.25f);
		bare.Advance(0.5f);
		Test.Assert(!bare.Scripts.IsActive, "advancing makes no runtime");

		let play = scope ScriptPlayScene();
		let waiter = play.Class("Waiter", """
			class Waiter
			{
				int fired = 0;
				void onStart() { startCoroutine(ScriptCoroutine(this.later)); }
				void later() { wait(0.5); fired++; }
			}
			""");
		let entity = play.AddBehavior(waiter, "waiter");
		play.Start();
		play.Step(); // started, its wait begun, a frame of it gone
		Test.Assert(play.Runtime.CoroutineCount == 1);
		// A second of scene ticks with no Advance: the wait holds.
		for (int i < 60)
			play.Scene.Update(1.0f / 60.0f);
		Test.Assert(play.PropInt(entity, "fired") == 0, "the scene's ticks do not move it");
		play.Host.Advance(0.25f);
		Test.Assert(play.PropInt(entity, "fired") == 0, "not yet");
		play.Host.Advance(0.25f);
		Test.Assert(play.PropInt(entity, "fired") == 1, "the host's clock reached the wait's end");
		Test.Assert(play.Runtime.CoroutineCount == 0);
	}

	/// A run that holds a script host, as a game's run does.
	private class HostRun : RunBase
	{
		public BehaviorRunHost Host = new .() ~ delete _;

		public this() : base("Host run")
		{
			Register<BehaviorRunHost>(Host);
			Host.OwningRun = this;
		}

		public ~this()
		{
			// Disposed while the host it registered is there; the host's runtime after.
			Dispose();
			DeleteAndNullify!(Host.TeardownCheck);
			Host.Teardown();
		}
	}

	/// The script subsystem binds a scene's behaviours to the host its run holds, and a scene
	/// outside every run to its own default host: a behaviour in the run's scene makes the run's
	/// runtime, not the default host's, which then goes with its scene.
	[Test]
	public static void ASceneInARunScriptsOnItsRunsHostOneOutsideEveryRunOnTheDefault()
	{
		let run = scope HostRun(); // outlives the scenes: destroying one may tear its host down
		let classes = scope ScriptPlayScene(); // compiles the class, as the cook would
		let surface = scope ScriptSurface();
		EngineScriptSurface.Populate(surface);
		let context = scope SubsystemManager();
		let scenes = context.AddSubsystem<SceneSubsystem>();
		var scriptModule = SceneModule("behavior", => BehaviorScene.AddBehaviorSceneManagers, null);
		var modules = SceneModule*[1](&scriptModule);
		scenes.SetComposition(SceneComposition.Build(modules));
		let scripts = context.AddSubsystem<BehaviorSubsystem>();
		scripts.Configure = new (runtime) =>
			{
				runtime.Bind(surface);
				ClearAndDeleteItems!(runtime.Problems);
			};
		context.Startup();
		scripts.ConfigureHost(run.Host);

		let inRun = scope SceneManager();
		inRun.SetSceneRun(run);
		let loose = scope SceneManager();
		scenes.RegisterManager(inRun);
		scenes.RegisterManager(loose);
		let owned = inRun.CreateScene("in-run");
		let outside = loose.CreateScene("loose");
		Test.Assert(scripts.RunHostFor(owned) === run.Host);
		Test.Assert(scripts.RunHostFor(outside) === scripts.Host);
		Test.Assert(owned.GetSystem<BehaviorSystem>().Host === run.Host);
		Test.Assert(outside.GetSystem<BehaviorSystem>().Host === scripts.Host);

		let counter = classes.Class("Counter", cCounter);
		let entity = owned.CreateEntity("counted");
		classes.Attach(entity, counter, owned);
		owned.Start();
		owned.SetSimulationEnabled(true);
		context.BeginFrame(1.0f / 60.0f);
		context.Update(1.0f / 60.0f);
		context.PostUpdate(1.0f / 60.0f);
		Test.Assert(run.Host.Scripts.IsActive, "the run's runtime made");
		Test.Assert(!scripts.Host.Scripts.IsActive, "the default host's not");
		let behavior = classes.BehaviorOf(entity, 0, owned);
		Test.Assert(behavior.Instance != null);
		var updates = ScriptValue.Nil;
		Test.Assert(run.Host.Scripts.Runtime.GetProperty(behavior.Instance, "updates", ref updates));
		Test.Assert(updates.AsInt == 1);

		owned.Stop();
		inRun.DestroyScene(owned);
		loose.DestroyScene(outside);
		Test.Assert(!run.Host.Scripts.IsActive, "nothing pins it once its scene is gone");
		scenes.UnregisterManager(inRun);
		scenes.UnregisterManager(loose);
		context.Shutdown();
	}

	/// A behaviour with no key names nothing to run: AddBehavior refuses it, and an entity
	/// without scripts is not given a component for it. One with a key is added under it, its
	/// class the one under the id the key makes.
	[Test]
	public static void AddBehaviorRefusesAnEmptyKeyAndAddsByKey()
	{
		let play = scope ScriptPlayScene();
		let entity = play.Scene.CreateEntity("bare");
		Test.Assert(!play.Components.AddBehavior(entity, "angelscript", ""));
		Test.Assert(play.Components.Get(entity) == null, "no component was added for it");
		Test.Assert(play.Components.AddBehavior(entity, "angelscript", "Scripts/Added.as"));
		let added = play.Components.Get(entity).Behaviors[0];
		Test.Assert((added.ClassKey.Language == "angelscript") && (added.ClassKey.Key == "Scripts/Added.as"));
		Test.Assert(added.BehaviorClass.Id == BehaviorKeys.BehaviorClassId("angelscript", "Scripts/Added.as"));
	}
}
