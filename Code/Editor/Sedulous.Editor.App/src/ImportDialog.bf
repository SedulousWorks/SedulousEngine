using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Graphics; // FrameContext
using Sedulous.Runtime.Client; // IApplicationHost
using Sedulous.GUI;
using Sedulous.Pipeline.Importer;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.App;

// The import window, over its
// markup (Data/Editor/Import.xml): one window for one file or many, where the old editor had a
// single-file and a batch dialog, in three panes. The files, grouped by the importer each resolves
// to and headed by that importer's Label, each kept or not, with its asset type's icon, its size,
// its state while it needs attention (reading, failed), one chosen. The chosen file's preview, a
// line of facts under it. Its settings: its importer (a choice when several take it), its options
// (a check box per toggle), and what it would create by kind, each kind closed to its count and
// opening to its items, each kept or not and named, a kind's box keeping or leaving all of it.
// Under the panes, where they go, in a field that opens the group picker. A file still being read
// says so and shows its settings when it is ready. Nothing here names a file type: each part comes
// from the file's importer. The line under the panes says what Import does, or why it waits,
// Import waiting with it. A name another asset holds is said on the file
// (AssetImport.ClashOf): one of another type waits for a rename; another file's of its type offers
// Replace or Keep both, Import waiting for the choice. It is the view of an AssetImport session,
// which does the work. Run is the editor's one import (a drop, Import...): at once when nothing needs
// review, else here.

/// What a preview that renders (a model's live view) implements beside IImportPreview: the editor's
/// frame hooks, which the window passes on while it is open, as the editor drives a page's.
interface IImportPreviewFrames
{
	/// Each frame, after the GUI laid out.
	void OnUpdate(IApplicationHost host, float dt);
	/// Each frame, inside the scene renderer's bracket, before the GUI draws.
	void OnRenderWindow(IApplicationHost host, ref FrameContext frame);
}

class ImportWindow
{
	/// Its markup, under the data root.
	public const String cMarkupPath = "Editor/Import.xml";
	private const float cWidth = 1100.0f;
	private const float cHeight = 680.0f;

	/// BORROWED: the application's, which outlives the window.
	private AssetImport mImport;
	/// BORROWED: the editor's one picker, which outlives the window; null: the group field picks
	/// nothing.
	private Picker mPicker;
	/// A reference of ours (the window holds its own).
	private Node mBody = null ~ _?.ReleaseRef();
	/// A reference of ours: closed, it leaves the tree, and this keeps it for the next open.
	private Sedulous.GUI.Window mWindow = null ~ _?.ReleaseRef();
	/// BORROWED: what it opened over (the group picker opens there too).
	private SceneRoot mRoot = null;
	/// The import it shows: a reference of ours while it is open, null closed.
	private AssetImport.Session mSession = null;
	/// The file whose preview and settings show.
	private int mSelected = 0;
	/// The chosen file's kinds shown item by item; the rest are closed to their counts.
	/// A kind open in the tree under a file.
	private struct OpenKind
	{
		public int File;
		public ImportResourceKind Kind;

		public this(int file, ImportResourceKind kind)
		{
			File = file;
			Kind = kind;
		}

		public static bool operator==(OpenKind a, OpenKind b) => (a.File == b.File) && (a.Kind == b.Kind);
	}
	/// The kinds open in the tree, by file.
	private List<OpenKind> mOpenKinds = new .() ~ delete _;
	/// The selected part, an entry of the selected file's plan; -1: the file itself.
	private int mPart = -1;
	/// The chosen file's settings, a set each (the importer's, then each added beside them), which
	/// their grids show; the grids references of ours, beside them.
	private List<FieldPropertySource> mSettings = new .() ~ DeleteContainerAndItems!(_);
	private List<PropertyGrid> mSettingsGrids = new .() ~ delete _;
	/// The selected part's own settings, which its grid shows; the grid and the settings references
	/// of ours.
	private FieldPropertySource mPartSettings = null;
	private PropertyGrid mPartGrid = null;
	private RefCounted mPartObject = null;
	/// The chosen file's preview, kept while its path and listed type stay; null: its type has none.
	private IImportPreview mPreview = null ~ delete _;
	private String mPreviewPath = new .() ~ delete _;
	private String mPreviewType = new .() ~ delete _;
	/// The options the preview was made with (the file's, which it borrows): new ones (another
	/// importer chosen) make it again.
	private ImportOptions mPreviewOptions = null;
	/// Whether the picker is open for this: it answers here, so it closes when this goes.
	private bool mPicking = false;
	// The body's: the tree holds them.
	private Sedulous.GUI.Button mGroupField = null;
	private Node mFilesScroll = null;
	private Node mFiles = null;
	private Node mPreviewView = null;
	private Node mFacts = null;
	private Node mDetail = null;
	private Sedulous.GUI.Label mWhy = null;
	private Sedulous.GUI.Button mRun = null;

	/// The asset types' icons, as the Assets panel shows them. BORROWED: the application's, which
	/// outlives the window; null: the generic one.
	public EditorIcons Icons = null;
	/// The domains' previews by asset type, and what reads their files. BORROWED: the context's;
	/// null: none, each file shows its icon.
	public ImportPreviewRegistry Previews = null;
	/// The pool the previews read their files on; null: no previews. Borrowed.
	public TaskPool Tasks = null;
	/// Asks for a name (the name prompt), taking the request; null: the group picker offers no New
	/// Group.... Owned.
	public delegate void(NameRequest request) AskName ~ delete _;
	/// Makes the group New Group... names; borrowed; null: no New Group....
	public AssetOperations Operations = null;

