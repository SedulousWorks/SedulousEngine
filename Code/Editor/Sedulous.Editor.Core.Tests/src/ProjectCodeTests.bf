using System;
using System.IO;
using Sedulous.Core.IO;
using Sedulous.Script;
using Sedulous.Script.Pipeline;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core.Tests;

/// A project makes its new scripts itself, for script_create and the Assets panel alike.
static class ProjectCodeTests
{
	/// A script is written under Code/<folder>/, seeded from its language's starter with its class
	/// named after the file, and answers the key the code gives it, its path within Code/; a language
	/// whose files stand alone gets no project file. A folder out of Code/, an unknown language and a
	/// name that is no plain file name are refused, each saying why, with nothing written.
	[Test]
	public static void AProjectWritesANewScriptAndAnswersItsKey()
	{
		AngelScript.AngelScriptCook.Register(ScriptLanguageCooks.CookSurface);
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_editor_project_code", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;

		let made = scope CreatedScript();
		project.CreateScript("angelscript", "Pickups", "Coin", .Entity, made);
		Test.Assert(made.Problem.IsEmpty, made.Problem);
		Test.Assert(made.FileName == "Code/Pickups/Coin.as", made.FileName);
		Test.Assert(made.Key == "Pickups/Coin.as", made.Key);
		Test.Assert(made.ProjectFile.IsEmpty, "its files stand alone");
		Test.Assert(!project.ProjectFileHolds("angelscript", "Pickups"));
		let source = scope String();
		Test.Assert(File.ReadAllText(project.SourceFile(made.FileName, .. scope .()), source) case .Ok);
		Test.Assert(source.Contains("class Coin"), source);

		let outside = scope CreatedScript();
		project.CreateScript("angelscript", "../Elsewhere", "Coin", .Entity, outside);
		Test.Assert(outside.FileName.IsEmpty && outside.Problem.Contains("not a path within Code/"), outside.Problem);
		Test.Assert(!File.Exists(PathJoin(dir, "Elsewhere/Coin.as", .. scope .())));

		let unknown = scope CreatedScript();
		project.CreateScript("nolanguage", "", "Coin", .Entity, unknown);
		Test.Assert(unknown.FileName.IsEmpty && unknown.Problem.Contains("no cook for the language 'nolanguage'"), unknown.Problem);

		let badName = scope CreatedScript();
		project.CreateScript("angelscript", "", "a/b", .Entity, badName);
		Test.Assert(badName.FileName.IsEmpty && badName.Key.IsEmpty && badName.Problem.Contains("could not create 'a/b'"), badName.Problem);
	}
}
