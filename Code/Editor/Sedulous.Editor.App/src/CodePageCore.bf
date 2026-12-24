using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.GUI;
using Sedulous.Editor.Core;
using Sedulous.Profiler; // the page's check

namespace Sedulous.Editor.App;

// What a page whose subject is written as code does whatever its code is (a script, a shader, a GUI
// document or sheet), held by the page over the markup it is built on: an asset's (CodeAssetPage),
// or a file's under Code/ that is no asset (CodeFilePage). The page names the source file (Open, a
// path the project's sources mount reads); the core reads it into the code editor of the markup
// (`page-code`), coloured by the language the page names (OpenCode, CodeLanguages), and checks it a
// moment after each edit, the problems (the page's check finds them) shown in the problems list of
// the markup (`page-problems`) and on their lines; choosing one takes the code there. Save writes the
// source when it changed, then what the page's base writes (an asset, or nothing), and asks for a
// cook; a check after it says whether the game takes the new code or keeps the last that built.
//
// One history: each step the code's document keeps (typing merges as the document merges it) is a
// command on the page's stack, so the bar's Undo and Redo, the Edit menu and the code's own Ctrl+Z
// walk one history with the page's other edits (a shader's entry points), and Discard Changes puts
// the code back with the rest. A source that is not there is a problem in the list, the code read
// only. A source changed on disk reloads a clean page; a page with edits says so, and its Save asks
// before overwriting it.

class CodePageCore
{
	/// How long the code rests after an edit before it is checked, in seconds.
	public const float cCheckDelay = 0.6f;

	private const int cUndoLimit = 100000;
	private const float cFileCheckInterval = 1.0f;

	// One of the code's steps on the page's stack: done when pushed (the code did it), its undo
	// and redo the code's.
	private class CodeStepCommand : EditorCommand
	{
		private CodePageCore mCore;
		private bool mDone = false;

		public this(CodePageCore core)
		{
			mCore = core;
		}

		public override bool Execute()
		{
			if (mDone)
				mCore.Step(.Redo);
			mDone = true;
			return true;
		}

		public override void Undo() => mCore.Step(.Undo);
		public override StringView TypeId => "code_text";
	}

	/// What the page's check of `text` finds (a compile's errors), appended; the core deletes them.
	public delegate void(StringView text, List<CodeProblem> outProblems) CheckCode ~ delete _;
	/// After each check (a status, a preview following the code); null for nothing.
	public delegate void() OnCodeChecked ~ delete _;
	/// What the problems line says when the check found none (empty: "No problems"), appended;
	/// asked after CheckCode. Null for nothing.
	public delegate void(String outText) CleanSummary ~ delete _;
	/// What the page's base writes and its cook asked for (the asset, or nothing).
	public delegate Result<void, ErrorCode>() SaveBase ~ delete _;
	/// What the page's base reads again (the asset, or nothing).
	public delegate bool() ReloadBase ~ delete _;

	/// Borrowed, all: the page holding the core, its context and services; the code editor is the
	/// markup's.
	private EditorPage mPage;
	private EditorContext mContext;
	private AssetPageServices mServices;
	private CodeEditor mCode = null;
	private ProblemsList mProblems = null ~ delete _;
	private String mFileName = new .() ~ delete _;
	private String mSourcePath = new .() ~ delete _;
	/// The source as read or last written.
	private String mSaved = new .() ~ delete _;
	private bool mRead = false;
	private bool mListening = false;
	private uint32 mListener = 0;
	private uint32 mKeyListener = 0;
	/// The code's steps the page's stack holds.
	private int mSteps = 0;
	/// The page walking the code's history: no new step.
	private bool mStepping = false;
	private float mCheckIn = 0.0f;
	// The source file's size and time as the page last read or wrote it; the hash of the disk text a
	// refused Save warned about (a second Save overwrites that text); and whether an outside change
	// under unsaved edits has been warned about.
	private int64 mDiskSize = 0;
	private int64 mDiskTime = 0;
	private uint64 mRefusedSaveHash = 0;
	private bool mConflictWarned = false;
	private float mNextFileCheck = 1.0f;
	private List<CodeProblem> mFound = new .() ~ DeleteContainerAndItems!(_);

