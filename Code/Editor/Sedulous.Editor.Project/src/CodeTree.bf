using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Engine.Project;

namespace Sedulous.Editor.Project;

/// A folder or a file under one of the project's code folders.
class CodeEntry
{
	public String Name = new .() ~ delete _;
	/// Within the project, forward slashes: Code/Enemies/Boss.as.
	public String Path = new .() ~ delete _;
	public bool IsFolder;
	/// Null for a code folder itself.
	public CodeEntry Parent;
	/// Folders first, then files, each by name. Owned.
	public List<CodeEntry> Children = new .() ~ DeleteContainerAndItems!(_);
}

/// The project's code folders as they are on disk, a tree each: Code/, its scripts and their
/// project files, and Plugins/, its own plugin packages (its game's native code, project-local
/// plugins), when it has that folder. What the editor's walks of Code/ pass by is not listed (a
/// language's build output, any name starting with a dot), so the tree and the sweeps agree.
///
/// Load walks the folders and is a worker's job; after it the tree is the main thread's, kept in
/// step by Apply with the files a sweep found changed, rather than walked again. A sweep sees
/// files, so a folder shows once a file is in it, and goes when it is gone from disk.
class CodeTree
{
	private static String[2] sFolders = .(ProjectLayout.CodeDir, ProjectLayout.PluginsDir);

	private String mProjectDirectory = new .() ~ delete _;
	private CodeEntry[2] mRoots;
	private uint64 mVersion = 0;

	public this(StringView projectDirectory)
	{
		mProjectDirectory.Set(projectDirectory);
	}

	public ~this()
	{
		for (let root in mRoots)
			delete root;
	}

	/// The code folders, in the order they are shown: Code, Plugins.
	public static Span<String> Folders => sFolders;

	/// Counts the changes: a view builds again when it moves.
	public uint64 Version => mVersion;

	/// Whether a name under a code folder is listed: a folder CodeTooling.IsSkippedFolder does not
	/// pass by, a file that is not hidden.
	public static bool IsListed(StringView name, bool isFolder, Span<String> buildOutput)
	{
		if (isFolder)
			return !CodeTooling.IsSkippedFolder(name, buildOutput);
		return name.IsEmpty || (name[0] != '.');
	}

	/// Walks the folders, passing by what `buildOutput` names (ScriptLanguageCooks.
	/// BuildOutputFolders). A worker's call, before the tree is handed to the main thread.
	public void Load(Span<String> buildOutput)
	{
		for (int i < 2)
		{
			DeleteAndNullify!(mRoots[i]);
			if (DirectoryExists(OnDisk(sFolders[i], .. scope .())))
			{
				mRoots[i] = Make(sFolders[i], sFolders[i], true, null);
				Walk(mRoots[i], buildOutput);
			}
		}
		mVersion++;
	}

	/// The folder's tree (one of Folders); null when the project has no such folder.
	public CodeEntry Root(StringView folder)
	{
		for (int i < 2)
		{
			if (sFolders[i] == folder)
				return mRoots[i];
		}
		return null;
	}

	/// The entry at `path` (within the project); null when the tree has none.
	public CodeEntry Find(StringView path)
	{
		let segments = Segments(path, .. scope .());
		if (segments.IsEmpty)
			return null;
		var entry = Root(segments[0]);
		for (int i = 1; (i < segments.Count) && (entry != null); i++)
			entry = Child(entry, segments[i]);
		return entry;
	}

	/// The files a sweep found added, changed or removed (paths within the project): each one there
	/// now is listed, with the folders it is in, and each one gone is taken out, with any folder
	/// around it that is gone from disk too. A path outside the code folders, or in a folder passed
	/// by, changes nothing. True when the tree changed.
	public bool Apply(Span<String> changed, Span<String> buildOutput)
	{
		bool any = false;
		for (let path in changed)
			any = ApplyOne(path, buildOutput) || any;
		if (any)
			mVersion++;
		return any;
	}

