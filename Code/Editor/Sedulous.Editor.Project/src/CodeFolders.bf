using System;
using System.Collections;
using System.Diagnostics;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.VFS;
using Sedulous.Script.Pipeline;
using Sedulous.Engine.Project;

namespace Sedulous.Editor.Project;

/// The project's code folders as the editor shows them (the Assets panel's Code and Plugins
/// nodes), a CodeTree kept in step with the disk. Code/ follows the cook's sweep of the sources
/// mount, which walks the code folder already (TakeSourceChanges, from the cook's OnSourcesSwept);
/// Plugins/, which no other sweep reaches, has a watch of its own here, swept on the watch lane
/// about once a second. What the walks pass by (a language's build output, hidden folders) is read
/// from the registered languages on the main thread and handed to the work.
///
/// The owner finishes the pool's work before it lets this go: a walk or a sweep in flight reads it.
class CodeFolders
{
	/// How often the Plugins watch is swept.
	public const double cSweepSeconds = 1.0;

	private CodeTree mTree ~ delete _;
	/// The project's folder, for the Plugins watch.
	private NativeFileSystem mProject ~ delete _;
	/// What the walk and the Plugins watch pass by, read again on the main thread only while no
	/// work is in flight, since the work reads it.
	private List<String> mBuildOutput = new .() ~ DeleteContainerAndItems!(_);
	/// Borrowed.
	private TaskPool mTasks = null;
	private TaskLane mLane = .Shared;
	/// The walk or a sweep in flight, a reference held until its completion, and what a sweep
	/// found (written on the worker, read by the completion).
	private TaskHandle mWork = null;
	private List<String> mSweepFound = null;
	private bool mLoaded = false;
	private int64 mLastSweep = 0;

	public this(StringView projectDirectory)
	{
		mTree = new CodeTree(projectDirectory);
		mProject = new NativeFileSystem(projectDirectory);
	}

	public ~this()
	{
		if (mWork != null)
			mWork.ReleaseRef();
		if (mSweepFound != null)
			DeleteContainerAndItems!(mSweepFound);
	}

	/// The tree; null until Start's walk has ended.
	public CodeTree Tree => mLoaded ? mTree : null;

	/// Loads the tree and baselines the Plugins watch on `lane` of `tasks` (a walk of both
	/// folders); the tree shows once that ends. Then Update sweeps on the same lane. `tasks` is
	/// BORROWED.
	public void Start(TaskPool tasks, TaskLane lane)
	{
		Debug.Assert(mWork == null);
		mTasks = tasks;
		mLane = lane;
		mLoaded = false;
		SkipNoCode();
		let tree = mTree;
		let watch = mProject.ChangeSource;
		let buildOutput = mBuildOutput;
		mWork = tasks.Submit("Code folders",
			new [=tree, =watch, =buildOutput] (context) =>
			{
				tree.Load(buildOutput);
				watch.Track(ProjectLayout.PluginsDir);
				return .Ok;
			},
			new (result) =>
			{
				mWork.ReleaseRef();
				mWork = null;
				mLoaded = true;
				mLastSweep = Stopwatch.GetTimestamp();
			},
			lane);
		mWork.AddRef();
	}

	/// Once a frame: the Plugins watch swept off the frame about once a second.
	public void Update()
	{
		if ((mTasks == null) || !mLoaded || (mWork != null))
			return;
		let now = Stopwatch.GetTimestamp();
		if ((now - mLastSweep) < (int64)(cSweepSeconds * 1000000))
			return;
		mLastSweep = now;
		SkipNoCode();
		let found = new List<String>();
		mSweepFound = found;
		let watch = mProject.ChangeSource; // only this sweep touches it while it runs
		mWork = mTasks.Submit("Plugins sweep",
			new [=watch, =found] (context) =>
			{
				watch.Poll(found);
				return .Ok;
			},
			new (result) =>
			{
				mWork.ReleaseRef();
				mWork = null;
				let buildOutput = ScriptLanguageCooks.BuildOutputFolders(.. scope .());
				defer { ClearAndDeleteItems!(buildOutput); }
				mTree.Apply(mSweepFound, buildOutput);
				DeleteContainerAndItems!(mSweepFound);
				mSweepFound = null;
			},
			mLane);
		mWork.AddRef();
	}

	/// What the cook's sweep of the sources found (paths in the sources mount): its Code/ paths
	/// are applied to the tree.
	public void TakeSourceChanges(Span<String> changed)
	{
		if (!mLoaded)
			return; // the walk in flight reads the folder as it is
		let code = scope List<String>();
		for (let path in changed)
		{
			if (SourcePath.AfterFolder(path, ProjectLayout.CodeDir, let rest) && !rest.IsEmpty)
				code.Add(path);
		}
		if (code.IsEmpty)
			return;
		let buildOutput = ScriptLanguageCooks.BuildOutputFolders(.. scope .());
		defer { ClearAndDeleteItems!(buildOutput); }
		mTree.Apply(code, buildOutput);
	}

	// The Plugins watch passes by what the tree does not list, the languages read here, on the main
	// thread, while no work is in flight.
	private void SkipNoCode()
	{
		ClearAndDeleteItems!(mBuildOutput);
		ScriptLanguageCooks.BuildOutputFolders(mBuildOutput);
		mProject.SetChangeSkip(new (folder) => CodeTooling.IsSkippedFolder(PathFilename(folder, .. scope .()), mBuildOutput));
	}
}
