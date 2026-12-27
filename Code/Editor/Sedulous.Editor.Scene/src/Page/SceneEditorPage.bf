using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.IO;
using Sedulous.Profiler; // the update's scopes
using Sedulous.Content;
using Sedulous.Run;
using Sedulous.Shell;
using Sedulous.Graphics;
using Sedulous.Runtime.Client;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Engine.Scene;
using Sedulous.Render;
using Sedulous.Engine.Render;
using Sedulous.GUI;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Editor.App;
using Sedulous.Editor.Camera;
using Sedulous.Editor.ViewportTools;
using Sedulous.Editor.PropertyAnimation; // the animation panel under the viewport
using Sedulous.PropertyAnimation.Pipeline; // PropertyAnimationCreators (the panel's New)
using Sedulous.Engine.Animation; // PropertyAnimatorComponent (a new clip given to it)
using Sedulous.Editor.Sequence; // the sequence panel beside the animation panel
using Sedulous.Sequence.Pipeline; // SequenceCreators (the sequence panel's New)
using Sedulous.Engine.Sequence; // SequenceComponent (Edit Sequence fills the panel's cast from it)

namespace Sedulous.Editor.Scene;

// SceneEditorPage: the scene (and prefab) document editor, on the GUI from markup
// (Data/Editor/Scene.xml). Each page owns its own live
// scene, in its own scene manager (several pages are open at once; everything scene scoped is per
// page), and is made of parts: its viewport (the renderer drawing the scene into it, the camera,
// picking, the capture), its overlays, Simulate, the prefab flows and the view state kept per scene,
// each a class of its own. The page holds them together: it loads the scene, edits it through its
// edit context and its tools, saves it, follows a change made elsewhere, and says on the page when
// the scene did not load (and then refuses to save over it). Its bar (SceneBar: Save, Undo, Redo
// and the editing controls) acts on this page; its hierarchy is the scene's tree in its left pane, its inspector
// the selection's components in its right.

/// What a page asks of the editor. Borrowed but the markup loader, the services' own.
class SceneEditorPageServices
{
	public IApplicationHost Host = null;
	/// What draws its viewport (null: none, a test).
	public GuiHost Gui = null;
	/// The page's markup by its path under the data root: a node with one reference, the caller's.
	public delegate Node(StringView path) LoadMarkup ~ delete _;
	/// The asset picker and the rest an asset slot asks (null: no picking, a test).
	public ResourceRefServices Refs = null;
	/// The type icons the hierarchy and the inspector show by (null: none).
	public EditorIcons Icons = null;
	/// Opens the picker for a request (the inspector's Add Component); OWNERSHIP of the request
	/// transfers. Null: no picking, a test.
	public delegate void(PickerRequest request) Pick ~ delete _;
	/// Opens Create Asset (a title, a suggested name, a group to start; null: the top), told the
	/// group and the name chosen (the animation panel's New Clip); OWNERSHIP of `create` transfers.
	/// Null: none, a test.
	public delegate void(StringView title, StringView suggested, Group group, delegate void(Group group, StringView name) create) CreateAsset ~ delete _;
	/// The live runs, which the page's run joins so the subsystems keeping per run state (the
	/// GUI's screens, audio) hear it. Null: none, a test.
	public RunRegistry Runs = null;
}

class SceneEditorPage : UIEditorPage, ISceneEditorPage
{
	public const String cPath = "Editor/Scene.xml";

	private EditorContext mContext;
	private SceneEditorPageServices mServices ~ delete _;
	/// The context's (registry and tick).
	private SceneSubsystem mScenes = null;
	/// The page's run and its Simulate. Declared before the scene group so it is destroyed after
	/// it (fields go in reverse order): the run outlives the scenes, whose destruction may tear its
	/// script host down.
	private SceneSimulation mSimulation = new .("Scene") ~ delete _;
	/// This page's own scene group, in the page's run.
	private SceneManager mSceneManager = new .() ~ delete _;
	private String mTitle = new .() ~ delete _;
	/// The scene manager's.
	private Sedulous.Scene.Scene mScene = null;
	private bool mLoadFailed = false;
	private bool mIsPrefab = false;
	/// Every edit, as this page's commands.
	private SceneEditContext mEditContext = null;
	private SceneViewport mViewport ~ delete _;
	private SceneOverlays mOverlays = new .() ~ delete _;
	private PrefabFlows mPrefabs = null ~ delete _;
	private SceneHierarchyView mHierarchy = null;
	private SceneInspectorView mInspector = null;
	/// An entity slot's pick, made the first time.
	private EntityPickerWindow mEntityPicker = null;
	/// Under the viewport (null: no markup); a clip of its own, never the scene's history.
	private PropertyAnimationPanel mAnimation = null;
	/// Held: out of the splitter while hidden, nothing else holds it.
	private Node mAnimationPane = null;
	private bool mAnimationShown = false;
	/// Takes a clip's open into the panel while the page is on screen; 0: none.
	private uint64 mOpenClipInterceptor = 0;
	/// Under the viewport beside the animation panel (null: no markup); a sequence of its own, never
	/// the scene's history.
	private SequencePanel mSequence = null;
	/// Held: out of the splitter while hidden, nothing else holds it.
	private Node mSequencePane = null;
	private bool mSequenceShown = false;
	/// Takes a sequence's open into the panel while the page is on screen; 0: none.
	private uint64 mOpenSequenceInterceptor = 0;
	/// After mEditContext (the tools borrow it), so deleted first.
	/// What the tools and their panels were made with.
	private ViewportToolHostContext mToolHost = .();
	private ViewportToolManager mViewportTools = new .() ~ delete _;
	/// The manager's default tool.
	private SelectTransformTool mSelectTool = null;
	private GizmoRendererRegistry mComponentGizmos = new .() ~ delete _;
	/// The component gizmos this page draws: the built-in ones and every provider's.
	public GizmoRendererRegistry ComponentGizmos => mComponentGizmos;
	/// The viewport's post show flags and debug view (not saved).
	private ViewPostOverride mPostOverride = .();
	/// The project's quality level the viewport previews; nil: the editor's own (not saved).
	private Guid mQualityLevel = .();
	private ViewDebugView mDebugView = new .() ~ delete _;
	/// One reference, the page's.
	private Node mContent = null;
	private SceneBar mBar = null ~ delete _;
	// Over the viewport.
	private SceneHud mHud = null ~ delete _;
	/// The HUD's bottom end: what a camera sees.
	private SceneCameraPreview mCameraPreview = null ~ delete _;
	// The viewport tools on the bar, the active one's panel.
	private SceneTools mTools = null ~ delete _;
	private MessageBox mConfirm = null;
	// The launcher's picture of the project: the default scene's view, taken once it settled when
	// there is none yet, and on every save of it.
	private bool mThumbnailChecked = false;
	private float mThumbnailWait = 0.0f;
	// A scene with no saved view is shown whole once its content has loaded (its bounds known),
	// unless the camera was moved meanwhile: where it opened, to tell.
	private bool mFrameWholePending = false;
	private Float3 mOpenedEye = .Zero;
	private float mOpenedYaw = 0.0f;
	private float mOpenedPitch = 0.0f;

	/// Takes `services`; `context` borrowed.
	public this(EditorContext context, SceneEditorPageServices services, Instance instance)
	{
		mContext = context;
		mServices = services;
		mTitle.Set(instance.Name);
		// The id now, before the view state is read: the per scene prefs are keyed by it.
		InstanceId = instance.Id;
		mIsPrefab = AssetTypeNames.Matches(instance.TypeName, "PrefabDocument");
		Build(instance);
	}

