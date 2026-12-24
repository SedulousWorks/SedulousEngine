using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.GUI;
using Sedulous.Runtime.Client;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.App;

// A page over a file under the project's Code/ that is no asset (a script is a file), built from
// its markup: the code page's core (CodePageCore) reads the file, checks it, saves it and keeps its
// history on the page's stack. Save writes the file when it changed and asks for a cook.

abstract class CodeFilePage : MarkupPage, ICodePage
{
	/// How long the code rests after an edit before it is checked, in seconds.
	public const float cCheckDelay = CodePageCore.cCheckDelay;

	private CodePageCore mCore ~ delete _;

	/// The page over `sourceName`, the file's path as the project's sources mount reads it
	/// ("Code/Enemies/Wolf.as"), titled by its file name, from the markup at `markupPath`. It takes
	/// `services`.
	public this(EditorContext context, AssetPageServices services, StringView sourceName, StringView markupPath)
		: base(context, services, FileNameOf(sourceName), markupPath)
	{
		mCore = new CodePageCore(this, context, Services, Content);
		mCore.CheckCode = new [=this] (text, outProblems) => { CheckCode(text, outProblems); };
		mCore.OnCodeChecked = new [=this] () => { OnCodeChecked(); };
		mCore.CleanSummary = new [=this] (outText) => { CleanSummary(outText); };
		mCore.SaveBase = new [=this] () => SaveMarkup(); // a cook asked for
		mCore.ReloadBase = new () => true;
		mCore.Open(sourceName);
	}

	public override void OnUpdate(IApplicationHost host, float dt)
	{
		base.OnUpdate(host, dt);
		mCore.Update(dt);
	}

	/// The file written when it changed, and a cook asked for; the code checked again, and the user
	/// told whether the game takes it or keeps the last that built.
	public override Result<void, ErrorCode> Save() => mCore.Save();

	/// Reads the file again. Replacing the text drops the code's own history with the page's.
	public override bool ReloadFromSource() => mCore.Reload();

	/// Looks at the file on disk (the page does every second): changed outside the editor, a clean
	/// page reloads it and a dirty one says so once (its Save then asks before overwriting).
	public void CheckSourceOnDisk() => mCore.CheckSourceOnDisk();

	/// Checks the code now (the page's own check), the problems shown in the list and on their lines.
	public void CheckNow() => mCore.CheckNow();

	/// Takes the code to `problem` (its own code's: an include's has no place here).
	public void GoTo(CodeProblem problem) => mCore.GoTo(problem);

	public void ShowLine(uint32 line, uint32 column) => mCore.ShowLine(line, column);

	// === For tests ===

	public CodeEditor Code => mCore.Code;
	public ProblemsList Problems => mCore.Problems;
	public bool SourceRead => mCore.SourceRead;
	public StringView SourceFileName => mCore.SourceFileName;
	public Span<CodeProblem> Found => mCore.Found;

	/// The code (as read, without a code editor), appended.
	public void Text(String outText) => mCore.Text(outText);

	public int ErrorCount => mCore.ErrorCount;

	/// Colours the code as `languageId` (the derived page's, once it knows it) and checks it, so
	/// the page opens with its problems.
	protected void OpenCode(StringView languageId) => mCore.OpenCode(languageId);

	/// What the page's check of `text` finds (a compile's errors), appended; the page deletes them.
	protected abstract void CheckCode(StringView text, List<CodeProblem> outProblems);

	/// After each check (a status, a preview following the code).
	protected virtual void OnCodeChecked() { }

	/// What the problems line says when the check found none (empty: "No problems"), appended;
	/// asked after CheckCode.
	protected virtual void CleanSummary(String outText) { }

	protected StringView SourcePath => mCore.SourcePath;

	/// A check a moment from now, as after an edit.
	protected void CheckSoon() => mCore.CheckSoon();

	private Result<void, ErrorCode> SaveMarkup() => base.Save();

	/// The file name ending `sourceName` ("Wolf.as" for "Code/Enemies/Wolf.as").
	private static StringView FileNameOf(StringView sourceName)
	{
		let slash = sourceName.LastIndexOf('/');
		return (slash >= 0) ? sourceName.Substring(slash + 1) : sourceName;
	}
}
