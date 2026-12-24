using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.Resource;
using Sedulous.Settings;
using Sedulous.Mcp;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core;

/// The central service object handed to every page, panel and plugin: Sedulous's
/// EditorContext, Traktor's IEditor. Holds the open project, the registries, the open pages
/// and the active one, the global asset selection, the status sink, and the seams the
/// application and the subsystem editors wire. The per subsystem editor modules register
/// their factories here from their RegisterEditor; the statically assembled editor
/// executable calls those entry points.
///
/// Everything the app owns is BORROWED here: the project, the job service, the thumbnails,
/// the resources, the settings stores. The hooks are owned delegates the app assigns.
class EditorContext : IAssetEditSink
{
	public typealias OpenAssetInterceptor = delegate bool(Instance instance);
	public typealias ImportListener = delegate void(Instance instance, ImportOptions options);
	public typealias ThumbnailListener = delegate void(Guid id);

	private class InterceptorEntry
	{
		public uint64 Id;
		public OpenAssetInterceptor Fn ~ delete _;
	}

	private class ThumbnailEntry
	{
		public uint64 Id;
		public ThumbnailListener Fn ~ delete _;
	}

	private class PendingAssetEdit
	{
		/// The history of the page the edit belongs to: compared by reference only, never read
		/// (the page may be gone when its edits are dropped).
		public EditorCommandStack Owner;
		public Guid Id;
		public AssetEditPersist Persist ~ delete _;
	}

	// ---- borrowed services ----
	private EditorProject mProject = null;
	private ThumbnailService mThumbnails = null;
	private ResourceManager mResources = null;
	private Settings mProjectEditorSettings = null;
	private Settings mUserEditorSettings = null;

	// ---- owned state ----
	private ImporterRegistry mImporters = new .() ~ delete _;
	private EditorPageRegistry mPageRegistry = new .() ~ delete _;
	private EditorFilePageRegistry mFilePageRegistry = new .() ~ delete _;
	private ImportPreviewRegistry mImportPreviews = new .() ~ delete _;
	/// The editor's long work off the frame: the workers start with the
	/// first task.
	private TaskPool mTasks = new .(TaskPool.DefaultWorkerCount()) ~ delete _;
	/// The lane that changes the project, one task at a time so nothing races the content databases:
	/// imports' reads and writes, project operations, export. The cook gates its own changes on it
	/// being idle.
	private TaskLane mBuildLane = mTasks.CreateLane("Build");
	/// Short side work that must never wait behind the build lane (thumbnails, a font page's bake),
	/// one at a time.
	private TaskLane mLightLane = mTasks.CreateLane("Light");
	/// The cook's sweeps of Sources/ and Content/ for changes made outside, one at a time, never
	/// waiting behind the build lane or a batch of thumbnails.
	private TaskLane mWatchLane = mTasks.CreateLane("Watch");
	private AssetCreatorRegistry mCreators = new .() ~ delete _;
	private List<EditorSettingsContribution> mSettingsContributions = new .() ~ DeleteContainerAndItems!(_);
	private List<delegate void(McpServer server)> mMcpToolContributions = new .() ~ DeleteContainerAndItems!(_);
	private String mClipboardKind = new .() ~ delete _;
	private List<uint8> mClipboard = new .() ~ delete _;
	private List<Guid> mFavorites = new .() ~ delete _;
	private List<ImportListener> mImportListeners = new .() ~ DeleteContainerAndItems!(_);
	private List<EditorPage> mPages = new .() ~ DeleteContainerAndItems!(_);
	private EditorPage mActivePage = null;
	private EditorActionRegistry mActions = new .() ~ delete _;
	private Selection<Instance> mAssetSelection = new .() ~ delete _;
	private List<InterceptorEntry> mOpenInterceptors = new .() ~ DeleteContainerAndItems!(_);
	/// Also numbers the thumbnail listeners.
	private uint64 mNextInterceptorId = 0;
	private List<ThumbnailEntry> mThumbnailListeners = new .() ~ DeleteContainerAndItems!(_);
	private List<PendingAssetEdit> mPendingAssetEdits = new .() ~ DeleteContainerAndItems!(_);
	private List<ScriptBreakpoint> mBreakpoints = new .() ~ DeleteContainerAndItems!(_);
	private ScriptExecutionPoint mExecutionPoint = new .() ~ delete _;
	private uint64 mExecutionPointVersion = 0;

	public this()
	{
		// The nullary action calls (the menu bar, a chord, the MCP bridge) run over the active
		// page; a page's own toolbar names its page instead.
		mActions.ActiveSubject = new () => mActivePage;
	}

	// ---- events and seams the app or a plugin wires; all owned ----

