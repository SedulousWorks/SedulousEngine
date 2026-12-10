using System;
using Sedulous.Core;
using Sedulous.Run;
using Sedulous.Scene;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Script.Pipeline;
using Sedulous.Engine.Behavior;
using Sedulous.Editor.Project;
using Sedulous.Pipeline.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Editor.Mcp;

namespace Sedulous.Integration.Plugins;

/// A native class as a game writes one: properties of its own (a number with a description, an
/// asset, a text), a field that is not one (Hits), handlers, and a method that is no handler.
[NativeBehavior]
class NativeCookTarget : EntityBehavior
{
	[BehaviorProperty, Description("Hits it takes")]
	public float Toughness = 3.0f;
	[BehaviorProperty("AudioClip")]
	public Guid Sound;
	[BehaviorProperty]
	public String Label = new .("crate") ~ delete _;
	public int32 Hits = 0;
	public String LastBy = new .() ~ delete _;

	public void OnStart()
	{
		Hits = 0;
	}

	/// An entity event: its argument an entity.
	public void OnHit(EntityHandle by)
	{
		Hits++;
		let scene = Scene;
		LastBy.Set((scene != null) ? scene.GetEntityName(by) : "");
	}

	public void Shake()
	{
	}
}

/// A class that marks a field of a type no property holds.
[NativeBehavior]
class NativeCookOdd : EntityBehavior
{
	[BehaviorProperty]
	public Float2 Turn;
}

/// A class that marks a Guid a property without naming the asset type it holds.
[NativeBehavior]
class NativeCookUntyped : EntityBehavior
{
	[BehaviorProperty]
	public Guid Clip;
}

/// The Native Behavior cook reads a class's declaration from its reflection, and what it cooks runs
/// on a scene.
class NativeBehaviorCookTests
{
	const String cTarget = "Sedulous.Integration.Plugins.NativeCookTarget";

	[Test]
	public static void TheCookHarvestsAClassesKindItsMarkedFieldsWithTheirDefaultsAndItsHandlers()
	{
		let type = NativeBehaviorTypes.FindClass(cTarget);
		Test.Assert(type != null);
		let cooked = scope BehaviorClassSource();
		let why = scope String();
		Test.Assert(NativeBehaviorHarvest.Harvest(type, cooked, why), why);
		Test.Assert(cooked.Language == NativeBehaviorTypes.cLanguage);
		Test.Assert(cooked.ClassName == cTarget);
		Test.Assert(cooked.Kind == .Entity);
		Test.Assert(cooked.Properties.Count == 3); // toughness, sound, label: not hits
		Test.Assert(cooked.Properties[0].Name == "toughness");
		Test.Assert(cooked.Properties[0].Type == .Float);
		Test.Assert(Math.Abs(cooked.Properties[0].Default.Number - 3.0) < 0.0001);
		Test.Assert(cooked.Properties[0].Description == "Hits it takes");
		Test.Assert(cooked.Properties[0].Hash == ScriptPropertyNames.HashOf("toughness"));
		Test.Assert(cooked.Properties[1].Type == .Asset);
		Test.Assert(cooked.Properties[1].AssetType == "AudioClip");
		Test.Assert(cooked.Properties[2].Type == .String);
		Test.Assert(cooked.Properties[2].Default.Text == "crate");
		Test.Assert(cooked.Handlers.Count == 2); // onStart, onHit: not Shake
		Test.Assert(cooked.Handlers.Contains("onStart"));
		Test.Assert(cooked.Handlers.Contains("onHit"));
		Test.Assert(NativeBehaviorHarvest.DeclarationsHash() != 0);

		let odd = scope BehaviorClassSource();
		why.Clear();
		Test.Assert(!NativeBehaviorHarvest.Harvest(NativeBehaviorTypes.FindClass("Sedulous.Integration.Plugins.NativeCookOdd"), odd, why));
		Test.Assert(why.Contains("Turn"), why);
		why.Clear();
		Test.Assert(!NativeBehaviorHarvest.Harvest(NativeBehaviorTypes.FindClass("Sedulous.Integration.Plugins.NativeCookUntyped"), scope BehaviorClassSource(), why));
		Test.Assert(why.Contains("Clip"), why);
		Test.Assert(NativeBehaviorTypes.KindOf(typeof(Float3)) == .None);
	}

