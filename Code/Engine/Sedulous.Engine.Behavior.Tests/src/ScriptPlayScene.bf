using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Run;
using Sedulous.Scene;
using Sedulous.Script;
using AngelScript;
using Sedulous.Script.Resource;
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Composition;

namespace Sedulous.Engine.Behavior.Tests;

/// A headless scene with the script systems, in a run of its own (whose bus is the scene's), and
/// a run host on the real backend bound to the real engine surface. Script classes are compiled and harvested
/// here from source, standing in for the cook.
class ScriptPlayScene
{
	public Scene Scene;
	/// The scenes' run: its bus is theirs, drained once a frame as a game's run drains its own.
	public RunBase SceneRun = new .("play");
	public BehaviorComponentManager Components;
	public BehaviorSystem Scripts;
	public BehaviorRunHost Host = new .();
	private ScriptSurface mSurface = new .();
	private List<BehaviorClass> mClasses = new .();
	private int mHarvested = 0;

	/// The scenes go first: their teardown releases instances through the host, which
	/// must still be there; then the host, the classes, the surface.
	public ~this()
	{
		delete Scene;
		DeleteContainerAndItems!(mExtraScenes);
		delete Host;
		DeleteContainerAndItems!(mClasses);
		delete SceneRun;
		delete mSurface;
	}

	private static bool sRegistered = false;

	public this(StringView name = "play")
	{
		if (!sRegistered)
		{
			AngelScriptBackend.Register();
			sRegistered = true;
		}
		EngineScriptSurface.Populate(mSurface);
		Host.Scripts.Configure = new (runtime) =>
			{
				runtime.Bind(mSurface);
				// The binding's known gaps (the lists) are not this test's business.
				ClearAndDeleteItems!(runtime.Problems);
			};

		Scene = new Scene(name);
		Scene.SetRun(SceneRun); // before its systems: they bind to its bus as they are made
		BehaviorScene.AddBehaviorSceneManagers(Scene);
		Components = Scene.GetSystem<BehaviorComponentManager>();
		Scripts = Scene.GetSystem<BehaviorSystem>();
		Scripts.SetRunHost(Host);
	}

	/// A second scene on the same run host.
	public Scene AddScene(StringView name)
	{
		let scene = new Scene(name);
		scene.SetRun(SceneRun);
		BehaviorScene.AddBehaviorSceneManagers(scene);
		scene.GetSystem<BehaviorSystem>().SetRunHost(Host);
		mExtraScenes.Add(scene);
		return scene;
	}
	private List<Scene> mExtraScenes = new .();

	/// Compiles `source` as `sourceName`, harvests `className` from it, and answers the
	/// product, of the behavior kind `kind` (a Level's is Scene). The class is owned here, as a
	/// resource manager would own it.
	public BehaviorClass Class(StringView className, StringView source, StringView sourceName = "Test.as", BehaviorKind kind = .Entity)
	{
		let runtime = Host.Scripts.EnsureRuntime(AngelScriptBackend.cLanguage);
		Test.Assert(runtime != null);
		let module = scope $"harvest#{mHarvested++}";
		let ok = runtime.Compile(module, sourceName, source);
		for (let p in runtime.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "the class compiled");

		let record = scope BehaviorClassSource();
		record.Language.Set(AngelScriptBackend.cLanguage);
		record.ClassName.Set(className);
		record.Kind = kind;
		record.SourceName.Set(sourceName);
		record.Source.Set(source);
		Test.Assert(ScriptHarvest.Harvest(runtime, module, className, record), "harvested");
		runtime.DiscardModule(module);

		let product = new BehaviorClass();
		product.From(record);
		mClasses.Add(product);
		return product;
	}

