using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Scene;
using Sedulous.GUI;
using Sedulous.Render;
using Sedulous.Editor.Core;
using Sedulous.Editor.Scene;
using Sedulous.Editor.Mcp;

namespace Navigation.Tests;

/// What the navigation plugin's Editor part adds to the scene editor, and the counterpart that
/// takes each back as the plugin unloads: the zone's gizmo, the inspector's Bake Navigation, the
/// Navigation preferences and the navigation_bake tool.
class NavigationEditorTests
{
	/// A page that IS a scene page to the rest of the editor: a headless scene and its edit
	/// context, the simulate state as a flag. No UI, no viewport.
	class HeadlessScenePage : EditorPage, ISceneEditorPage
	{
		private String mTitle = new .() ~ delete _;
		private Sedulous.Scene.Scene mScene = new .("headless") ~ delete _;
		private SceneEditContext mEdit ~ delete _;
		private bool mSimulating = false;

		public this(StringView title, Guid asset)
		{
			mTitle.Set(title);
			InstanceId = asset;
			mEdit = new .(mScene, Commands);
		}

		public override StringView Title => mTitle;
		public override Result<void, ErrorCode> Save() => .Ok;
		public SceneEditContext EditContext => mEdit;
		public void StartSimulation() { mSimulating = true; }
		public void StopSimulation() { mSimulating = false; }
		public void PauseSimulation(bool paused) {}
		public bool IsSimulating => mSimulating;
		public bool IsPaused => false;
		public Sedulous.Editor.ViewportTools.ViewportToolManager ViewportTools => null;
		public GizmoController Gizmos => null;
		public bool CameraOwnsInput => false;
		// A viewport is pretended when HasViewport: the camera is real, the capture advances
		// when the test says the frame rendered (CompleteCapture, FailCapture).
		public bool HasViewport = false;
		public Sedulous.Editor.Camera.EditorCamera Camera = new .() ~ delete _;
		public ViewportCapture Capture = new .() ~ delete _;
		public int CaptureRequests = 0;
		public Sedulous.Editor.Camera.EditorCamera ViewportCamera => HasViewport ? Camera : null;
		/// Records what was framed; the real page measures and moves the camera.
		public List<Guid> Framed = new .() ~ delete _;
		public bool FramedEased = true;
		public bool FrameEntities(Span<Guid> entities, bool ease)
		{
			Framed.Clear();
			Framed.AddRange(entities);
			FramedEased = ease;
			return HasViewport && !entities.IsEmpty;
		}
		public Result<void, ErrorCode> RequestProjectThumbnail() => .Err(.NotSupported);
		public Result<void, ErrorCode> RequestViewportCapture(StringView path)
		{
			if (!HasViewport)
				return .Err(.NotSupported);
			Capture.State = .Pending;
			Capture.Path.Set(path);
			CaptureRequests++;
			return .Ok;
		}
		public ViewportCapture LastViewportCapture => Capture;
		public void CompleteCapture(uint32 width, uint32 height)
		{
			Capture.State = .Written;
			Capture.Width = width;
			Capture.Height = height;
		}
		public void FailCapture() { Capture.State = .Failed; }
		// A playtest of the pretended viewport: the test moves its clock (AdvanceRun).
		public Sedulous.Input.ScriptedInputSource Scripted ~ delete _;
		public double ScriptedTime = 0;
		public bool RunEnded = false;
		public bool BeginScriptedInput(Sedulous.Input.ScriptedInputSource source)
		{
			if (!HasViewport)
			{
				delete source;
				return false;
			}
			delete Scripted;
			Scripted = source;
			ScriptedTime = 0;
			RunEnded = false;
			return true;
		}
		public void EndScriptedInput() { RunEnded = true; }
		public double ScriptedInputTime => (Scripted != null) ? ScriptedTime : -1.0;
		public Float2 ViewportPixels => .(800.0f, 600.0f);
		public void AdvanceRun(double to)
		{
			ScriptedTime = to;
			Scripted.Advance(to);
		}
		public bool MarkersShown => true;
		public void SetMarkersShown(bool shown) {}
		public bool AnimationPanelShown => false;
		public void SetAnimationPanelShown(bool shown) {}
		public bool SequencePanelShown => false;
		public void SetSequencePanelShown(bool shown) {}
		public void EditSequence(Guid sequence, Guid owner) {}
		public bool PreviewSequence(Guid sequence, Span<String> parts, Span<Guid> entities, float time, String outError) => true;
		public void EditAnimationClip(Guid clip, Guid entity) {}
		public void CreatePrefabFromEntity(Guid entity) {}
		public void PickAndSpawnPrefab(Guid parent) {}
		public void ApplyInstanceToPrefab(Guid root) {}
		public void RevertInstance(Guid root) {}
	}