	/// The window over `body` (the markup's controls by id), showing sessions of `import`, its group
	/// field opening `picker` (both borrowed: they outlive it; a null picker picks nothing). TAKES
	/// OWNERSHIP of a reference to `body`; null makes a window that never opens.
	public this(AssetImport import, Picker picker, Node body)
	{
		mImport = import;
		mPicker = picker;
		mBody = body;
		if (mBody == null)
			return;
		mWindow = new Sedulous.GUI.Window();
		mWindow.Title = "Import";
		mWindow.AddClass("import-window");
		mWindow.Size = .(cWidth, cHeight);
		mWindow.Content.AddChild(mBody);
		mGroupField = Find<Sedulous.GUI.Button>("import-group");
		mFilesScroll = Find<Node>("import-files-scroll");
		mFiles = Find<Node>("import-files");
		mPreviewView = Find<Node>("import-preview-view");
		mFacts = Find<Node>("import-facts");
		mDetail = Find<Node>("import-detail");
		mWhy = Find<Sedulous.GUI.Label>("import-why");
		mRun = Find<Sedulous.GUI.Button>("import-run");
		if (mGroupField != null)
			mGroupField.SetOnClick(new () => { PickGroup(); });
		if (mRun != null)
			mRun.SetOnClick(new () => { Import(); });
		if (let cancel = Find<Sedulous.GUI.Button>("import-cancel"))
			cancel.SetOnClick(new () => { Close(); });
		// However it closes, the session lets go of it: a read that arrives after is dropped.
		mWindow.SetOnClose(new () => { Release(); });
	}

	/// Open as it goes, the group picker would answer into nothing: it closes, and so does this,
	/// letting go of its session. The body may outlive this: what of it calls back here goes.
	public ~this()
	{
		if (mPicking && (mPicker != null) && mPicker.IsOpen)
			mPicker.Close();
		Close();
		Release();
		DropSettings();
		if (mWindow != null)
			mWindow.SetOnClose(null);
	}

	/// One import of `paths` into `group`, as the editor runs one (files dropped, Import...): at
	/// once when nothing needs review; else in the window `window` gives (made only when one is
	/// needed) over `root`, `context` told when one is open already. Nothing to review in with no
	/// root.
	public static void Run(AssetImport import, EditorContext context, Span<StringView> paths, Group group, SceneRoot root,
		delegate ImportWindow() window)
	{
		let session = import.Begin(paths, group);
		if (session == null)
			return;
		defer session.ReleaseRef(); // the window takes its own
		if (AssetImport.NeedsNoReview(session))
		{
			import.Commit(session);
			return;
		}
		Review(context, session, root, window);
	}

	/// Opens the window made by `window` over `root` on `session` (a drop's, or a reimport's), which
	/// says so when one is open already.
	public static void Review(EditorContext context, AssetImport.Session session, SceneRoot root, delegate ImportWindow() window)
	{
		if (root == null)
			return;
		let shown = window();
		if ((shown == null) || !shown.Open(root, session))
			context.Notify(.Info, "An import is open already: finish it first.");
	}

	/// Where files dropped on the editor go: the group the Assets panel shows (`assets`, null: no
	/// panel), else the top of `sources`.
	public static Group DropGroup(AssetsView assets, ContentDatabase sources)
	{
		if ((assets != null) && (assets.CurrentGroup != null))
			return assets.CurrentGroup;
		return sources.RootGroup;
	}

	/// Opens it over `root` for `session` (it takes a reference of its own), its first file chosen;
	/// false with no markup, no session or one open.
	public bool Open(SceneRoot root, AssetImport.Session session)
	{
		if ((mWindow == null) || (session == null) || mWindow.IsOpen)
			return false;
		Release(); // a session left by a modal open refused
		session.AddRef();
		mSession = session;
		mRoot = root;
		mSelected = 0;
		mOpenKinds.Clear();
		delete mSession.OnChanged;
		mSession.OnChanged = new (file) =>
			{
				ShowFiles();
				if (file == mSelected)
				{
					ShowPreview(); // one waiting for the importer's read is made now
					ShowDetail();
				}
				ShowWhy();
			};
		ShowAll();
		mWindow.OpenModal(root);
		return true;
	}

	public bool IsOpen => (mWindow != null) && mWindow.IsOpen;

	public void Close()
	{
		if (IsOpen)
			mWindow.Close();
	}

	/// The editor's frame, passed to the chosen file's preview while the window is open.
	public void OnUpdate(IApplicationHost host, float dt)
	{
		if (!IsOpen)
			return;
		if (let frames = mPreview as IImportPreviewFrames)
			frames.OnUpdate(host, dt);
	}

	public void OnRenderWindow(IApplicationHost host, ref FrameContext frame)
	{
		if (!IsOpen)
			return;
		if (let frames = mPreview as IImportPreviewFrames)
			frames.OnRenderWindow(host, ref frame);
	}

	/// Imports what is kept and closes; false (it stays, saying why) when it cannot yet.
	public bool Import()
	{
		if (mSession == null)
			return false;
		if (mPreview != null)
			mPreview.StopReading(); // before the import changes what the importer read
		if (!mImport.Commit(mSession))
		{
			// The window stays, saying why: its preview is made again rather than stay stopped.
			mPreviewPath.Clear();
			ShowPreview();
			return false;
		}
		Close();
		return true;
	}

	/// Setting `name` of file `index`'s options was changed (in the grid, or by a kind row's box):
	/// the settings that follow from it (its importer's to say: a texture's colour space with its
	/// usage), what the file makes described again, shown in the tree and the details, and in the
	/// preview at once (a sound's trim shaded on its waveform).
	public void SettingChanged(int index, StringView name)
	{
		if ((mSession == null) || (index < 0) || (index >= mSession.Files.Count))
			return;
		let changed = mSession.Files[index];
		if ((changed.Importer != null) && (changed.Options != null) && changed.Options.FindSettingNamed(name, let setting))
		{
			changed.Importer.SettingChanged(changed.Options, setting.Field);
			// Not inside the grid's own edit.
			Later(new [=this, =index] () =>
				{
					if ((mSession == null) || (index >= mSession.Files.Count))
						return;
					// The part selected, found again in the new plan by what it is (its place may
					// move, or it may be gone: the file is selected then).
					let file = mSession.Files[index];
					let hadPart = (index == mSelected) && (mPart >= 0) && (mPart < file.Plan.Entries.Count);
					var kind = ImportResourceKind.Asset;
					let sourceName = scope String();
					if (hadPart)
					{
						kind = file.Plan.Entries[mPart].Kind;
						sourceName.Set(file.Plan.Entries[mPart].SourceName);
					}
					mImport.RefreshPlan(mSession, index);
					PlanChanged(index);
					if (hadPart)
					{
						mPart = -1;
						for (int e < file.Plan.Entries.Count)
						{
							if ((file.Plan.Entries[e].Kind == kind) && (file.Plan.Entries[e].SourceName == sourceName))
								mPart = e;
						}
					}
					ShowFiles(); // the tree: what it makes now
					if (index == mSelected)
						ShowDetail();
					ShowWhy();
				});
		}
		if (mPreview != null)
			mPreview.OnSettingsChanged();
	}

