using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.Resource;
using Sedulous.Settings;
using Sedulous.Fonts.Resource;
using Sedulous.Runtime;
using Sedulous.Runtime.Client;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Core;
using Sedulous.Engine.DefaultApp;
using Sedulous.Engine.Project;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;
using Sedulous.Editor.Preview;

namespace Sedulous.Editor.App;

/// What an EditorSession works over. The services are borrowed for its life; the delegates are
/// its own.
class EditorSessionServices
{
	public EditorContext Context = null;
	public EditorCookService Cook = null;
	public BuilderRegistry Builders = null;
	public ThumbnailService Thumbnails = null;
	/// The per-user editor settings, saved after an open is recorded. Null: not saved.
	public Settings UserSettings = null;
	/// The user's project registry an open is recorded in. Null: not recorded.
	public ProjectManagerController Projects = null;
	/// The embedded runtime the project's resources attach to; both null until the application
	/// starts it (SetEmbedded), and a headless session runs without one.
	public IApplicationHost EmbeddedHost = null;
	public DefaultApplication EmbeddedApp = null;
	/// The plugin parts a project may enable; null is the parts that registered in this binary
	/// (PluginRegistry). BORROWED.
	public List<PluginPart> PluginParts = null;
	/// What the project's plugins' Tooling parts add their MCP tools through (null: none).
	/// BORROWED.
	public Sedulous.Editor.Mcp.McpPluginServices PluginTools = null;
	/// What a plugin's Editor part makes its asset pages with, as the editor's own pages are made
	/// (null: none, and a plugin's pages are not made). BORROWED.
	public AssetPageServicesSource PageServices = null;
	/// Seeds a new project's starter content (the executable composes it); null: none. Owned.
	public delegate void(EditorContext context, EditorProject project) SeedNewProject ~ delete _;
	/// The project opened, its services up: the application brings its views up (the MCP host,
	/// the pages, the project's layout, else the default). Owned.
	public delegate void(EditorProject project) OnOpened ~ delete _;
	/// The project is about to close, its services still up, its views' state already saved
	/// (CaptureState): the views go first, what they add as they go written by the close after.
	/// Owned.
	public delegate void() OnClosing ~ delete _;
	/// The views' state into the store, each time it is written and before the project closes
	/// (the dock's layout). Owned.
	public delegate void(Settings store) CaptureState ~ delete _;
	/// A cook finished (its summary on the cook service), the products reloaded and the game
	/// UI bound again: the views refresh, the user hears. Owned.
	public delegate void() OnCookFinished ~ delete _;
	/// The project's settings were saved, the game UI's defaults applied again: the views that
	/// show the settings refresh (the Project page). Owned.
	public delegate void() OnSettingsChanged ~ delete _;
}

/// What an Open may do besides open.
struct EditorSessionOpenOptions
{
	/// A folder with no project becomes one (the command line's fallback; the manager scaffolds
	/// only through its New Project flow).
	public bool Scaffold = false;
	public StringView ScaffoldName = "Untitled";
	/// The script languages a project this open makes enables (their plugin ids; null:
	/// EditorProject.NewProjectLanguages); they must outlive the open.
	public Span<StringView>? ScaffoldLanguages = null;
	/// Seed the starter content into a project this open created.
	public bool Seed = false;
	/// Hears how many source assets the open's scan has read, as it reads them. BORROWED: for the
	/// call.
	public delegate void(int scanned) OnScanned = null;

	public this()
	{
	}
}