	public ~this()
	{
		// The tools borrow the edit context, the flows, the hierarchy and the inspector too: they go
		// first.
		DeleteAndNullify!(mAnimation); // what its preview posed goes back while the scene is here
		DeleteAndNullify!(mSequence);
		DeleteAndNullify!(mEntityPicker);
		DeleteAndNullify!(mInspector);
		DeleteAndNullify!(mHierarchy);
		DeleteAndNullify!(mPrefabs);
		DeleteAndNullify!(mViewportTools);
		delete mEditContext;
		if (mConfirm != null)
			mConfirm.ReleaseRef();
		if (mAnimationPane != null)
			mAnimationPane.ReleaseRef();
		if (mSequencePane != null)
			mSequencePane.ReleaseRef();
		if (mContent != null)
			mContent.ReleaseRef();
	}

	// === UIEditorPage ===
	public override Node Content => mContent;
	public override StringView Title => mTitle;

	// === ISceneEditorPage ===
	public SceneEditContext EditContext => mEditContext;
	public bool IsSimulating => mSimulation.IsRunning;
	public bool IsPaused => mSimulation.IsPaused;
	public GizmoController Gizmos => (mSelectTool != null) ? mSelectTool.Gizmos : null;
	public bool CameraOwnsInput => mViewport.CameraOwnsInput;
	public bool MarkersShown => mOverlays.Settings.ShowMarkers;
	/// The property animation panel under the viewport: a clip of its own, never the
	/// scene's history or its unsaved mark.
	public bool AnimationPanelShown => mAnimationShown;
	public PropertyAnimationPanel AnimationPanel => mAnimation;
	/// The sequence panel under the viewport: a sequence of its own, never the scene's history or its
	/// unsaved mark. Selecting an entity never opens it: its toggle, the Scene menu or a sequence
	/// component's Edit Sequence does.
	public bool SequencePanelShown => mSequenceShown;
	public SequencePanel SequencePanelView => mSequence;
	public EditorCamera ViewportCamera => mViewport.Camera;
	public ViewportCapture LastViewportCapture => mViewport.LastCapture;
	public Result<void, ErrorCode> RequestViewportCapture(StringView path) => mViewport.RequestCapture(path, false);
	public bool BeginScriptedInput(Sedulous.Input.ScriptedInputSource source)
	{
		mViewport.BeginScripted(source);
		return true;
	}
	public void EndScriptedInput() { mViewport.EndScripted(); }
	public double ScriptedInputTime => mViewport.ScriptedTime;
	public Float2 ViewportPixels => .((float)mViewport.View.RenderWidth, (float)mViewport.View.RenderHeight);
	public void CreatePrefabFromEntity(Guid entity) { if (mPrefabs != null) mPrefabs.CreateFromEntity(entity); }
	public void PickAndSpawnPrefab(Guid parent) { if (mPrefabs != null) mPrefabs.PickAndSpawn(parent); }
	public void ApplyInstanceToPrefab(Guid root) { if (mPrefabs != null) mPrefabs.Apply(root); }
	public void RevertInstance(Guid root) { if (mPrefabs != null) mPrefabs.Revert(root); }

	// === For tests ===
	public Sedulous.Scene.Scene ScenePtr => mScene;
	/// Whether the scene failed to load (and what the page says).
	public bool LoadFailed => mLoadFailed;
	public bool IsPrefab => mIsPrefab;
	public SceneOverlays Overlays => mOverlays;
	public SceneViewport Viewport => mViewport;
	public SceneHierarchyView Hierarchy => mHierarchy;
	/// Its bar: the editing controls bound to the page's actions.
	public SceneBar Bar => mBar;
	/// Its HUD over the viewport.
	public SceneHud Hud => mHud;
	/// Its camera preview at the HUD's bottom end.
	public SceneCameraPreview CameraPreview => mCameraPreview;
	/// Its viewport tools on the bar, and the active one's panel.
	public SceneTools ToolsView => mTools;
	public ViewportToolManager ViewportTools => mViewportTools;
	public SceneInspectorView Inspector => mInspector;
	public EntityPickerWindow EntityPicker => mEntityPicker;
	public MessageBox OpenConfirm => ((mConfirm != null) && mConfirm.IsOpen) ? mConfirm : null;