	/// A tools/call's answer: the payload when it succeeded, OWNED, or the error text.
	class Answer
	{
		public bool Ok;
		public JsonValue Payload ~ delete _;
		public String Error = new .() ~ delete _;
	}

	private static Answer Call(McpServer server, StringView tool, StringView argumentsJson)
	{
		let line = scope String();
		line.AppendF("{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{{\"name\":\"{}\",\"arguments\":{}}}}}", tool, argumentsJson);
		let reply = scope String();
		Test.Assert(server.HandleLine(line, reply) == .Answered);
		let response = JsonValue.Parse(reply);
		defer delete response;
		let result = response.Get("result");
		let answer = new Answer();
		answer.Ok = !result.Get("isError").AsBool();
		let text = result.Get("content").At(0).Get("text").AsString();
		if (answer.Ok)
			answer.Payload = JsonValue.Parse(text);
		else
			answer.Error.Set(text);
		return answer;
	}

	/// The zone's extents box, shown when the zone is selected; a scene page asks the providers
	/// for it, and a page opened after the plugin unloads draws none.
	[Test]
	public static void TheZonesGizmoDrawsItsBoxWhenSelectedAndGoesWithThePlugin()
	{
		GizmoRendererProviders.Unregister(=> NavigationEditorTools.AddGizmos);
		let providers = GizmoRendererProviders.Count;
		GizmoRendererProviders.Register(=> NavigationEditorTools.AddGizmos);
		Test.Assert(GizmoRendererProviders.Count == providers + 1);

		let registry = scope GizmoRendererRegistry();
		GizmoRendererProviders.AddTo(registry);
		let renderer = registry.Find(typeof(NavMeshZoneComponent));
		Test.Assert((renderer != null) && !renderer.DrawWhenUnselected);

		let scene = scope Sedulous.Scene.Scene();
		let zones = scene.AddSystem<NavMeshZoneComponentManager>();
		let e = scene.CreateEntity("Zone");
		zones.Add(e).Extents = .(2, 1, 3);
		let dd = scope DebugDraw();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;
		registry.DrawEntity(e, false, ctx);
		Test.Assert(!dd.HasAnyDraws, "not unselected");
		registry.DrawEntity(e, true, ctx);
		Test.Assert(dd.LineVertices.Length == 24, "the box's twelve edges");

		GizmoRendererProviders.Unregister(=> NavigationEditorTools.AddGizmos);
		Test.Assert(GizmoRendererProviders.Count == providers);
		let after = scope GizmoRendererRegistry();
		GizmoRendererProviders.AddTo(after);
		Test.Assert(after.Find(typeof(NavMeshZoneComponent)) == null);
	}

	/// The extras the inspector's section shows, as labels, and the actions to press.
	class GatheredExtras : InspectorExtras
	{
		private SceneEditContext mEdit;
		private EditorContext mContext;
		public List<String> Labels = new .() ~ DeleteContainerAndItems!(_);
		public List<delegate void()> Actions = new .() ~ DeleteContainerAndItems!(_);