	/// A product of `className` in `language`, its `handlers` named, as a cook in that language
	/// would record it; no backend need be here to make it.
	public BehaviorClass LanguageClass(StringView language, StringView className, Span<StringView> handlers)
	{
		let product = new BehaviorClass();
		product.Language.Set(language);
		product.ClassName.Set(className);
		product.SourceName.Set(className);
		product.Kind = .Entity;
		for (let handler in handlers)
			product.Handlers.Add(new String(handler));
		mClasses.Add(product);
		return product;
	}

	/// A native class's product: its full name, kind and handlers, and its properties' floats
	/// (name and default), as its cook would record them.
	public BehaviorClass NativeClass(StringView fullName, BehaviorKind kind, Span<StringView> handlers, Span<(StringView name, float value)> floats = default)
	{
		let product = new BehaviorClass();
		product.Language.Set(NativeBehaviorTypes.cLanguage);
		product.ClassName.Set(fullName);
		product.SourceName.Set(fullName);
		product.Kind = kind;
		for (let handler in handlers)
			product.Handlers.Add(new String(handler));
		for (let entry in floats)
		{
			let property = new BehaviorProperty();
			property.Name.Set(entry.name);
			property.Hash = ScriptPropertyNames.HashOf(entry.name);
			property.Type = .Float;
			property.Default.Kind = .Float;
			property.Default.Number = entry.value;
			product.Properties.Add(property);
		}
		mClasses.Add(product);
		return product;
	}

	/// Frees a product as a hot reload does when it swaps in the rebuilt one.
	public void Free(BehaviorClass scriptClass)
	{
		mClasses.Remove(scriptClass);
		delete scriptClass;
	}

	/// An entity with one behaviour of the class.
	public EntityHandle AddBehavior(BehaviorClass scriptClass, StringView entityName = "e", Scene into = null)
	{
		let scene = into ?? Scene;
		let entity = scene.CreateEntity(entityName);
		Attach(entity, scriptClass, scene);
		return entity;
	}

	public AttachedBehavior Attach(EntityHandle entity, BehaviorClass scriptClass, Scene into = null)
	{
		let scene = into ?? Scene;
		let components = scene.GetSystem<BehaviorComponentManager>();
		var component = components.Get(entity);
		if (component == null)
			component = components.Add(entity);
		let behavior = new AttachedBehavior();
		behavior.BehaviorClass.SetDirect(scriptClass);
		component.Behaviors.Add(behavior);
		return behavior;
	}

	public AttachedBehavior BehaviorOf(EntityHandle entity, int index = 0, Scene into = null)
	{
		let scene = into ?? Scene;
		return scene.GetSystem<BehaviorComponentManager>().Get(entity).Behaviors[index];
	}

	public void Start()
	{
		Scene.Start();
		for (let s in mExtraScenes)
			s.Start();
	}

	public void Stop()
	{
		Scene.Stop();
		for (let s in mExtraScenes)
			s.Stop();
	}

	/// Ticks the scene(s) and drains the run's bus, as a frame does.
	public void Step(int frames = 1, float dt = 1.0f / 60.0f)
	{
		for (int i = 0; i < frames; i++)
		{
			Scene.Update(dt);
			for (let s in mExtraScenes)
				s.Update(dt);
			SceneRun.Events.Drain();
			// Once per frame, as the host's owner does: the run's one clock.
			Host.Advance(dt);
		}
	}

	public ScriptRuntime Runtime => Host.Scripts.Runtime;

	/// A property of the entity's first behaviour's instance.
	public ScriptValue Prop(EntityHandle entity, StringView name, Scene into = null)
	{
		let behavior = BehaviorOf(entity, 0, into);
		var v = ScriptValue.Nil;
		if (behavior.Instance != null)
			behavior.Instance.GetProperty(name, ref v);
		return v;
	}

	public int PropInt(EntityHandle entity, StringView name, Scene into = null) => (int)Prop(entity, name, into).AsInt;
	public float PropFloat(EntityHandle entity, StringView name, Scene into = null) => (float)Prop(entity, name, into).AsNumber;
}