	/// Shows file `index`'s preview and settings.
	public void Select(int index)
	{
		if ((mSession == null) || (index < 0) || (index >= mSession.Files.Count))
			return;
		mSelected = index;
		mPart = -1;
		ShowFiles();
		ShowPreview();
		ShowDetail();
	}

	/// Shows part `entry` of file `index` (an entry of its plan): its preview and its details.
	public void SelectPart(int index, int entry)
	{
		if ((mSession == null) || (index < 0) || (index >= mSession.Files.Count) || (entry < 0)
			|| (entry >= mSession.Files[index].Plan.Entries.Count))
		{
			return;
		}
		mSelected = index;
		mPart = entry;
		ShowFiles();
		ShowPreview();
		ShowDetail();
	}

	/// The selected part's index in the selected file's plan; -1 when the file itself is selected.
	public int SelectedPart => mPart;

	/// A kind row's box: keeps or leaves every part of `kind` in file `index`. Where its importer has
	/// a setting for the kind, the box is that setting: unticked leaves them out as the importer does
	/// (a model's materials then name no textures), ticked imports them again; ticked while the
	/// setting is on but every part was left, it keeps them all again.
	public void SetKindKept(int index, ImportResourceKind kind, bool on)
	{
		if ((mSession == null) || (index < 0) || (index >= mSession.Files.Count))
			return;
		let file = mSession.Files[index];
		let setting = KindFlag(file, kind);
		if ((setting != null) && (*setting != on))
		{
			*setting = on;
			SettingChanged(index, file.Importer.KindSetting(kind));
			return;
		}
		for (let entry in file.Plan.Entries)
		{
			if (entry.Kind == kind)
				entry.Enabled = on;
		}
		PlanChanged(index);
		Later(new [=this] () =>
			{
				ShowFiles();
				ShowDetail();
				ShowWhy();
			});
	}

	/// File `index`'s plan changed (a part kept or dropped, the file described again): its settings
	/// carry the plan as the review stands, what the import will make part by part, and its preview
	/// draws that (a material dropped draws the default).
	private void PlanChanged(int index)
	{
		if ((mSession == null) || (index < 0) || (index >= mSession.Files.Count))
			return;
		let file = mSession.Files[index];
		if (file.Options != null)
			file.Options.Selection.CopyFrom(file.Plan);
		if ((index == mSelected) && (mPreview != null))
			mPreview.OnSettingsChanged();
	}

	/// Gives the other parts of part `e`'s kind in file `index` its own settings (the "Apply to all"
	/// in a part's details); how many it gave them to.
	public int SharePartSettings(int index, int e)
	{
		if ((mSession == null) || (index < 0) || (index >= mSession.Files.Count) || (e < 0)
			|| (e >= mSession.Files[index].Plan.Entries.Count))
		{
			return 0;
		}
		let file = mSession.Files[index];
		let given = file.Plan.Entries[e];
		if ((given.Settings == null) || (file.Importer == null))
			return 0;
		int count = 0;
		for (int i < file.Plan.Entries.Count)
		{
			let other = file.Plan.Entries[i];
			if ((i == e) || (other.Kind != given.Kind))
				continue;
			if (other.Settings == null)
				MakePartSettings(file, other);
			if ((other.Settings != null) && (other.Settings.GetType() == given.Settings.GetType()))
			{
				CopyScalars(given.Settings, other.Settings);
				count++;
			}
		}
		return count;
	}

	// `entry`'s own settings as its importer makes them, kept by the plan for the import; none when
	// parts of its kind have none.
	private void MakePartSettings(AssetImport.File file, ImportPlanEntry entry)
	{
		if (file.Importer == null)
			return;
		let group = (mSession.FindGroup != null) ? mSession.FindGroup() : null;
		let made = file.Importer.PartSettings(file.Path, file.Options, entry, group);
		entry.SetSettings(made);
		made?.ReleaseRef(); // the entry's reference holds it
	}

	// Copies `source`'s shown settings that are values (a flag, a number, a choice) into `target`, an
	// object of the same type; one held by reference is left alone.
	private static void CopyScalars(Object source, Object target)
	{
		let read = (uint8*)Internal.UnsafeCastToPtr(source);
		let write = (uint8*)Internal.UnsafeCastToPtr(target);
		for (Type t = source.GetType(); (t != null) && (t != typeof(RefCounted)) && (t != typeof(Object)); t = t.BaseType)
		{
			for (let field in t.GetFields())
			{
				if (!field.IsPublic || field.IsStatic || field.HasCustomAttribute<HiddenAttribute>() || field.FieldType.IsObject)
					continue;
				Internal.MemCpy(write + field.MemberOffset, read + field.MemberOffset, field.FieldType.Size);
			}
		}
	}

	/// The importer's setting that leaves `kind` out of `file`'s import, or null when it has none.
	private static bool* KindFlag(AssetImport.File file, ImportResourceKind kind)
	{
		let importer = file.Importer;
		if ((importer == null) || (file.Options == null))
			return null;
		let name = importer.KindSetting(kind);
		return name.IsEmpty ? null : file.Options.FindBoolSetting(name);
	}

	/// Opens or closes a kind of what file `index` would create, in the tree under it (its items
	/// listed or not).
	public void SetKindOpen(int index, ImportResourceKind kind, bool open)
	{
		let key = OpenKind(index, kind);
		if (open)
		{
			if (!mOpenKinds.Contains(key))
				mOpenKinds.Add(key);
		}
		else
			mOpenKinds.Remove(key);
		ShowFiles();
	}

	/// SetKindOpen for the chosen file.
	public void SetKindOpen(ImportResourceKind kind, bool open) => SetKindOpen(mSelected, kind, open);

	public bool IsKindOpen(int index, ImportResourceKind kind) => mOpenKinds.Contains(OpenKind(index, kind));
	public bool IsKindOpen(ImportResourceKind kind) => IsKindOpen(mSelected, kind);