/// The project the editor has open, out of the application. Opening one (or, from the command
/// line, scaffolding a bare folder into one) sets up
/// what lives as long as it does: the context's project, the per-project editor store (dock
/// layout, favourites, open pages), the resources over its cooked database and its prefabs
/// attached to the embedded runtime, the cook service and the hooks the context runs it
/// through, the thumbnails, and the game UI's defaults; it records the open in the user's
/// project registry and seeds a new project's starter content. Closing takes them down in the reverse order and
/// saves the store. What the views do at those moments (the pages, the layout, the MCP host)
/// goes through the hooks the application gives it, and their state goes into the store each
/// time it is written.
///
/// The store's section types must be registered (EditorAppSerializables) before an open:
/// a section it cannot make aborts the load, and a later save would drop what was left out.
class EditorSession
{
	private EditorSessionServices mServices ~ delete _;
	private EditorProject mProject = null ~ delete _;
	/// What the projects' Pipeline parts add to the editor's registries, attached to each
	/// project's plugin host, which goes before it.
	private PipelinePluginServices mPipelinePlugins = null ~ delete _;
	/// The export hooks the projects' Tooling parts add, attached to each project's plugin host.
	private ExportPluginServices mExportHooks = null ~ delete _;
	private Settings mStore = null ~ delete _;
	/// Close is closing the views: a save writes, captures nothing.
	private bool mClosingViews = false;
	private ResourceManager mResources = null ~ delete _;
	private ReferenceCookRounds mReferenceRounds = new .() ~ delete _;
	private NamedBehaviorCheck mBehaviorCheck = new .() ~ delete _; // run after the code changes (CheckNamedBehaviors)
	/// The thumbnails' GPU stage while a project is open over an embedded runtime.
	private ThumbnailStage mThumbnailStage = null ~ delete _;
	/// The project's code folders, with the cook, from StartCook.
	private CodeFolders mCodeFolders = null ~ delete _;

	/// TAKES OWNERSHIP of the services.
	public this(EditorSessionServices services)
	{
		mServices = services;
	}

	/// The project closes with the session; the fields then have nothing left to free.
	public ~this()
	{
		Close();
	}

	/// Opens the project in `directory`, closing the one open first: false (said on the status
	/// line) when there is none there and none may be made.
	/// Enables the plugins the project enables, those this editor links, in the embedded runtime's
	/// plugin host, before anything reads their types (the resources, the pages): their Engine,
	/// Pipeline, Tooling and Editor parts, each part offered the editor's context. Without an
	/// embedded runtime no plugin loads.
	private void LoadPlugins(EditorProject project, EditorContext context)
	{
		let app = mServices.EmbeddedApp;
		if (app == null)
			return;
		let plugins = app.CreatePluginHost(.Editor);
		if (plugins == null)
			return;
		plugins.Provide(context);
		if (mServices.PageServices != null)
			plugins.Provide(mServices.PageServices);
		if (mPipelinePlugins == null)
			mPipelinePlugins = new .(PipelineRegistries(mServices.Builders, context.Importers, context.Creators));
		mPipelinePlugins.Attach(plugins);
		if (mServices.PluginTools != null)
			mServices.PluginTools.Attach(plugins);
		if (mExportHooks == null)
			mExportHooks = new .();
		mExportHooks.Attach(plugins);
		context.ExportHooks = mExportHooks;
		let parts = (mServices.PluginParts != null) ? (Span<PluginPart>)mServices.PluginParts : PluginRegistry.Parts;
		ProjectPlugins.Load(plugins, parts, project.Settings, scope .());
		// The enabled plugins' content, linked into the source database (a plugin turned on or off
		// since the project opened comes or goes with its records).
		project.RelinkPluginContent(scope ContentChanges());
		// The loaded packages' Data/ over the data mount, off again with the plugin host.
		app.LayProjectPluginData(project.Directory, project.Settings.Plugins);
		context.Plugins = plugins;
	}

	/// Tells the user which of the project's plugins did not load here (missing or refused), each
	/// with why in the log; their entries and settings are kept as written.
	private static void ReportPluginsNotLoaded(EditorProject project, EditorContext context)
	{
		let names = scope String();
		for (let entry in project.Settings.Plugins)
		{
			let status = scope Sedulous.Engine.Project.PluginStatus();
			Sedulous.Engine.Project.PluginStatus.Of(entry, context.Plugins, status);
			if ((status.State != .Missing) && (status.State != .Refused))
				continue;
			if (context.Plugins == null) // a host logged its own refusals as it loaded
				GlobalLog(.Warning, "Editor: {}; its entry and settings are kept as written", status.Reason);
			if (!names.IsEmpty)
				names.Append(", ");
			names.Append(entry.Id);
		}
		if (!names.IsEmpty)
			context.Notify(.Warning, scope $"Plugins not loaded: {names} (the Console says why; their settings are kept).");
	}

