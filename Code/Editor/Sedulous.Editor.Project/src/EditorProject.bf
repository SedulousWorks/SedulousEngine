using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Xml.Serialization;
using Sedulous.Engine.Project;
using Sedulous.Runtime;
using Sedulous.Script.Pipeline;
using Sedulous.Pipeline.Core;

namespace Sedulous.Editor.Project;

/// A script language New Project offers: its plugin id and the name its manifest gives it.
class ScriptLanguageChoice
{
	public String Id = new .() ~ delete _;
	public String Name = new .() ~ delete _;
}

/// One of the project's quality levels as the editor offers it: its id and its asset's path.
class ProjectQualityLevel
{
	public Guid Id;
	public String Name = new .() ~ delete _;
}

/// An opened project: the manifest, and the source and cooked content databases mounted
/// over its fixed layout.
///
/// The layout is the engine's (ProjectLayout), so the player and the editor cannot
/// disagree about where anything lives; what is here is the editor's and the tools' way
/// in: the manifest read, the generated directories recreated, the two databases scanned.
/// The cooker, the exporter and the headless MCP host open a project through this without
/// an editor around it.
///
/// Each enabled plugin with content has its Content/ linked into the source database's mount as
/// the group Plugins/<id>, and its Sources/ into every sources mount at the same path, so its
/// records are read, cooked and referred to as the project's own.
///
/// The project's explicit "Always Export" set is a separate committed sidecar,
/// export_roots.xml, loaded on Open: absent is the empty set, the common case, and a present
/// but unreadable file leaves the set empty rather than blocking the open, so an export then
/// over includes, which is safe, never mis-prunes.
class EditorProject
{
	private String mDirectory = new .() ~ delete _;
	private ProjectSettings mSettings ~ delete _;
	private ExportRootsSet mExportRoots = new .() ~ delete _;
	private NativeFileSystem mContentMount ~ delete _;
	private NativeFileSystem mCookedMount ~ delete _;
	/// Sources/ with Code/ and the plugins' Sources/ linked (SourceFile).
	private NativeFileSystem mSourcesMount ~ delete _;
	/// What PlaceAllFiles renamed an older Sources/Code to, for the code in it (NameBehaviorsByKey
	/// places it); empty when nothing was renamed.
	private String mCodeFolderRenamedTo = new .() ~ delete _;
	private SerializerFactory mSourceFactory ~ delete _;
	/// The sources' scan reads each envelope's header alone, not the payload after it.
	private SerializerFactory mSourceHeaderFactory ~ delete _;
	/// The plugins' content, linked into the mounts.
	private List<PluginContentLink> mPluginLinks = new .() ~ DeleteContainerAndItems!(_);
	/// Of two records with one guid, the project's own answers, then the plugin listed first when
	/// the project opened (mKeepsIdentity).
	private ContentIdentityOrder mIdentityOrder ~ delete _;
	private delegate bool(StringView heldPath, StringView claimingPath) mKeepsIdentity ~ delete _;
	/// PluginLinksRevision.
	private uint64 mPluginLinksRevision = 0;
	private SerializerFactory mCookedFactory ~ delete _;
	private ContentDatabase mSourceDb ~ delete _;
	private ContentDatabase mCookedDb ~ delete _;
	/// The cooked database over the sources, for the resources (ResourceDb).
	private LayeredContentDatabase mResourceDb ~ delete _;
	/// The paths written through the Content/ mount while a watcher listens (RecordContentWrites),
	/// from whichever thread wrote, until it takes them (TakeContentWrites). The project holds
	/// them, not the watcher: a write on a worker can land while the watcher goes, and the
	/// mount's hook must never reach a freed listener.
	private Monitor mContentWritesLock = new .() ~ delete _;
	private List<String> mContentWrites = new .() ~ DeleteContainerAndItems!(_);
	private bool mRecordContentWrites = false;