	/// Gives file `index`'s settings to the session's other files of its importer (its "Apply to all
	/// ... in this import"); how many took them.
	public int ShareSettings(int index)
	{
		if ((mSession == null) || (index < 0) || (index >= mSession.Files.Count) || (mSession.Files[index].Options == null))
			return 0;
		let from = mSession.Files[index];
		int shared = 0;
		for (int i < mSession.Files.Count)
		{
			let to = mSession.Files[i];
			if ((i != index) && (to.Importer == from.Importer) && (to.Options != null) && to.Options.CopySettingsFrom(from.Options))
				shared++;
		}
		return shared;
	}

	// For tests: the session, the window, the chosen file, the line, its parts.
	public AssetImport.Session Session => mSession;
	/// Its window. Ours: a caller that keeps it takes a reference.
	public Sedulous.GUI.Window Window => mWindow;
	public int Selected => mSelected;
	public StringView Why => (mWhy != null) ? mWhy.Text : default;
	public Sedulous.GUI.Label WhyLine => mWhy;
	public Sedulous.GUI.Button ImportButton => mRun;
	public Sedulous.GUI.Button GroupField => mGroupField;
	/// The files' list, by importer, and what holds it.
	public Node Files => mFiles;
	public Node FilesScroll => mFilesScroll;
	/// The chosen file's preview, and the facts under it.
	public Node PreviewView => mPreviewView;
	/// The chosen file's registered preview; null when its type has none.
	public IImportPreview Preview => mPreview;
	public Node Facts => mFacts;
	/// The chosen file's settings.
	public Node Detail => mDetail;

	// The session lets go of it: told no more, a read that arrives after dropped.
	private void Release()
	{
		if (mSession == null)
			return;
		DeleteAndNullify!(mPreview); // first: it may read the session's files' settings (its view stays in the pane until the next one shows)
		mPreviewOptions = null;
		DeleteAndNullify!(mSession.OnChanged);
		mSession.Closed = true;
		mSession.ReleaseRef();
		mSession = null;
		DropSettings(); // its grid's source reads the session's options
		mPreviewPath.Clear();
		mPreviewType.Clear();
	}

	private void ShowAll()
	{
		if ((mGroupField != null) && (mSession != null))
			mGroupField.Text = AssetImport.ShownGroup(mSession, .. scope .());
		ShowFiles();
		ShowPreview();
		ShowDetail();
		ShowWhy();
	}

	// The group picker below the group field, the import's group checked.
	private void PickGroup()
	{
		let sources = mImport.Sources;
		if ((mSession == null) || (mPicker == null) || (mRoot == null) || (sources == null))
			return;
		let request = GroupPicker.Request(sources, mImport.GroupOf(mSession));
		request.OnPicked = new (key) => { PickedGroup(key); };
		request.OnContextMenu = new (menu, key) => { GroupMenu(menu, key); };
		mPicking = mPicker.Open(mRoot, request);
	}

	// Right-click a group (or the space under them, for the top one): New Group..., its name asked;
	// the picker stays open with the new group lit to pick. Each step finds its group again by key.
	private void GroupMenu(Sedulous.GUI.Menu menu, StringView key)
	{
		let sources = mImport.Sources;
		if ((sources == null) || (AskName == null) || (Operations == null))
			return;
		let parent = key.IsEmpty ? sources.RootGroup : GroupPicker.Find(sources, key);
		if (parent == null)
			return;
		let parentKey = GroupPicker.KeyOf(parent, .. new .());
		menu.AddItem("New Group...", new [=this, =parentKey] () => { AskNewGroup(parentKey); } ~ delete parentKey);
	}

	private void AskNewGroup(StringView parentKey)
	{
		let sources = mImport.Sources;
		let parent = (sources != null) ? GroupPicker.Find(sources, parentKey) : null;
		if ((parent == null) || (AskName == null))
			return;
		let request = new NameRequest();
		request.Title.Append("New Group in ");
		GroupPicker.ShownName(parent, request.Title);
		parent.UniqueGroupName("Group", request.Suggested);
		request.Accept.Set("Create");
		let refusalKey = new String(parentKey);
		request.Refusal = new [=this, =refusalKey] (name, outWhy) =>
			{
				if (let found = GroupFor(refusalKey))
					AssetNames.GroupRefusal(found, name, outWhy);
			} ~ delete refusalKey;
		let describeKey = new String(parentKey);
		request.Describe = new [=this, =describeKey] (name, outText) =>
			{
				if (let found = GroupFor(describeKey))
				{
					outText.AppendF("Makes the group {} in ", name);
					GroupPicker.ShownName(found, outText);
					outText.Append('.');
				}
			} ~ delete describeKey;
		let acceptedKey = new String(parentKey);
		request.Accepted = new [=this, =acceptedKey] (name) => { NewGroupNamed(acceptedKey, name); } ~ delete acceptedKey;
		AskName(request);
	}

	/// The group `key` names in the project's sources; null when it has gone.
	private Group GroupFor(StringView key)
	{
		let sources = mImport.Sources;
		return (sources != null) ? GroupPicker.Find(sources, key) : null;
	}

	// The group made in the one `parentKey` names, and the open picker refilled with it lit.
	private void NewGroupNamed(StringView parentKey, StringView name)
	{
		let parent = GroupFor(parentKey);
		if ((parent == null) || (Operations == null))
			return;
		let made = Operations.CreateGroup(parent, name);
		if ((made == null) || (mPicker == null) || !mPicker.IsOpen)
			return;
		let fresh = GroupPicker.Request(mImport.Sources, null);
		defer delete fresh;
		mPicker.Refill(fresh.Items, GroupPicker.KeyOf(made, .. scope .()));
	}

	private void PickedGroup(StringView key)
	{
		mPicking = false;
		let sources = mImport.Sources;
		if ((mSession == null) || (sources == null))
			return;
		if (let picked = GroupPicker.Find(sources, key))
		{
			mImport.SetGroup(mSession, picked);
			ShowAll();
		}
	}

	/// What heads the file's group: its importer's label.
	private static StringView LabelOf(AssetImport.File file)
	{
		let importer = file.Importer;
		if (importer == null)
			return "Other";
		return importer.Label;
	}

	/// The icon of the asset type the file's importer makes, as the Assets panel shows that type,
	/// appended to `outSource`.
	private void IconOf(AssetImport.File file, String outSource)
	{
		let importer = file.Importer;
		StringView typeName = default;
		if (importer != null)
			typeName = importer.ListedTypeName(file.Path);
		if (Icons == null)
			outSource.Append("Editor/Icons/Types/Asset.svg");
		else
			outSource.Append(Icons.ForTypeName(typeName, "Asset").Source);
	}

