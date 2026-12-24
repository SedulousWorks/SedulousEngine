using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Pipeline.Core;
using Sedulous.Script;
using Sedulous.Script.Pipeline;

namespace Sedulous.Editor.Project;

/// A script made in the code (EditorProject.CreateScript): its file (a source path, Code/...), the
/// key its behavior is named by, and the project file made with it (empty: none); on failure the
/// file is empty and Problem says why.
class CreatedScript
{
	public String FileName = new .() ~ delete _;
	public String Key = new .() ~ delete _;
	public String ProjectFile = new .() ~ delete _;
	public String Problem = new .() ~ delete _;
}

/// New code: a script seeded from its language's starter, and the project file a language whose
/// classes build together needs. The Assets panel's New Script and script_create both make code
/// here, so one place decides where a project file goes and what key a new script answers to.
extension EditorProject
{
	/// Writes a new script of `language` named `name` in `folder` (a path within Code/; empty: Code/
	/// itself), seeded from the language cook's starter for a behavior of `kind`, its class named
	/// after the file. A language whose classes build together also gets a project file at the top of
	/// Code/, named for the project, when none holds the folder.
	public void CreateScript(StringView language, StringView folder, StringView name, BehaviorKind kind, CreatedScript outMade)
	{
		let cook = ScriptLanguageCooks.Find(language);
		if (cook == null)
		{
			outMade.Problem.AppendF("no cook for the language '{}' is loaded", language);
			return;
		}
		if (!folder.IsEmpty && !PathStaysInside(folder))
		{
			outMade.Problem.AppendF("folder '{}' is not a path within Code/", folder);
			return;
		}
		// Its classes build in a project: with none holding the folder, one goes at the top of Code/.
		if (cook.BuildsInAssembly && !ProjectFileHolds(language, folder))
		{
			let projectName = PathIsPlainComponent(Name) ? Name : "Game";
			if (!CreateScriptProject(language, "", projectName, outMade.ProjectFile))
			{
				outMade.Problem.AppendF("could not write a {} project file at the top of '{}'", language, CodeRoot(.. scope .()));
				return;
			}
		}
		if (!ScriptCreators.CreateScriptFile(SourcesMount, language, folder, name, kind, outMade.FileName))
		{
			outMade.FileName.Clear();
			outMade.Problem.AppendF("could not create '{}': the name is not one plain file name, or the file under '{}' did not write",
				name, CodeRoot(.. scope .()));
			return;
		}
		// The key the code gives it: its path within Code/ for a script, its class's name for a
		// language whose classes build together.
		let records = scope List<CodeRecord>();
		defer { ClearAndDeleteItems!(records); }
		ListCode(records);
		for (let record in records)
		{
			if ((record.Asset != null) && (record.Asset.FileName.Value == outMade.FileName) && !record.Key.IsEmpty)
			{
				outMade.Key.Set(record.Key);
				break;
			}
		}
	}

	/// Whether a project file of `language` is in `folder` (a path within Code/) or a folder above
	/// it, up to Code/ itself; false for a language whose classes do not build together.
	public bool ProjectFileHolds(StringView language, StringView folder)
	{
		let build = ScriptAssemblyCooks.Find(language);
		if (build == null)
			return false;
		let at = scope String(folder);
		let files = scope List<String>();
		defer { ClearAndDeleteItems!(files); }
		while (true)
		{
			let inCode = at.IsEmpty ? scope String(SourceGroups.Code) : PathJoin(SourceGroups.Code, at, .. scope .());
			ClearAndDeleteItems!(files);
			ScriptAssemblies.ListSourcesUnder(SourcesMount, inCode, build.ProjectExtension, files);
			for (let file in files)
			{
				if (PathParent(file, .. scope .()) == inCode)
					return true;
			}
			if (at.IsEmpty)
				return false;
			let parent = PathParent(at, .. scope .());
			at.Set(parent);
		}
	}

	/// Writes a project file of `language` named `name` in `folder` (a path within Code/), with its
	/// local files beside it, its source path appended to `outFileName`; false when the language
	/// builds no project, the name is not one plain file name or the file is there already.
	public bool CreateScriptProject(StringView language, StringView folder, StringView name, String outFileName)
	{
		return ScriptCreators.CreateScriptProjectFile(SourcesMount, language, folder, name, outFileName);
	}
}