	private static String[5] sDirectories = .(ProjectLayout.ContentDir, ProjectLayout.SourcesDir,
		ProjectLayout.CookedDir, ProjectLayout.EditorDir, ProjectLayout.CacheDir);

	/// The script languages a new project enables unless it is given others: AngelScript, the
	/// language a script with none recorded is written in.
	public static StringView[1] NewProjectLanguages = .("angelscript");

	/// The plugins every new project enables beside its languages: physics and its Jolt backend,
	/// and audio and its miniaudio backend, so a new game has rigid bodies, colliders and sound as
	/// it had when they were the engine's.
	public static StringView[4] NewProjectPlugins = .("physics_jolt", "physics", "audio_miniaudio", "audio");

	/// The script languages among the `linked` plugin parts (the official language plugins, by the
	/// ids their manifests give), one each, ordered by name and appended to `outLanguages`, which
	/// owns them: what New Project offers. None in a build with no language.
	public static void LinkedScriptLanguages(Span<PluginPart> linked, List<ScriptLanguageChoice> outLanguages)
	{
		for (let part in linked)
		{
			let manifest = scope PluginManifest();
			if (PluginManifest.Read(part.ManifestXml, manifest) case .Err)
				continue;
			bool language = false;
			for (let former in ProjectSettings.LanguagesBecamePlugins)
				language = language || (former.Id == manifest.Id);
			for (let known in outLanguages)
				language = language && (known.Id != manifest.Id); // a plugin's other parts
			if (!language)
				continue;
			let choice = new ScriptLanguageChoice();
			choice.Id.Set(manifest.Id);
			choice.Name.Set(manifest.Name.IsEmpty ? manifest.Id : manifest.Name);
			outLanguages.Add(choice);
		}
		outLanguages.Sort(scope (a, b) => a.Name <=> b.Name);
	}

	/// Scaffolds a new project at `directory`, created when absent, its PARENT existing:
	/// the manifest, enabling `plugins` (default NewProjectPlugins: physics, audio and their
	/// backends) and the script `languages` (their plugin ids; default NewProjectLanguages), and the
	/// fixed subdirectories. AlreadyExists when a manifest is there.
	public static Result<void, ErrorCode> Create(StringView directory, StringView name)
	{
		return Create(directory, name, NewProjectLanguages);
	}

	public static Result<void, ErrorCode> Create(StringView directory, StringView name, Span<StringView> languages)
	{
		return Create(directory, name, languages, NewProjectPlugins);
	}

	public static Result<void, ErrorCode> Create(StringView directory, StringView name, Span<StringView> languages,
		Span<StringView> plugins)
	{
		if (!DirectoryExists(directory) && !CreateDirectory(directory))
			return .Err(.NotFound);
		let root = scope NativeFileSystem(directory);
		if (root.Exists(ProjectLayout.ManifestFile))
			return .Err(.AlreadyExists);
		if (!EnsureDirectories(directory))
			return .Err(.Internal);
		let settings = scope ProjectSettings();
		settings.Name.Set(name);
		for (let plugin in plugins)
		{
			let entry = new EnabledPlugin();
			entry.Id.Set(plugin);
			settings.Plugins.Add(entry);
		}
		for (let language in languages)
		{
			let entry = new EnabledPlugin();
			entry.Id.Set(language);
			settings.Plugins.Add(entry);
		}
		return ProjectManifest.Save(root, settings);
	}