	/// The open pages list or the active page changed.
	public delegate void() OnPagesChanged ~ delete _;
	/// Fired after the project settings are SAVED, the settings dialog invoking it through
	/// NotifyProjectSettingsChanged, so session state derived from them re-applies without
	/// a reopen.
	public delegate void() OnProjectSettingsChanged ~ delete _;
	/// A request for an incremental cook, wired by the app to its cook service. A page calls
	/// RequestCook after saving a builder backed asset so the product refreshes.
	public delegate void(bool rebuild) OnCookRequested ~ delete _;
	/// Whether a cook is running, wired by the app; a page that must not start against a
	/// half written cooked database polls it and defers. Unwired is never busy.
	public delegate bool() CookBusy ~ delete _;
	/// Whether an asset waits for the cook to make its product: it has a source the cook builds
	/// and no product, and no cook is running (one that failed is not waiting; it stays
	/// missing). Wired by the app to the project and its cook; unwired, nothing waits.
	public delegate bool(Guid id) AwaitsCook ~ delete _;
	/// Cook these assets and what they need, wired by the app to its cook service, for a view
	/// that shows them before the project was cooked (a scene's thumbnail).
	public delegate void(Span<Guid> roots) OnCookRequestedFor ~ delete _;
	/// The source asset types a resource reference to `product` takes, a picker's filter:
	/// wired by the app from its builders and the engine composition. Unwired (headless hosts,
	/// tests), a reference row keeps the list it was generated with.
	public delegate void(Type product, List<Type> outAssets) SourceAssetTypesOf ~ delete _;
	/// Transient status bar text.
	public delegate void(StringView text) OnStatus ~ delete _;
	/// A transient user facing notification, a toast. Unwired falls back to the status bar,
	/// so a page can Notify unconditionally.
	public delegate void(NoticeKind kind, StringView message) OnNotice ~ delete _;
	/// Opens the asset with this guid for editing: the app maps it to the instance and the
	/// SAME page path a browser double click takes.
	public delegate void(Guid id) OpenAsset ~ delete _;
	/// Opens a code file (a path on disk) at a 1-based line and column (0: the start) where the
	/// user's Code Editor preference says: an outside editor, or the built-in page. An empty file
	/// opens the project's Code/ folder. Wired by the app; may be unset.
	public delegate void(StringView file, uint32 line, uint32 column) OpenCode ~ delete _;
	/// Reveals the asset with this guid in the asset browser.
	public delegate void(Guid id) RevealAsset ~ delete _;

	// === Log references: what a log line points at, followed from the console ===

	/// Follows a reference of one kind: `open` is a double click, which opens what a click only
	/// selects (an asset's page). The reference is borrowed for the call.
	public typealias LogReferenceHandler = delegate void(LogReference reference, bool open);

	private LogReferenceRecognizers mLogRecognizers = new .() ~ delete _;
	private Dictionary<String, LogReferenceHandler> mLogHandlers = new .() ~ { for (let entry in _) { delete entry.key; delete entry.value; } delete _; };

	/// The recognizers that find references in a log line's text: the application adds the
	/// engine's for the open project; a plugin or a language adds its own.
	public LogReferenceRecognizers LogRecognizers => mLogRecognizers;

	/// Sets the handler for `kind`, TAKING OWNERSHIP of it and replacing any before it; null
	/// removes it.
	public void SetLogReferenceHandler(StringView kind, LogReferenceHandler handler)
	{
		if (mLogHandlers.GetAndRemoveAlt(kind) case .Ok(let removed))
		{
			delete removed.key;
			delete removed.value;
		}
		if (handler != null)
			mLogHandlers[new String(kind)] = handler;
	}

	/// Whether a handler follows `reference`'s kind (one without shows as text).
	public bool CanFollow(LogReference reference) => mLogHandlers.ContainsKeyAlt<StringView>(reference.Kind);