	private void Build(Instance instance)
	{
		let context = mContext;
		let host = mServices.Host;
		var view = SceneViewportServices();
		if (host != null)
		{
			mScenes = host.Subsystems.GetSubsystem<SceneSubsystem>();
			view.Render = host.Subsystems.GetSubsystem<RenderSubsystem>();
			view.GameGui = host.Subsystems.GetSubsystem<Sedulous.Engine.GUI.GuiSubsystem>();
		}
		mViewport = new SceneViewport(view);

		// The page's run: its scenes belong to it, and the runs it joins tell the subsystems that
		// keep per run state (the GUI's screens, audio) when a Simulate starts and stops.
		let run = mSimulation.Run;
		run.SetName(mTitle);
		if (mServices.Runs != null)
			mServices.Runs.Add(run); // it leaves the registry as it is destroyed, with the page
		if (host != null)
		{
			if (let scripts = host.Subsystems.GetSubsystem<Sedulous.Engine.Behavior.BehaviorSubsystem>())
				scripts.ConfigureHost(run.Scripts); // the surface and services, before its first runtime
		}

		// Its own live scene in its own scene manager, registered with the subsystem so it ticks.
		if (mScenes != null)
		{
			mScenes.RegisterManager(mSceneManager);
			// The run is set before the scene is made, so systems binding as it is assembled see
			// it and its bus (its behaviours bind to the run's script host); OnUpdate drains the
			// run's bus once a frame.
			mSceneManager.SetSceneRun(run);
			mScene = mSceneManager.CreateScene(instance.Name);
			mScene.SetSimulationEnabled(false); // edit mode is frozen; Simulate unfreezes it
			let loaded = SceneLoading.LoadEditorScene(context, instance, mScene);
			if (loaded case .Ok)
				GlobalLog(.Information, "Editor: opened scene '{}'", mTitle);
			else if (loaded case .Err(.NotFound))
				GlobalLog(.Information, "Editor: new scene '{}' (no scene stream yet)", mTitle);
			else
			{
				GlobalLog(.Error, "Editor: scene '{}' failed to load", mTitle);
				mLoadFailed = true;
			}
		}

		if (mScene != null)
		{
			mEditContext = new SceneEditContext(mScene, Commands);
			mEditContext.SetResources(context.Resources);
			// A settings edit that lands in a profile (the block's source is a profile) is written
			// to the profile's asset by the save flow, like any live asset edit.
			let profileEdit = mEditContext;
			let owner = Commands; // the profile's write goes with this page's save
			mEditContext.OnSettingsProfileEdited = new [=context, =profileEdit, =owner](type, profile) =>
				{
					if (let system = profileEdit.FindSystemBySettingsType(type))
						SettingsProfiles.QueueEdit(context, owner, system, profile);
				};
			mEditContext.SetPrefabResolver(SceneLoading.ProjectPrefabResolver(context));
			BuildTools(context);
			BuiltinGizmoRenderers.Register(mComponentGizmos);
			GizmoRendererProviders.AddTo(mComponentGizmos); // a plugin's components' gizmos

			let flows = new PrefabFlowServices();
			flows.Context = context;
			flows.Edit = mEditContext;
			flows.Scenes = mScenes;
			flows.PageAsset = new [=this]() => InstanceId;
			flows.Confirm = new [=this](title, text, verb, yes) => { Confirm(title, text, verb, yes); };
			flows.Later = new [=this](work) => { Later(work); };
			if ((mServices.Refs != null) && (mServices.Refs.Pick != null))
			{
				let refs = mServices.Refs;
				flows.PickAsset = new [=refs](types, chosen) => { refs.Pick(types, .(), chosen); };
			}
			mPrefabs = new PrefabFlows(flows);
		}

		// The page from its markup: the bar over the hierarchy, the viewport and the inspector.
		mContent = (mServices.LoadMarkup != null) ? mServices.LoadMarkup(cPath) : null;
		if (mContent == null)
			mContent = new Panel(); // no markup: still a page, with its viewport
		let viewportPane = Find<Node>("scene-viewport");
		((viewportPane != null) ? viewportPane : mContent).AddChildAt(mViewport.View, 0);
		mViewport.HostIn(mServices.Gui);
		if (mEditContext != null)
		{
			// The HUD over the viewport: the chips, the stats and the view gizmo, the tool's status.
			let hud = new SceneHudServices();
			hud.Context = context;
			hud.Edit = mEditContext;
			hud.Camera = mViewport.Camera;
			hud.Overlays = mOverlays;
			hud.Post = &mPostOverride;
			hud.DebugView = mDebugView;
			hud.Tools = mViewportTools;
			hud.SelectTool = mSelectTool;
			hud.Gizmos = new [=this] () => Gizmos;
			if (let renderer = mViewport.Renderer)
				hud.DebugResources = new [=renderer] (rows) => { renderer.GetDebugResources(rows); };
			if (mServices.Pick != null)
				hud.Pick = new [=this] (request) => { mServices.Pick(request); };
			hud.OverlaysChanged = new [=this] () => { SaveViewState(); };
			hud.QualityLevel = &mQualityLevel;
			hud.QualityLevels = new [=this] (outLevels) =>
				{
					if (let project = mContext.Project)
						project.QualityLevels(outLevels);
				};
			mHud = new SceneHud(hud, scope [=this] (id) => Find<Node>(id));
			// The camera preview at the HUD's bottom end: the selected or pinned camera's view.
			if (viewportPane != null)
			{
				var preview = SceneCameraPreviewServices();
				preview.Edit = mEditContext;
				preview.Icons = mServices.Icons;
				preview.Render = mViewport.Renderer;
				mCameraPreview = new SceneCameraPreview(preview, viewportPane);
				mCameraPreview.HostIn(mServices.Gui);
			}
			// The viewport tools on the bar, and the active one's panel over the view.
			let tools = new SceneToolsServices();
			tools.Context = context;
			tools.Page = this;
			tools.Tools = mViewportTools;
			tools.HostContext = mToolHost;
			tools.BarEnd = Find<Node>("scene-tools-end");
			tools.Pane = Find<Node>("scene-viewport");
			tools.Zone = Find<Node>("hud-top-start");
			tools.PlaceChanged = new [=this] () => { SaveViewState(); };
			mTools = new SceneTools(tools);
		}
		mBar = new SceneBar(context.Actions, this, scope [=this] (id) => Find<ButtonBase>(id), Find<Sedulous.GUI.Label>("scene-simulate-state"), new [=this] () => Gizmos);
		// A prefab is marked as one: the same page edits both.
		if (let kind = Find<UIWidget>("scene-kind"))
			kind.Displayed = mIsPrefab;
		// A scene that did not load says so where it would show, not only in the log.
		if (let state = Find<UIWidget>("scene-state"))
			state.Displayed = mLoadFailed || (mScene == null);
		if (mScene == null)
		{
			if (let text = Find<Sedulous.GUI.Label>("scene-state-text"))
				text.Text = "The editor has no scenes to show it in.";
		}

		// The hierarchy in its pane: the scene's tree, the page's selection.
		if (mEditContext != null)
		{
			if (let pane = Find<Node>("scene-hierarchy"))
			{
				let tree = new SceneHierarchyServices();
				tree.Context = context;
				tree.Page = this;
				tree.Icons = mServices.Icons;
				tree.SceneIcon.Set(mIsPrefab ? "Editor/Icons/Types/PrefabDocument.svg" : "Editor/Icons/Types/SceneDocument.svg");
				tree.SceneName = new [=this]() => mTitle;
				tree.Frame = new [=this](entity) => { var one = entity; FrameEntities(.(&one, 1), true); };
				tree.SpawnPrefab = new [=this](prefab, parent) => (mPrefabs != null) && mPrefabs.Spawn(prefab, parent);
				mHierarchy = new SceneHierarchyView(mEditContext, tree, pane);
			}
		}

		// The inspector in its pane: the selection's entities and components.
		if (mEditContext != null)
		{
			if (let pane = Find<Node>("scene-inspector"))
			{
				let inspector = new SceneInspectorServices();
				inspector.Context = context;
				inspector.Page = this;
				inspector.Icons = mServices.Icons;
				inspector.Refs = mServices.Refs;
				inspector.Resources = context.Resources;
				if (mServices.Pick != null)
					inspector.Pick = new [=this](request) => { mServices.Pick(request); };
				inspector.PickEntity = new [=this](request) => { PickEntity(request); };
				inspector.Simulating = new [=this]() => mSimulation.IsRunning;
				inspector.SceneSelected = new [=this]() => (mHierarchy != null) && mHierarchy.SceneSelected;
				inspector.SceneIcon.Set(mIsPrefab ? "Editor/Icons/Types/PrefabDocument.svg" : "Editor/Icons/Types/SceneDocument.svg");
				inspector.SceneName = new [=this]() => mTitle;
				mInspector = new SceneInspectorView(mEditContext, inspector, pane);
			}
		}

		BuildAnimationPanel(context);
		BuildSequencePanel(context);
		mOverlays.Settings = SceneViewState.LoadOverlays(context.ProjectEditorSettings, InstanceId, mOverlays.Settings);
		RestoreViewState();
	}

	private void BuildAnimationPanel(EditorContext context)
	{
		// Under the viewport, its pane out of the splitter until shown (a pane that goes gives its
		// share to the viewport).
		let pane = Find<Node>("scene-animation");
		if ((pane == null) || (mScene == null) || (mEditContext == null) || (mServices.LoadMarkup == null))
			return;
		let content = mServices.LoadMarkup(PropertyAnimationPanel.cMarkupPath);
		if (content == null)
			return;
		pane.AddChild(content);
		mAnimation = new PropertyAnimationPanel(context, mScene, content);
		content.ReleaseRef(); // the pane's and the panel's keep it
		mAnimation.SelectedEntity = new [=this] () => mEditContext.EntitySelection.IsEmpty ? Guid.Empty : mEditContext.EntitySelection.Primary;
		mAnimation.GuardUnsaved = new [=this] (proceed) => { AskAboutClip(proceed); };
		// Hidden: what it posed goes back, its clip stays open in it (unsaved or not) for next time.
		mAnimation.RequestClose = new [=this] () => { Later(new [=this] () => { SetAnimationPanelShown(false); }); };
		if ((mServices.Refs != null) && (mServices.Refs.Pick != null))
		{
			mAnimation.RequestOpenClip = new [=this] () =>
				{
					String[1] types = .("PropertyAnimationClipAsset");
					mServices.Refs.Pick(types, mAnimation.Document.ClipId, new [=this] (picked) =>
						{
							if (picked != .Empty)
								mAnimation.RequestEditClip(picked, .Empty);
						});
				};
		}
		// New: the clip named and placed in Create Asset (Animations and the entity's name to start),
		// then opened; an animator on the entity with no clip yet plays it.
		mAnimation.RequestNewClip = new [=this] () => { AskAboutClip(new [=this] () => { NewClip(); }); };
		// Pick: the page's entity picker, the bound entity lit.
		mAnimation.RequestPickEntity = new [=this] (current, chosen) =>
			{
				let request = new EntityPickRequest();
				request.Current = current;
				request.Chosen = chosen;
				PickEntity(request);
			};
		// A clip opened from the browser or a slot while this page is on screen: into the panel,
		// shown, bound to the selected entity (the old page's), not a page of its own.
		mOpenClipInterceptor = mContext.AddOpenAssetInterceptor(new [=this] (instance) =>
			{
				if (!AssetTypeNames.Matches(instance.TypeName, "PropertyAnimationClipAsset") || !IsOnScreen)
					return false;
				SetAnimationPanelShown(true);
				let selection = mEditContext.EntitySelection;
				mAnimation.RequestEditClip(instance.Id, selection.IsEmpty ? Guid.Empty : selection.Primary);
				return true;
			});
		mAnimationPane = pane;
		mAnimationPane.AddRef();
		pane.Parent.RemoveChild(pane); // hidden until shown
	}

