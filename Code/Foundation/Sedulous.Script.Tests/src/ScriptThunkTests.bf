using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Script;
using Sedulous.Script.Fixture;

namespace Sedulous.Script.Tests;

/// Calling the emitted thunks through the frame: every role, every direction a value
/// crosses, and the failures a frame reports.
static class ScriptThunkTests
{
	private const String cFixture = "Sedulous.Script.Fixture";

	private static ScriptMethodInfo Method(ScriptSurface s, StringView type, StringView name, int arity = -1)
	{
		let t = s.Find(type);
		for (let m in t.Methods)
		{
			if ((m.ScriptName == name) && ((arity < 0) || (m.Params.Count == arity)))
				return m;
		}
		return null;
	}

	private static ScriptFieldInfo Field(ScriptSurface s, StringView type, StringView name)
	{
		let t = s.Find(type);
		for (let f in t.Fields)
			if (f.Name == name)
				return f;
		return null;
	}

	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-4f;

	[Test]
	public static void EveryFixtureMemberIsCallable()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		for (let t in s.Types)
		{
			for (let m in t.Methods)
				Test.Assert(m.IsCallable, scope $"{t.FullName}.{m.Name}: {m.Unsupported}");
			for (let f in t.Fields)
				Test.Assert(f.Get != null, scope $"{t.FullName}.{f.Name}: {f.Unsupported}");
		}
	}

	[Test]
	public static void AGlobalAndAStaticTakeArgumentsAndAnswer()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();

		let lerp = Method(s, cFixture, "Lerp");
		var args = ScriptValue[3](.FromFloat(0), .FromFloat(10), .FromFloat(0.25));
		var frame = ScriptCallFrame(ctx, args);
		lerp.Invoke(ref frame);
		Test.Assert(!frame.Failed);
		Test.Assert((frame.Result.Kind == .Float) && Near((float)frame.Result.AsFloat, 2.5f));

		// A struct that is not an inline kind crosses by pointer.
		var a = Vec2(1, 2);
		var b = Vec2(3, 4);
		let dot = Method(s, scope $"{cFixture}.Vec2", "Dot");
		var dotArgs = ScriptValue[2](.FromStruct(&a, typeof(Vec2)), .FromStruct(&b, typeof(Vec2)));
		frame = ScriptCallFrame(ctx, dotArgs);
		dot.Invoke(ref frame);
		Test.Assert(Near((float)frame.Result.AsFloat, 11.0f));
	}

	[Test]
	public static void AConstructorAndAStructResultLandInContextStorage()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();

		let ctor = Method(s, scope $"{cFixture}.Vec2", "this");
		var args = ScriptValue[2](.FromFloat(5), .FromFloat(6));
		var frame = ScriptCallFrame(ctx, args);
		ctor.Invoke(ref frame);
		Test.Assert(frame.Result.Kind == .Struct);
		Test.Assert(frame.Result.StructType == typeof(Vec2));
		let storage = (Vec2*)frame.Result.AsStruct;
		let v = *storage;
		Test.Assert(Near(v.X, 5) && Near(v.Y, 6));

		// A field on that storage, read and written through Self.
		let x = Field(s, scope $"{cFixture}.Vec2", "X");
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromStruct(storage, typeof(Vec2));
		x.Get(ref frame);
		Test.Assert(Near((float)frame.Result.AsFloat, 5));
		var setArgs = ScriptValue[1](.FromFloat(9));
		frame.Args = setArgs;
		x.Set(ref frame);
		Test.Assert(Near(v.X, 5), "the copy taken before is untouched");
		Test.Assert(Near((*(Vec2*)frame.Self.AsStruct).X, 9), "the storage was written");

		// A read only static field has no setter.
		let zero = Field(s, scope $"{cFixture}.Vec2", "Zero");
		Test.Assert((zero.Get != null) && (zero.Set == null));
	}

	[Test]
	public static void AClassIsReachedThroughSelf()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let thing = scope $"{cFixture}.Thing";

		// The factory lends the object: the fixture keeps what it makes.
		var frame = ScriptCallFrame(ctx, default);
		Method(s, thing, "Make").Invoke(ref frame);
		Test.Assert(frame.Result.Kind == .Object);
		let made = frame.Result.AsObject as Thing;
		Test.Assert(made != null);

		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(made);
		Method(s, thing, "Go", 0).Invoke(ref frame);
		Test.Assert(made.Goes == 1);

		// A field, a writable property, a read only property.
		var one = ScriptValue[1](.FromInt(42));
		frame.Args = one;
		Field(s, thing, "Count").Set(ref frame);
		Test.Assert(made.Count == 42);
		Field(s, thing, "Count").Get(ref frame);
		Test.Assert(frame.Result.AsInt == 42);
		one[0] = .FromFloat(2.5);
		Field(s, thing, "Speed").Set(ref frame);
		Test.Assert(Near(made.Speed, 2.5f));
		Field(s, thing, "Ready").Get(ref frame);
		Test.Assert(frame.Result.AsBool);
		Test.Assert(Field(s, thing, "Ready").Set == null);

		// An enum crosses as its integer, a string as a view.
		one[0] = .FromInt((int64)Mode.Auto);
		Method(s, thing, "SetMode").Invoke(ref frame);
		Test.Assert(made.LastMode == .Auto);
		Method(s, thing, "GetMode").Invoke(ref frame);
		Test.Assert(frame.Result.AsInt == (int64)Mode.Auto);
		Method(s, thing, "Label").Invoke(ref frame);
		Test.Assert(frame.Result.AsString == "thing");

		// A struct result from an instance method.
		Method(s, thing, "Bounds").Invoke(ref frame);
		Test.Assert(Near((*(Vec2*)frame.Result.AsStruct).Y, 4));

		// The wrong self fails, and says so.
		frame.Self = .FromObject(scope Object());
		Method(s, thing, "Go", 0).Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("Thing"));
		Test.Assert(frame.Result.IsNil);
	}

	[Test]
	public static void DefaultsFillMissingArgumentsAndRefsWriteBack()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let thing = scope $"{cFixture}.Thing";
		let made = scope Thing();

		// Move(to, speed = 1.5f, teleport = false), called with one argument.
		var to = Vec2(7, 8);
		var one = ScriptValue[1](.FromStruct(&to, typeof(Vec2)));
		var frame = ScriptCallFrame(ctx, one);
		frame.Self = .FromObject(made);
		Method(s, thing, "Move").Invoke(ref frame);
		Test.Assert(!frame.Failed);
		Test.Assert(Near(made.LastTarget.X, 7) && Near(made.LastSpeed, 1.5f) && !made.LastTeleport);

		// And with all three.
		var three = ScriptValue[3](.FromStruct(&to, typeof(Vec2)), .FromFloat(3), .FromBool(true));
		frame.Args = three;
		Method(s, thing, "Move").Invoke(ref frame);
		Test.Assert(Near(made.LastSpeed, 3) && made.LastTeleport);

		// The renamed overload.
		frame.Args = one;
		Method(s, thing, "GoTo").Invoke(ref frame);
		Test.Assert(Near(made.LastTarget.X, 7));

		// TryGet(index, ref outValue): the callee's write reaches the caller's storage.
		var slot = Vec2(0, 0);
		var refArgs = ScriptValue[2](.FromInt(3), .FromStruct(&slot, typeof(Vec2)));
		frame.Args = refArgs;
		Method(s, thing, "TryGet").Invoke(ref frame);
		Test.Assert(frame.Result.AsBool);
		Test.Assert(Near(slot.X, 3) && Near(slot.Y, 3));
	}

	[Test]
	public static void SceneRolesResolveThroughTheContextScene()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let component = scope $"{cFixture}.WidgetComponent";
		let system = scope $"{cFixture}.FixtureSystem";

		// No scene: a scene bound member fails rather than crashing.
		var frame = ScriptCallFrame(ctx, default);
		Field(s, system, "Ticks").Get(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("FixtureSystem"));

		let scene = scope Scene();
		let widgets = scene.AddSystem<WidgetComponentManager>();
		let fixtureSystem = scene.AddSystem<FixtureSystem>();
		ctx.Scene = scene;

		frame = ScriptCallFrame(ctx, default);
		Field(s, system, "Ticks").Get(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsInt == 7));
		fixtureSystem.TickCount = 8;
		Field(s, system, "Ticks").Get(ref frame);
		Test.Assert(frame.Result.AsInt == 8);

		// A component: Self is the entity; no component is a failure, not a crash.
		let bare = scene.CreateEntity("bare");
		frame.Self = .FromEntity(bare);
		Field(s, component, "Size").Get(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("WidgetComponent"));

		let entity = scene.CreateEntity("widget");
		widgets.Add(entity).Size = 2.0f;
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromEntity(entity);
		Field(s, component, "Size").Get(ref frame);
		Test.Assert(!frame.Failed && Near((float)frame.Result.AsFloat, 2.0f));
		var one = ScriptValue[1](.FromFloat(5));
		frame.Args = one;
		Field(s, component, "Size").Set(ref frame);
		Test.Assert(Near(widgets.Get(entity).Size, 5.0f), "written into the pool");

		// The manager's verb: no Self needed, the entity is an argument.
		var entityArg = ScriptValue[1](.FromEntity(entity));
		frame = ScriptCallFrame(ctx, entityArg);
		Method(s, scope $"{cFixture}.WidgetComponentManager", "Poke").Invoke(ref frame);
		Test.Assert(!frame.Failed);
	}

	/// A script's writes to a component mark it, so a manager that keeps track of writes sees
	/// them: a property set and a mut method do; a read and a method that cannot write do not.
	[Test]
	public static void AScriptsWritesToAComponentMarkItAndItsReadsDoNot()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let component = scope $"{cFixture}.WidgetComponent";
		let scene = scope Scene();
		let widgets = scene.AddSystem<WidgetComponentManager>();
		ctx.Scene = scene;
		let entity = scene.CreateEntity("widget");
		widgets.Add(entity).Size = 2.0f;
		widgets.SetMarking(true);
		widgets.ClearMarked();

		var frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromEntity(entity);
		Field(s, component, "Size").Get(ref frame);
		Method(s, component, "Twice").Invoke(ref frame);
		Test.Assert(!frame.Failed && Near((float)frame.Result.AsFloat, 4.0f));
		Test.Assert(widgets.Marked().IsEmpty, "a read and a method that cannot write mark nothing");

		var one = ScriptValue[1](.FromFloat(5));
		frame = ScriptCallFrame(ctx, one);
		frame.Self = .FromEntity(entity);
		Field(s, component, "Size").Set(ref frame);
		Test.Assert(!frame.Failed && (widgets.Marked().Length == 1) && (widgets.Marked()[0] == entity), "a property set marks");
		widgets.ClearMarked();

		var by = ScriptValue[1](.FromFloat(1));
		frame = ScriptCallFrame(ctx, by);
		frame.Self = .FromEntity(entity);
		Method(s, component, "Grow").Invoke(ref frame);
		Test.Assert(!frame.Failed && Near(widgets.Get(entity).Size, 6.0f));
		Test.Assert(widgets.Marked().Length == 1, "a mut method marks");
	}

	/// A component's reach from its entity: present or not, added when it is not there (the one
	/// there kept), and taken off, saying whether it was there. A gone entity gets nothing, and a
	/// scene without the manager answers no.
	[Test]
	public static void AComponentIsFoundAddedAndRemovedThroughItsEntity()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let widget = s.Find(scope $"{cFixture}.WidgetComponent");
		Test.Assert((widget.IsOn != null) && (widget.AddTo != null) && (widget.RemoveFrom != null), "all three, together");

		let scene = scope Scene();
		ctx.Scene = scene;
		let entity = scene.CreateEntity("widget");
		var frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromEntity(entity);

		// No manager in the scene: nothing to add to, nothing to take off.
		widget.AddTo(ref frame);
		Test.Assert(!frame.Failed && !frame.Result.AsBool);
		widget.RemoveFrom(ref frame);
		Test.Assert(!frame.Failed && !frame.Result.AsBool);

		let widgets = scene.AddSystem<WidgetComponentManager>();
		widget.IsOn(ref frame);
		Test.Assert(!frame.Result.AsBool);
		widget.AddTo(ref frame);
		Test.Assert(!frame.Failed && frame.Result.AsBool && widgets.Has(entity), "added");
		Test.Assert(Near(widgets.Get(entity).Size, 1.0f), "default-made");
		widgets.Get(entity).Size = 4.0f;
		widget.AddTo(ref frame);
		Test.Assert(frame.Result.AsBool && (widgets.Count == 1) && Near(widgets.Get(entity).Size, 4.0f), "the one there is kept");
		widget.IsOn(ref frame);
		Test.Assert(frame.Result.AsBool);

		widget.RemoveFrom(ref frame);
		Test.Assert(!frame.Failed && frame.Result.AsBool && !widgets.Has(entity), "taken off, and it was there");
		widget.RemoveFrom(ref frame);
		Test.Assert(!frame.Failed && !frame.Result.AsBool, "nothing there the second time");

		// A gone entity: no component is added to a handle whose slot may be reused.
		scene.DestroyEntity(entity);
		widget.AddTo(ref frame);
		Test.Assert(!frame.Failed && !frame.Result.AsBool && (widgets.Count == 0));

		// Self must be an entity.
		frame.Self = .FromInt(3);
		widget.AddTo(ref frame);
		Test.Assert(frame.Failed);
	}

	/// A thunk trusts nothing in the frame: too few arguments, the wrong kind, the wrong
	/// struct or a null one all fail with a message, before anything is read.
	[Test]
	public static void ThunksCheckTheArgumentsBeforeReadingThem()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let thing = scope $"{cFixture}.Thing";
		let made = scope Thing();

		// Too few.
		var frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(made);
		Method(s, thing, "SetMode").Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("at least 1"));

		// Wrong kind.
		var text = ScriptValue[1](.FromString("x"));
		frame = ScriptCallFrame(ctx, text);
		frame.Self = .FromObject(made);
		Method(s, thing, "SetMode").Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("argument 0") && frame.Error.Contains("Int"));

		// A number promotes into a float slot; a float does not into an integer slot.
		var one = ScriptValue[1](.FromInt(3));
		frame = ScriptCallFrame(ctx, one);
		frame.Self = .FromObject(made);
		Field(s, thing, "Speed").Set(ref frame);
		Test.Assert(!frame.Failed && (made.Speed == 3.0f));
		one[0] = .FromFloat(2.5);
		Field(s, thing, "Count").Set(ref frame);
		Test.Assert(frame.Failed);

		// The wrong struct, and a null struct pointer, for a ref parameter.
		var wrong = Guid();
		var refArgs = ScriptValue[2](.FromInt(1), .FromStruct(&wrong, typeof(Guid)));
		frame = ScriptCallFrame(ctx, refArgs);
		frame.Self = .FromObject(made);
		Method(s, thing, "TryGet").Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("Vec2"));
		refArgs[1] = .FromStruct(null, typeof(Vec2));
		Method(s, thing, "TryGet").Invoke(ref frame);
		Test.Assert(frame.Failed, "a null pointer never reaches the write back");

		// A field setter with nothing to set.
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(made);
		Field(s, thing, "Count").Set(ref frame);
		Test.Assert(frame.Failed);
	}

	/// A Ref<T> field crosses as its Guid. On a component the manager rebinds it; on a
	/// plain class there is nothing to bind through, so the identity lands unbound.
	[Test]
	public static void ResourceReferencesCrossAsGuids()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let made = scope Thing();
		let id = Guid.Create();

		var one = ScriptValue[1](.FromGuid(id));
		var frame = ScriptCallFrame(ctx, one);
		frame.Self = .FromObject(made);
		Field(s, scope $"{cFixture}.Thing", "Buddy").Set(ref frame);
		Test.Assert(!frame.Failed && (made.Buddy.Id == id) && (made.Buddy.Get == null));
		Field(s, scope $"{cFixture}.Thing", "Buddy").Get(ref frame);
		Test.Assert((frame.Result.Kind == .Guid) && (frame.Result.AsGuid == id));

		// On a component, through the pool.
		let scene = scope Scene();
		let widgets = scene.AddSystem<WidgetComponentManager>();
		let entity = scene.CreateEntity("w");
		widgets.Add(entity);
		ctx.Scene = scene;
		frame = ScriptCallFrame(ctx, one);
		frame.Self = .FromEntity(entity);
		Field(s, scope $"{cFixture}.WidgetComponent", "Skin").Set(ref frame);
		Test.Assert(!frame.Failed && (widgets.Get(entity).Skin.Id == id));
	}

	/// An entity value names its scene: a component resolves there whatever scene is
	/// ambient, a manager refuses an entity from another scene, and a scene answers the
	/// system a script asks for.
	[Test]
	public static void EntitiesAndSystemsAreSceneBound()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let component = scope $"{cFixture}.WidgetComponent";

		let a = scope Scene("a");
		let b = scope Scene("b");
		a.AddSystem<WidgetComponentManager>();
		let widgetsB = b.AddSystem<WidgetComponentManager>();
		let systemB = b.AddSystem<FixtureSystem>();
		let inB = b.CreateEntity("in b");
		widgetsB.Add(inB).Size = 7;
		let inA = a.CreateEntity("in a");

		// The ambient scene is A; the entity says B; B is where it resolves.
		ctx.Scene = a;
		var frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromEntity(inB, b);
		Field(s, component, "Size").Get(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsFloat == 7), scope String(frame.Error));

		// A manager held as an object works in its own scene, and refuses another's entity.
		let manager = s.Find(scope $"{cFixture}.WidgetComponentManager");
		var arg = ScriptValue[1](.FromEntity(inB, b));
		frame = ScriptCallFrame(ctx, arg);
		frame.Self = .FromObject(widgetsB);
		Method(s, scope $"{cFixture}.WidgetComponentManager", "Poke").Invoke(ref frame);
		Test.Assert(!frame.Failed);
		arg[0] = .FromEntity(inA, a);
		Method(s, scope $"{cFixture}.WidgetComponentManager", "Poke").Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("another scene"));
		// An entity naming no scene is taken to be in it.
		arg[0] = .FromEntity(inB);
		Method(s, scope $"{cFixture}.WidgetComponentManager", "Poke").Invoke(ref frame);
		Test.Assert(!frame.Failed);

		// The resolver: the scene's instance, from a Scene self.
		let system = s.Find(scope $"{cFixture}.FixtureSystem");
		Test.Assert((system.FromScene != null) && (manager.FromScene != null));
		Test.Assert(s.Find(scope $"{cFixture}.Thing").FromScene == null, "a plain class has none");
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(b);
		system.FromScene(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsObject === systemB));
		frame.Self = .FromObject(scope Object());
		system.FromScene(ref frame);
		Test.Assert(frame.Failed);

		// And a system held as an object is used as is, not the ambient scene's.
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(systemB);
		Field(s, scope $"{cFixture}.FixtureSystem", "Ticks").Get(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsInt == systemB.TickCount));
	}

	/// The entity side of an entity-first method: Self the entity, its scene resolving the
	/// manager, the arguments shifted past it.
	[Test]
	public static void AnEntityFirstMethodIsAlsoCalledOnTheEntity()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let poke = Method(s, scope $"{cFixture}.WidgetComponentManager", "Poke");
		Test.Assert(poke.OnEntity && (poke.EntityName == "Poke"));
		Test.Assert(poke.EntityParams.Length == 0);
		Test.Assert(!Method(s, scope $"{cFixture}.WidgetComponentManager", "Nudge").OnEntity, "a verb that did not ask stays off the entity");

		let a = scope Scene("a");
		let b = scope Scene("b");
		a.AddSystem<WidgetComponentManager>();
		let widgetsB = b.AddSystem<WidgetComponentManager>();
		let inB = b.CreateEntity("in b");

		// The entity carries B; B's manager is poked, whatever the ambient scene.
		ctx.Scene = a;
		var frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromEntity(inB, b);
		poke.EntityInvoke(ref frame);
		Test.Assert(!frame.Failed, scope String(frame.Error));
		Test.Assert((widgetsB.Pokes == 1) && (widgetsB.LastPoked == inB));

		// Not an entity: refused, not dereferenced.
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromInt(3);
		poke.EntityInvoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("not an entity"));

		// A scene with no such manager: refused by name.
		let bare = scope Scene("bare");
		let orphan = bare.CreateEntity("orphan");
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromEntity(orphan, bare);
		poke.EntityInvoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("WidgetComponentManager"));
	}

	/// Lists cross by copy in both directions: an argument unpacked, a filled argument
	/// packed back, a result packed, a field read and replaced.
	[Test]
	public static void ListsCrossByCopyBothWays()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let thing = scope $"{cFixture}.Thing";
		let made = scope Thing();

		let sum = Method(s, thing, "Sum");
		Test.Assert((sum.Params[0].Kind == .List) && (sum.Params[0].TypeName == "System.Collections.List<float>"));
		Test.Assert(sum.IsCallable, sum.Unsupported);

		// In: a packed list of floats, summed.
		let values = ctx.AllocList(3, .Float, "float");
		values.Items[0] = .FromFloat(1); values.Items[1] = .FromFloat(2.5); values.Items[2] = .FromInt(4);
		var args = ScriptValue[1](.FromList(values));
		var frame = ScriptCallFrame(ctx, args);
		frame.Self = .FromObject(made);
		sum.Invoke(ref frame);
		Test.Assert(!frame.Failed, scope String(frame.Error));
		Test.Assert(Near((float)frame.Result.AsFloat, 7.5f));

		// The element type is checked; Nil is an empty list.
		args[0] = .FromList(ctx.AllocList(0, .Int, "int"));
		sum.Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("argument 0"));
		args[0] = .Nil;
		sum.Invoke(ref frame);
		Test.Assert(!frame.Failed && Near((float)frame.Result.AsFloat, 0));

		// Out: Fill(outValues, 3) fills the callee's list, packed back into the slot.
		var fillArgs = ScriptValue[2](.Nil, .FromInt(3));
		frame = ScriptCallFrame(ctx, fillArgs);
		frame.Self = .FromObject(made);
		Method(s, thing, "Fill").Invoke(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsInt == 3));
		let filled = fillArgs[0].AsList;
		Test.Assert((filled != null) && (filled.Count == 3) && (filled.ElementKind == .Int) && (filled.ElementType == "int"));
		Test.Assert((filled.Items[0].AsInt == 1) && (filled.Items[2].AsInt == 3));

		// A result of objects.
		let a = scope Thing();
		let b = scope Thing();
		made.mFollowers.Add(a);
		made.mFollowers.Add(b);
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(made);
		Method(s, thing, "Followers").Invoke(ref frame);
		let followers = frame.Result.AsList;
		Test.Assert((followers != null) && (followers.Count == 2) && (followers.ElementKind == .Object));
		Test.Assert((followers.Items[0].AsObject === a) && (followers.Items[1].AsObject === b));

		// A field of plain structs: read as a copy, written by replacing the contents.
		made.Points.Add(.(1, 2));
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(made);
		let points = Field(s, thing, "Points");
		Test.Assert((points.Kind == .List) && (points.Set != null), points.Unsupported);
		points.Get(ref frame);
		let read = frame.Result.AsList;
		Test.Assert((read != null) && (read.Count == 1) && (read.ElementKind == .Struct));
		Test.Assert(Near((*(Vec2*)read.Items[0].AsStruct).Y, 2));

		let replacement = ctx.AllocList(2, .Struct, scope $"{cFixture}.Vec2");
		var p0 = Vec2(5, 6);
		var p1 = Vec2(7, 8);
		replacement.Items[0] = .FromStruct(&p0, typeof(Vec2));
		replacement.Items[1] = .FromStruct(&p1, typeof(Vec2));
		var setArgs = ScriptValue[1](.FromList(replacement));
		frame = ScriptCallFrame(ctx, setArgs);
		frame.Self = .FromObject(made);
		points.Set(ref frame);
		Test.Assert(!frame.Failed, scope String(frame.Error));
		Test.Assert((made.Points.Count == 2) && Near(made.Points[1].X, 7));
	}

	/// A scene facade: one per scene, made on first use, resolved from the scene like a
	/// system, its verbs in script shape over the scene's systems, and released with it.
	[Test]
	public static void ASceneFacadeIsMadePerSceneAndResolvedThroughIt()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let facade = s.Find(scope $"{cFixture}.WidgetsFacade");
		Test.Assert((facade != null) && (facade.Role == .SceneFacade) && (facade.DisplayName == "Widgets"));
		Test.Assert(facade.FromScene != null, "resolved through the scene");

		let a = scope Scene("a");
		let b = scope Scene("b");
		defer { SceneFacades.Release(a); SceneFacades.Release(b); }
		let widgetsA = a.AddSystem<WidgetComponentManager>();
		let systemA = a.AddSystem<FixtureSystem>();
		b.AddSystem<WidgetComponentManager>();
		let e = a.CreateEntity("e");
		widgetsA.Add(e).Size = 3;

		// The resolver: the scene's facade, the same object each time, one per scene.
		var frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(a);
		facade.FromScene(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsObject != null));
		let fa = frame.Result.AsObject as WidgetsFacade;
		Test.Assert((fa != null) && (fa.Scene === a) && (fa.Attached == 1));
		facade.FromScene(ref frame);
		Test.Assert(frame.Result.AsObject === fa, "made once");
		frame.Self = .FromObject(b);
		facade.FromScene(ref frame);
		Test.Assert((frame.Result.AsObject !== fa) && ((frame.Result.AsObject as WidgetsFacade).Scene === b), "b's own");
		Test.Assert((SceneFacades.CountFor(a) == 1) && (SceneFacades.CountFor(b) == 1));

		// A call on the held facade: the composite reaches both systems.
		var arg = ScriptValue[1](.FromEntity(e, a));
		frame = ScriptCallFrame(ctx, arg);
		frame.Self = .FromObject(fa);
		Method(s, scope $"{cFixture}.WidgetsFacade", "PokeAndTick").Invoke(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsInt == 1) && (systemA.TickCount == 8));
		// The script shaped read.
		Method(s, scope $"{cFixture}.WidgetsFacade", "SizeOf").Invoke(ref frame);
		Test.Assert(!frame.Failed && Near((float)frame.Result.AsNumber, 3));
		// Through the ambient scene with no object held, and on the entity itself.
		ctx.Scene = a;
		frame = ScriptCallFrame(ctx, default);
		Field(s, scope $"{cFixture}.WidgetsFacade", "Pokes").Get(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsInt == 1));
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromEntity(e, a);
		Method(s, scope $"{cFixture}.WidgetsFacade", "PokeAndTick").EntityInvoke(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsInt == 2), "the entity side resolves the entity's scene's facade");

		// Released with the scene.
		SceneFacades.Release(a);
		Test.Assert(SceneFacades.CountFor(a) == 0);
	}

	/// A weakly held class is reached through the handle in Self, resolved on every use: a live
	/// one answers, a gone one fails every member with the one gone-object error, a gone
	/// argument reaches the callee as null, and the cast and the comparison never fail.
	[Test]
	public static void AWeakHandleResolvesOnEveryUse()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let gadgetName = scope $"{cFixture}.Gadget";
		let gizmoName = scope $"{cFixture}.Gizmo";
		// Released last, after every gadget in it is gone.
		let table = new FakeWeakTable();
		defer table.ReleaseLastRef();

		let gadget = new Gadget(table);
		gadget.Charge = 4;
		let handle = ScriptValue.FromWeak(gadget);
		let sameAgain = ScriptValue.FromWeak(gadget);
		Test.Assert(handle.Kind == .Weak);
		Test.Assert(ScriptValue.FromWeak(null).IsNil && ScriptValue.FromWeak(scope Gadget(null)).IsNil, "no object, or one in no table, is Nil");

		// A get answers.
		var frame = ScriptCallFrame(ctx, default);
		frame.Self = handle;
		Field(s, gadgetName, "Charge").Get(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.AsInt == 4));
		frame.Self = .Nil;
		Field(s, gadgetName, "Charge").Get(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("self is not a Gadget"), "no handle at all is not a gone one");

		// The cast: Self again for the right type, Nil for another, never a failure.
		frame = ScriptCallFrame(ctx, default);
		frame.Self = handle;
		s.Find(gadgetName).Cast(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.Kind == .Weak) && frame.Result.SameWeak(handle));
		s.Find(gizmoName).Cast(ref frame);
		Test.Assert(!frame.Failed && frame.Result.IsNil, "a gadget is no gizmo");

		// Matches: Nil passes, the type and a base pass, another type and another kind do not.
		bool exact = false;
		Test.Assert(ScriptValue.Nil.Matches(.Weak, gadgetName, out exact) && !exact);
		Test.Assert(handle.Matches(.Weak, gadgetName, out exact) && exact);
		Test.Assert(!handle.Matches(.Weak, gizmoName, out exact), "the wrong type");
		Test.Assert(!ScriptValue.FromInt(1).Matches(.Weak, gadgetName, out exact), "the wrong kind");
		let sprocket = new Sprocket(table);
		Test.Assert(ScriptValue.FromWeak(sprocket).Matches(.Weak, gadgetName, out exact), "a derived one fills its base's slot");
		delete sprocket;

		// An argument: the object while it lives, null to the callee once it is gone.
		let other = new Gadget(table);
		let otherSlot = other.Slot;
		let otherHandle = ScriptValue.FromWeak(other);
		gadget.Other = other;
		var holdsArgs = ScriptValue[1](otherHandle);
		frame = ScriptCallFrame(ctx, holdsArgs);
		frame.Self = handle;
		Method(s, gadgetName, "Holds").Invoke(ref frame);
		Test.Assert(!frame.Failed && frame.Result.AsBool && !gadget.SawNull);
		gadget.Other = null;
		delete other;
		Test.Assert(otherHandle.Matches(.Weak, gizmoName, out exact), "a gone handle passes any slot: the callee reads null");
		frame = ScriptCallFrame(ctx, holdsArgs);
		frame.Self = handle;
		Method(s, gadgetName, "Holds").Invoke(ref frame);
		Test.Assert(!frame.Failed && !frame.Result.AsBool && gadget.SawNull, "the gone argument arrived as null");

		// The comparison, by identity: the same gadget, a different one, a reused slot.
		Test.Assert(handle.SameWeak(sameAgain), "two handles to one gadget");
		Test.Assert(!handle.SameWeak(otherHandle), "two gadgets");
		let reuser = new Gadget(table);
		defer delete reuser;
		Test.Assert(reuser.Slot == otherSlot, "the freed slot is reused");
		Test.Assert(!otherHandle.SameWeak(.FromWeak(reuser)), "a reused slot is another handle");
		Test.Assert(otherHandle.ResolveWeak() == null, "and the old one does not answer");

		// Destroyed: a get, a set and a method each fail, saying the object is gone.
		delete gadget;
		frame = ScriptCallFrame(ctx, default);
		frame.Self = handle;
		Field(s, gadgetName, "Charge").Get(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains(ScriptErrors.ObjectGone), "the get");
		var nine = ScriptValue[1](.FromInt(9));
		frame = ScriptCallFrame(ctx, nine);
		frame.Self = handle;
		Field(s, gadgetName, "Charge").Set(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains(ScriptErrors.ObjectGone), "the set");
		frame = ScriptCallFrame(ctx, holdsArgs);
		frame.Self = handle;
		Method(s, gadgetName, "Holds").Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains(ScriptErrors.ObjectGone), "the method");
		// The cast of a gone handle is Nil, not a failure, and a gone handle still compares.
		frame = ScriptCallFrame(ctx, default);
		frame.Self = handle;
		s.Find(gadgetName).Cast(ref frame);
		Test.Assert(!frame.Failed && frame.Result.IsNil);
		Test.Assert(handle.SameWeak(sameAgain), "gone, and still the same handle");

		// Closed: nothing in the table resolves, and its handles still compare.
		let reuserHandle = ScriptValue.FromWeak(reuser);
		Test.Assert(reuserHandle.ResolveWeak() === reuser);
		table.Close();
		Test.Assert(reuserHandle.ResolveWeak() == null, "a closed table answers nothing");
		Test.Assert(reuserHandle.SameWeak(.FromWeak(reuser)));
	}

	/// A counted class crosses as a borrowed reference. A constructor's result and a
	/// [ScriptReturnsReference] method's carry a reference, released after the call (by when a
	/// VM keeping the object holds its own); a lent result is left alone; a derived object
	/// fills its base's slot.
	[Test]
	public static void ACountedResultsReferenceIsReleasedAfterTheCall()
	{
		let s = scope ScriptSurface();
		FixtureSurface.Populate(s);
		let ctx = scope ScratchCallContext();
		let spoolName = scope $"{cFixture}.Spool";
		let bobbinName = scope $"{cFixture}.Bobbin";
		let live = Spool.Live;

		// The constructor: its one reference pending, released back to the mark.
		let mark = ctx.PendingMark;
		var frame = ScriptCallFrame(ctx, default);
		Method(s, spoolName, "this").Invoke(ref frame);
		Test.Assert(!frame.Failed && (frame.Result.Kind == .Counted));
		let made = frame.Result.AsCounted as Spool;
		Test.Assert((made != null) && (made.RefCount == 1) && (Spool.Live == live + 1));
		Test.Assert(ctx.PendingMark == mark + 1, "the constructor's reference is pending");
		made.AddRef(); // what a VM keeping it does
		ctx.ReleasePending(mark);
		Test.Assert((made.RefCount == 1) && (ctx.PendingMark == mark), "released after the call, the keeper's left");

		// A method that hands its reference over: the same.
		frame = ScriptCallFrame(ctx, default);
		Method(s, spoolName, "Make").Invoke(ref frame);
		let handed = frame.Result.AsCounted as Spool;
		Test.Assert((handed != null) && (handed.Turns == 1) && (ctx.PendingMark == mark + 1));
		ctx.ReleasePending(mark);
		Test.Assert(Spool.Live == live + 1, "nothing kept it, so the release freed it");

		// A lent result: nothing pending, the count untouched.
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromCounted(made);
		Method(s, spoolName, "Itself").Invoke(ref frame);
		Test.Assert(!frame.Failed && ((frame.Result.AsCounted as Spool) === made) && (made.RefCount == 1) && (ctx.PendingMark == mark));

		// A field through Self, and the property that holds a reference.
		var turns = ScriptValue[1](.FromInt(6));
		frame = ScriptCallFrame(ctx, turns);
		frame.Self = .FromCounted(made);
		Field(s, spoolName, "Turns").Set(ref frame);
		Test.Assert(!frame.Failed && (made.Turns == 6));
		let bobbin = new Bobbin();
		var next = ScriptValue[1](.FromCounted(bobbin));
		frame = ScriptCallFrame(ctx, next);
		frame.Self = .FromCounted(made);
		Field(s, spoolName, "Next").Set(ref frame);
		Test.Assert(!frame.Failed && (made.Next === bobbin) && (bobbin.RefCount == 2), "a derived one into its base's slot, held");
		frame = ScriptCallFrame(ctx, next);
		frame.Self = .FromCounted(made);
		Method(s, spoolName, "Holds").Invoke(ref frame);
		Test.Assert(!frame.Failed && frame.Result.AsBool);

		// Matches: Nil passes, the type and a base pass, a base into a derived slot does not.
		bool exact = false;
		Test.Assert(ScriptValue.Nil.Matches(.Counted, spoolName, out exact) && !exact);
		Test.Assert(ScriptValue.FromCounted(bobbin).Matches(.Counted, spoolName, out exact) && exact, "a bobbin is a spool");
		Test.Assert(!ScriptValue.FromCounted(made).Matches(.Counted, bobbinName, out exact), "a spool is no bobbin");
		Test.Assert(!ScriptValue.FromInt(1).Matches(.Counted, spoolName, out exact), "the wrong kind");
		Test.Assert(!ScriptValue.FromObject(made).Matches(.Counted, spoolName, out exact), "an Object value is another kind");
		Test.Assert(ScriptValue.FromCounted(null).IsNil);

		// The wrong self fails, and says so.
		frame = ScriptCallFrame(ctx, default);
		frame.Self = .FromObject(made);
		Method(s, spoolName, "Itself").Invoke(ref frame);
		Test.Assert(frame.Failed && frame.Error.Contains("self is not a Spool"));

		// Every reference back: the bobbin's to the spool and to this test.
		bobbin.ReleaseRef();
		made.ReleaseRef();
		Test.Assert(Spool.Live == live, scope $"{Spool.Live - live} spools left");
	}
}