	/// The file's size on disk, appended to `outSize`; nothing when it cannot be read.
	private static void SizeOf(AssetImport.File file, String outSize)
	{
		if (FileStat(file.Path, let size, ?))
			ByteSizeText((uint64)size, outSize);
	}

	// The files, grouped by the importer each resolves to, in the order those first come, each group
	// headed by its label and count: each file kept or not (a failed one's box off), its icon, its
	// size, its state while it needs attention, the chosen one marked.
	private void ShowFiles()
	{
		if ((mFiles == null) || (mSession == null))
			return;
		mFiles.RemoveAllChildren();
		let labels = scope List<StringView>();
		for (let file in mSession.Files)
		{
			let label = LabelOf(file);
			if (!labels.Contains(label))
				labels.Add(label);
		}
		for (let label in labels)
		{
			int count = 0;
			for (let file in mSession.Files)
			{
				if (LabelOf(file) == label)
					count++;
			}
			Add(mFiles, Text(scope $"{label} · {count}", "import-section"));
			for (int i < mSession.Files.Count)
			{
				if (LabelOf(mSession.Files[i]) == label)
				{
					Add(mFiles, FileRow(i));
					AddPartRows(i);
				}
			}
		}
	}

	/// File `i`'s row: a node with one reference, the caller's.
	private Node FileRow(int i)
	{
		let file = mSession.Files[i];
		let row = new Sedulous.GUI.Panel();
		row.AddClass("import-file");
		if ((i == mSelected) && (mPart < 0))
			row.AddClass("selected");
		let kept = new Sedulous.GUI.CheckBox();
		kept.Checked = file.Kept;
		kept.Enabled = file.State != .Failed;
		kept.Tooltip = "Import this file";
		kept.SetOnToggled(new [=this, =i] (keep) =>
			{
				if ((mSession != null) && (i < mSession.Files.Count))
					mSession.Files[i].Kept = keep;
				ShowWhy();
			});
		let name = new Sedulous.GUI.Button();
		name.AddClass("import-file-name");
		name.Text = file.Name;
		name.Tooltip = file.Path;
		// The rows are made again: not under the click.
		name.SetOnClick(new [=this, =i] () => { Later(new [=this, =i] () => { Select(i); }); });
		let icon = new Sedulous.GUI.Image();
		icon.AddClass("import-file-icon");
		icon.Source = IconOf(file, .. scope .());
		icon.HitTestVisible = false;
		Add(row, kept);
		Add(row, icon);
		Add(row, name);
		// Its state only while it needs attention; a ready file shows its size.
		switch (file.State)
		{
		case .Ready:
			Add(row, Text(SizeOf(file, .. scope .()), "import-file-size"));
		case .Failed:
			Add(row, Text("Failed", "badge danger"));
		case .Reading:
			Add(row, Text("Reading", "badge warning"));
		}
		return row;
	}

	// The chosen file's preview, its facts under it: the preview a domain registers for the type its
	// importer lists it by, made again only when the file or that type changes (choosing a file again
	// reads it once); with none, its type's icon and its name. A preview reads its file off the main
	// thread, and its facts show again when the read comes back.
	private void ShowPreview()
	{
		if ((mPreviewView == null) || (mFacts == null) || (mSession == null) || (mSelected >= mSession.Files.Count))
			return;
		let file = mSession.Files[mSelected];
		let importer = file.Importer;
		let typeName = scope String();
		if (importer != null)
			typeName.Append(importer.ListedTypeName(file.Path));
		if ((file.Path != mPreviewPath) || (typeName != mPreviewType) || (file.Options !== mPreviewOptions))
		{
			mPreviewView.RemoveAllChildren();
			DeleteAndNullify!(mPreview);
			IImportPreviewFactory factory = null;
			if ((Previews != null) && (Tasks != null))
				factory = Previews.FindByName(typeName);
			// While the importer reads the file, its preview waits to show that read rather than
			// read it again (made when the read arrives, see Open).
			let waits = (factory != null) && (file.State == .Reading);
			if (waits)
			{
				mPreviewPath.Clear();
				mPreviewType.Clear();
				mPreviewOptions = null;
			}
			else
			{
				mPreviewPath.Set(file.Path);
				mPreviewType.Set(typeName);
				mPreviewOptions = file.Options;
			}
			if ((factory != null) && !waits)
			{
				if (file.Options != null)
					file.Options.Selection.CopyFrom(file.Plan); // the preview draws the plan as it stands
				mPreview = factory.Create(ImportPreviewSource(file.Path, file.Options, file.Prepared), Tasks);
			}
			if (mPreview != null)
			{
				mPreview.SetOnChanged(new [=this] () =>
					{
						ShowFacts();
						if (mPart >= 0)
							Later(new [=this] () => { ShowDetail(); }); // a part's view, now its preview has it
					});
				mPreviewView.AddChild(mPreview.View); // the preview keeps its own reference
			}
			else
			{
				let icon = new Sedulous.GUI.Image();
				icon.AddClass("import-preview-icon");
				icon.Source = IconOf(file, .. scope .());
				Add(mPreviewView, icon);
				Add(mPreviewView, Text(waits ? scope $"Reading {file.Name}..." : file.Name, "import-preview-name"));
			}
		}
		ShowSelectedPart(); // the whole file, or the part selected in the tree
		ShowFacts();
	}

	// Asks the preview to show the part selected in the tree, or the whole file when none is (or when
	// it cannot show that part): a preview that implements IImportPartPreview.
	private void ShowSelectedPart()
	{
		if ((mPreview == null) || (mSession == null) || (mSelected >= mSession.Files.Count))
			return;
		let parts = mPreview as IImportPartPreview;
		if (parts == null)
			return;
		let plan = mSession.Files[mSelected].Plan;
		if ((mPart >= 0) && (mPart < plan.Entries.Count) && parts.ShowPart(plan.Entries[mPart]))
			return;
		parts.ShowWhole();
	}