	/// Follows `reference` by its kind's handler; false when its kind has none.
	public bool FollowLogReference(LogReference reference, bool open)
	{
		if (!mLogHandlers.TryGetValueAlt<StringView>(reference.Kind, let handler))
			return false;
		handler(reference, open);
		return true;
	}
	/// Fired on every favorite toggle; the app persists to the project's Editor/ state.
	public delegate void() OnFavoritesChanged ~ delete _;
	/// The app's persist hook for the project editor settings.
	public delegate void() OnProjectEditorSettingsSaveRequested ~ delete _;
	/// Fired on every breakpoint toggle: the gutter repaints, a live run re-applies.
	public delegate void() OnBreakpointsChanged ~ delete _;
	/// The play in editor seam: makes the Game page. `newInstance` false reuses the app's
	/// primary application run; true spins up an additional one. `pieId` names the tab, the same
	/// id its dock panel persists under and the PIE tools address it by (`game-page`, then
	/// `game-page-1`, ...). Registered by the scene editor plugin; unset, the Game menu item
	/// notifies.
	public delegate EditorPage(bool newInstance, StringView pieId) GamePageFactory ~ delete _;
	/// The export seam: transcodes a scene or prefab instance's TEXT stream to the binary
	/// wire for staging. Registered by the scene editor plugin; false for a non scene
	/// instance or on failure, and the exporter then stages the source verbatim. MAIN
	/// THREAD only.
	public delegate bool(Instance instance, List<uint8> outBytes) SceneStreamStager ~ delete _;
	/// The export reachability seam: what a scene or prefab references, for the export closure
	/// and the project's checks: its component resource Refs, its nested prefab instance ids and
	/// the behaviors it names by key, into `outReferences`. Registered by the scene editor plugin.
	/// MAIN THREAD only, which is why the editor pre-scans on the main thread and hands the set to
	/// the background job.
	public delegate bool(Instance instance, ContentDatabase db, SceneReferences outReferences) SceneRefScanner ~ delete _;
	/// The debugger's value lookup for hover inspection: an identifier's display text,
	/// "value : Type", or empty when unavailable. Installed by the Game page for the run.
	public delegate void(StringView identifier, String outText) ScriptValueProbe ~ delete _;

	// ---- project and services ----

	/// The app owns the project; the context borrows it. Null is no project open.
	public void SetProject(EditorProject project)
	{
		mProject = project;
		mAssetSelection.Clear();
	}

	public EditorProject Project => mProject;

	/// The process's plugin host, which enabled the project's plugins; null where none does.
	/// Project Settings reports each entry against it and edits the settings it holds. BORROWED:
	/// the application owns it.
	public Sedulous.Runtime.PluginHost Plugins;
	/// The export hooks the project's plugins added, which the editor's exports run; null while no
	/// project is open. BORROWED: the session's.
	public ExportPluginServices ExportHooks;

	/// The build lane of Tasks: the project's changes, one at a time.
	public TaskLane BuildLane => mBuildLane;
	/// The light lane of Tasks: side work, one at a time, never behind the build lane.
	public TaskLane LightLane => mLightLane;
	/// The watch lane of Tasks: the cook's sweeps for outside changes, one at a time.
	public TaskLane WatchLane => mWatchLane;

	/// The app's thumbnail service, borrowed; null in a headless context.
	public ThumbnailService Thumbnails
	{
		get => mThumbnails;
		set => mThumbnails = value;
	}

	/// The runtime products over the project's cooked database and its authored records
	/// (EditorProject.ResourceDb), owned by the application and made at project open; pages
	/// resolve scene refs and the pickers bind through it.
	public ResourceManager Resources
	{
		get => mResources;
		set => mResources = value;
	}

	/// The importers, OS file to Sources/ plus a typed asset instance; registered by the
	/// executable.
	public ImporterRegistry Importers => mImporters;

	/// The PER PROJECT editor state store, <project>/Editor/: the dock layout, favorites,
	/// open pages, per page preferences. Borrowed for the lifetime of the open project.
	/// Pages mutate their section then RequestProjectEditorSettingsSave.
	public Settings ProjectEditorSettings
	{
		get => mProjectEditorSettings;
		set => mProjectEditorSettings = value;
	}

	/// The PER USER editor settings store. Borrowed; domains keep their OWN typed sections
	/// in it, the app never learning their shapes.
	public Settings UserEditorSettings
	{
		get => mUserEditorSettings;
		set => mUserEditorSettings = value;
	}

	public void RequestProjectEditorSettingsSave()
	{
		if (OnProjectEditorSettingsSaveRequested != null)
			OnProjectEditorSettingsSaveRequested();
	}

	public void NotifyProjectSettingsChanged()
	{
		if (OnProjectSettingsChanged != null)
			OnProjectSettingsChanged();
	}

	public void RequestCook(bool rebuild = false)
	{
		if (OnCookRequested != null)
			OnCookRequested(rebuild);
	}

	public bool IsCookBusy => (CookBusy != null) ? CookBusy() : false;

	public bool WaitsForCook(Guid id) => (AwaitsCook != null) ? AwaitsCook(id) : false;

	public void RequestCookFor(Span<Guid> roots)
	{
		if ((OnCookRequestedFor != null) && !roots.IsEmpty)
			OnCookRequestedFor(roots);
	}

	/// TAKES OWNERSHIP.
	public void RegisterEditorSettingsContribution(EditorSettingsContribution contribution)
	{
		mSettingsContributions.Add(contribution);
	}