	// Folders before files, then by name as a reader sorts them, case only breaking a tie.
	private static bool Before(CodeEntry a, CodeEntry b)
	{
		if (a.IsFolder != b.IsFolder)
			return a.IsFolder;
		StringView x = a.Name;
		StringView y = b.Name;
		let shared = Math.Min(x.Length, y.Length);
		for (int i < shared)
		{
			let lx = x[i].ToLower;
			let ly = y[i].ToLower;
			if (lx != ly)
				return lx < ly;
		}
		if (x.Length != y.Length)
			return x.Length < y.Length;
		for (int i < shared)
		{
			if (x[i] != y[i])
				return x[i] < y[i];
		}
		return false;
	}

	// The parts of a path, split at either slash, empty ones dropped.
	private static void Segments(StringView path, List<StringView> outParts)
	{
		int start = 0;
		for (int i = 0; i <= path.Length; i++)
		{
			if ((i < path.Length) && (path[i] != '/') && (path[i] != '\\'))
				continue;
			if (i > start)
				outParts.Add(path.Substring(start, i - start));
			start = i + 1;
		}
	}

	private static void Insert(CodeEntry folder, CodeEntry child)
	{
		int at = 0;
		while ((at < folder.Children.Count) && Before(folder.Children[at], child))
			at++;
		folder.Children.Insert(at, child);
	}

	private static CodeEntry Child(CodeEntry folder, StringView name)
	{
		for (let child in folder.Children)
		{
			if (child.Name == name)
				return child;
		}
		return null;
	}

	private void Walk(CodeEntry folder, Span<String> buildOutput)
	{
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		let folders = scope List<bool>();
		ListDirectory(OnDisk(folder.Path, .. scope .()), scope [&](name, isDirectory) =>
			{
				names.Add(new String(name));
				folders.Add(isDirectory);
			});
		for (int i < names.Count)
		{
			if (!IsListed(names[i], folders[i], buildOutput))
				continue;
			let child = Make(names[i], scope $"{folder.Path}/{names[i]}", folders[i], folder);
			if (child.IsFolder)
				Walk(child, buildOutput);
			Insert(folder, child);
		}
	}

	private bool ApplyOne(StringView path, Span<String> buildOutput)
	{
		let segments = Segments(path, .. scope .());
		int root = 2;
		for (int i = 0; (i < 2) && (segments.Count >= 2); i++)
		{
			if (segments[0] == sFolders[i])
				root = i;
		}
		if (root == 2)
			return false;
		for (int i = 1; i < segments.Count; i++)
		{
			if (!IsListed(segments[i], i + 1 < segments.Count, buildOutput))
				return false;
		}
		let joined = scope String(segments[0]);
		for (int i = 1; i < segments.Count; i++)
			joined.AppendF("/{}", segments[i]);
		return FileExists(OnDisk(joined, .. scope .())) ? Add(root, segments) : Remove(root, segments);
	}

	private bool Add(int root, Span<StringView> segments)
	{
		bool added = false;
		if (mRoots[root] == null)
		{
			mRoots[root] = Make(segments[0], segments[0], true, null);
			added = true;
		}
		var entry = mRoots[root];
		for (int i = 1; i < segments.Length; i++)
		{
			var child = Child(entry, segments[i]);
			if (child == null)
			{
				child = Make(segments[i], scope $"{entry.Path}/{segments[i]}", i + 1 < segments.Length, entry);
				Insert(entry, child);
				added = true;
			}
			entry = child;
		}
		return added;
	}

	private bool Remove(int root, Span<StringView> segments)
	{
		var entry = mRoots[root];
		for (int i = 1; (i < segments.Length) && (entry != null); i++)
			entry = Child(entry, segments[i]);
		if ((entry == null) || entry.IsFolder)
			return false;
		// The file, then each folder around it that went with it.
		while (entry.Parent != null)
		{
			let parent = entry.Parent;
			parent.Children.Remove(entry);
			delete entry;
			if (DirectoryExists(OnDisk(parent.Path, .. scope .())))
				return true;
			entry = parent;
		}
		DeleteAndNullify!(mRoots[root]);
		return true;
	}

	private static CodeEntry Make(StringView name, StringView path, bool isFolder, CodeEntry parent)
	{
		let entry = new CodeEntry();
		entry.Name.Set(name);
		entry.Path.Set(path);
		entry.IsFolder = isFolder;
		entry.Parent = parent;
		return entry;
	}

	private void OnDisk(StringView path, String outPath) => PathJoin(mProjectDirectory, path, outPath);
}
