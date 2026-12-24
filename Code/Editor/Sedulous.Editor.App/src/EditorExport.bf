using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Resource;
using Sedulous.Settings;
using Sedulous.Pipeline.Core;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Engine.Project; // ProjectLayout.DistDir: where exports go

namespace Sedulous.Editor.App;

/// What an EditorExport works over. The services are borrowed for its life; the strings and
/// the delegate are its own.
class EditorExportServices
{
	/// Where it says what happened (Notify, SetStatus), and the scene stager and reference
	/// scanner, when wired.
	public EditorContext Context = null;
	public EditorCookService Cook = null;
	/// The pool and lane the export runs on (the context's build lane). Borrowed.
	public TaskPool Tasks = null;
	public TaskLane Lane = .Shared;
	public BuilderRegistry Builders = null;
	/// The per-user editor settings: the templates root override. Null reads as no override.
	public Settings UserSettings = null;
	/// The engine data root; the shader cook reads <DataRoot>/Shaders.
	public String DataRoot = new .() ~ delete _;
	/// The export was written to `folder` (the application offers to open it). Owned.
	public delegate void(StringView folder) OnExported ~ delete _;
	/// Asks the user for a name or a secret (the keystore's password an Android export signs
	/// with); it takes the request. Owned; null asks nothing.
	public delegate void(NameRequest request) AskName ~ delete _;
}

/// Project > Export, out of the application: the same
/// ExportOne and ExportAll the export CLI calls, in two phases so the UI never freezes. An
/// export asked for waits for a background cook through the cook service; once it is done the
/// scenes' text sources are transcoded to the wire and, when a preset prunes to what is
/// reachable, the reachable closure found, both on the main thread (they load scenes), then
/// the cook-free pack, stage and player copy run as a job, reader-only. It also keeps the
/// presets the Export dialog edits, finds the templates (the user's override, else the
/// environment's, else the user data's) and reports the resource manager's live products to
/// the log.
///
/// The running job reads this object's scene streams and presets, so the owner shuts the job
/// service down, or stops pumping it, before this goes.
class EditorExport
{
	/// An export waiting on its pre-cook: Run records it, Pump submits the job once the cook
	/// finishes.
	private class Pending
	{
		public String PresetName = new .() ~ delete _;
		public bool All = false;
		public bool WaitingCook = false;
		public bool Active = false;
		/// The cook service's Revision last counted.
		public uint64 CookRevision = 0;
		/// Items the cooks it waited on failed, and sources they could not read.
		public int Failed = 0;
		public int Unreadable = 0;
	}

	private EditorExportServices mServices ~ delete _;
	/// Borrowed: the session's.
	private EditorProject mProject = null;
	private Pending mPending = new .() ~ delete _;
	/// Backs the Export dialog.
	private ExportPresetsController mPresetsController = new .() ~ delete _;
	/// The running job's transcoded scenes; the map owns its lists.
	private Dictionary<Guid, List<uint8>> mSceneStreams = new .() ~ { for (let e in _) delete e.value; delete _; };
	/// The running job's presets, loaded on the main thread.
	private ExportPresetSet mPresets = new .() ~ delete _;
	/// The running job's reachable closure.
	private List<Guid> mReachableRoots = new .() ~ delete _;
	/// True when the pre-scan ran; otherwise no pruning this run.
	private bool mReachableValid = false;
	/// The running job's reach for presets that do not prune, in a project with plugin content.
	private List<Guid> mContentReach = new .() ~ delete _;
	private bool mContentReachValid = false;

	/// TAKES OWNERSHIP of the services.
	public this(EditorExportServices services)
	{
		mServices = services;
	}

	/// The project it exports (null between projects), its presets read from it (its
	/// export_presets.xml, else the default one), as the old editor read them when its Export
	/// dialog opened: they were saved and never read back, so a restart lost them.
	public void SetProject(EditorProject project)
	{
		mProject = project;
		if (mProject == null)
			return;
		let projectFs = scope NativeFileSystem(mProject.Directory);
		mPresetsController.Load(projectFs);
	}