	/// Removes a category's preferences (the plugin that added them unloading).
	public void RemoveEditorSettingsContribution(StringView category)
	{
		for (int i = mSettingsContributions.Count - 1; i >= 0; i--)
		{
			if (mSettingsContributions[i].Category == category)
			{
				delete mSettingsContributions[i];
				mSettingsContributions.RemoveAt(i);
			}
		}
	}

	public List<EditorSettingsContribution> EditorSettingsContributions => mSettingsContributions;

	/// Domain contributed MCP tools: a domain's RegisterEditor (the scene editor, ...) registers
	/// what only IT can serve over the live editor (the selection, simulate); the MCP host
	/// applies every contribution to its server when it starts. Registered at boot, before any
	/// host exists, like the settings contributions. TAKES OWNERSHIP.
	public void RegisterMcpToolContribution(delegate void(McpServer server) contribution)
	{
		mMcpToolContributions.Add(contribution);
	}

	/// Applies every contribution, in registration order, to a host's server.
	public void ApplyMcpToolContributions(McpServer server)
	{
		for (let contribution in mMcpToolContributions)
			contribution(server);
	}

	public int McpToolContributionCount => mMcpToolContributions.Count;

	// ---- pending asset edits: a viewport tool edits a cooked product live and registers
	// the closure persisting it back to its SOURCE, for the page whose history holds the
	// edit's undo; that page's save (SavePage) drains them, its Discard (DiscardPage) or its
	// close without saving drops them ----

	/// The last edit per page and asset wins. A nil id, a null closure (an in memory asset with
	/// no source) or no owner registers nothing.
	public void RegisterAssetEdit(EditorCommandStack owner, Guid assetId, AssetEditPersist persist)
	{
		if ((owner == null) || !assetId.IsSet || (persist == null))
		{
			delete persist;
			return;
		}
		for (let edit in mPendingAssetEdits)
		{
			if ((edit.Owner === owner) && (edit.Id == assetId))
			{
				delete edit.Persist;
				edit.Persist = persist;
				return;
			}
		}
		let edit = new PendingAssetEdit();
		edit.Owner = owner;
		edit.Id = assetId;
		edit.Persist = persist;
		mPendingAssetEdits.Add(edit);
	}

	/// Whether the page whose history is `owner` has edits waiting for its save.
	public bool HasPendingAssetEdits(EditorCommandStack owner)
	{
		for (let edit in mPendingAssetEdits)
		{
			if (edit.Owner === owner)
				return true;
		}
		return false;
	}

	/// The pending edits of the page whose history is `owner`, taken out of the list into
	/// `outEdits` (the caller's to delete).
	private void TakeAssetEdits(EditorCommandStack owner, List<PendingAssetEdit> outEdits)
	{
		for (int i = 0; i < mPendingAssetEdits.Count;)
		{
			if (mPendingAssetEdits[i].Owner === owner)
			{
				outEdits.Add(mPendingAssetEdits[i]);
				mPendingAssetEdits.RemoveAt(i);
			}
			else
			{
				i++;
			}
		}
	}

	/// Runs and clears the pending edits of the page whose history is `owner`, persisting through
	/// `db`; requests a recook when any succeeded. The first failure is reported, every edit
	/// still attempted.
	public Result<void, ErrorCode> DrainAssetEdits(ContentDatabase db, EditorCommandStack owner)
	{
		// Taken out first: a persist may register again (it should not, but the list must not
		// move under the loop).
		let pending = scope List<PendingAssetEdit>();
		defer { ClearAndDeleteItems(pending); }
		TakeAssetEdits(owner, pending);
		if (pending.IsEmpty)
			return .Ok;
		Result<void, ErrorCode> result = .Ok;
		bool anyOk = false;
		for (let edit in pending)
		{
			let outcome = edit.Persist(db);
			if (outcome case .Ok)
				anyOk = true;
			else if (result case .Ok)
				result = outcome;
		}
		if (anyOk)
			RequestCook(false);
		return result;
	}

	/// Drops the pending edits of the page whose history is `owner`, unwritten. The live products
	/// they changed are built again from what was cooked, so no page shows an edit its file does
	/// not hold.
	public void DropAssetEdits(EditorCommandStack owner)
	{
		let dropped = scope List<PendingAssetEdit>();
		defer { ClearAndDeleteItems(dropped); }
		TakeAssetEdits(owner, dropped);
		// The edit is in the live product, which every page showing it shares: build it again
		// from what was cooked, which is what the file held at its last save.
		if (mResources != null)
		{
			for (let edit in dropped)
				mResources.Reload(edit.Id);
		}
	}

	// ---- notices ----

	public void SetStatus(StringView text)
	{
		if (OnStatus != null)
			OnStatus(text);
	}