		public this(SceneEditContext edit, EditorContext context)
		{
			mEdit = edit;
			mContext = context;
		}

		public override SceneEditContext Edit => mEdit;
		public override EditorContext Context => mContext;
		public override Span<Guid> Entities => .();
		public override void AddNotice(StringView name, delegate void(String outMessage) message) { delete message; }
		public override void AddAction(StringView name, StringView label, StringView description, delegate void() run)
		{
			Labels.Add(new .(label));
			Actions.Add(run);
		}
		public override void AddSection(IPropertySource source, delegate void() refresh)
		{
			delete source;
			delete refresh;
		}
	}

	/// A zone's section has a Bake Navigation action that says what it needs; it goes with the
	/// plugin.
	[Test]
	public static void AZoneHasABakeActionThatSaysWhatItNeedsAndItGoesWithThePlugin()
	{
		NavigationEditorTools.RemoveInspectorExtras();
		NavigationEditorTools.RegisterInspectorExtras();
		let context = scope EditorContext();
		let said = scope String();
		context.OnNotice = new [&] (kind, message) => { said.Set(message); };
		let scene = scope Sedulous.Scene.Scene();
		let commands = scope EditorCommandStack();
		let edit = scope SceneEditContext(scene, commands);
		let extras = scope GatheredExtras(edit, context);
		InspectorExtrasRegistry.ForEach(typeof(NavMeshZoneComponent), scope (provider) => provider(extras));
		Test.Assert((extras.Labels.Count == 1) && (extras.Labels[0] == "Bake Navigation"));
		extras.Actions[0]();
		Test.Assert(said == "No project is open.");

		NavigationEditorTools.RemoveInspectorExtras();
		int left = 0;
		InspectorExtrasRegistry.ForEach(typeof(NavMeshZoneComponent), scope [&] (provider) => { left++; });
		Test.Assert(left == 0);
	}

	/// The preference section registers by name: left out, the user's saved section stays kept and
	/// the preference reads as its default.
	[Test]
	public static void ThePreferenceSectionIsRegistered()
	{
		let registry = scope Sedulous.Core.Serialization.SerializableRegistry();
		NavigationEditorSerializables.RegisterAll(registry);
		Test.Assert(registry.IsRegistered(NavigationEditorSettings.TypeId));
		Test.Assert(registry.Count == 1, "the plugin's other parts' types are theirs to register");
	}

	/// The Navigation preferences tab comes with the plugin and goes with it, and the parallel
	/// bake reads the user's store when there is one.
	[Test]
	public static void ThePreferencesComeAndGoWithThePlugin()
	{
		let context = scope EditorContext();
		NavigationEditorPreferences.Register(context);
		int found = 0;
		for (let contribution in context.EditorSettingsContributions)
			if (contribution.Category == "Navigation")
				found++;
		Test.Assert(found == 1);
		Test.Assert(NavigationEditorPreferences.ParallelBakeEnabled(context), "the default with no store");

		NavigationEditorPreferences.Unregister(context);
		for (let contribution in context.EditorSettingsContributions)
			Test.Assert(contribution.Category != "Navigation");
	}