	// The chosen file's facts: its preview's (its importer's label without one), then its size.
	private void ShowFacts()
	{
		if ((mFacts == null) || (mSession == null) || (mSelected >= mSession.Files.Count))
			return;
		let file = mSession.Files[mSelected];
		mFacts.RemoveAllChildren();
		if (mPreview != null)
		{
			for (let fact in mPreview.Facts)
				Add(mFacts, Text(fact, "import-fact"));
		}
		else
			Add(mFacts, Text(LabelOf(file), "import-fact"));
		let size = SizeOf(file, .. scope .());
		if (!size.IsEmpty)
			Add(mFacts, Text(size, "import-fact"));
	}

	// The chosen file: its importer, its options, what it would create by kind.
	private void ShowDetail()
	{
		if ((mDetail == null) || (mSession == null) || (mSelected >= mSession.Files.Count))
			return;
		DropSettings(); // first: a part's grid reads its settings
		mDetail.RemoveAllChildren();
		let file = mSession.Files[mSelected];
		let index = mSelected;
		if ((mPart >= 0) && (mPart < file.Plan.Entries.Count))
		{
			ShowPart(index, mPart);
			return;
		}
		Add(mDetail, Text(file.Name, "import-title"));
		if (file.Importers.Count > 1)
		{
			let line = Row("import-importer");
			Add(line, Text("Import as", "form-label"));
			let choice = new Sedulous.GUI.ComboBox();
			for (let importer in file.Importers)
				choice.AddItem(importer.Label);
			choice.SelectedIndex = (int32)file.ImporterIndex; // before its callback: no change told
			choice.SetOnSelectionChanged(new [=this, =index] (picked) =>
				{
					if ((mSession == null) || (picked < 0))
						return;
					if (mPreview != null)
						mPreview.StopReading(); // another importer frees what this one read
					mImport.SetImporter(mSession, index, picked);
					Later(new [=this] () => { ShowAll(); }); // not under the combo's own event
				});
			Add(line, choice);
			Add(mDetail, line);
		}
		if (file.State == .Reading)
		{
			Add(mDetail, Text(scope $"Reading {file.Name}...", "form-help"));
			let bar = new Sedulous.GUI.ProgressBar();
			bar.Indeterminate = true;
			Add(mDetail, bar);
			return;
		}
		if (file.State == .Failed)
		{
			Add(mDetail, Text("It could not be read; the Console says why.", "form-help refused"));
			return;
		}
		// Its settings, as its importer declares them, drawn by the inspector's property editors,
		// written straight through: the importer's own, then each set added beside them (a
		// plugin's part of a model import), a grid each.
		DropSettings();
		if ((file.Options != null) && file.Options.HasSettings)
		{
			let targets = scope List<Object>();
			targets.Add(file.Options);
			for (let added in file.Options.AllAdded)
			{
				if (added.Settings != null)
					targets.Add(added.Settings);
			}
			for (let target in targets)
			{
				let source = new FieldPropertySource(target.GetType(), 1,
					new [=target] (index) => Internal.UnsafeCastToPtr(target),
					new [=target] (apply) => { apply(0, Internal.UnsafeCastToPtr(target)); });
				// A change brings the settings that follow from it (its importer's to say: a
				// texture's colour space with its usage), and shows in the preview at once (a
				// sound's trim shaded on its waveform).
				source.SetOnCommitted(new [=this, =index] (path) => { SettingChanged(index, path); });
				// Each setting beside what its importer says it does to this file, or disabled with
				// why it cannot apply.
				source.SetOnDescribe(new [=this, =index] (path, info) => { DescribeSetting(index, path, info); });
				let grid = new PropertyGrid();
				grid.AddClass("import-settings");
				grid.FitsRows = true; // as tall as its settings: what the file makes follows right under them
				grid.Source = source;
				mDetail.AddChild(grid);
				mSettings.Add(source);
				mSettingsGrids.Add(grid);
			}
			// The same settings for the drop's other files of this importer, in one click.
			int others = 0;
			for (int i < mSession.Files.Count)
			{
				if ((i != index) && (mSession.Files[i].Importer == file.Importer) && (mSession.Files[i].Options != null))
					others++;
			}
			if (others > 0)
			{
				let share = new Sedulous.GUI.Button();
				share.AddClass("import-share");
				share.Text = scope $"Apply to all {LabelOf(file)} in this import";
				share.Tooltip = scope $"Gives the {others} other {LabelOf(file)} files these settings";
				share.SetOnClick(new [=this, =index] () => { ShareSettings(index); });
				Add(mDetail, share);
			}
		}
		ShowClash(file, index);
		if (file.Plan.IsEmpty)
		{
			Add(mDetail, Text("It makes one asset, named after the file.", "form-help"));
			return;
		}
		if (HasTree(file))
			Add(mDetail, Text("What it makes is in the tree under it: open a kind, and select an item to see it.", "form-help"));
	}

	/// Whether a file's plan makes a tree under it: more than the one asset a single-file importer
	/// makes.
	private static bool HasTree(AssetImport.File file)
	{
		if ((file.Plan.Entries.Count > 1) || ((file.Plan.Entries.Count == 1) && (file.Plan.Entries[0].Kind != .Asset)))
			return true;
		for (let kind in ImportResourceKinds.InOrder(.. scope .())) // a kind left out still has its row, to tick it back
		{
			let setting = KindFlag(file, kind);
			if ((setting != null) && !*setting)
				return true;
		}
		return false;
	}