	/// The core of `page`, over the markup `content` (null: none loaded). All are borrowed and
	/// outlive it.
	public this(EditorPage page, EditorContext context, AssetPageServices services, Node content)
	{
		mPage = page;
		mContext = context;
		mServices = services;
		if (content == null)
			return;
		mCode = content.FindElement("page-code") as CodeEditor;
		if (let host = content.FindElement("page-problems") as UIWidget)
		{
			mProblems = new ProblemsList(host);
			mProblems.SetOnChoose(new [=this] (problem) => { GoTo(problem); });
		}
	}

	public ~this()
	{
		if ((mCode != null) && mListening)
		{
			mCode.RemoveEventListener(mKeyListener);
			mCode.Document.RemoveChangeListener(mListener);
		}
	}

	/// Reads the source `fileName` (a path the project's sources mount reads, "Code/Player.as";
	/// empty: the subject names none) into the code editor, and from then on keeps the page's
	/// history and dirty state with it. Called once, by the page's constructor.
	public void Open(StringView fileName)
	{
		if (!fileName.IsEmpty && (mContext.Project != null))
		{
			mFileName.Set(fileName);
			mContext.Project.SourceFile(mFileName, mSourcePath);
			if (System.IO.File.ReadAllText(mSourcePath, mSaved, true) case .Ok)
			{
				mRead = true;
				RememberSourceFile();
			}
			else
				mSaved.Clear();
		}
		if (mCode == null)
			return;
		mCode.SetText(mSaved);
		mCode.IsReadOnly = !mRead;
		let doc = mCode.Document;
		doc.SetUndoLimit(cUndoLimit); // the page's stack holds every step: none dropped under it
		mSteps = doc.UndoCount;
		mListener = doc.AddChangeListener(new [=this] (change) => { CodeChanged(); });
		// The code's own undo keys walk the page's one history.
		mKeyListener = mCode.AddEventListener(.KeyDown, new [=this] (e) =>
			{
				let key = (KeyEvent)e;
				let ctrl = (key.Modifiers & KeyModCtrl) != 0;
				let shift = (key.Modifiers & KeyModShift) != 0;
				let code = (Sedulous.GUI.KeyCode)key.KeyCode;
				if (!ctrl || ((key.Modifiers & (KeyModAlt | KeyModSuper)) != 0))
					return;
				if ((code == .Z) && !shift)
					mPage.Commands.Undo();
				else if (((code == .Z) && shift) || ((code == .Y) && !shift))
					mPage.Commands.Redo();
				else
					return;
				e.Handled = true;
			}, true);
		mListening = true;
	}

	/// Colours the code as `languageId` (the page's, once it knows it) and checks it, so the page
	/// opens with its problems.
	public void OpenCode(StringView languageId)
	{
		if ((mCode != null) && (mServices.Languages != null))
			mCode.SetLanguage(mServices.Languages.Find(languageId));
		CheckNow();
	}

	/// The page's frame: the source on disk looked at each second, and a check due run.
	public void Update(float dt)
	{
		mNextFileCheck -= dt;
		if (mNextFileCheck <= 0.0f)
		{
			mNextFileCheck = cFileCheckInterval;
			CheckSourceOnDisk();
		}
		if (mCheckIn > 0.0f)
		{
			mCheckIn -= dt;
			if (mCheckIn <= 0.0f)
				CheckNow();
		}
	}