	/// Opens an existing project: reads the manifest, ensures the fixed subdirectories exist
	/// and mounts and scans both databases. Null when there is no readable manifest; a
	/// present but unreadable one is logged, since the caller's shell may only show a
	/// status line. `onScanned` (borrowed, for the call) hears how many source assets the scan has
	/// read, as it reads them.
	public static EditorProject Open(StringView directory, delegate void(int scanned) onScanned = null)
	{
		let root = scope NativeFileSystem(directory);
		let settings = new ProjectSettings();
		if (ProjectManifest.Load(root, settings) case .Err)
		{
			delete settings;
			if (root.Exists(ProjectLayout.ManifestFile))
				GlobalLog(.Error, scope $"Project: '{directory}/{ProjectLayout.ManifestFile}' exists but failed to parse (an old or corrupt format?); the project was not opened");
			return null;
		}
		// The generated directories may be missing on a fresh checkout, Cooked, Editor and
		// .cache being ignored by version control: recreated so mounts and state saves
		// always have a target.
		if (!EnsureDirectories(directory))
		{
			delete settings;
			return null;
		}
		if (!settings.EngineVersion.IsEmpty && (settings.EngineVersion != EngineVersion.String))
		{
			// Informational today; a launcher routing projects to their engine version and
			// driving a migration is planned.
			GlobalLog(.Warning, scope $"Project: last saved by engine {settings.EngineVersion}, this is {EngineVersion.String}");
		}
		// Read from the manifest here: a copy of the settings carries no count (it is never
		// written).
		let msaaBeforeLevels = settings.MsaaSamplesBeforeLevels;
		let project = new EditorProject(directory, settings, onScanned);
		if ((msaaBeforeLevels != 0) && settings.QualityLevelIds.IsEmpty)
			ProjectSeed.UpgradeToQualityLevels(project, msaaBeforeLevels);
		// An older project's files go into their groups' folders once the host has registered the
		// types they are read as (PlaceAllFiles): not here, before the pipeline's and the plugins'
		// types are known.
		EnableLanguagesInUse(project);
		return project;
	}

	/// A project written before a script language became a plugin keeps the languages its scripts
	/// are written in: each one whose files it has, under the sources or Code/, is enabled, and no
	/// other. The manifest keeps it from the next save.
	public static void EnableLanguagesInUse(EditorProject project)
	{
		let settings = project.mSettings;
		for (let language in ProjectSettings.LanguagesBecamePlugins)
		{
			if (!settings.ReadBefore(language.LeftAt) || (settings.FindPlugin(language.Id) != null))
				continue;
			// The sources with Code/ linked in: an older project's scripts may still sit in Sources/,
			// before PlaceAllFiles moves them.
			let files = scope List<String>();
			defer { ClearAndDeleteItems!(files); }
			ScriptAssemblies.ListSourcesUnder(project.mSourcesMount, "", language.SourceExtension, files);
			if (files.IsEmpty)
				continue;
			let entry = new EnabledPlugin();
			entry.Id.Set(language.Id);
			settings.Plugins.Add(entry);
			GlobalLog(.Information, "Project: enabled the {} plugin: the project's scripts use it", language.Id);
		}
	}

	/// Every instance under `group`, its subgroups' included, appended.
	internal static void CollectInstances(Group group, List<Instance> outInstances)
	{
		outInstances.AddRange(group.Instances);
		for (let child in group.Groups)
			CollectInstances(child, outInstances);
	}

	private static bool EnsureDirectories(StringView directory)
	{
		for (let dir in sDirectories)
		{
			let path = PathJoin(directory, dir, .. scope .());
			if (!DirectoryExists(path) && !CreateDirectory(path))
				return false;
		}
		return true;
	}