	public bool Open(StringView directory)
	{
		return Open(directory, EditorSessionOpenOptions());
	}

	public bool Open(StringView directory, EditorSessionOpenOptions options)
	{
		let context = mServices.Context;
		if (directory.IsEmpty)
		{
			context.SetStatus("No project directory - pass one on the command line.");
			return false;
		}
		Close();
		bool seed = false;
		mProject = EditorProject.Open(directory, options.OnScanned);
		if ((mProject == null) && options.Scaffold)
		{
			if (EditorProject.Create(directory, options.ScaffoldName, options.ScaffoldLanguages ?? EditorProject.NewProjectLanguages) case .Ok)
			{
				mProject = EditorProject.Open(directory, options.OnScanned);
				seed = (mProject != null) && options.Seed;
			}
		}
		if (mProject == null)
		{
			context.SetStatus(scope $"Failed to open project: {directory}");
			return false;
		}
		let project = mProject;
		context.SetProject(project);
		LoadPlugins(project, context);
		// Every type the project's files are read as is registered now.
		project.PlaceAllFiles();
		project.NameBehaviorsByKey(); // after the files are in place: a project made when code was assets
		ConfigureThumbnails();
		{
			// What the open-time header scans read: how many envelopes, in files of how many bytes.
			let source = project.SourceDb.LastScanStats;
			let cooked = project.CookedDb.LastScanStats;
			GlobalLog(.Information, "Editor: project open scan: sources {} envelopes in {} KB of files, cooked {} envelopes in {} KB of files",
				source.Envelopes, source.BytesOpened / 1024, cooked.Envelopes, cooked.BytesOpened / 1024);
		}
		OpenProjectStore();
		AttachResources();
		// The GPU half of the thumbnails, once the resources exist (the stage keeps them: a null
		// one stalls every queued job), on the embedded host whose context holds the scene and
		// render subsystems. It goes before the service resets, so a job in flight unstages.
		if ((mServices.EmbeddedHost != null) && (mServices.Thumbnails != null))
			mThumbnailStage = new ThumbnailStage(mServices.EmbeddedHost, mServices.Thumbnails, mResources);
		let app = mServices.EmbeddedApp;
		if (app != null)
			app.SetContentDatabase(project.SourceDb); // scripted scene loads read the sources
		ReportPluginsNotLoaded(project, context);
		ApplyGameUiDefaults();
		if ((app != null) && (app.Gui != null) && !project.Settings.DefaultUiFontId.IsSet && HasFontAssets(project.SourceDb.RootGroup))
		{
			// A project with fonts and no default draws with the built-in one: the setting is named.
			GlobalLog(.Information, "UI: the project has fonts but none is the default UI font, so game UI text draws with the built-in font; set Project Settings > Default UI font to use one of them");
		}
		delete context.OnProjectSettingsChanged;
		context.OnProjectSettingsChanged = new () =>
			{
				ApplyGameUiDefaults();
				if (mServices.OnSettingsChanged != null)
					mServices.OnSettingsChanged();
			};
		StartCook();

		if (mServices.OnOpened != null)
			mServices.OnOpened(project);
		if (mServices.Projects != null)
		{
			// The open records in the per-user registry, most recent first.
			mServices.Projects.NoteOpened(directory, project.Name, project.Settings.EngineVersion);
			if (mServices.UserSettings != null)
				EditorSettingsStore.SaveToUserData(mServices.UserSettings).IgnoreError();
		}
		if (seed && (mServices.SeedNewProject != null))
		{
			// Once, before the first cook picks everything up; the assets view shows the new
			// rows when that cook finishes (its hook).
			mServices.SeedNewProject(context, project);
			project.SaveSettings().IgnoreError(); // the seed set the manifest's defaults
			mServices.Cook.RequestCook(false);
			context.SetStatus("Project created with starter content.");
		}
		// Sedulous's order: the project's line follows the starter content's, always.
		context.SetStatus(scope $"Project: {project.Name}  ({project.Directory})");
		return true;
	}