	/// An asset's display name for a reference row: its name, "(none)" for nil, and
	/// "(missing)" for an id the open project does not have (a dangling reference).
	public void AssetNameFor(Guid id, String outName)
	{
		if (id.IsNil)
		{
			outName.Set("(none)");
			return;
		}
		if (Project != null)
		{
			if (let instance = Project.SourceDb.GetInstance(id))
			{
				outName.Set(instance.Name);
				return;
			}
		}
		outName.Set("(missing)");
	}

	/// An error or a warning ALWAYS reaches the log too: a toast is transient, and a failure
	/// a user reports from memory must be reconstructable from the log.
	public void Notify(NoticeKind kind, StringView message)
	{
		if (kind == .Error)
			GlobalLog(.Error, "Editor: {}", message);
		else if (kind == .Warning)
			GlobalLog(.Warning, "Editor: {}", message);
		if (OnNotice != null)
			OnNotice(kind, message);
		else
			SetStatus(message);
	}

	// ---- asset open interception: a claimant, the scene page for animation clips into its
	// animation bar say, sees an OpenAsset BEFORE it routes to a page; newest first ----

	/// TAKES OWNERSHIP; remove with the returned id when the claimant dies.
	public uint64 AddOpenAssetInterceptor(OpenAssetInterceptor interceptor)
	{
		let entry = new InterceptorEntry();
		entry.Id = ++mNextInterceptorId;
		entry.Fn = interceptor;
		mOpenInterceptors.Add(entry);
		return entry.Id;
	}

	public void RemoveOpenAssetInterceptor(uint64 id)
	{
		for (int i < mOpenInterceptors.Count)
		{
			if (mOpenInterceptors[i].Id == id)
			{
				delete mOpenInterceptors[i];
				mOpenInterceptors.RemoveAt(i);
				return;
			}
		}
	}

	// ---- thumbnail readiness: the thumbnail service only queues a missing thumbnail, so a
	// view showing one (the asset picker, the assets browser) hears here when it lands ----

	/// TAKES OWNERSHIP; remove with the returned id when the listener goes.
	public uint64 AddThumbnailListener(ThumbnailListener listener)
	{
		let entry = new ThumbnailEntry();
		entry.Id = ++mNextInterceptorId;
		entry.Fn = listener;
		mThumbnailListeners.Add(entry);
		return entry.Id;
	}

	public void RemoveThumbnailListener(uint64 id)
	{
		for (int i < mThumbnailListeners.Count)
		{
			if (mThumbnailListeners[i].Id == id)
			{
				delete mThumbnailListeners[i];
				mThumbnailListeners.RemoveAt(i);
				return;
			}
		}
	}

	public int ThumbnailListenerCount => mThumbnailListeners.Count;

	/// A thumbnail finished: every listener hears its asset's id.
	public void NotifyThumbnailReady(Guid id)
	{
		for (let entry in mThumbnailListeners)
		{
			if (entry.Fn != null)
				entry.Fn(id);
		}
	}

	public bool TryInterceptOpenAsset(Instance instance)
	{
		for (int i = mOpenInterceptors.Count - 1; i >= 0; i--)
			if ((mOpenInterceptors[i].Fn != null) && mOpenInterceptors[i].Fn(instance))
				return true;
		return false;
	}

	// ---- registries ----

	public EditorPageRegistry Pages => mPageRegistry;
	/// The pages that open a file under Code/ by its path (a script's code page).
	public EditorFilePageRegistry FilePages => mFilePageRegistry;
	/// The import window's previews, by asset type: a domain registers one beside its page.
	public ImportPreviewRegistry ImportPreviews => mImportPreviews;
	/// The editor's long work off the frame: the import previews' reads, cooks, imports, exports.
	/// The host pumps it each frame, which runs the completions.
	public TaskPool Tasks => mTasks;

	/// File > New's creators, every pipeline domain's (PipelineRegistration.RegisterAllCreators
	/// fills it); the host runs one and does what follows a creation.
	public AssetCreatorRegistry Creators => mCreators;

	// ---- favorites: pinned instances the browser and the pickers surface first ----

	public bool IsFavorite(Guid id)
	{
		for (let favorite in mFavorites)
			if (favorite == id)
				return true;
		return false;
	}

	public void ToggleFavorite(Guid id)
	{
		for (int i < mFavorites.Count)
		{
			if (mFavorites[i] == id)
			{
				mFavorites.RemoveAt(i);
				if (OnFavoritesChanged != null)
					OnFavoritesChanged();
				return;
			}
		}
		mFavorites.Add(id);
		if (OnFavoritesChanged != null)
			OnFavoritesChanged();
	}

	public List<Guid> Favorites => mFavorites;

	public void SetFavorites(Span<Guid> favorites)
	{
		mFavorites.Clear();
		mFavorites.AddRange(favorites);
	}