	/// Use Create and Open. Takes the settings the manifest read produced.
	private this(StringView directory, ProjectSettings settings, delegate void(int scanned) onScanned = null)
	{
		mDirectory.Set(directory);
		mSettings = settings;

		PluginLinksFor(directory, settings, mPluginLinks);
		mContentMount = new NativeFileSystem(PathJoin(directory, ProjectLayout.ContentDir, .. scope .()));
		// The plugins' content, linked in before the database scans the mount.
		for (let link in mPluginLinks)
			mContentMount.Link(link.Path, link.Content, link.ReadOnly);
		mContentMount.OnWritten = new (path) => NoteContentWrite(path);
		mCookedMount = new NativeFileSystem(PathJoin(directory, ProjectLayout.CookedDir, .. scope .()));
		mSourceFactory = XmlSerializerFactory();
		mCookedFactory = new (stream, mode) => new BinarySerializerContext(stream, mode);
		mSourceHeaderFactory = XmlLeadingSerializerFactory(ContentDatabase.cHeaderKeyCount);
		var scan = ContentScanOptions();
		scan.HeaderFactory = mSourceHeaderFactory;
		scan.OnScanned = onScanned;
		mIdentityOrder = new ContentIdentityOrder(settings);
		mKeepsIdentity = new (held, claiming) => mIdentityOrder.Keeps(held, claiming);
		scan.KeepsIdentity = mKeepsIdentity;
		mSourceDb = new ContentDatabase(mContentMount, mSourceFactory, ProjectLayout.SourceAssetExtension, scan);
		mCookedDb = new ContentDatabase(mCookedMount, mCookedFactory, ProjectLayout.CookedAssetExtension);
		mResourceDb = new LayeredContentDatabase(mCookedDb, mSourceDb);
		mSourcesMount = new NativeFileSystem(PathJoin(directory, ProjectLayout.SourcesDir, .. scope .()));
		LinkSourceFolders(mSourcesMount);

		let root = scope NativeFileSystem(directory);
		ExportRootsFile.Load(root, mExportRoots).IgnoreError();
	}

	/// The "Always Export" roots; the export driver seeds from these.
	public ExportRootsSet ExportRoots => mExportRoots;

	/// Persists the export roots to <project>/export_roots.xml; the editor calls this after
	/// a right click "Always Export" toggle.
	public Result<void, ErrorCode> SaveExportRoots()
	{
		let root = scope NativeFileSystem(mDirectory);
		return ExportRootsFile.Save(root, mExportRoots);
	}

	public StringView Name => mSettings.Name;
	public StringView Directory => mDirectory;
	public ProjectSettings Settings => mSettings;

	/// What a file cannot hold in its name, on any platform the project is opened on.
	public const String cRefusedNameCharacters = "/\\:*?\"<>|";

	/// Why `name` cannot name an asset (empty, a character a file cannot hold, a space at an end,
	/// a dot at its end), appended to `outWhy`; nothing when it can. The one rule for a name a file
	/// takes.
	public static void AssetNameRefusal(StringView name, String outWhy)
	{
		if (name.IsEmpty)
		{
			outWhy.Append("Enter a name.");
			return;
		}
		for (let c in name)
		{
			if (cRefusedNameCharacters.Contains(c))
			{
				outWhy.AppendF("A name cannot hold {}.", c);
				return;
			}
		}
		if ((name[0] == ' ') || (name[name.Length - 1] == ' ') || (name[name.Length - 1] == '.'))
			outWhy.Append("A name cannot start or end with a space, or end with a dot.");
	}

	/// Renames the asset `id` within its group, its guid kept (everything binds by guid): the
	/// source instance, its cooked product's name, and the default scene's path mirror. True when
	/// it was renamed (or already had the name), else false with why not appended to `outWhy`: no
	/// such asset, a name the rule refuses, one taken in its group, or a failed write.
	/// What a write refused as read-only says, appended to `outWhy`: the record is a plugin's
	/// content, read-only in this editor (an official plugin's in an editor distribution).
	public static void ReadOnlyContent(Instance instance, String outWhy)
	{
		outWhy.AppendF("'{}' is a plugin's content, read-only in this editor: nothing was changed", instance.GetPath(.. scope .()));
	}