	/// Closes the project: the views' state saved while they are up, the views (the hook), then
	/// the cook, the thumbnails, the store written again, the resources, the store, the project
	/// last. Nothing when none is open.
	public void Close()
	{
		if (mProject == null)
			return;
		let context = mServices.Context;
		SaveStore(); // the views' state, while they are up
		// The pages close next, and a page saves its own state as it goes (a scene its view), which
		// asks for a save: that writes what they add without capturing the views again, or the
		// open pages would be written as they close, the last leaving none to reopen.
		mClosingViews = true;
		if (mServices.OnClosing != null)
			mServices.OnClosing();
		mClosingViews = false;
		mServices.Cook.Shutdown(); // joins a cook in flight before the databases go
		// The editor's long work reads the project (an export, an import's writes, a preview): what
		// waits is dropped and what runs is told to stop and waited for, before the project goes.
		context.Tasks.CancelAll();
		context.Tasks.Finish();
		DeleteAndNullify!(mServices.Cook.OnCookFinished); // it reaches this session
		DeleteAndNullify!(mServices.Cook.OnContentChanged);
		DeleteAndNullify!(mServices.Cook.OnSourcesSwept);
		DeleteAndNullify!(mCodeFolders); // after the pool's work, which may read it
		DeleteAndNullify!(mServices.Cook.SettingsAssets); // it reaches this session's context
		DeleteAndNullify!(mThumbnailStage); // unstages and drops its GPU objects while the renderer lives
		mServices.Thumbnails.Reset(); // in-flight slots outlive harmlessly; the entries drop
		// What the views put in it as they closed (the open pages), the views not captured again:
		// what they were is in it already, and what they are now is closing.
		WriteStore();
		DeleteAndNullify!(context.OnCookRequested);
		DeleteAndNullify!(context.CookBusy);
		DeleteAndNullify!(context.AwaitsCook);
		DeleteAndNullify!(context.OnCookRequestedFor);
		DeleteAndNullify!(context.OnFavoritesChanged);
		DeleteAndNullify!(context.OnProjectSettingsChanged);
		if (let app = mServices.EmbeddedApp)
		{
			// The resources detach before they go; the runtime's consumers are null-tolerant
			// between projects.
			app.AttachResourceManager(null, mServices.EmbeddedHost);
			app.SetContentDatabase(null); // the sources go with the project
		}
		context.Resources = null;
		// The view's predicate asks the manager, which goes next.
		mProject.ResourceDb.SetFallthrough(null);
		DeleteAndNullify!(mResources);
		// The project's plugins after what may hold their types (the resources), before the project.
		context.Plugins = null;
		context.ExportHooks = null;
		if (let app = mServices.EmbeddedApp)
			app.DestroyPluginHost();
		context.ProjectEditorSettings = null;
		DeleteAndNullify!(context.OnProjectEditorSettingsSaveRequested);
		DeleteAndNullify!(mStore);
		context.SetProject(null);
		DeleteAndNullify!(mProject);
		mBehaviorCheck.Reset(); // the next project is checked afresh
		context.SetStatus("Project closed.");
	}

	/// The embedded runtime's host and application, once they are up (the application starts
	/// them after this is made).
	public void SetEmbedded(IApplicationHost host, DefaultApplication app)
	{
		mServices.EmbeddedHost = host;
		mServices.EmbeddedApp = app;
	}

	/// Null with no project.
	public EditorProject Project => mProject;
	/// The per-project editor store (dock layout, favourites, open pages); null with no project.
	public Settings Store => mStore;
	/// The resources over the project's cooked database and its authored records
	/// (EditorProject.ResourceDb); null with no project.
	public ResourceManager Resources => mResources;
	/// The thumbnails' GPU stage while a project is open over an embedded runtime: the
	/// application stages a job each frame and renders it in the scene renderer's bracket.
	public ThumbnailStage Stage => mThumbnailStage;
	/// The project's code folders as they are on disk (the Assets panel's Code and Plugins
	/// nodes); null with no project, or until their first walk has ended.
	public CodeTree Code => (mCodeFolders != null) ? mCodeFolders.Tree : null;

	/// Once a frame: the code folders' own watch.
	public void UpdateCodeFolders()
	{
		if (mCodeFolders != null)
			mCodeFolders.Update();
	}