	[Test]
	public static void ACookedNativeClassTakesAnEntitysOverrideAndHearsAnEntityEvent()
	{
		let cooked = scope BehaviorClassSource();
		let why = scope String();
		Test.Assert(NativeBehaviorHarvest.Harvest(NativeBehaviorTypes.FindClass(cTarget), cooked, why), why);
		let product = scope BehaviorClass();
		product.From(cooked);

		let run = scope RunBase("native");
		let host = scope BehaviorRunHost();
		let scene = scope Scene("native");
		scene.SetRun(run);
		BehaviorScene.AddBehaviorSceneManagers(scene);
		scene.GetSystem<BehaviorSystem>().SetRunHost(host);
		let components = scene.GetSystem<BehaviorComponentManager>();

		let target = scene.CreateEntity("crate");
		let rock = scene.CreateEntity("rock");
		let behavior = new AttachedBehavior();
		behavior.BehaviorClass.SetDirect(product);
		behavior.SetOverride(ScriptPropertyNames.HashOf("toughness"), .Float(5.0));
		components.Add(target).Behaviors.Add(behavior);

		scene.Start();
		scene.Update(1.0f / 60.0f);
		run.Events.Publish(StringHash("Hit"), ScriptPayloads.Of(rock));
		run.Events.Drain();
		scene.Update(1.0f / 60.0f);

		let instance = components.Get(target).Behaviors[0].Instance;
		Test.Assert(instance != null);
		Test.Assert(host.Scripts.Runtime == null); // no script runtime was made for it
		let object = (instance as NativeBehaviorObject).Object as NativeCookTarget;
		Test.Assert(Math.Abs(object.Toughness - 5.0f) < 0.0001f); // the override, over the default
		Test.Assert(object.Hits == 1);
		Test.Assert(object.LastBy == "rock");
		Test.Assert(!components.Get(target).Behaviors[0].Faulted);
		scene.Stop();
	}

	/// A scene that is not running (an editor page not simulating) never drains its behaviors'
	/// queue: an entity event posted then is heard by nothing and kept by nothing, and one queued
	/// before a stop does not reach the next run.
	[Test]
	public static void OnlyARunningScenesBehaviorsHearEntityEventsAndAStopDropsWhatWasQueued()
	{
		let cooked = scope BehaviorClassSource();
		let why = scope String();
		Test.Assert(NativeBehaviorHarvest.Harvest(NativeBehaviorTypes.FindClass(cTarget), cooked, why), why);
		let product = scope BehaviorClass();
		product.From(cooked);

		let run = scope RunBase("native");
		let host = scope BehaviorRunHost();
		let scene = scope Scene("native");
		scene.SetRun(run);
		BehaviorScene.AddBehaviorSceneManagers(scene);
		scene.GetSystem<BehaviorSystem>().SetRunHost(host);
		let components = scene.GetSystem<BehaviorComponentManager>();
		let target = scene.CreateEntity("target");
		let rock = scene.CreateEntity("rock");
		let behavior = new AttachedBehavior();
		behavior.BehaviorClass.SetDirect(product);
		components.Add(target).Behaviors.Add(behavior);
		var by = EntityEventArg.FromEntity(rock);
		void Hit() => scene.PostEntityEvent(.(target, "Hit", .(&by, 1)));
		int32 Hits() => ((components.Get(target).Behaviors[0].Instance as NativeBehaviorObject).Object as NativeCookTarget).Hits;

		Hit(); // before the scene starts: nothing hears it, nothing keeps it
		scene.Start();
		scene.SetSimulationEnabled(true);
		scene.Update(1.0f / 60.0f);
		Test.Assert(Hits() == 0);

		Hit(); // running: heard at the next update
		scene.Update(1.0f / 60.0f);
		Test.Assert(Hits() == 1);

		Hit(); // queued, then the scene stops before it is drained
		scene.Stop();
		scene.Start();
		scene.Update(1.0f / 60.0f);
		Test.Assert(Hits() == 0); // a new object, which heard nothing
		scene.Stop();
	}