	public bool RenameAsset(Guid id, StringView name, String outWhy)
	{
		let instance = mSourceDb.GetInstance(id);
		if (instance == null)
		{
			outWhy.AppendF("no asset with guid {}", id);
			return false;
		}
		if (instance.Name == name)
			return true;
		let start = outWhy.Length;
		AssetNameRefusal(name, outWhy);
		if (outWhy.Length != start)
			return false;
		if (instance.OwningGroup.GetInstance(name) != null)
		{
			outWhy.AppendF("an asset named '{}' already exists in '{}'", name, instance.OwningGroup.GetPath(.. scope .()));
			return false;
		}
		let oldPath = instance.GetPath(.. scope .());
		if (mSourceDb.RenameInstance(id, name) case .Err(let error))
		{
			if (error == .ReadOnly)
			{
				ReadOnlyContent(instance, outWhy);
				return false;
			}
			GlobalLog(.Warning, "Project: the rename of '{}' failed ({})", oldPath, error);
			outWhy.Append("the rename failed (the log says why)");
			return false;
		}
		// Its product keeps step; a product not cooked yet has none.
		mCookedDb.RenameInstance(id, name).IgnoreError();
		// The manifest's default scene is the guid; its path the readable mirror. The path's
		// compare covers a manifest with no guid, which then takes it.
		if ((mSettings.DefaultSceneId == id) || (mSettings.DefaultScene == oldPath))
		{
			mSettings.DefaultSceneId = id;
			instance.GetPath(mSettings.DefaultScene..Clear());
			SaveSettings().IgnoreError();
		}
		return true;
	}

	/// The quality levels the manifest lists, in its order, each named by its asset's path (by
	/// its id when the asset is gone), for the menus that offer them. Appends to `outLevels`;
	/// the caller owns what it appends.
	public void QualityLevels(List<ProjectQualityLevel> outLevels)
	{
		for (let id in mSettings.QualityLevelIds)
		{
			let level = new ProjectQualityLevel();
			level.Id = id;
			let instance = mSourceDb.GetInstance(id);
			if (instance != null)
				instance.GetPath(level.Name);
			else
				id.ToString(level.Name);
			outLevels.Add(level);
		}
	}

	/// The authored source database, XML envelopes: what the editor edits.
	public ContentDatabase SourceDb => mSourceDb;
	/// The cooked output database, binary envelopes: what the runtime loads.
	public ContentDatabase CookedDb => mCookedDb;
	/// What the editor's resources read: the cooked products first, and beneath them the
	/// sources, for the authored records the cook never builds (a prefab). It lives with the two
	/// databases it borrows. Nothing falls through until a resource manager gives it its
	/// predicate (LayeredContentDatabase.SetFallthrough), and whoever gives it clears it before
	/// that manager goes.
	public LayeredContentDatabase ResourceDb => mResourceDb;

	/// The Content/ mount the source database reads and writes through: what the Content/
	/// watcher sweeps.
	public NativeFileSystem ContentMount => mContentMount;

	/// Starts or stops keeping the paths written through the Content/ mount, for the watcher
	/// that must not take the editor's own writes for outside changes. Stopping drops what was
	/// kept; starting begins empty. Any thread.
	public void RecordContentWrites(bool record)
	{
		using (mContentWritesLock.Enter())
		{
			mRecordContentWrites = record;
			ClearAndDeleteItems!(mContentWrites);
		}
	}

	/// Moves the paths written since the last take into `outPaths`, the caller's to delete. Any
	/// thread.
	public void TakeContentWrites(List<String> outPaths)
	{
		using (mContentWritesLock.Enter())
		{
			outPaths.AddRange(mContentWrites);
			mContentWrites.Clear();
		}
	}

	private void NoteContentWrite(StringView path)
	{
		using (mContentWritesLock.Enter())
		{
			if (mRecordContentWrites)
				mContentWrites.Add(new String(path));
		}
	}