	/// Writes the per-project store, the views' state captured into it first (not while they
	/// close: what they were is already in it).
	public void SaveStore()
	{
		if ((mProject == null) || (mStore == null))
			return;
		if ((mServices.CaptureState != null) && !mClosingViews)
			mServices.CaptureState(mStore);
		WriteStore();
	}

	/// Writes the per-project store as it is.
	private void WriteStore()
	{
		if ((mProject != null) && (mStore != null))
			ProjectEditorSettings.Save(mStore, mProject.EditorStateRoot(.. scope .())).IgnoreError();
	}

	/// Binds the project's fonts (the default and its others) and its sheets onto the embedded
	/// app's engine GUI.
	/// Idempotent: at project open, after every finished cook (a fresh checkout's first cook
	/// creates the products the open-time bind missed), and on settings save.
	public void ApplyGameUiDefaults()
	{
		let app = mServices.EmbeddedApp;
		if ((mProject == null) || (mResources == null) || (app == null))
			return;
		// Bound only once cooked: a new project's first open asks before its first cook has
		// made them, and a bind of a product that is not there warns of a broken reference.
		let cooked = mProject.CookedDb;
		bool Ready(Guid id) => id.IsSet && (cooked.GetInstance(id) != null);
		let fontId = mProject.Settings.DefaultUiFontId;
		// A hold per font bound: the GUI's font service points into each product.
		let owners = scope List<SharedObject>();
		defer { for (let owner in owners) owner.Release(); }
		Font defaultFont = null;
		if (Ready(fontId))
		{
			let proxy = mResources.Bind<Font>(fontId);
			owners.Add(new ResourceHold(proxy.Handle));
			defaultFont = proxy.Get;
		}
		// The other UI fonts, each a family beside the default; always set, so one taken off the
		// list leaves the game GUI too.
		let extras = scope List<Font>();
		for (let id in mProject.Settings.UiFontIds)
		{
			if (!Ready(id))
				continue;
			let proxy = mResources.Bind<Font>(id);
			if (let font = proxy.Get)
			{
				extras.Add(font);
				owners.Add(new ResourceHold(proxy.Handle));
			}
		}
		// The engine GUI takes the fonts, and the project's sheets in order (a sheet not
		// cooked yet resolves once it is: the cook finished callback lands here again).
		if (app.Gui != null)
		{
			app.Gui.SetFonts(defaultFont, extras, owners);
			app.Gui.SetStyleSheets(mProject.Settings.GuiStyleSheetIds);
			app.Gui.SetScreenReference(mProject.Settings.GuiReferenceWidth, mProject.Settings.GuiReferenceHeight);
		}
	}

	/// Does the source database hold any FontAsset, recursively? Answers "the project has fonts
	/// but none is the default", so the game UI can warn actionably.
	private static bool HasFontAssets(Group group)
	{
		if (group == null)
			return false;
		for (let instance in group.Instances)
		{
			if (instance.TypeName == "FontAsset")
				return true;
		}
		for (let child in group.Groups)
		{
			if (HasFontAssets(child))
				return true;
		}
		return false;
	}

	/// The thumbnail cache under the project's gitignored .cache.
	private void ConfigureThumbnails()
	{
		let thumbsDir = scope String();
		PathJoin(mProject.CacheRoot(.. scope .()), "thumbs", thumbsDir);
		CreateDirectory(thumbsDir);
		let project = mProject;
		let cook = mServices.Cook;
		mServices.Thumbnails.Configure(thumbsDir,
			new [=project](id) => project.SourceDb.GetInstance(id),
			mServices.Context.Tasks, mServices.Context.LightLane,
			new [=cook](id) => cook.RecipeHashFor(id),
			mProject.SourcesRoot(.. scope .()));
		// A scene's or a prefab's thumbnail is named by the recipe hashes of what it shows, which
		// read nought while a cook runs: it waits for the cook rather than file under a passing name.
		mServices.Thumbnails.SetCookBusy(new [=cook]() => cook.IsReady && !cook.IsIdle);
	}