	/// Exports `presetName`, or every preset when `all`: a background cook first, then the
	/// job, which Pump submits once the cook is done.
	public void Run(StringView presetName, bool all)
	{
		let context = mServices.Context;
		if (mProject == null)
		{
			context.Notify(.Info, "Open a project first.");
			return;
		}
		if (mServices.Tasks.IsLaneBusy(mServices.Lane) || mPending.Active)
		{
			context.Notify(.Info, "An export is already in progress.");
			return;
		}
		// An Android app signed with a release keystore needs its password, which no preset holds:
		// asked for here when the environment lacks it, and kept in this editor's environment,
		// where the export's Gradle build reads it, until the editor closes.
		if (NeedsKeystorePassword(presetName, all) && (mServices.AskName != null))
		{
			let request = new NameRequest();
			request.Title.Set("Keystore Password");
			request.Accept.Set("Export");
			request.Secret = true;
			request.Refusal = new (text, outWhy) => { if (text.IsEmpty) outWhy.Append("Type the keystore's password."); };
			request.Describe = new (text, outText) => { outText.Append("Signs the Android app; kept until the editor closes, never saved."); };
			let name = new String(presetName);
			// The delegate owns the name: a prompt cancelled never calls it, and deletes it unasked.
			request.Accepted = new [=this, =name, =all] (password) =>
				{
					Environment.SetEnvironmentVariable(ExportAndroid.cStorePasswordVariable, password);
					Run(name, all);
				} ~ delete name;
			mServices.AskName(request);
			return;
		}
		mPending.PresetName.Set(presetName);
		mPending.All = all;
		mPending.WaitingCook = true;
		mPending.Active = true;
		mPending.CookRevision = mServices.Cook.Revision;
		mPending.Failed = 0;
		mPending.Unreadable = 0;
		context.Notify(.Info, "Cooking before export...");
		mServices.Cook.RequestCook(false); // the safe background cook; Pump submits the job after it
	}

	/// An export asked for and not yet handed to the jobs.
	public bool IsPending => mPending.Active;

	/// Whether the export of `presetName` (or every preset) signs an Android app with a keystore
	/// whose password the environment does not give.
	public bool NeedsKeystorePassword(StringView presetName, bool all)
	{
		let given = scope String();
		if ((Environment.GetEnvironmentVariable(ExportAndroid.cStorePasswordVariable, given) case .Ok) && !given.IsEmpty)
			return false;
		let presets = scope ExportPresetSet();
		if (ExportPresetsFile.Load(scope NativeFileSystem(mProject.Directory), presets) case .Err)
			return false;
		for (let preset in presets.Presets)
		{
			if ((all || (preset.Name == presetName)) && ExportAndroid.IsAndroidPlatform(preset.Platform) && !preset.AndroidKeystore.IsEmpty)
				return true;
		}
		return false;
	}

	/// Each frame, after the cook service's Update: an export waiting on its cook goes to the
	/// jobs once the cook is done, and the cook it remembered after it too (IsIdle). A cook that
	/// left an asset failed or unread stops the export, with a notice: the game would ship
	/// without it.
	public void Pump()
	{
		if (!mPending.Active || !mPending.WaitingCook)
			return;
		let cook = mServices.Cook;
		// Each cook that finishes while the export waits is counted (Revision moves once a cook),
		// so a later, smaller cook does not hide what an earlier one failed.
		if (cook.Revision != mPending.CookRevision)
		{
			mPending.CookRevision = cook.Revision;
			mPending.Failed += cook.LastCookSummary.Failed;
			mPending.Unreadable += cook.LastCookSummary.Unreadable;
		}
		if (!cook.IsIdle)
			return;
		if ((mPending.Failed > 0) || (mPending.Unreadable > 0))
		{
			mServices.Context.Notify(.Error, scope $"Export stopped: {mPending.Failed} asset(s) failed to cook and {mPending.Unreadable} did not read; the Console names them. Fix or remove them, then export again.");
			mPending.WaitingCook = false;
			mPending.Active = false;
			return;
		}
		mPending.WaitingCook = false;
		SubmitJob(mPending.PresetName, mPending.All);
		mPending.Active = false; // the job owns it now
	}

	/// The export templates root: the EditorExportSettings override when set, else the
	/// environment, else the user-data default, the same order as the CLI.
	public void TemplatesRoot(String outPath)
	{
		StringView overrideRoot = "";
		if (mServices.UserSettings != null)
		{
			if (let s = mServices.UserSettings.Find<EditorExportSettings>())
				overrideRoot = s.TemplatesRoot;
		}
		ExportTemplates.ResolveRoot(overrideRoot, outPath);
	}

	/// The templates as the main thread sees them (the Export dialog's list): the host
	/// template beside this editor plus the bundles under the templates root.
	public void BuildTemplateRegistry(TemplateRegistry outRegistry)
	{
		let toolDir = GetExecutableDirectory(.. scope .());
		outRegistry.Refresh(TemplatesRoot(.. scope .()), BuildLayout.PlayerDirectoryBeside(toolDir, .. scope .()));
	}

	/// The presets the Export dialog edits; SavePresets writes them to the project.
	public ExportPresetsController Presets => mPresetsController;