	private void BuildSequencePanel(EditorContext context)
	{
		// Under the viewport beside the animation panel, its pane out of the splitter until shown.
		let pane = Find<Node>("scene-sequence");
		if ((pane == null) || (mScene == null) || (mEditContext == null) || (mServices.LoadMarkup == null))
			return;
		let content = mServices.LoadMarkup(SequencePanel.cMarkupPath);
		if (content == null)
			return;
		pane.AddChild(content);
		mSequence = new SequencePanel(context, mScene, content, mServices.Refs);
		content.ReleaseRef(); // the pane's and the panel's keep it
		mSequence.SelectedEntity = new [=this] () => mEditContext.EntitySelection.IsEmpty ? Guid.Empty : mEditContext.EntitySelection.Primary;
		mSequence.GuardUnsaved = new [=this] (proceed) => { AskAboutSequence(proceed); };
		// Hidden: what it posed goes back, its sequence stays open in it for next time.
		mSequence.RequestClose = new [=this] () => { Later(new [=this] () => { SetSequencePanelShown(false); }); };
		if ((mServices.Refs != null) && (mServices.Refs.Pick != null))
		{
			mSequence.RequestOpenSequence = new [=this] () =>
				{
					String[1] types = .("SequenceAsset");
					mServices.Refs.Pick(types, mSequence.Document.SequenceId, new [=this] (picked) =>
						{
							if (picked != .Empty)
								mSequence.RequestEditSequence(picked, CastFor(picked, .Empty, .. scope .()));
						});
				};
		}
		mSequence.RequestNewSequence = new [=this] () => { AskAboutSequence(new [=this] () => { NewSequence(); }); };
		// A sequence opened from the browser or a slot while this page is on screen: into the panel,
		// shown, not a page of its own.
		mOpenSequenceInterceptor = mContext.AddOpenAssetInterceptor(new [=this] (instance) =>
			{
				if (!AssetTypeNames.Matches(instance.TypeName, "SequenceAsset") || !IsOnScreen)
					return false;
				SetSequencePanelShown(true);
				mSequence.RequestEditSequence(instance.Id, CastFor(instance.Id, .Empty, .. scope .()));
				return true;
			});
		mSequencePane = pane;
		mSequencePane.AddRef();
		pane.Parent.RemoveChild(pane); // hidden until shown
	}

	// New Sequence: named and placed (Create Asset, starting in Sequences), then opened.
	private void NewSequence()
	{
		let top = (mContext.Project != null) ? mContext.Project.SourceDb.RootGroup : null;
		if (top == null)
			return;
		Group sequences = null;
		for (let child in top.Groups)
		{
			if (child.Name == "Sequences")
				sequences = child;
		}
		let suggested = scope String();
		((sequences != null) ? sequences : top).UniqueInstanceName("Sequence", suggested);
		delegate void(Group group, StringView name) make = new [=this] (group, name) =>
			{
				let made = SequenceCreators.CreateSequence(group, name);
				if (made == null)
				{
					mContext.Notify(.Warning, "The sequence could not be made; the Console says why.");
					return;
				}
				mSequence.LoadSequence(made.Id);
			};
		if (mServices.CreateAsset != null)
		{
			mServices.CreateAsset("New Sequence", suggested, sequences, make);
			return;
		}
		// No dialog (a test): Sequences, as suggested.
		defer delete make;
		if (sequences == null)
			sequences = top.CreateGroup("Sequences");
		if (sequences != null)
			make(sequences, suggested);
	}

	// The page's prompt for the panel's unsaved sequence: Save, Discard (as saved) or Cancel;
	// `proceed` (taken) runs after Save or Discard.
	private void AskAboutSequence(delegate void() proceed)
	{
		if ((mSequence == null) || !mSequence.Document.IsDirty)
		{
			proceed();
			delete proceed;
			return;
		}
		let root = (mContent != null) ? mContent.RootNode : null;
		if (root == null)
		{
			delete proceed;
			return; // nothing to ask over: the sequence stays
		}
		if (mConfirm != null)
			mConfirm.ReleaseRef();
		let question = new MessageBox();
		mConfirm = question;
		question.Configure("Unsaved sequence", scope $"The sequence '{mSequence.Document.Name}' has unsaved changes.", .Ok);
		question.ClearButtons();
		question.AddButton("Discard", "discard", .Destructive);
		question.AddButton("Cancel", "cancel", .Cancel);
		question.AddButton("Save", "save", .Primary);
		question.AddEventListener(.Changed, new [=question, =proceed, =this] (e) =>
			{
				let answer = question.ResultName;
				if ((answer == "save") && !(mSequence.Save() case .Ok))
					return; // it said why
				if ((answer == "save") || (answer == "discard"))
					proceed();
			} ~ delete proceed);
		question.OpenModal(root);
	}

	/// The panel shown editing `sequence` (empty: the one it has), its cast filled from the sequence
	/// component on `owner` (empty: as it is), an unsaved sequence asked about first (a sequence
	/// component's Edit Sequence).
	public void EditSequence(Guid sequence, Guid owner)
	{
		if (mSequence == null)
			return;
		SetSequencePanelShown(true);
		if (sequence == .Empty)
			return;
		mSequence.RequestEditSequence(sequence, CastFor(sequence, owner, .. scope .()));
	}

	/// The cast a sequence component gives `sequence`, into `outCast`: each part's entity, or the
	/// component's own entity. The component on `owner` when one is named, otherwise the first in
	/// the scene that plays `sequence`, so the panel shows the scene's cast however the sequence
	/// opened. The names are the component's, borrowed.
	private void CastFor(Guid sequence, Guid owner, List<SequencePanelCast> outCast)
	{
		let components = (mScene != null) ? mScene.GetSystem<SequenceComponentManager>() : null;
		if (components == null)
			return;
		var handle = (owner == .Empty) ? EntityHandle.Invalid : mScene.FindEntity(owner);
		if (!handle.IsAssigned)
		{
			components.ForEach(scope [&](candidate, entity) =>
				{
					if (!handle.IsAssigned && (candidate.Sequence.Id == sequence))
						handle = entity;
				});
		}
		let component = handle.IsAssigned ? components.Get(handle) : null;
		if ((component == null) || (component.Cast == null))
			return;
		let self = mScene.GetEntityId(handle);
		for (let entry in component.Cast)
			outCast.Add(.(entry.Name, entry.Self ? self : entry.Entity.Id));
	}

	public bool PreviewSequence(Guid sequence, Span<String> parts, Span<Guid> entities, float time, String outError)
	{
		if (mSequence == null)
		{
			outError.Append("this page has no sequence panel");
			return false;
		}
		if (mSequence.Document.IsDirty && (mSequence.Document.SequenceId != sequence))
		{
			outError.AppendF("the sequence panel holds unsaved edits to '{}': save or discard them first", mSequence.Document.Name);
			return false;
		}
		SetSequencePanelShown(true);
		let cast = scope List<SequencePanelCast>();
		for (int i = 0; (i < parts.Length) && (i < entities.Length); i++)
			cast.Add(.(parts[i], entities[i]));
		mSequence.RequestEditSequence(sequence, cast);
		if (mSequence.Document.SequenceId != sequence)
		{
			outError.Append("no sequence with that guid in the project");
			return false;
		}
		mSequence.Pause();
		mSequence.Scrub(Math.Max(0.0f, time));
		return true;
	}

	// What the panels posed is not the scene's: put back (a save, a simulation), posed again after.
	private void StopPreviews()
	{
		if (mAnimation != null)
			mAnimation.StopPreview();
		if (mSequence != null)
			mSequence.StopPreview();
	}

	private void Repose()
	{
		if (mAnimation != null)
			mAnimation.Repose();
		if ((mSequence != null) && mSequenceShown)
			mSequence.Repose();
	}