	// The tree under file `index`: each kind it makes, its box keeping or leaving all of it (mixed
	// while some are kept), its chevron and its count; an open kind lists its items, each with its
	// box and its name, selected to show it.
	private void AddPartRows(int index)
	{
		let file = mSession.Files[index];
		if ((file.State != .Ready) || !HasTree(file))
			return;
		for (let kind in ImportResourceKinds.InOrder(.. scope .()))
		{
			int count = 0;
			int kept = 0;
			for (let entry in file.Plan.Entries)
			{
				if (entry.Kind != kind)
					continue;
				count++;
				if (entry.Enabled)
					kept++;
			}
			// A kind its importer's setting has left out keeps its row, unticked, so it is turned back
			// on where it was turned off.
			let setting = KindFlag(file, kind);
			let off = (setting != null) && !*setting;
			if ((count == 0) && !off)
				continue;
			// The kind: open or close it, keep or leave all of it, and how many are kept.
			let open = IsKindOpen(index, kind);
			let head = Row("import-kind");
			let all = new Sedulous.GUI.CheckBox();
			all.Tooltip = (setting != null) ? "Import them, or leave them all out" : "Keep or leave all of them";
			all.Checked = !off && (kept == count);
			all.Indeterminate = !off && (kept > 0) && (kept < count); // after Checked, which settles it
			all.SetOnToggled(new [=this, =index, =kind] (on) => { SetKindKept(index, kind, on); });
			let toggle = new Sedulous.GUI.Button();
			toggle.AddClass("import-kind-toggle");
			toggle.AddClass("with-icon");
			toggle.Icon = open ? "Editor/Icons/chevron-down.svg" : "Editor/Icons/chevron-right.svg";
			toggle.Text = kind.Label;
			toggle.Tooltip = off ? "Left out: tick to import them" : (open ? "Hide them" : "Show them");
			toggle.Enabled = !off;
			toggle.SetOnClick(new [=this, =index, =kind, =open] () => { Later(new [=this, =index, =kind, =open] () => { SetKindOpen(index, kind, !open); }); });
			Add(head, all);
			Add(head, toggle);
			if (off)
				Add(head, Text("Left out", "import-kind-count"));
			else
				Add(head, Text(scope $"{kept} of {count}", "import-kind-count"));
			Add(mFiles, head);
			if (!open || off)
				continue;
			for (int e < file.Plan.Entries.Count)
			{
				let entry = file.Plan.Entries[e];
				if (entry.Kind != kind)
					continue;
				let line = Row("import-part");
				if ((index == mSelected) && (mPart == e))
					(line as UIWidget).AddClass("selected");
				let keep = new Sedulous.GUI.CheckBox();
				keep.Checked = entry.Enabled;
				keep.Tooltip = "Import it";
				keep.SetOnToggled(new [=this, =index, =e] (on) =>
					{
						if (let planned = Planned(index, e))
							planned.Enabled = on;
						PlanChanged(index);
						Later(new [=this] () =>
							{
								ShowFiles(); // its kind's box follows
								ShowDetail();
								ShowWhy();
							});
					});
				let name = new Sedulous.GUI.Button();
				name.AddClass("import-part-name");
				name.Text = entry.TargetName.IsEmpty ? entry.SourceName : entry.TargetName;
				// The rows are made again: not under the click.
				name.SetOnClick(new [=this, =index, =e] () => { Later(new [=this, =index, =e] () => { SelectPart(index, e); }); });
				Add(line, keep);
				Add(line, name);
				Add(mFiles, line);
			}
		}
	}

	// The selected part's details: what it is, its name to give it (with the file's own name when
	// it differs), and its box.
	private void ShowPart(int index, int e)
	{
		let entry = mSession.Files[index].Plan.Entries[e];
		Add(mDetail, Text(entry.Kind.ItemName, "import-part-kind"));
		let line = Row("import-part-name-line");
		Add(line, Text("Name", "form-label"));
		let name = new Sedulous.GUI.TextField();
		name.Text = entry.TargetName;
		name.Placeholder = entry.SourceName; // emptied, it keeps the importer's name
		name.SetOnTextChanging(new [=this, =index, =e] (text) =>
			{
				if (let planned = Planned(index, e))
					planned.TargetName.Set(text);
				ShowWhy(); // a rename may free the name, or take one
			});
		// Committed (Enter, or leaving it): the tree shows the new name.
		name.SetOnTextChanged(new [=this] (text) => { Later(new [=this] () => { ShowFiles(); }); });
		Add(line, name);
		Add(mDetail, line);
		if (!entry.TargetName.IsEmpty && (entry.TargetName != entry.SourceName))
			Add(mDetail, Text(scope $"In the file it is {entry.SourceName}.", "form-help"));
		let keep = new Sedulous.GUI.CheckBox();
		keep.Text = "Import it";
		keep.Checked = entry.Enabled;
		keep.SetOnToggled(new [=this, =index, =e] (on) =>
			{
				if (let planned = Planned(index, e))
					planned.Enabled = on;
				PlanChanged(index);
				Later(new [=this] () =>
					{
						ShowFiles();
						ShowWhy();
					});
			});
		Add(mDetail, keep);
		// What the part holds, as the file has it: read only, from the importer's read.
		let file = mSession.Files[index];
		let importer = file.Importer;
		if (importer == null)
			return;
		let facts = scope List<ImportPartFact>();
		defer { ClearAndDeleteItems!(facts); }
		importer.DescribePart(file.Path, file.Options, file.Prepared, entry, facts);
		if (!facts.IsEmpty)
		{
			Add(mDetail, Text("As the file has it", "import-part-kind"));
			for (let fact in facts)
			{
				let row = Row("import-part-fact");
				Add(row, Text(fact.Label, "form-label"));
				Add(row, Text(fact.Value, "import-part-fact-value"));
				Add(mDetail, row);
			}
		}
		ShowPartSettings(index, e);
		// What the preview shows of the part in its details (a skeleton's bones).
		if ((mPreview != null) && (index == mSelected))
		{
			if (let parts = mPreview as IImportPartPreview)
			{
				let view = parts.PartView(mSession.Files[index].Plan.Entries[e]);
				if (view != null)
					Add(mDetail, view);
			}
		}
	}

	// The part's own settings (a clip's root motion), as its importer makes them, in a grid; the plan
	// keeps them for the import. With others of its kind in the file, a button gives them all the
	// same.
	private void ShowPartSettings(int index, int e)
	{
		let file = mSession.Files[index];
		let entry = file.Plan.Entries[e];
		if (entry.Settings == null)
			MakePartSettings(file, entry);
		let settings = entry.Settings;
		if (settings == null)
			return;
		Add(mDetail, Text("Its own settings", "import-part-kind"));
		settings.AddRef(); // ours while the grid shows them: a new plan may let the entry's go
		mPartObject = settings;
		mPartSettings = new FieldPropertySource(settings.GetType(), 1,
			new [=settings] (slot) => Internal.UnsafeCastToPtr(settings),
			new [=settings] (apply) => { apply(0, Internal.UnsafeCastToPtr(settings)); });
		mPartGrid = new PropertyGrid();
		mPartGrid.AddClass("import-settings");
		mPartGrid.FitsRows = true;
		mPartGrid.Source = mPartSettings;
		mDetail.AddChild(mPartGrid);
		int others = 0;
		for (int i < file.Plan.Entries.Count)
			others += ((i != e) && (file.Plan.Entries[i].Kind == entry.Kind)) ? 1 : 0;
		if (others == 0)
			return;
		let share = new Sedulous.GUI.Button();
		share.AddClass("import-share");
		share.Text = scope $"Apply to all {entry.Kind.Label} in this file";
		share.Tooltip = "Gives every part of this kind in the file these settings";
		share.SetOnClick(new [=this, =index, =e] () => { SharePartSettings(index, e); });
		Add(mDetail, share);
	}