	/// The per-project store: absent on a fresh project, its sections then read as defaults.
	private void OpenProjectStore()
	{
		let context = mServices.Context;
		mStore = new Settings();
		if (ProjectEditorSettings.Load(mStore, mProject.EditorStateRoot(.. scope .())) case .Err(let error))
		{
			// NotFound is fine; anything else means the store loaded partially, since Settings
			// aborts at the first section it cannot make, and a later save would rewrite the
			// file from what is left, losing the layout, favourites or open pages.
			if (error != .NotFound)
				GlobalLog(.Error, "Editor: editor.project.settings.xml load FAILED (partial store), check for unregistered section types; later saves may drop sections");
		}
		context.ProjectEditorSettings = mStore;
		delete context.OnProjectEditorSettingsSaveRequested;
		context.OnProjectEditorSettingsSaveRequested = new () => { SaveStore(); };
		// The per-user pinned assets; the browser and picker surface them first.
		ProjectEditorSettings.ApplyFavorites(context, mStore);
		delete context.OnFavoritesChanged;
		context.OnFavoritesChanged = new () =>
			{
				if ((mProject != null) && (mStore != null))
				{
					ProjectEditorSettings.CaptureFavorites(mServices.Context, mStore);
					mServices.Context.RequestProjectEditorSettingsSave();
				}
			};
	}

	/// The project's resources, attached to the embedded runtime (which registers the engine's
	/// factories into it), decoding on the editor's task pool. They read the project's cooked
	/// products and, beneath them, the authored records a factory here declares (a prefab),
	/// which only the sources hold: the manager answers which, from its factories at each
	/// lookup, and Close takes that answer back before the manager goes.
	private void AttachResources()
	{
		let view = mProject.ResourceDb;
		mResources = new ResourceManager(view, mServices.Context.Tasks);
		// What nothing has held for a while is released; the scenes (every page's and a run's) say
		// what they use, and a page holds what it shows directly.
		mResources.SetUnusedFrames(ResourceManager.cApplicationUnusedFrames);
		Sedulous.Scene.Scene.HoldResources(mResources);
		let resources = mResources;
		view.SetFallthrough(new [=resources] (storedTypeName) => resources.ReadsAuthoredRecord(storedTypeName));
		// An asset with a source and no product yet (an uncooked project's first open) waits for
		// the cook: the page that binds it says so once (EditorPages.CookMissing) instead of a
		// warning per reference. A reference to no source at all still warns.
		let project = mProject;
		mResources.SetAwaitsBuild(new [=project](id) => (project.CookedDb.GetInstance(id) == null) && (project.SourceDb.GetInstance(id) != null));
		mServices.Context.Resources = mResources;
		if (mServices.EmbeddedApp != null)
			mServices.EmbeddedApp.AttachResourceManager(mResources, mServices.EmbeddedHost);
	}

	/// The cook over the project, and how the context reaches it.
	private void StartCook()
	{
		let context = mServices.Context;
		let cook = mServices.Cook;
		let builders = mServices.Builders;
		cook.Initialize(mProject, builders);
		cook.SetTasks(context.Tasks, context.WatchLane); // the watchers' sweeps off the frame
		// Pages request re-cooks after saving builder-backed assets.
		delete context.OnCookRequested;
		context.OnCookRequested = new [=cook](rebuild) => { cook.RequestCook(rebuild); };
		// Cook-gated starts (play waits for the cook): anything in flight, or a request still
		// waiting to re-issue.
		delete context.CookBusy;
		context.CookBusy = new [=cook]() => cook.IsReady && !cook.IsIdle;
		// A view drawn before the project was cooked (a scene's thumbnail) asks for what it shows,
		// and waits while the cook has not made it. A cook that ran and failed is not waited on.
		let project = mProject;
		delete context.AwaitsCook;
		context.AwaitsCook = new [=project, =cook](id) =>
			{
				if (!cook.IsReady || !cook.IsIdle)
					return false;
				let source = project.SourceDb.GetInstance(id);
				return (source != null) && (cook.BadgeFor(source) == .Missing);
			};
		delete context.OnCookRequestedFor;
		context.OnCookRequestedFor = new [=cook](roots) => { cook.RequestCookFor(roots, false); };
		delete context.SourceAssetTypesOf;
		context.SourceAssetTypesOf = new [=builders](product, outAssets) => SceneReference.SourceAssetTypesFor(builders, product, outAssets);
		// The build lane's work (an export, an import's writes) reads the databases: mutations and
		// new cooks wait while it has any, as during a cook.
		delete cook.ExternalMutationLock;
		cook.ExternalMutationLock = new [=context]() => context.Tasks.IsLaneBusy(context.BuildLane);
		delete cook.OnCookFinished;
		cook.OnCookFinished = new () => { CookFinished(); };
		// What the settings name cooks though no record refers to it (a plugin's box sheet).
		delete cook.SettingsAssets;
		cook.SettingsAssets = new [=context] (outIds) =>
			{
				if (let project = context.Project)
					SettingFields.ForEachAsset(project.Settings, scope [&](key, id) => { if (id.IsSet) outIds.Add(id); });
				SettingFields.ForEachPluginAsset(context.Plugins, scope [&](plugin, key, id) => { if (id.IsSet) outIds.Add(id); });
			};
		// What changed under Content/ outside the editor reaches the open pages, the thumbnails and
		// the asset selection; the assets view follows the database's revision.
		delete cook.OnContentChanged;
		cook.OnContentChanged = new [=context](changes, removed) => { context.ApplyContentChanges(changes, removed); };
		// The code folders follow what the cook's sweep finds under Code/, and walk Plugins/
		// themselves.
		delete mCodeFolders;
		mCodeFolders = new CodeFolders(mProject.Directory);
		mCodeFolders.Start(context.Tasks, context.WatchLane);
		let folders = mCodeFolders;
		delete cook.OnSourcesSwept;
		cook.OnSourcesSwept = new [=folders](changed) => { folders.TakeSourceChanges(changed); };
	}