	// New Clip: named and placed (Create Asset), opened, given to the entity's animator when it has
	// none.
	private void NewClip()
	{
		let top = (mContext.Project != null) ? mContext.Project.SourceDb.RootGroup : null;
		if (top == null)
			return;
		Group animations = null;
		for (let child in top.Groups)
		{
			if (child.Name == "Animations")
				animations = child;
		}
		let entity = mAnimation.BoundEntity;
		let handle = (entity == .Empty) ? EntityHandle.Invalid : mScene.FindEntity(entity);
		// A name not taken where it starts.
		let start = handle.IsAssigned ? scope String()..AppendF("{} Clip", mScene.GetEntityName(handle)) : scope String("Clip");
		let suggested = scope String();
		((animations != null) ? animations : top).UniqueInstanceName(start, suggested);
		delegate void(Group group, StringView name) make = new [=this, =entity] (group, name) =>
			{
				let made = PropertyAnimationCreators.CreateClip(group, name);
				if (made == null)
				{
					mContext.Notify(.Warning, "The clip could not be made; the Console says why.");
					return;
				}
				mAnimation.LoadClip(made.Id);
				GiveClipToAnimator(entity, made.Id);
			};
		if (mServices.CreateAsset != null)
		{
			mServices.CreateAsset("New Clip", suggested, animations, make);
			return;
		}
		// No dialog (a test): Animations, as suggested.
		defer delete make;
		if (animations == null)
			animations = top.CreateGroup("Animations");
		if (animations != null)
			make(animations, suggested); // made unique there
	}

	// Only an animator with no clip takes it: one that plays another keeps it (this is another clip).
	private void GiveClipToAnimator(Guid entity, Guid clip)
	{
		let animators = mScene.GetSystem<PropertyAnimatorComponentManager>();
		let handle = (entity == .Empty) ? EntityHandle.Invalid : mScene.FindEntity(entity);
		let animator = ((animators != null) && handle.IsAssigned) ? animators.Get(handle) : null;
		if ((animator == null) || (animator.Clip.Id != .Empty))
			return;
		mEditContext.SetComponentResourceRef<Sedulous.PropertyAnimation.PropertyAnimationClip>(entity, typeof(PropertyAnimatorComponent), "Clip", clip,
			mContext.Resources);
	}

	// The page's prompt for the panel's unsaved clip: Save, Discard (as saved) or Cancel; `proceed`
	// (taken) runs after Save or Discard.
	private void AskAboutClip(delegate void() proceed)
	{
		if ((mAnimation == null) || !mAnimation.Document.IsDirty)
		{
			proceed();
			delete proceed;
			return;
		}
		let root = (mContent != null) ? mContent.RootNode : null;
		if (root == null)
		{
			delete proceed;
			return; // nothing to ask over: the clip stays
		}
		if (mConfirm != null)
			mConfirm.ReleaseRef();
		let question = new MessageBox();
		mConfirm = question;
		question.Configure("Unsaved clip", scope $"The clip '{mAnimation.Document.Name}' has unsaved changes.", .Ok);
		question.ClearButtons();
		question.AddButton("Discard", "discard", .Destructive);
		question.AddButton("Cancel", "cancel", .Cancel);
		question.AddButton("Save", "save", .Primary);
		question.AddEventListener(.Changed, new [=question, =proceed, =this] (e) =>
			{
				let answer = question.ResultName;
				if ((answer == "save") && !(mAnimation.Save() case .Ok))
					return; // it said why
				if ((answer == "save") || (answer == "discard"))
					proceed();
			} ~ delete proceed);
		question.OpenModal(root);
	}

	/// The panel shown editing the clip `clip` (empty: the one it has) and animating `entity` (empty:
	/// the one it binds), an unsaved clip asked about first (an animator's Edit Clip).
	public void EditAnimationClip(Guid clip, Guid entity)
	{
		if (mAnimation == null)
			return;
		SetAnimationPanelShown(true);
		if (clip != .Empty)
			mAnimation.RequestEditClip(clip, entity);
		else if (entity != .Empty)
			mAnimation.BindEntity(entity);
	}

	/// The clip its animation panel edits, while unsaved: asked about beside the scene.
	public override void ListUnsavedBesides(List<String> outNames)
	{
		if ((mAnimation != null) && mAnimation.Document.IsDirty)
			outNames.Add(new String()..AppendF("The clip '{}'", mAnimation.Document.Name));
		if ((mSequence != null) && mSequence.Document.IsDirty)
			outNames.Add(new String()..AppendF("The sequence '{}'", mSequence.Document.Name));
	}

	public override Result<void, ErrorCode> SaveBesides()
	{
		Result<void, ErrorCode> saved = ((mAnimation != null) && mAnimation.Document.IsDirty) ? mAnimation.Save() : .Ok;
		if ((mSequence != null) && mSequence.Document.IsDirty)
		{
			let sequenceSaved = mSequence.Save();
			if (saved case .Ok)
				saved = sequenceSaved;
		}
		return saved;
	}

	private void BuildTools(EditorContext context)
	{
		mSelectTool = (SelectTransformTool)mViewportTools.Add(new SelectTransformTool(mEditContext)); // the default
		mSelectTool.SetPicker(mViewport.Picker); // the GPU pick over this page's viewport
		mToolHost.Scene = mScene;
		mToolHost.Commands = Commands;
		mToolHost.EntitySelection = mEditContext.EntitySelection;
		mToolHost.Picker = mViewport.Picker;
		// A tool that edits a cooked product live (terrain sculpt) registers its write back to the
		// source on the context; the save flow drains it.
		mToolHost.AssetEdits = context;
		mToolHost.EditorContext = context;
		ViewportToolProviderRegistry.CreateAll(mViewportTools, mToolHost);
	}