	/// Writes the dialog's presets to the project's export_presets.xml.
	public void SavePresets()
	{
		if (mProject == null)
			return;
		let projectFs = scope NativeFileSystem(mProject.Directory);
		if (mPresetsController.Save(projectFs) case .Err)
			mServices.Context.Notify(.Error, "Saving export presets FAILED (see console).");
	}

	/// The resource manager's live products by type, to the log (Project > Report Resource
	/// Memory); null, with no project open, is a line saying so.
	public static void ReportResourceMemory(ResourceManager resources)
	{
		if (resources == null)
		{
			GlobalLog(.Information, "Editor: resource report: no resource manager (no project open)");
			return;
		}
		let rows = scope List<LiveProductRow>();
		resources.ReportLiveProducts(rows);
		int totalLive = 0;
		int totalUnreferenced = 0;
		for (let row in rows)
		{
			GlobalLog(.Information, "Editor: resource report: type {:X}: live {}, pending {}, failed {}, unreferenced {}",
				row.ProductTypeId, row.Live, row.Pending, row.Failed, row.Unreferenced);
			totalLive += row.Live;
			totalUnreferenced += row.Unreferenced;
		}
		GlobalLog(.Information, "Editor: resource report: {} live products total, {} unreferenced (cache-only, what a purge would release)",
			totalLive, totalUnreferenced);
	}

	/// The absolute form of a path, resolved against the working directory: the project
	/// directory can be relative, but the folder reveal needs an absolute path.
	private static void Absolutize(StringView path, String outPath)
	{
		if (PathIsAbsolute(path))
			outPath.Set(path);
		else
			PathJoin(GetCurrentDirectory(.. scope .()), path, outPath);
	}

	/// Does this run include a preset that prunes to reachable? Decides whether the
	/// main-thread reachability pre-scan is worth running.
	private bool AnyPresetPrunes(bool all, StringView presetName)
	{
		if (all)
		{
			for (let p in mPresets.Presets)
			{
				if (p.PruneToReachable)
					return true;
			}
			return false;
		}
		let p = mPresets.Find(presetName);
		return (p != null) && p.PruneToReachable;
	}