	/// The source written when it changed, then what the page's base writes; the code checked
	/// again, and the user told whether the game takes it or keeps the last that built.
	public Result<void, ErrorCode> Save()
	{
		if (!mRead)
		{
			mContext.Notify(.Error, scope String()..AppendF("Not saved: {} is not there", mFileName.IsEmpty ? "its source" : (StringView)mFileName));
			return .Err(.NotFound);
		}
		// Changed outside the editor since the page read or wrote it: the first Save says so and
		// writes nothing; a second Save (the user's choice, having been told) overwrites it. Saved
		// over in silence, an edit made in another editor was lost.
		let onDisk = scope String();
		if (System.IO.File.ReadAllText(mSourcePath, onDisk, true) case .Ok)
		{
			let diskHash = HashBytes(onDisk.Ptr, onDisk.Length);
			if ((onDisk != mSaved) && (diskHash != mRefusedSaveHash))
			{
				mRefusedSaveHash = diskHash;
				mContext.Notify(.Warning, scope String()..AppendF(
					"Not saved: {} changed outside the editor. Save again to overwrite it, or Reload to take it", mFileName));
				return .Err(.OutOfDate);
			}
		}
		let text = Text(.. scope .());
		if ((text != mSaved) || (mRefusedSaveHash != 0))
		{
			if (System.IO.File.WriteAllText(mSourcePath, text) case .Err)
			{
				mContext.Notify(.Error, scope String()..AppendF("Could not write {}", mFileName));
				return .Err(.Unknown);
			}
			mSaved.Set(text);
			RememberSourceFile();
		}
		let saved = SaveBase(); // what the base holds, and a cook asked for
		if (saved case .Err)
			return saved;
		CheckNow();
		let clean = ErrorCount == 0;
		mContext.Notify(clean ? NoticeKind.Success : .Warning,
			clean ? "Saved: it cooks again now" : "Saved with errors: the game keeps the last version that built");
		return saved;
	}

	/// Reads the source file and what the page's base shows again. Replacing the text drops the
	/// code's own history with the page's.
	public bool Reload()
	{
		let text = scope String();
		if (mRead && (System.IO.File.ReadAllText(mSourcePath, text, true) case .Err))
			return false;
		if (!ReloadBase())
			return false;
		if (mRead)
		{
			mSaved.Set(text);
			if (mCode != null)
				mCode.SetText(mSaved);
			RememberSourceFile();
		}
		mPage.ClearDirty(); // the new text marked the page changed
		CheckSoon();
		return true;
	}

	/// Looks at the source on disk (the page does every second): changed outside the editor, a clean
	/// page reloads it and a dirty one says so once (its Save then asks before overwriting).
	public void CheckSourceOnDisk()
	{
		if (!mRead)
			return;
		int64 size = 0;
		int64 time = 0;
		if (!FileStat(mSourcePath, out size, out time))
			return;
		if ((size == mDiskSize) && (time == mDiskTime))
			return;
		mDiskSize = size;
		mDiskTime = time;
		let onDisk = scope String();
		if (System.IO.File.ReadAllText(mSourcePath, onDisk, true) case .Err)
			return;
		if (onDisk == mSaved)
			return; // touched, not changed
		if (!mPage.IsDirty)
		{
			if (mPage.ReloadFromSource())
				mContext.Notify(.Info, scope String()..AppendF("Reloaded {}: it changed outside the editor", mFileName));
			return;
		}
		if (!mConflictWarned)
		{
			mConflictWarned = true;
			mContext.Notify(.Warning, scope String()..AppendF(
				"{} changed outside the editor while it has edits here. Save asks before it overwrites that; Reload takes it", mFileName));
		}
	}

	/// Checks the code now (the page's own check), the problems shown in the list and on their lines.
	public void CheckNow()
	{
		using (ProfileScope("Editor.CodeCheck"))
		{
			mCheckIn = 0.0f;
			ClearAndDeleteItems!(mFound);
			if (mRead)
				CheckCode(Text(.. scope .()), mFound);
			else
			{
				let message = scope String();
				if (mFileName.IsEmpty)
					message.Append("The asset names no source file");
				else
					message.AppendF("The source file {} is not there (the code cannot be edited)", mFileName);
				mFound.Add(new CodeProblem(.Error, message, "", 0, 0, false));
			}
			let marks = scope List<CodeDiagnostic>();
			defer { ClearAndDeleteItems!(marks); }
			for (let p in mFound)
			{
				if (p.File.IsEmpty && mRead && (mCode != null))
					marks.Add(new CodeDiagnostic(RangeOf(p), p.Severity, p.Message));
			}
			if (mCode != null)
				mCode.SetDiagnostics(marks);
			if (mProblems != null)
			{
				let clean = scope String();
				if (mRead && (CleanSummary != null))
					CleanSummary(clean);
				mProblems.SetClean(clean);
				mProblems.Show(mFound);
			}
			if (OnCodeChecked != null)
				OnCodeChecked();
		}
	}

