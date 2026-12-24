using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Content;
using Sedulous.GUI;
using Sedulous.Runtime.Client;
using Sedulous.Pipeline.Core;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.App;

// A page over an asset written as code (a shader, a GUI document or sheet): the asset names its
// source file, which the code page's core (CodePageCore) reads, checks, saves and keeps in one
// history with the asset's edits. Save writes the source when it changed, then the asset.

abstract class CodeAssetPage : AssetObjectPage, ICodePage
{
	/// How long the code rests after an edit before it is checked, in seconds.
	public const float cCheckDelay = CodePageCore.cCheckDelay;

	private CodePageCore mCore ~ delete _;

	public this(EditorContext context, AssetPageServices services, Instance instance, Type type, StringView markupPath)
		: base(context, services, instance, type, markupPath)
	{
		mCore = new CodePageCore(this, context, Services, Content);
		mCore.CheckCode = new [=this] (text, outProblems) => { CheckCode(text, outProblems); };
		mCore.OnCodeChecked = new [=this] () => { OnCodeChecked(); };
		mCore.CleanSummary = new [=this] (outText) => { CleanSummary(outText); };
		mCore.SaveBase = new [=this] () => SaveAsset(); // the asset, and a cook asked for
		mCore.ReloadBase = new [=this] () => ReadAsset();
		let asset = ObjectAs<Asset>();
		mCore.Open(((asset != null) && !asset.FileName.IsEmpty) ? asset.FileName.Value : "");
	}

	public override void OnUpdate(IApplicationHost host, float dt)
	{
		base.OnUpdate(host, dt);
		mCore.Update(dt);
	}

	/// The source written when it changed, then the asset; the code checked again, and the user
	/// told whether the game takes it or keeps the last that built.
	public override Result<void, ErrorCode> Save() => mCore.Save();

	/// Reads the source file and the asset again. Replacing the text drops the code's own history
	/// with the page's.
	public override bool ReloadFromSource() => mCore.Reload();

	/// Looks at the source on disk (the page does every second): changed outside the editor, a clean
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

	/// A check a moment from now, as after an edit (a page's other code changed: a sheet's preview
	/// markup).
	protected void CheckSoon() => mCore.CheckSoon();

	private Result<void, ErrorCode> SaveAsset() => base.Save();
	private bool ReadAsset() => base.ReloadFromSource();
}