	// ---- the editor clipboard, one typed slot across pages: entity subtrees, components.
	// `kind` says what the bytes are; a consumer checks it before parsing ----

	public void SetClipboard(StringView kind, Span<uint8> data)
	{
		mClipboardKind.Set(kind);
		mClipboard.Clear();
		mClipboard.AddRange(data);
	}

	/// SetClipboard for a copy the USER asked for: a toast says what was copied.
	public void CopyToEditorClipboard(StringView kind, Span<uint8> data, StringView what)
	{
		SetClipboard(kind, data);
		Notify(.Success, scope $"Copied {what}");
	}

	/// Puts text on the OS clipboard and says so: every copy the user asks for announces
	/// itself, "Copied <what>", so they know it took. No clipboard (a headless view) is a
	/// warning instead; the GUI's clipboard takes text without a verdict. `clipboard` is
	/// BORROWED and may be null.
	public bool CopyText(Sedulous.GUI.IClipboard clipboard, StringView text, StringView what)
	{
		if (clipboard == null)
		{
			Notify(.Warning, scope $"Could not copy {what} to the clipboard");
			return false;
		}
		clipboard.SetText(text);
		Notify(.Success, scope $"Copied {what}");
		return true;
	}

	public StringView ClipboardKind => mClipboardKind;

	/// The bytes when the slot holds `kind`, else empty.
	public Span<uint8> ClipboardData(StringView kind) => (mClipboardKind == kind) ? Span<uint8>(mClipboard.Ptr, mClipboard.Count) : Span<uint8>();

	// ---- open pages ----

	/// Opens, or focuses, a page editing `instance`: an existing page for the instance is
	/// activated; otherwise the registry's nearest type factory creates one. Null when no
	/// factory matches or the instance's type is not one the registry can resolve.
	public EditorPage OpenPage(Instance instance)
	{
		for (let page in mPages)
		{
			if (page.InstanceId == instance.Id)
			{
				SetActivePage(page);
				return page;
			}
		}
		let factory = mPageRegistry.FindFactory(instance.TypeName);
		if (factory == null)
			return null;
		let page = factory.CreatePage(this, instance);
		if (page == null)
			return null;
		page.InstanceId = instance.Id;
		page.[Friend]mFactoryKey = mPageRegistry.FindFactoryKey(instance.TypeName);
		mPages.Add(page);
		mActivePage = page;
		NotifyPagesChanged();
		return page;
	}

	/// Adopts an instance LESS page, the Game tab, TAKING OWNERSHIP: the same ownership and
	/// active page flow as OpenPage, the caller having constructed it.
	public EditorPage AdoptPage(EditorPage page)
	{
		if (page == null)
			return null;
		mPages.Add(page);
		mActivePage = page;
		NotifyPagesChanged();
		return page;
	}

	/// Closes and deletes a page; the caller save prompts a dirty one first.
	public void ClosePage(EditorPage page)
	{
		for (int i < mPages.Count)
		{
			if (mPages[i] == page)
			{
				// A page closed with edits unsaved: what its tools edited live goes with them.
				DropAssetEdits(page.Commands);
				if (mActivePage == page)
					mActivePage = (mPages.Count > 1) ? mPages[(i + 1 < mPages.Count) ? i + 1 : i - 1] : null;
				mPages.RemoveAt(i);
				delete page;
				NotifyPagesChanged();
				return;
			}
		}
	}

	/// Closes every open page the factory `key` made (logging one with unsaved edits), then removes
	/// the factory from the page registry: a plugin's Editor part calls it as it unloads, so no
	/// page is left running its code. Its type then opens through the next nearest factory.
	public void RemovePageFactory(uint64 key)
	{
		if (key == 0)
			return;
		for (int i = mPages.Count; i > 0; i--)
		{
			let page = mPages[i - 1];
			if (page.FactoryKey != key)
				continue;
			if (page.IsDirty)
				GlobalLog(.Warning, "Editor: page '{}' closed with unsaved edits: the plugin that edits it was unloaded", page.Title);
			ClosePage(page);
		}
		mPageRegistry.Unregister(key);
	}

	public List<EditorPage> OpenPages => mPages;

	/// The source asset changed OUTSIDE its page (an apply to prefab, a regenerated model
	/// prefab or scene, an agent's write over MCP): its loaded resource, an authored record's
	/// (ReloadAuthoredResource), reads it again, and every open page editing it is told
	/// (EditorPage.OnAssetExternallyModified) and refreshes by its own rule. Returns how many
	/// pages were told.
	public int NotifyAssetExternallyModified(Guid assetId)
	{
		ReloadAuthoredResource(assetId);
		int told = 0;
		for (let page in mPages)
		{
			if (page.InstanceId == assetId)
			{
				page.[Friend]ForgetAssetDeleted(); // modified is there: a deleted asset came back
				page.OnAssetExternallyModified();
				told++;
			}
		}
		return told;
	}