	/// Raw import sources, mounted as the build context's sources at cook time.
	public void SourcesRoot(String outPath) => PathJoin(mDirectory, ProjectLayout.SourcesDir, outPath);
	/// The project's code folder, read through the sources mount as its code group (LinkSourceFolders).
	public void CodeRoot(String outPath) => PathJoin(mDirectory, ProjectLayout.CodeDir, outPath);
	/// The file on disk a source path names (an asset's file name), into `outPath`: under Code/
	/// when it starts with Code/, in a linked plugin's Sources/ under Plugins/<id>, else under
	/// Sources/.
	public void SourceFile(StringView sourceName, String outPath) => mSourcesMount.FullPath(sourceName, outPath);
	/// The source path a file on disk has, the other way from SourceFile, appended: Code/ and its
	/// place under the code folder, or its place under Sources/. Nothing when it is under neither.
	/// Either separator may stand in `file` and in the project's folder (Windows paths).
	public void SourceNameOf(StringView file, String outName)
	{
		let path = scope String(file)..Replace('\\', '/');
		let code = CodeRoot(.. scope .())..Replace('\\', '/');
		if (SourcePath.AfterFolder(path, code, let codeRest) && !codeRest.IsEmpty)
		{
			PathJoin(SourceGroups.Code, codeRest, outName);
			return;
		}
		let sources = SourcesRoot(.. scope .())..Replace('\\', '/');
		if (SourcePath.AfterFolder(path, sources, let sourcesRest) && !sourcesRest.IsEmpty)
			outName.Append(sourcesRest);
	}
	/// The project's sources, its code folder laid in as their code group (LinkSourceFolders): what
	/// an import, a creator or a script page writes and reads a source file through.
	public NativeFileSystem SourcesMount => mSourcesMount;

	/// Appends to `outRecords` (the caller's) the project's code as the cook builds it
	/// (CookDriver.SetCode): a record of each script, project assembly, assembly class and native
	/// class, made from walking Code/ now, each under the id made from what names it, passing by a
	/// language's build output and an outside editor's files. Reads the registries: the main
	/// thread's, before a plan.
	public void ListCode(List<CodeRecord> outRecords)
	{
		let buildOutput = ScriptLanguageCooks.BuildOutputFolders(.. scope .());
		defer { ClearAndDeleteItems!(buildOutput); }
		CodeRecords.List(mSourcesMount, scope (pathInCode, folder) =>
			{
				if (folder)
					return CodeTooling.IsSkippedFolder(PathFilename(pathInCode, .. scope .()), buildOutput);
				return CodeTooling.IsToolingFile(pathInCode);
			}, outRecords);
	}

	/// Makes a mount of SourcesRoot read the code folder as its code group and each linked plugin's
	/// Sources/ at Plugins/<id>: every mount the sources are read through (the cook, an export, the
	/// tools) is given them.
	public void LinkSourceFolders(NativeFileSystem sources)
	{
		sources.Link(SourceGroups.Code, CodeRoot(.. scope .()));
		for (let link in mPluginLinks)
			if (!link.Sources.IsEmpty)
				sources.Link(link.Path, link.Sources, link.ReadOnly);
	}

	/// The enabled plugins' content, linked into the source database as Plugins/<id>.
	public Span<PluginContentLink> PluginLinks => mPluginLinks;

	/// Counts the changes to the plugin content links: what keeps a copy of them (a sources mount,
	/// the cook's keys) takes them again when it moves.
	public uint64 PluginLinksRevision => mPluginLinksRevision;

	/// The recipe salt for the plugin content linked now, for CookDriver.SetRecipeSalt: a linked
	/// plugin's version (with the engine's, for an official one) for a record of its content, 0
	/// for the project's own. Every cook of the project is given it, the editor's and the tools',
	/// so each computes the recipe the others do and none cooks again after another. It reads a
	/// copy taken here, so a cook on another thread may call it while the links change. The
	/// caller owns the delegate.
	public delegate uint64(Instance instance) RecipeSalt()
	{
		let salts = new Dictionary<String, uint64>();
		for (let link in mPluginLinks)
		{
			let key = scope String(link.Version);
			if (link.Official)
				key.AppendF("|{}", EngineVersion.String);
			if (salts.TryAdd(link.Id, let keyPtr, let valuePtr))
				*keyPtr = new .(link.Id);
			*valuePtr = HashBytes(key.Ptr, key.Length);
		}
		return new [=salts] (instance) =>
			{
				// The path outlives the view into it that names the plugin.
				let path = instance.GetPath(.. scope .());
				if (!PluginOfContent(path, let plugin))
					return 0;
				return salts.TryGetValueAlt(plugin, let salt) ? salt : 0;
			} ~ { DeleteDictionaryAndKeys!(salts); };
	}