	// Describes file `index`'s setting `path` for its grid: hidden when a part or a kind row stands
	// for it, else beside what its importer says it does to this file, or disabled with why it
	// cannot apply.
	private void DescribeSetting(int index, StringView path, PropertyInfo info)
	{
		if ((mSession == null) || (index >= mSession.Files.Count))
			return;
		let described = mSession.Files[index];
		let importer = described.Importer;
		if ((importer == null) || (described.Options == null))
			return;
		// Only each part's default (each part carries its own): shown on the parts.
		if (importer.SettingIsPerPart(path))
		{
			info.Visible = false;
			return;
		}
		// A setting a kind row in the tree stands for is that row, not a second switch here.
		for (let kind in ImportResourceKinds.InOrder(.. scope .()))
		{
			let flag = importer.KindSetting(kind);
			if (!flag.IsEmpty && (flag == path))
			{
				info.Visible = false;
				return;
			}
		}
		if (!described.Options.FindSettingNamed(path, let setting))
			return;
		let effect = scope String();
		let reason = scope String();
		importer.DescribeSetting(described.Path, described.Options, described.Prepared, setting.Field, effect, reason);
		if (!reason.IsEmpty)
		{
			info.ReadOnly = true;
			info.Note.Set(reason);
		}
		else
			info.Note.Set(effect);
	}

	/// The settings' grids let go of their sources, then both go: the grids out of the detail.
	private void DropSettings()
	{
		for (let grid in mSettingsGrids)
		{
			grid.Source = null;
			grid.RemoveFromParent();
			grid.ReleaseRef();
		}
		mSettingsGrids.Clear();
		ClearAndDeleteItems!(mSettings);
		if (mPartGrid != null)
		{
			mPartGrid.Source = null;
			mPartGrid.RemoveFromParent();
			mPartGrid.ReleaseRef();
			mPartGrid = null;
		}
		DeleteAndNullify!(mPartSettings);
		if (mPartObject != null)
		{
			mPartObject.ReleaseRef();
			mPartObject = null;
		}
	}

	// What the file's name meets (AssetImport.ClashOf): nothing said when it is free or the file's
	// own earlier import; another type's asset said, to rename; another file's of its type said,
	// with Replace and Keep both.
	private void ShowClash(AssetImport.File file, int index)
	{
		let clash = AssetImport.ClashOf(mSession, file, .. scope .());
		if ((clash.Kind == .None) || (clash.Kind == .Reimport))
			return;
		let chosen = ImportPaths.ImportClashAllows(clash, file.OnConflict);
		Add(mDetail, Text(ImportPaths.DescribeImportClash(clash, .. scope .()), chosen ? "form-help" : "form-help refused"));
		if (clash.Kind != .SameType)
			return;
		let choices = Row("segmented");
		AddChoice(choices, file, index, "Replace", "The asset there takes this file; what refers to it keeps working", .Replace);
		AddChoice(choices, file, index, "Keep both", "This one under the next free name", .KeepBoth);
		Add(mDetail, choices);
	}

	private void AddChoice(Node into, AssetImport.File file, int index, StringView text, StringView tip, ImportConflictChoice choice)
	{
		let segment = new Sedulous.GUI.Button();
		segment.AddClass("segment");
		segment.Text = text;
		segment.Tooltip = tip;
		segment.IsToggle = true;
		segment.Checked = file.OnConflict == choice;
		segment.SetOnClick(new [=this, =index, =choice] () =>
			{
				if ((mSession != null) && (index < mSession.Files.Count))
					mSession.Files[index].OnConflict = choice;
				Later(new [=this] () =>
					{
						ShowDetail();
						ShowWhy();
					});
			});
		Add(into, segment);
	}

	// File `index`'s plan entry `entry`, while the session still has it.
	private ImportPlanEntry Planned(int index, int entry)
	{
		if ((mSession == null) || (index >= mSession.Files.Count))
			return null;
		let entries = mSession.Files[index].Plan.Entries;
		return (entry < entries.Count) ? entries[entry] : null;
	}

	// What Import does, or why it waits; Import with it.
	private void ShowWhy()
	{
		if (mSession == null)
			return;
		let why = scope String();
		let can = AssetImport.CanImport(mSession, why);
		if (mWhy != null)
		{
			mWhy.Text = why;
			if (can)
				mWhy.RemoveClass("refused");
			else
				mWhy.AddClass("refused");
		}
		if (mRun != null)
		{
			mRun.Enabled = can;
			int kept = 0;
			for (let file in mSession.Files)
			{
				if (file.Kept)
					kept++;
			}
			if (kept > 1)
				mRun.Text = scope $"Import {kept} Files";
			else
				mRun.Text = "Import";
		}
	}

	/// `work` after the event that asked (a control's own callback rebuilding the controls), at
	/// the GUI's next drain; at once out of one. TAKES OWNERSHIP of `work`.
	private void Later(delegate void() work)
	{
		let queue = (mBody != null) ? mBody.MutationQueue : null;
		if (queue == null)
		{
			defer delete work;
			work();
			return;
		}
		queue.Enqueue(work);
	}

	/// `child` into `into`, whose reference keeps it: the caller's one goes.
	private static void Add(Node into, Node child)
	{
		into.AddChild(child);
		child.ReleaseRef();
	}

	/// A label of `text` with the sheet's `classes`: a node with one reference, the caller's.
	private static Node Text(StringView text, StringView classes)
	{
		let label = new Sedulous.GUI.Label();
		label.AddClasses(classes);
		label.Text = text;
		return label;
	}

	/// A row of the sheet's class `cls`: a node with one reference, the caller's.
	private static Node Row(StringView cls)
	{
		let row = new Sedulous.GUI.Panel();
		row.AddClass(cls);
		return row;
	}

	private T Find<T>(StringView id) where T : Node => (mBody != null) ? mBody.FindElement(id) as T : null;
}