	/// Phase two: pack, stage and player as a background job, the cook having already run.
	/// File I/O only, no database mutation, so it is safe alongside the main thread's reads.
	private void SubmitJob(StringView presetName, bool all)
	{
		let project = mProject;
		let builders = mServices.Builders;
		let context = mServices.Context;

		// The main-thread pre-pass: scene and prefab text sources transcode to the binary wire,
		// since the stager needs the scene subsystem. One export at a time, so the member map
		// stays valid for the job's lifetime.
		for (let e in mSceneStreams)
			delete e.value;
		mSceneStreams.Clear();
		if (context.SceneStreamStager != null)
			ExportDriver.CollectSceneStreams(project.SourceDb.RootGroup, context.SceneStreamStager, mSceneStreams);

		// The presets load on the main thread: the pre-scan needs to know whether pruning is
		// requested, and the job reuses this copy.
		ClearAndDeleteItems(mPresets.Presets);
		{
			let projectFs = scope NativeFileSystem(project.Directory);
			if (ExportPresetsFile.Load(projectFs, mPresets) case .Err)
				ExportPresetsFile.Defaults(mPresets);
		}

		// Every behavior the project names is one its code provides: checked here, where the scenes
		// can be read, as the job cannot.
		if (context.SceneRefScanner != null)
		{
			SceneReferenceScanner adapter = scope (inst, db, refs) => { context.SceneRefScanner(inst, db, refs); };
			let missing = scope List<MissingBehavior>();
			defer { ClearAndDeleteItems!(missing); }
			NamedBehaviors.Check(project, context.Plugins, adapter, missing);
			if (!missing.IsEmpty)
			{
				for (let entry in missing)
					GlobalLog(.Error, "Export: {}", NamedBehaviors.Describe(entry, .. scope .()));
				context.Notify(.Error, scope $"Not exported: the project names {missing.Count} behavior{(missing.Count == 1) ? "" : "s"} its code does not provide (see Console).");
				return;
			}
		}

		// The main-thread reachability pre-scan: pruning needs the scene-to-asset edges, which
		// means loading scenes, unsafe off the main thread. When a preset prunes and the scene
		// editor supplied a scanner, the reachable closure expands now and the guid set goes
		// to the job. Without a scanner the job packs everything.
		mReachableRoots.Clear();
		mReachableValid = false;
		if (AnyPresetPrunes(all, presetName) && (context.SceneRefScanner != null))
		{
			SceneReferenceScanner adapter = scope (inst, db, refs) => { context.SceneRefScanner(inst, db, refs); };
			let seeds = scope List<ExportRoot>();
			defer ClearAndDeleteItems(seeds); // the caller owns the roots
			// One reachable set serves every preset the job exports, so it starts from the roots
			// of each pruning preset's platform (a plugin's assets go where it is enabled).
			let platformRoots = scope List<ExportRoot>();
			defer ClearAndDeleteItems(platformRoots);
			for (let p in mPresets.Presets)
			{
				if (!p.PruneToReachable || (!all && (p.Name != presetName)))
					continue;
				ExportDriver.CollectExportRoots(project, context.Plugins, p.Platform, platformRoots);
				for (let root in platformRoots)
				{
					bool known = false;
					for (let seen in seeds)
						known = known || (seen.Id == root.Id);
					if (known)
						delete root;
					else
						seeds.Add(root);
				}
				platformRoots.Clear();
			}
			ExportDriver.ExpandReachableRoots(project, seeds, adapter, mReachableRoots);
			mReachableValid = true;
		}
		let reachableRoots = mReachableValid ? mReachableRoots : null;

		// A preset that does not prune, in a project with plugin content, ships a plugin's content
		// only where the project's own reaches it: that reach is found here too, from the roots of
		// each such preset's platform.
		mContentReach.Clear();
		mContentReachValid = false;
		if (!project.PluginLinks.IsEmpty && (context.SceneRefScanner != null))
		{
			SceneReferenceScanner adapter = scope (inst, db, refs) => { context.SceneRefScanner(inst, db, refs); };
			let seeds = scope List<ExportRoot>();
			defer ClearAndDeleteItems(seeds);
			let platformRoots = scope List<ExportRoot>();
			defer ClearAndDeleteItems(platformRoots);
			for (let p in mPresets.Presets)
			{
				if (p.PruneToReachable || (!all && (p.Name != presetName)))
					continue;
				ExportDriver.ContentRoots(project, context.Plugins, p.Platform, platformRoots);
				for (let root in platformRoots)
				{
					bool known = false;
					for (let seen in seeds)
						known = known || (seen.Id == root.Id);
					if (known)
						delete root;
					else
						seeds.Add(root);
				}
				platformRoots.Clear();
			}
			if (!seeds.IsEmpty)
			{
				ExportDriver.ExpandReachableRoots(project, seeds, adapter, mContentReach);
				mContentReachValid = true;
			}
		}
		let contentReach = mContentReachValid ? mContentReach : null;
		let presets = mPresets;
		let sceneStreams = mSceneStreams;
		let hooks = context.ExportHooks;
		let plugins = context.Plugins;

		// Resolved here, on the main thread (the templates root reads settings); the work
		// delegate owns its copies and the completion its own, so a job dropped at shutdown,
		// its completion never run, leaks nothing.
		let toolDir = new String();
		GetExecutableDirectory(toolDir);
		let templatesRoot = new String();
		TemplatesRoot(templatesRoot);
		let dataRoot = new String(mServices.DataRoot);
		let outRoot = new String();
		Absolutize(PathJoin(project.Directory, ProjectLayout.DistDir, .. scope .()), outRoot);
		let name = new String(presetName);
		let revealRoot = new String(outRoot);

		mServices.Tasks.Submit(all ? "Export All" : "Export",
			new [=project, =builders, =toolDir, =templatesRoot, =dataRoot, =name, =all, =outRoot, =sceneStreams, =reachableRoots, =contentReach, =presets, =hooks, =plugins](task) =>
			{
				let registry = scope TemplateRegistry();
				registry.Refresh(templatesRoot, BuildLayout.PlayerDirectoryBeside(toolDir, .. scope .()));
				ExportProgress onProgress = scope (step, fraction) =>
					{
						task.SetStep(step);
						task.SetFraction(fraction);
					};
				if (all)
				{
					return ExportDriver.ExportAll(project, presets.Presets, registry, builders, outRoot, dataRoot,
						false, onProgress, false, sceneStreams, null, reachableRoots, hooks, plugins, contentReach);
				}
				let preset = presets.Find(name);
				if (preset == null)
					return .Err(.NotFound);
				return ExportDriver.ExportOne(project, preset, registry, builders, outRoot, dataRoot,
					false, null, onProgress, false, sceneStreams, null, reachableRoots, hooks, plugins, false, contentReach);
			} ~ { delete toolDir; delete templatesRoot; delete dataRoot; delete name; delete outRoot; },
			new [=revealRoot, =this](result) => // main thread
			{
				if (result case .Err)
				{
					mServices.Context.Notify(.Error, "Export failed (see Console).");
					return;
				}
				mServices.Context.SetStatus("Export complete.");
				if (mServices.OnExported != null)
					mServices.OnExported(revealRoot);
			} ~ delete revealRoot);
	}
}