	/// Rebuilt products swap in behind their handles (live scenes see them, no reopen), then the
	/// game UI binds again (a fresh checkout's first cook makes what the open-time bind missed;
	/// AFTER the reload, since the game UI borrows the font product itself).
	private void CookFinished()
	{
		mServices.Thumbnails.InvalidateAll(); // recipe hashes moved; unchanged ones load from disk
		if (mResources != null)
		{
			for (let product in mServices.Cook.LastCookedProducts)
				mResources.Reload(product);
		}
		ApplyGameUiDefaults();
		CookRevealedReferences();
		CheckNamedBehaviors();
		if (mServices.OnCookFinished != null)
			mServices.OnCookFinished();
	}

	/// After the code changes, every behavior the project names is checked against it: each one no
	/// file or class provides is a warning in the Console, with where it is named, and the editor
	/// says how many.
	private void CheckNamedBehaviors()
	{
		let context = mServices.Context;
		if ((mProject == null) || (context.SceneRefScanner == null))
			return;
		SceneReferenceScanner scanner = scope (instance, db, refs) => { context.SceneRefScanner(instance, db, refs); };
		let missing = scope List<MissingBehavior>();
		defer { ClearAndDeleteItems!(missing); }
		if (!mBehaviorCheck.RunIfCodeChanged(mProject, context.Plugins, scanner, missing) || missing.IsEmpty)
			return;
		for (let entry in missing)
			GlobalLog(.Warning, "Editor: {}", NamedBehaviors.Describe(entry, .. scope .()));
		context.Notify(.Warning, scope $"The project names {missing.Count} behavior{(missing.Count == 1) ? "" : "s"} its code does not provide (see Console).");
	}

	/// The reload just now built products that may hold references no earlier bind could see (a
	/// terrain's splat weights): those with a source and no product cook next, as a page's open
	/// cooks what it binds, until a round reveals nothing new.
	private void CookRevealedReferences()
	{
		if ((mResources == null) || (mProject == null))
			return;
		let unresolved = scope List<Guid>();
		mResources.CollectUnresolved(unresolved);
		let project = mProject;
		let cook = mServices.Cook;
		let roots = scope List<Guid>();
		mReferenceRounds.Next(unresolved, scope [=project, =cook] (id) =>
			{
				let source = project.SourceDb.GetInstance(id);
				return (source != null) && (cook.BadgeFor(source) == .Missing);
			}, roots);
		if (roots.IsEmpty)
			return;
		GlobalLog(.Information, "Editor: {} more referenced assets wait for the cook", roots.Count);
		cook.RequestCookFor(roots);
	}
}