	public override void OnUpdate(IApplicationHost host, float dt)
	{
		// The steps below each have their own scope: a large scene shows which costs.
		var updateScope = ProfileScope("ScenePage.Update");
		defer updateScope.Dispose();
		mViewport.CompleteCapture(host); // a capture recorded last frame: the GPU finished the copy
		// A scene with no saved view opens showing it whole once nothing is left loading, so its
		// bounds are whole; a camera the user has moved by then stays where they put it.
		if (mFrameWholePending && (mScene != null) && ((mContext.Resources == null) || (mContext.Resources.PendingCount == 0)))
		{
			mFrameWholePending = false;
			let camera = mViewport.Camera;
			if ((camera.Position == mOpenedEye) && (camera.Yaw == mOpenedYaw) && (camera.Pitch == mOpenedPitch))
			{
				mScene.UpdateTransforms(); // the bounds are world bounds
				if (SceneLoading.SceneWorldBounds(mScene, let bounds))
					SceneViewState.FrameWhole(bounds, camera);
			}
		}
		// A project with no launcher picture gets one from its default scene, once the view has been
		// up a moment with nothing left loading (content pops in asynchronously).
		if (!mThumbnailChecked && IsProjectDefaultScene)
		{
			mThumbnailWait += dt;
			let settled = (mContext.Resources == null) || (mContext.Resources.PendingCount == 0);
			if ((mThumbnailWait > 1.5f) && settled && mViewport.IsShown)
			{
				mThumbnailChecked = true;
				if (!FileExists(EditorProject.ThumbnailPath(mContext.Project.Directory, .. scope .())))
					RequestProjectThumbnail();
			}
		}

		if ((mAnimation != null) && mAnimationShown)
			mAnimation.Update(dt, mSimulation.IsRunning);
		if ((mSequence != null) && mSequenceShown)
			mSequence.Update(dt, mSimulation.IsRunning);
		mViewport.AdvanceScripted(dt); // a playtest's frame (viewport_run), before the view's input is read
		// A modal tool (a brush) owns Shift + wheel to size itself, so the camera leaves that wheel
		// to it; the bare wheel stays the camera's under a brush too.
		let modalTool = (mViewportTools.ActiveTool != null) && (mViewportTools.ActiveTool != mSelectTool);
		// Its Shift read with the pointer: the brush's panel, just used, may have the keys.
		let active = mViewport.UpdateCamera(dt, !(modalTool && mViewport.ShiftHeld));
		if (active && mViewport.ZoomedThisFrame && (mHud != null))
			mHud.Zoomed();
		if (mEditContext != null)
		{
			using (ProfileScope("ScenePage.Tools"))
				UpdateTools(active, dt);
		}
		// The page's run: its scripts' clock, and its bus drained once a frame (events a Simulate
		// tick emitted last frame arrive now). The clock moves by the scene's time, as a game's
		// moves by its gameplay time, and holds while the Simulate is paused, as a game's while
		// the toolbar pauses it.
		let run = mSimulation.Run;
		using (ProfileScope("ScenePage.Run"))
		{
			if ((run.State == .Running) && (mScene != null))
			{
				let contextScale = (host != null) ? host.Subsystems.TimeScale : 1.0f;
				run.Scripts.Advance(FrameTime(dt, contextScale, mSceneManager.TimeScale, mScene.TimeScale).SceneDelta);
			}
			run.DrainEvents();
		}
		// Clicking into a simulating viewport makes its run the one heard, as with a Game tab.
		if (mSimulation.IsRunning && (mServices.Runs != null) && mViewport.IsFocused && ((Object)mServices.Runs.Focused !== run))
			mServices.Runs.SetFocused(run);

		// The overlays into this viewport's own debug list (the lists clear each frame, so they are
		// drawn again every frame); none on the frame a project picture is captured.
		let dd = mViewport.Overlay;
		if ((dd != null) && (mScene != null) && !mViewport.CleanCaptureFrame)
		{
			var frame = SceneOverlayFrame();
			frame.Scene = mScene;
			frame.Selection = (mEditContext != null) ? mEditContext.EntitySelection : null;
			frame.Camera = mViewport.Camera;
			frame.Width = mViewport.View.RenderWidth;
			frame.Height = mViewport.View.RenderHeight;
			frame.Tools = mViewportTools;
			frame.ComponentGizmos = mComponentGizmos;
			if ((mAnimation != null) && mAnimationShown && mAnimation.Preview.IsPosing)
				frame.Previewed = mAnimation.Preview.PosedEntity;
			using (ProfileScope("ScenePage.Overlays"))
				mOverlays.Draw(dd, frame);
		}
		if (mTools != null)
		{
			using (ProfileScope("ScenePage.ToolsSync"))
				mTools.Sync();
		}
		if (mHud != null)
		{
			using (ProfileScope("ScenePage.Hud"))
				mHud.Update(dt, mViewport.View.RenderHeight);
		}
		if (mCameraPreview != null)
		{
			using (ProfileScope("ScenePage.CameraPreview"))
				mCameraPreview.Update();
		}
		if (mHierarchy != null)
		{
			using (ProfileScope("ScenePage.Hierarchy"))
				mHierarchy.Refresh(); // the scene changed: built again
		}
		if (mInspector != null)
		{
			using (ProfileScope("ScenePage.Inspector"))
				mInspector.Refresh(); // the selection or its components changed: built again; else its values
		}
		// A move snapping by the grid's cell takes the cell where the camera is now.
		if (let gizmos = Gizmos)
		{
			if (gizmos.MoveSnapsToGrid)
				gizmos.Gizmo.TranslateSnap = mOverlays.CurrentGridSpacing(mViewport.Camera).Spacing;
		}
		if (mBar != null)
		{
			using (ProfileScope("ScenePage.Bar"))
				mBar.Sync();
		}
	}

	/// The viewport tools' frame of input (picking lives in the select tool). Runs every frame so
	/// the active tool follows selections and undo while the mouse is elsewhere (the pointer then
	/// flagged invalid). The page keeps the camera's policy: no buttons and no keyboard for the
	/// tools while the camera has the mouse; Simulate is editing locked.
	private void UpdateTools(bool viewportActive, float deltaSeconds)
	{
		let camera = mViewport.Camera;
		var input = ViewportToolInput();
		input.DeltaSeconds = deltaSeconds;
		// The draw eye: under orthographic what lies behind the eye's own plane is in view too, and
		// the gizmo's size and the marquee take a depth from here (the eye in perspective).
		input.CameraPosition = camera.DrawEye;
		input.CameraForward = camera.Forward;
		input.CameraUp = camera.Up;
		input.FovY = camera.FovY;
		input.OrthoHeight = camera.Orthographic ? camera.OrthoHeight : 0.0f;
		// Simulate: edits are refused (the select tool's read only gizmo); selecting still works.
		input.EditingLocked = mSimulation.IsRunning;
		GizmoRay ray = ?;
		input.PointerValid = viewportActive && mViewport.MouseRay(out ray);
		input.Ray.Origin = ray.Origin;
		input.Ray.Direction = ray.Direction;
		input.PointerOver = mViewport.IsHovered;
		if (!input.PointerValid)
		{
			mViewportTools.Update(input);
			return;
		}
		let mouse = mViewport.Mouse;
		let keyboard = mViewport.Keyboard;
		// The pointer's pixel and the view's size: the GPU pick's input, in the render target's space.
		input.PointerX = (int32)mouse.X;
		input.PointerY = (int32)mouse.Y;
		input.ViewportWidth = mViewport.View.RenderWidth;
		input.ViewportHeight = mViewport.View.RenderHeight;
		let cameraOwnsMouse = mViewport.CameraOwnsInput;
		if (!cameraOwnsMouse)
		{
			input.LeftPressed = mouse.IsButtonPressed(.Left);
			input.LeftDown = mouse.IsButtonDown(.Left);
		}
		// A release always reaches the tool, so a gesture can finish when a modifier goes down mid drag.
		input.LeftReleased = mouse.IsButtonReleased(.Left) || !mouse.IsButtonDown(.Left);
		if (keyboard != null)
		{
			input.Ctrl = keyboard.IsKeyDown(.LeftCtrl) || keyboard.IsKeyDown(.RightCtrl);
		}
		input.Shift = mViewport.ShiftHeld; // with the pointer, focused or not (a brush's Shift + wheel)
		input.WheelDelta = mouse.ScrollY;
		// The tools' keys (the select tool's W/E/R/X) belong to the camera while it owns the input.
		input.Keyboard = cameraOwnsMouse ? null : keyboard;
		mViewportTools.Update(input);
	}

	/// Inside the app's one renderer bracket, before the GUI draws.
	/// The quality level the viewport is drawn at: the one its HUD chose while the project lists it
	/// and it resolves (BORROWED: the resource's); null draws it at the editor's own.
	public RenderQualitySettings PreviewedQuality
	{
		get
		{
			let project = mContext.Project;
			let resources = mContext.Resources;
			if (mQualityLevel.IsNil || (project == null) || (resources == null) || !project.Settings.IsQualityLevel(mQualityLevel))
				return null;
			if (let quality = resources.Bind<RenderQualityLevel>(mQualityLevel).Get)
				return quality.Values;
			return null;
		}
	}

	public override void OnRenderWindow(IApplicationHost host, ref FrameContext frame)
	{
		if (mScene == null)
			return;
		mViewport.SetQualityLevel(PreviewedQuality);
		mViewport.Render(ref frame, mScene, &mPostOverride, mViewport.CleanCaptureFrame ? null : mDebugView);
		if (mCameraPreview != null)
			mCameraPreview.Render(ref frame);
	}

	/// A Simulate's screens over its view, as a Game tab shows its run's, and a requested capture,
	/// once the renderer composed the frame.
	public override void OnAfterSceneRender(IApplicationHost host, ref FrameContext frame)
	{
		mViewport.AfterRender(host, ref frame, mSimulation.IsRunning ? mSimulation.Run : null);
	}