	/// The source asset's file went OUTSIDE the editor (a pull, another tool) and the source
	/// database let its record go: every open page editing it is told (EditorPage.OnAssetDeleted)
	/// and stays open, marked unsaved, so its content can be saved again, which writes the file
	/// back where it was (SavePage); the asset's thumbnail goes, and the asset selection lets the
	/// record go. `recordPath` ("group/name") and `typeName` are where it lived and what it was;
	/// `former` is the record the database dropped, FREED, compared and never read (null: none
	/// held). The loaded resource of an authored record (a prefab) is evicted, so a spawn of it
	/// is refused rather than served from memory, and a held reference reads unbound until the
	/// record comes back. Returns how many pages were told.
	public int NotifyAssetDeleted(Guid assetId, StringView recordPath, StringView typeName, Instance former = null)
	{
		if ((mResources != null) && mResources.ReadsAuthoredRecord(typeName))
			mResources.Evict(assetId);
		if (mThumbnails != null)
			mThumbnails.Invalidate(assetId);
		if (former != null)
			mAssetSelection.Remove(former);
		int told = 0;
		for (let page in mPages)
		{
			if (page.InstanceId != assetId)
				continue;
			page.[Friend]NoteAssetDeleted(recordPath, typeName);
			page.MarkDirty();
			page.OnAssetDeleted();
			Notify(.Warning, scope $"'{page.Title}' was deleted on disk. It stays open; saving it writes it back.");
			told++;
		}
		return told;
	}

	/// The loaded resource of an authored record (a prefab) reads its record again, after a
	/// write to it: a page's own save, or a change from outside. Its handle is rebuilt in place,
	/// so what holds it sees the new content, and one that was evicted comes back. Only an
	/// authored record's: a cooked product is reloaded when its cook finishes, and until then
	/// its product has not changed. Nothing without a resource manager or a loaded handle.
	public void ReloadAuthoredResource(Guid assetId)
	{
		if ((mResources == null) || (mResources.FindHandle(assetId) == null))
			return;
		let database = mResources.Database;
		let record = (database != null) ? database.GetInstance(assetId) : null;
		if ((record != null) && mResources.ReadsAuthoredRecord(record.TypeName))
			mResources.Reload(assetId);
	}

	/// What the Content/ watcher found changed outside the editor, the source database brought in
	/// line already (EditorCookService.OnContentChanged): each record changed or added has its
	/// thumbnail dropped and its open pages told (NotifyAssetExternallyModified: they reload, or
	/// warn with unsaved edits); each removed one goes through NotifyAssetDeleted. A record is
	/// told once.
	public void ApplyContentChanges(ContentChanges changes, Span<ContentWatcher.RemovedRecord> removed)
	{
		for (let id in changes.Changed)
		{
			if (changes.Removed.Contains(id) || changes.Added.Contains(id))
				continue;
			if (mThumbnails != null)
				mThumbnails.Invalidate(id);
			NotifyAssetExternallyModified(id);
		}
		for (let id in changes.Added)
		{
			if (mThumbnails != null)
				mThumbnails.Invalidate(id);
			NotifyAssetExternallyModified(id);
		}
		for (let record in removed)
			NotifyAssetDeleted(record.Id, record.Path, record.TypeName, record.Former);
	}

	/// Saves `page` (Save), first putting back the record of an asset whose file went outside the
	/// editor (EditorPage.IsAssetDeleted): at its old place, with its identity and type, so what
	/// referred to it does again; the save writes its file. A save that fails takes the record out
	/// again. Refused, said, when another asset has taken the place: Save As keeps the content.
	/// What the page's tools edited live in other assets (a terrain's heights) is written after
	/// its own file, whether or not that was.
	public Result<void, ErrorCode> SavePage(EditorPage page)
	{
		let saved = SavePageItself(page);
		if ((mProject == null) || !HasPendingAssetEdits(page.Commands))
			return saved;
		let persisted = DrainAssetEdits(mProject.SourceDb, page.Commands);
		if (persisted case .Err)
			GlobalLog(.Error, "Editor: '{}': writing what its tools edited in other assets failed", page.Title);
		return (saved case .Ok) ? persisted : saved;
	}

	/// Puts `page` back to its last save (EditorPage.DiscardChanges) and drops the live asset
	/// edits it made since. False, with everything kept, when the page could not.
	public bool DiscardPage(EditorPage page)
	{
		if (!page.DiscardChanges())
			return false;
		DropAssetEdits(page.Commands);
		return true;
	}