	/// Takes the code to `problem` (its own code's: an include's has no place here).
	public void GoTo(CodeProblem problem)
	{
		if ((mCode == null) || !problem.File.IsEmpty)
			return;
		mCode.SetCaret(.(problem.Line, problem.AtColumn ? problem.Column : 0));
		mCode.ScrollToCaret();
		mCode.RequestFocus();
	}

	/// Moves the cursor to `line` and `column` (1-based; 0 is the start) and brings it into view.
	public void ShowLine(uint32 line, uint32 column)
	{
		if (mCode == null)
			return;
		mCode.SetCaret(.((line > 0) ? line - 1 : 0, (column > 0) ? column - 1 : 0));
		mCode.ScrollToCaret();
		mCode.RequestFocus();
	}

	/// A check a moment from now, as after an edit (a page's other code changed: a sheet's preview
	/// markup).
	public void CheckSoon()
	{
		mCheckIn = cCheckDelay;
	}

	public CodeEditor Code => mCode;
	public ProblemsList Problems => mProblems;
	public bool SourceRead => mRead;
	public StringView SourceFileName => mFileName;
	public StringView SourcePath => mSourcePath;
	public Span<CodeProblem> Found => mFound;

	/// The code (as read, without a code editor), appended.
	public void Text(String outText)
	{
		if (mCode != null)
			mCode.GetText(outText);
		else
			outText.Append(mSaved);
	}

	public int ErrorCount
	{
		get
		{
			int errors = 0;
			for (let p in mFound)
				errors += (p.Severity == .Error) ? 1 : 0;
			return errors;
		}
	}

	/// The source file as it now stands is the one the page knows: no refused Save, no warning given.
	private void RememberSourceFile()
	{
		FileStat(mSourcePath, out mDiskSize, out mDiskTime);
		mRefusedSaveHash = 0;
		mConflictWarned = false;
	}

	private static bool IsWordByte(char8 c)
	{
		return ((c >= 'a') && (c <= 'z')) || ((c >= 'A') && (c <= 'Z')) || ((c >= '0') && (c <= '9')) || (c == '_') || ((uint8)c >= 0x80);
	}

	// Where a problem is marked: the word at its place, or one character; its line's text when the
	// check named no column.
	private CodeRange RangeOf(CodeProblem p)
	{
		let doc = mCode.Document;
		uint32 l = (doc.LineCount == 0) ? 0 : Math.Min(p.Line, doc.LineCount - 1);
		let text = doc.LineText(l);
		if (!p.AtColumn)
		{
			int first = 0;
			while ((first < text.Length) && ((text[first] == ' ') || (text[first] == '\t')))
				++first;
			return .(.(l, (uint32)first), .(l, (uint32)text.Length));
		}
		let c = Math.Min((int)p.Column, text.Length);
		var end = c;
		while ((end < text.Length) && IsWordByte(text[end]))
			++end;
		if ((end == c) && (end < text.Length))
			++end;
		return .(.(l, (uint32)c), .(l, (uint32)end));
	}

	private void CodeChanged()
	{
		mPage.MarkDirty(); // typing merged into a step already on the stack changes the code too
		mCheckIn = cCheckDelay;
		if (mStepping)
			return;
		let steps = mCode.Document.UndoCount;
		if (steps > mSteps)
			mPage.Commands.Execute(new CodeStepCommand(this));
		mSteps = steps;
	}

	private void Step(TextEditCommand command)
	{
		if (mCode == null)
			return;
		mStepping = true;
		mCode.Run(command);
		mStepping = false;
		mCode.Document.BreakMerge(); // typing after an undo starts a step of its own
		mSteps = mCode.Document.UndoCount;
		mCheckIn = cCheckDelay;
	}
}