	/// Opens the entity picker over the page's GUI for `request` (made the first time); false with
	/// no markup, no edit context, or the page in no GUI. OWNERSHIP of `request` transfers, opened
	/// or not.
	public bool PickEntity(EntityPickRequest request)
	{
		let root = (mContent != null) ? (mContent.RootNode as SceneRoot) : null;
		if ((mEditContext == null) || (root == null) || (mServices.LoadMarkup == null))
		{
			delete request;
			return false;
		}
		if (mEntityPicker == null)
		{
			let services = new EntityPickerServices();
			services.Icons = mServices.Icons;
			services.SceneIcon.Set(mIsPrefab ? "Editor/Icons/Types/PrefabDocument.svg" : "Editor/Icons/Types/SceneDocument.svg");
			services.SceneName = new [=this]() => mTitle;
			mEntityPicker = new EntityPickerWindow(mEditContext, services, mServices.LoadMarkup(EntityPickerWindow.cMarkupPath));
		}
		return mEntityPicker.Open(root, request);
	}

	/// Whether its content is shown in the window now (its tab the one in front).
	public bool IsOnScreen => (mContent != null) && (mContent.RootNode is SceneRoot) && mContent.IsTreeVisible;

	public override void OnClose()
	{
		if (mOpenClipInterceptor != 0)
		{
			mContext.RemoveOpenAssetInterceptor(mOpenClipInterceptor);
			mOpenClipInterceptor = 0;
		}
		if (mOpenSequenceInterceptor != 0)
		{
			mContext.RemoveOpenAssetInterceptor(mOpenSequenceInterceptor);
			mOpenSequenceInterceptor = 0;
		}
		DeleteAndNullify!(mAnimation); // what its preview posed goes back while the scene is here
		DeleteAndNullify!(mSequence);
		DeleteAndNullify!(mEntityPicker); // it lets the scene's tree go before the scene does
		DeleteAndNullify!(mCameraPreview); // its picture's targets go with the viewports, before the scene
		DeleteAndNullify!(mInspector); // the grid lets its sources go before the scene does
		DeleteAndNullify!(mHierarchy); // it lets the selection and the tree go before the scene does
		// Where the scene was left: the camera, the selection, the panes, for the next open.
		if (mScene != null)
			SaveViewState();
		DeleteAndNullify!(mTools); // a tool's panel goes before the scene it shows
		mViewport.Close(mServices.Host);
		if (mScene != null)
		{
			// A Simulate under way ends here: the scene stops and the run's session with it, so
			// what its scripts showed and played goes now, not when the page is destroyed.
			mSimulation.Abandon(mScene);
			mSceneManager.DestroyScene(mScene); // aware subsystems are told OnSceneDestroyed
			mScene = null;
		}
		if (mScenes != null)
			mScenes.UnregisterManager(mSceneManager);
		// The run's `Gui` goes with the page, as a game's goes with its instance, after the run's
		// runtime: that went with its scene (nothing else runs on the host), and goes here for
		// certain. The run, which lives on with the page, lets go of it first.
		let run = mSimulation.Run;
		run.Scripts.Teardown();
		run.Remove<GuiFacade>();
		if (mServices.Host != null)
		{
			if (let gui = mServices.Host.Subsystems.GetSubsystem<Sedulous.Engine.GUI.GuiSubsystem>())
				gui.EndRunScripts(run.Id);
		}
	}

	/// Saves the scene, or the prefab once it has one root and does not hold itself; a saved
	/// prefab rebuilds its instances in every other open scene, and its loaded resource reloads.
	/// A scene that did not load is never saved over. During Simulate it writes the scene as it
	/// was when Simulate started: what the run changed is not an edit.
	public override Result<void, ErrorCode> Save()
	{
		if ((mScene == null) || (mContext.Project == null))
			return .Err(.NotFound);
		let instance = mContext.Project.SourceDb.GetInstance(InstanceId);
		if (instance == null)
			return .Err(.NotFound);
		// A scene that did not load is empty here: saving would write that over its source.
		if (mLoadFailed)
		{
			mContext.Notify(.Warning, scope $"'{mTitle}' did not load, so it is not saved over: the Console says why.");
			return .Err(.NotSupported);
		}
		// During Simulate the scene holds what the run did to it; the scene the edits made is the
		// one Simulate started from, rebuilt aside from its snapshot.
		let simulating = IsSimulating;
		var source = mScene;
		if (simulating)
		{
			source = mSceneManager.CreateScene(mScene.Name, false);
			source.SetSimulationEnabled(false);
			if (mSimulation.RestoreStartInto(source) case .Err(let error))
			{
				mSceneManager.DestroyScene(source);
				mContext.Notify(.Error, scope $"'{mTitle}' was not saved: the scene Simulate started from could not be rebuilt. Stop Simulate and save again.");
				return .Err(error);
			}
		}
		let saved = SaveSceneFrom(source, instance);
		if (simulating)
			mSceneManager.DestroyScene(source);
		if (saved case .Err)
			return saved;
		ClearDirty();
		let isPrefab = AssetTypeNames.Matches(instance.TypeName, "PrefabDocument");
		GlobalLog(.Information, "Editor: saved {} '{}'", isPrefab ? "prefab" : "scene", mTitle);
		// The launcher's picture of the project follows its default scene as it is saved (a
		// running Simulate would picture the run, not the scene).
		if (!isPrefab && !simulating && IsProjectDefaultScene)
			RequestProjectThumbnail();
		// The template changed: its instances in every other open scene rebuild, their overrides kept.
		if (isPrefab && (mPrefabs != null))
			mPrefabs.RebuildOtherInstances(instance);
		// And the loaded prefab reads it again, so the next spawn of a running game is the saved
		// one. A page's own save is not an outside change (the watcher skips it), so nothing else
		// would tell it.
		if (isPrefab)
			mContext.ReloadAuthoredResource(InstanceId);
		return saved;
	}

	/// Writes `source` (the page's scene, or the one Simulate started from) to `instance`, as a
	/// scene or a prefab.
	private Result<void, ErrorCode> SaveSceneFrom(Sedulous.Scene.Scene source, Instance instance)
	{
		let isPrefab = AssetTypeNames.Matches(instance.TypeName, "PrefabDocument");
		if (isPrefab)
		{
			let refused = scope String();
			if (PrefabFlows.SaveRefusal(source, InstanceId, refused))
			{
				mContext.Notify(.Warning, refused);
				return .Err(.InvalidArgument);
			}
		}
		// What the animation and sequence panels posed is not the scene's: saved as it is, posed
		// again after.
		let posed = source === mScene;
		if (posed)
			StopPreviews();
		let saved = isPrefab ? SceneStorage.SavePrefab(source, instance) : SceneStorage.SaveScene(source, instance);
		if (posed)
			Repose();
		return saved;
	}

	public override void OnSavedAs(Instance instance)
	{
		base.OnSavedAs(instance);
		mTitle.Set(instance.Name);
		// SavePrefab stamps the document's name from the scene, so the fork gets its own.
		if (mScene != null)
			mScene.SetName(instance.Name);
		mSimulation.Run.SetName(instance.Name);
	}

	/// The asset changed under this page (apply to prefab from another page): read again, its
	/// history gone; unsaved edits are never clobbered, the page warns instead.
	public override void OnAssetExternallyModified()
	{
		if ((mScene == null) || (mContext.Project == null))
			return;
		if (IsDirty)
		{
			mContext.Notify(.Warning, scope $"'{mTitle}' changed on disk but has unsaved edits here - not refreshed.");
			return;
		}
		if (IsSimulating)
		{
			mContext.Notify(.Warning, scope $"'{mTitle}' changed on disk while it simulates - stop Simulate and reload it to see the change.");
			return;
		}
		ReloadFromSource();
	}

	/// Stops Simulate first: its run is not an edit, and it locks the history.
	public override bool DiscardChanges()
	{
		StopSimulation();
		return base.DiscardChanges();
	}