	/// SavePage's write of the page's own file.
	private Result<void, ErrorCode> SavePageItself(EditorPage page)
	{
		if (!page.IsAssetDeleted || (mProject == null))
			return page.Save();
		let db = mProject.SourceDb;
		if (db.GetInstance(page.InstanceId) != null)
		{
			page.[Friend]ForgetAssetDeleted(); // back on disk already
			return page.Save();
		}
		let path = page.DeletedRecordPath;
		var group = db.RootGroup;
		var name = path;
		let slash = path.LastIndexOf('/');
		if (slash >= 0)
		{
			for (let part in StringView(path, 0, slash).Split('/'))
			{
				if (!part.IsEmpty)
					group = group.CreateGroup(part);
			}
			name = StringView(path, slash + 1);
		}
		if (group.GetInstance(name) != null)
		{
			Notify(.Warning, scope $"'{page.Title}' was deleted on disk and another asset is at '{path}' now: Save As keeps it.");
			return .Err(.AlreadyExists);
		}
		let restored = group.CreateInstanceWithId(page.InstanceId, name, page.DeletedTypeName);
		let saved = page.Save();
		if (saved case .Err)
		{
			db.DeleteInstance(restored.Id).IgnoreError();
			return saved;
		}
		page.[Friend]ForgetAssetDeleted();
		return saved;
	}

	public EditorPage ActivePage => mActivePage;

	/// Raises a page's panel so the user (and its viewport) can see it: the app wires this to
	/// its dock, since the context owns no panels. OWNED; null in a headless context.
	public delegate void(EditorPage page) OnRevealPage ~ delete _;

	/// Makes `page` the active page AND brings its panel to front. SetActivePage alone does not
	/// raise a background dock tab, and a hidden page's viewport never renders. Null clears the
	/// active page and raises nothing.
	public void RevealPage(EditorPage page)
	{
		SetActivePage(page);
		if ((page != null) && (OnRevealPage != null))
			OnRevealPage(page);
	}

	public void SetActivePage(EditorPage page)
	{
		if (mActivePage == page)
			return;
		mActivePage = page;
		NotifyPagesChanged();
	}

	// ---- actions ----

	/// The editor's actions (see EditorActions): registered in the composition roots, every
	/// surface built from them, executed through them. Edit > Undo and Redo are the edit.undo
	/// and edit.redo actions over the subject page's own stack.
	public EditorActionRegistry Actions => mActions;

	// ---- selection ----

	/// The global asset selection, the browser's and the pickers'. Entity selection is per
	/// scene page.
	public Selection<Instance> AssetSelection => mAssetSelection;

	// ---- import notifications: a step above the importer's layer, model to prefab say ----

	/// TAKES OWNERSHIP. Fired by the import flow AFTER the importer returned; `options` is
	/// the dialog edited options, null when none.
	public void AddImportListener(ImportListener listener)
	{
		mImportListeners.Add(listener);
	}

	public void NotifyImported(Instance instance, ImportOptions options)
	{
		for (let listener in mImportListeners)
			listener(instance, options);
	}

	// ---- script breakpoints and the execution point ----

	public void ToggleBreakpoint(StringView file, int32 line)
	{
		for (int i < mBreakpoints.Count)
		{
			if ((mBreakpoints[i].Line == line) && (mBreakpoints[i].File == file))
			{
				delete mBreakpoints[i];
				mBreakpoints.RemoveAt(i);
				if (OnBreakpointsChanged != null)
					OnBreakpointsChanged();
				return;
			}
		}
		mBreakpoints.Add(new ScriptBreakpoint(file, line));
		if (OnBreakpointsChanged != null)
			OnBreakpointsChanged();
	}

	public bool HasBreakpoint(StringView file, int32 line)
	{
		for (let breakpoint in mBreakpoints)
			if ((breakpoint.Line == line) && (breakpoint.File == file))
				return true;
		return false;
	}

	public List<ScriptBreakpoint> Breakpoints => mBreakpoints;

	public void SetScriptExecutionPoint(StringView file, int32 line)
	{
		mExecutionPoint.File.Set(file);
		mExecutionPoint.Line = line;
		mExecutionPoint.Active = true;
		mExecutionPointVersion++;
	}

	public void ClearScriptExecutionPoint()
	{
		if (!mExecutionPoint.Active)
			return;
		mExecutionPoint.Active = false;
		mExecutionPointVersion++;
	}

	public ScriptExecutionPoint ScriptExecution => mExecutionPoint;
	/// Stamped on every set and clear so a consumer polls cheaply per frame.
	public uint64 ScriptExecutionVersion => mExecutionPointVersion;

	private void NotifyPagesChanged()
	{
		if (OnPagesChanged != null)
			OnPagesChanged();
	}
}