	/// File > New's Native Behavior names the built-in class of the asset's own name, and leaves the
	/// class to set when none has it.
	[Test]
	public static void TheNativeBehaviorCreatorNamesTheClassOfTheAssetsName()
	{
		ScriptPipeline.RegisterAll(); // the asset types an editor registers as it starts
		let dir = PathJoin(System.IO.Directory.GetCurrentDirectory(.. scope .()), "scratch_native_behavior_creator", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;

		let named = ScriptCreators.CreateNative(AssetCreationContext(null, project.SourceDb.RootGroup, null, "NativeCookTarget"));
		Test.Assert(named != null);
		Test.Assert(named.Name == "NativeCookTarget");
		let read = named.ReadObject();
		defer delete read;
		Test.Assert(read != null, scope String(named.TypeName));
		Test.Assert((read as NativeBehaviorAsset).ClassName == cTarget);

		let unnamed = ScriptCreators.CreateNative(AssetCreationContext(null, project.SourceDb.RootGroup, null, "Nowhere"));
		Test.Assert(unnamed != null);
		let other = unnamed.ReadObject();
		defer delete other;
		Test.Assert(other != null);
		Test.Assert((other as NativeBehaviorAsset).ClassName.IsEmpty); // the asset's field to set
		Test.Assert(ScriptCreators.NativeClassNamed("Nowhere") == null);
	}

	/// A behavior class is cooked from a script's asset and from a native behavior's: the reference
	/// picker offers both, and the project's run behavior takes a Native Behavior asset, through
	/// project_settings_set as through Project Settings.
	[Test]
	public static void TheRunBehaviorTakesANativeBehaviorsAsset()
	{
		ScriptPipeline.RegisterAll();
		let builders = scope BuilderRegistry();
		builders.Register(new ScriptClassAssetBuilder());
		builders.Register(new NativeBehaviorAssetBuilder());
		let assets = scope System.Collections.List<Type>();
		SceneReference.SourceAssetTypesFor(builders, typeof(BehaviorClass), assets);
		Test.Assert(assets.Contains(typeof(ScriptClassAsset)) && assets.Contains(typeof(NativeBehaviorAsset)));

		let dir = PathJoin(System.IO.Directory.GetCurrentDirectory(.. scope .()), "scratch_native_run_behavior", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let session = scope ProjectSession();
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project; // after the server, which is made below it
		session.Project = project;
		let native = ScriptCreators.CreateNative(AssetCreationContext(null, project.SourceDb.RootGroup, null, "NativeCookTarget"));
		let other = project.SourceDb.RootGroup.CreateInstance("Odd", typeof(NativeBehaviorAsset).GetFullName(.. scope .()));
		Test.Assert((native != null) && (other != null));

		let server = scope McpServer();
		ProjectInfoTool.Register(server, session, builders);
		let arguments = JsonValue.MakeObject();
		arguments.Set("runBehaviorId", JsonValue.MakeString(native.Id.ToString(.. scope .())));
		let result = scope String();
		Test.Assert(Call(server, "project_settings_set", arguments, result), result);
		Test.Assert(project.Settings.RunBehaviorId == native.Id);

		// What is no behavior's asset is refused, the refusal naming every type the setting takes.
		let scene = project.SourceDb.RootGroup.CreateInstance("Level", "Sedulous.Scene.Resource.SceneDocument");
		let refused = JsonValue.MakeObject();
		refused.Set("runBehaviorId", JsonValue.MakeString(scene.Id.ToString(.. scope .())));
		Test.Assert(!Call(server, "project_settings_set", refused, result..Clear()));
		Test.Assert(result.Contains("ScriptClassAsset") && result.Contains("NativeBehaviorAsset"), result);
	}

	/// A tools/call through the real JSON-RPC path; the tool's text into `outText`, true when it
	/// succeeded. The arguments are consumed.
	static bool Call(McpServer server, StringView tool, JsonValue arguments, String outText)
	{
		let parameters = JsonValue.MakeObject();
		parameters.Set("name", JsonValue.MakeString(tool));
		parameters.Set("arguments", arguments);
		let request = JsonValue.MakeObject();
		defer delete request;
		request.Set("jsonrpc", JsonValue.MakeString("2.0"));
		request.Set("id", JsonValue.MakeNumber(1));
		request.Set("method", JsonValue.MakeString("tools/call"));
		request.Set("params", parameters);
		let line = scope String();
		Test.Assert(server.HandleLine(request.ToString(.. scope String()), line) == .Answered);
		let response = JsonValue.Parse(line);
		defer delete response;
		let answer = response.Get("result");
		outText.Set(answer.Get("content").At(0).Get("text").AsString());
		return !answer.Get("isError").AsBool();
	}
}