	/// navigation_bake, the plugin's tool: the inspector's Bake Navigation for an agent. It bakes a page's zone
	/// into its asset and says why not: no project, no asset assigned, an entity that is no
	/// zone, a page that simulates.
	[Test]
	public static void NavigationBakeBakesAPagesZoneIntoItsAssetAndSaysWhyNot()
	{
		Navigation.NavigationPipeline.RegisterAll();
		let dir = "scratch_navigation_bake_project";
		Sedulous.Core.IO.RemoveDirectoryRecursive(dir);
		defer Sedulous.Core.IO.RemoveDirectoryRecursive(dir);
		Test.Assert(Sedulous.Editor.Project.EditorProject.Create(dir, "P") case .Ok);
		let project = Sedulous.Editor.Project.EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;

		let context = scope EditorContext();
		let server = scope McpServer();
		// Registered as the plugin's MCP services register it into a server they serve.
		let registered = scope List<String>();
		defer { ClearAndDeleteItems!(registered); }
		NavigationEditorTools.RegisterBakeTool(scope PluginToolTarget(server, null, registered), context);
		Test.Assert(server.HasTool("navigation_bake") && (registered.Count == 1));
		server.Paths.AddFolder(GetCurrentDirectory(.. scope .())); // the test's scratch folder, as a host allows its own
		var rng = Random(77);
		let page = new HeadlessScenePage("Block", Guid.Generate(ref rng));
		context.AdoptPage(page);
		context.SetActivePage(page);
		let edit = page.EditContext;
		let scene = edit.Scene;
		Navigation.NavigationScene.AddNavigationSceneManagers(scene);
		scene.AddSystem<Sedulous.Engine.Physics.RigidBodyComponentManager>();

		// A static ground slab and a zone over it.
		let groundId = edit.CreateEntity("Ground");
		let ground = edit.Resolve(groundId);
		scene.SetLocalPosition(ground, .(0, -0.5f, 0));
		let body = scene.GetSystem<Sedulous.Engine.Physics.RigidBodyComponentManager>().Add(ground);
		body.Motion = .Static;
		body.HalfExtents = .(10, 0.5f, 10);
		let zoneId = edit.CreateEntity("Zone");
		let zone = scene.GetSystem<Navigation.NavMeshZoneComponentManager>().Add(edit.Resolve(zoneId));
		zone.Extents = .(15, 10, 15);

		// No project: refused.
		{
			let bake = Call(server, "navigation_bake", "{}");
			defer delete bake;
			Test.Assert(!bake.Ok);
		}
		context.SetProject(project);
		defer context.SetProject(null);

		// A zone with no asset: refused, saying what to do.
		{
			let bake = Call(server, "navigation_bake", "{}");
			defer delete bake;
			Test.Assert(!bake.Ok);
			Test.Assert(bake.Error.Contains("Navigation Zone asset"), bake.Error);
		}
		// An entity that is not a zone: refused.
		{
			let bake = Call(server, "navigation_bake", "{\"entity\":\"Ground\"}");
			defer delete bake;
			Test.Assert(!bake.Ok);
			Test.Assert(bake.Error.Contains("has no navigation zone component"), bake.Error);
		}

		// With the asset: baked, the scene's only zone found without naming it.
		let asset = project.SourceDb.RootGroup.CreateInstance("BlockZone", "Navigation.NavigationZoneAsset");
		Test.Assert(asset != null);
		zone.Zone.SetId(asset.Id);
		{
			let bake = Call(server, "navigation_bake", "{}");
			defer delete bake;
			Test.Assert(bake.Ok, bake.Error);
			Test.Assert(bake.Payload.Get("baked").AsBool(), scope String(bake.Payload.Get("message").AsString()));
			Test.Assert(bake.Payload.Get("triangles").AsInt() == 12); // the slab's box
			Test.Assert(bake.Payload.Get("asset").AsString() == asset.Id.ToString(.. scope .()));
			Test.Assert(bake.Payload.Get("entity").AsString() == zoneId.ToString(.. scope .()));
		}
		{
			let object = asset.ReadObject();
			defer delete object;
			let stored = object as Navigation.NavigationZoneAsset;
			Test.Assert(stored != null);
			Test.Assert(Navigation.NavigationZoneStorage.EnsureNavMeshLoaded(asset, stored) case .Ok);
			Test.Assert(!stored.NavMeshBlob.IsEmpty);
		}

		// Not while the page simulates.
		page.StartSimulation();
		{
			let bake = Call(server, "navigation_bake", "{\"entity\":\"Zone\"}");
			defer delete bake;
			Test.Assert(!bake.Ok);
			Test.Assert(bake.Error.Contains("is simulating"), bake.Error);
		}
		page.StopSimulation();
	}
}