	/// Reads the scene again from its asset, dropping the history. False while Simulate runs (its
	/// stop would put the old scene back).
	public override bool ReloadFromSource()
	{
		if ((mScene == null) || (mContext.Project == null) || IsSimulating)
			return false;
		let instance = mContext.Project.SourceDb.GetInstance(InstanceId);
		if (instance == null)
			return false;
		// The same entities come back from the stream; the history predates the reload and would
		// replay onto the old content, so it goes.
		while (mScene.FirstRoot.IsAssigned)
			mScene.DestroyEntity(mScene.FirstRoot);
		mScene.ClearPrefabInstances();
		mEditContext.EntitySelection.Clear();
		Commands.Clear();
		let loaded = SceneLoading.LoadEditorScene(mContext, instance, mScene);
		mLoadFailed = (loaded case .Err(let error)) && (error != .NotFound);
		if (let state = Find<UIWidget>("scene-state"))
			state.Displayed = mLoadFailed;
		ClearDirty();
		return true;
	}

	public void StartSimulation()
	{
		// The scene as it is, not as the panels posed it, is what the run starts from and what its
		// end puts back.
		StopPreviews();
		if ((mScene == null) || !mSimulation.Start(mScene, Commands))
			return;
		// The page Simulate was pressed in is the run heard, as the tab Play was pressed in is.
		if (mServices.Runs != null)
			mServices.Runs.SetFocused(mSimulation.Run);
		// Modal edit tools (terrain sculpt) share runtime state with the simulation (the collider):
		// back to the default select tool for the run.
		mViewportTools.ActivateDefault();
	}

	public void PauseSimulation(bool paused)
	{
		if (mScene != null)
			mSimulation.Pause(mScene, paused);
	}

	public void StopSimulation()
	{
		if (mScene != null)
			mSimulation.Stop(mScene, Commands, mContext.Resources);
	}

	public void SetMarkersShown(bool shown)
	{
		mOverlays.Settings.ShowMarkers = shown;
		SaveViewState();
	}

	public void SetAnimationPanelShown(bool shown)
	{
		if ((mAnimation == null) || (mAnimationPane == null) || (shown == mAnimationShown) || (Find<Splitter>("scene-center") == null))
			return;
		mAnimationShown = shown;
		if (!shown)
			mAnimation.StopPreview(); // what it posed goes back with it
		ShowPaneUnderViewport(mAnimationPane, shown);
	}

	public void SetSequencePanelShown(bool shown)
	{
		if ((mSequence == null) || (mSequencePane == null) || (shown == mSequenceShown) || (Find<Splitter>("scene-center") == null))
			return;
		mSequenceShown = shown;
		if (!shown)
			mSequence.StopPreview(); // what it posed goes back with it
		ShowPaneUnderViewport(mSequencePane, shown);
	}

	// A pane under the viewport shown or hidden, the viewport keeping two thirds and the panes shown
	// sharing the rest.
	private void ShowPaneUnderViewport(Node pane, bool shown)
	{
		let center = Find<Splitter>("scene-center");
		if (shown)
			center.AddChild(pane);
		else
			center.RemoveChild(pane);
		let panes = (mAnimationShown ? 1 : 0) + (mSequenceShown ? 1 : 0);
		if (panes == 0)
			return;
		let weights = scope List<float>();
		weights.Add(0.68f);
		for (int i < panes)
			weights.Add(0.32f / (float)panes);
		center.SetWeights(weights);
	}

	public bool FrameEntities(Span<Guid> entities, bool ease) => (mScene != null) && mViewport.Frame(mScene, entities, ease);

	public Result<void, ErrorCode> RequestProjectThumbnail()
	{
		if (mContext.Project == null)
			return .Err(.NotSupported);
		let path = EditorProject.ThumbnailPath(mContext.Project.Directory, .. scope .());
		CreateDirectory(PathParent(path, .. scope .()));
		return mViewport.RequestCapture(path, true);
	}

	private bool IsProjectDefaultScene
	{
		get
		{
			let project = mContext.Project;
			return (project != null) && !InstanceId.IsNil && (project.Settings.DefaultSceneId == InstanceId);
		}
	}

	/// The whole pref (overlays, camera, selection, panes), so saving one never brings back
	/// another's default.
	private void SaveViewState()
	{
		ScenePaneWeights? panes = null;
		if (let body = Find<Splitter>("scene-body"))
		{
			let weights = scope List<float>();
			body.GetWeights(weights);
			if (weights.Count == 3)
				panes = ScenePaneWeights(weights[0], weights[1], weights[2]);
		}
		let selection = (mEditContext != null) ? mEditContext.EntitySelection.Items : Span<Guid>();
		if (SceneViewState.Save(mContext.ProjectEditorSettings, InstanceId, mOverlays.Settings, mViewport.Camera, panes, selection,
			(mTools != null) ? mTools.Place : null))
		{
			mContext.RequestProjectEditorSettingsSave();
			// The scene's thumbnail is taken from this view: the next one asked for takes the new one.
			if (mContext.Thumbnails != null)
				mContext.Thumbnails.Invalidate(InstanceId);
		}
	}

	/// The panes, the camera and the selection as this scene was left; with no camera saved, the
	/// scene is shown whole once its content has loaded (OnUpdate).
	private void RestoreViewState()
	{
		let pref = SceneViewPrefs.Find(mContext.ProjectEditorSettings, InstanceId);
		if ((pref != null) && pref.HasSplits)
		{
			if (let body = Find<Splitter>("scene-body"))
			{
				let panes = SceneViewState.WeightsFromSplits(pref.Splits.Hierarchy, pref.Splits.Inspector);
				var weights = float[3](panes.Hierarchy, panes.Viewport, panes.Inspector);
				body.SetWeights(weights);
			}
		}
		if ((pref != null) && (mTools != null))
			mTools.SetPlace(pref.HasToolPanelPlace ? (Float2?)pref.ToolPanelPlace : null);
		if (!SceneViewState.RestoreCamera(pref, mViewport.Camera))
		{
			// Never saved by a page: shown whole once its content has loaded (OnUpdate).
			let camera = mViewport.Camera;
			mFrameWholePending = true;
			mOpenedEye = camera.Position;
			mOpenedYaw = camera.Yaw;
			mOpenedPitch = camera.Pitch;
			return;
		}
		if ((mEditContext != null) && (mScene != null))
		{
			let live = scope List<Guid>();
			SceneViewState.LiveSelection(pref, mScene, live);
			if (!live.IsEmpty)
				mEditContext.EntitySelection.Set(live);
		}
	}

	/// Asks `text` under `title`; `yes` (taken) runs when the user takes `verb`.
	private void Confirm(StringView title, StringView text, StringView verb, delegate void() yes)
	{
		let root = (mContent != null) ? mContent.RootNode : null;
		if (root == null)
		{
			delete yes;
			return;
		}
		if (mConfirm != null)
			mConfirm.ReleaseRef();
		let question = new MessageBox();
		mConfirm = question;
		question.Configure(title, text, .Ok);
		question.ClearButtons();
		question.AddButton("Cancel", "cancel", .Cancel);
		question.AddButton(verb, "yes", .Destructive);
		question.AddEventListener(.Changed, new [=question, =yes](e) =>
			{
				if (question.ResultName == "yes")
					yes();
			} ~ delete yes);
		question.OpenModal(root);
	}

	/// Runs `work` (taken) after the event that asked for it: on the GUI's mutation queue, or now
	/// with no GUI around the page.
	private void Later(delegate void() work)
	{
		let queue = (mContent != null) ? mContent.MutationQueue : null;
		if (queue != null)
		{
			queue.Enqueue(work);
			return;
		}
		work();
		delete work;
	}

	/// The page's widget with this id, as a T; null when it has none.
	private T Find<T>(StringView id) where T : Node
	{
		if (mContent == null)
			return null;
		let pending = scope List<Node>();
		pending.Add(mContent);
		while (!pending.IsEmpty)
		{
			let node = pending.PopBack();
			if (let widget = node as UIWidget)
			{
				if (widget.Id == id)
					return node as T;
			}
			for (int i < node.ChildCount)
				pending.Add(node.GetChildAt(i));
		}
		return null;
	}
}