	/// The plugin whose linked content holds the record at `path` (Plugins/<id>/...), into
	/// `outPlugin`; false for one of the project's own.
	public static bool PluginOfContent(StringView path, out StringView outPlugin)
	{
		outPlugin = default;
		if (!SourcePath.AfterFolder(path, ProjectLayout.PluginContentGroup, let rest))
			return false;
		let slash = rest.IndexOf('/');
		if (slash < 0)
			return false;
		outPlugin = StringView(rest, 0, slash);
		return true;
	}

	/// Brings the plugin content links in line with the plugins the manifest enables now (one
	/// turned on links its content, one turned off unlinks it), and the source database with them:
	/// the records that came and went, into `outChanges`.
	public void RelinkPluginContent(ContentChanges outChanges)
	{
		let now = scope List<PluginContentLink>();
		defer { ClearAndDeleteItems!(now); }
		PluginLinksFor(mDirectory, mSettings, now);
		let paths = scope List<String>();
		defer { ClearAndDeleteItems!(paths); }
		for (let old in mPluginLinks)
		{
			if (HoldsLink(now, old))
				continue;
			CollectEnvelopes(old.Path, paths); // the records it showed, gone once it is unlinked
			mContentMount.Unlink(old.Path);
		}
		for (let link in now)
		{
			if (HoldsLink(mPluginLinks, link))
				continue;
			mContentMount.Link(link.Path, link.Content, link.ReadOnly);
			CollectEnvelopeFiles(link.Path, paths);
		}
		if (!paths.IsEmpty || (now.Count != mPluginLinks.Count))
			mPluginLinksRevision++;
		ClearAndDeleteItems!(mPluginLinks);
		mPluginLinks.AddRange(now);
		now.Clear(); // the links are mPluginLinks' now
		mSourcesMount.UnlinkAll();
		LinkSourceFolders(mSourcesMount);
		if (paths.IsEmpty)
			return;
		let views = scope List<StringView>();
		for (let path in paths)
			views.Add(path);
		mSourceDb.Refresh(views, outChanges);
	}

	/// Why plugin `id` may not be enabled in this project, into `outWhy` (empty when it may): its
	/// content would be linked as Plugins/<id>, and the project has a content group of its own
	/// named Plugins, which must be renamed first (nothing is moved for the user). `packagePath`
	/// is a project package's folder, empty for an official plugin.
	public void PluginEnableRefusal(StringView id, StringView packagePath, String outWhy)
	{
		outWhy.Clear();
		if (!HasOwnPluginContentGroup(mDirectory))
			return;
		let probe = scope ProjectSettings();
		let entry = new EnabledPlugin();
		entry.Id.Set(id);
		entry.Path.Set(packagePath);
		probe.Plugins.Add(entry);
		let links = scope List<PluginContentLink>();
		defer { ClearAndDeleteItems!(links); }
		Sedulous.Engine.Project.PluginContentLinks.Find(mDirectory, probe, FindDataRoot(.. scope .()), links);
		if (links.IsEmpty)
			return;
		outWhy.AppendF("plugin '{}' has content, which is shown in the group '{}', and the project has a group of its own named '{}': rename it first",
			id, ProjectLayout.PluginContentGroup, ProjectLayout.PluginContentGroup);
	}

	private static bool SameLink(PluginContentLink a, PluginContentLink b) =>
		(a.Path == b.Path) && (a.Content == b.Content) && (a.Sources == b.Sources) && (a.ReadOnly == b.ReadOnly);

	private static bool HoldsLink(List<PluginContentLink> links, PluginContentLink link)
	{
		for (let other in links)
			if (SameLink(other, link))
				return true;
		return false;
	}

	/// Whether the project's Content/ has a folder of its own named Plugins, where the plugins'
	/// content would be shown.
	private static bool HasOwnPluginContentGroup(StringView directory) =>
		DirectoryExists(PathJoin(PathJoin(directory, ProjectLayout.ContentDir, .. scope .()), ProjectLayout.PluginContentGroup, .. scope .()));

	/// The content links of the plugins `settings` enables, into `outLinks`; none while the project
	/// has its own Plugins group (an older project), which is said once.
	private static void PluginLinksFor(StringView directory, ProjectSettings settings, List<PluginContentLink> outLinks)
	{
		Sedulous.Engine.Project.PluginContentLinks.Find(directory, settings, FindDataRoot(.. scope .()), outLinks);
		if (!outLinks.IsEmpty && HasOwnPluginContentGroup(directory))
		{
			GlobalLog(.Warning, "Project: the plugins' content is not linked: the project has a content group of its own named '{}' (rename it to see the plugins' content there)",
				ProjectLayout.PluginContentGroup);
			ClearAndDeleteItems!(outLinks);
		}
	}

	/// The envelope paths of the records the database holds under the group at `path`.
	private void CollectEnvelopes(StringView path, List<String> outPaths)
	{
		var group = mSourceDb.RootGroup;
		for (let part in path.Split('/'))
		{
			if (group == null)
				break;
			group = group.GetGroup(part);
		}
		if (group != null)
			CollectGroupEnvelopes(group, outPaths);
	}

	private static void CollectGroupEnvelopes(Group group, List<String> outPaths)
	{
		for (let instance in group.Instances)
			outPaths.Add(instance.EnvelopePath(.. new .()));
		for (let child in group.Groups)
			CollectGroupEnvelopes(child, outPaths);
	}

	/// The envelope files on disk under `folder` of the Content/ mount.
	private void CollectEnvelopeFiles(StringView folder, List<String> outPaths)
	{
		let entries = scope List<DirEntry>();
		defer { for (var entry in ref entries) entry.Dispose(); }
		if (mContentMount.Enumerate(folder, entries) case .Err)
			return;
		let envelopeSuffix = scope $".{ProjectLayout.SourceAssetExtension}";
		for (let entry in entries)
		{
			let path = scope $"{folder}/{entry.Name}";
			if (entry.IsDirectory)
				CollectEnvelopeFiles(path, outPaths);
			else if (path.EndsWith(envelopeSuffix))
				outPaths.Add(new .(path));
		}
	}
	/// Per user editor state: the dock layout, the open pages.
	public void EditorStateRoot(String outPath) => PathJoin(mDirectory, ProjectLayout.EditorDir, outPath);

	/// Play in editor's saves: the `<project>.saves` folder in EditorStateRoot, apart from a
	/// player's (in the user data directory), so testing never touches them. A Game tab's run reads
	/// and writes it; the save tools and the Game menu show and clear it.
	public void PlaySavesFolder(String outPath)
	{
		let name = ProjectLayout.SavesFolderName(Settings.Name, .. scope String());
		PathJoin(EditorStateRoot(.. scope String()), name, outPath);
	}
	/// The picture the launcher shows a project by: its scene view, captured by the editor
	/// (when the default scene opens without one, when it is saved, on Set as Project
	/// Thumbnail) or an image the user chose, in the project's per machine editor folder (not
	/// under version control).
	public static void ThumbnailPath(StringView projectDirectory, String outPath)
	{
		let editorDir = PathJoin(projectDirectory, ProjectLayout.EditorDir, .. scope .());
		PathJoin(editorDir, "launcher-thumbnail.png", outPath);
	}

	/// Thumbnails and cook hashes.
	public void CacheRoot(String outPath) => PathJoin(mDirectory, ProjectLayout.CacheDir, outPath);

	/// Persists the manifest after the editor changed the settings.
	public Result<void, ErrorCode> SaveSettings()
	{
		let root = scope NativeFileSystem(mDirectory);
		return ProjectManifest.Save(root, mSettings);
	}
}
