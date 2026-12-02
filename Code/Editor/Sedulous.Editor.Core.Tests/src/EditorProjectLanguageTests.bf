using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Engine.Project;
using Sedulous.Editor.Project;
using Sedulous.Script.Pipeline;

namespace Sedulous.Editor.Core.Tests;

/// The script languages a project enables: a new one AngelScript unless it is given others, and one
/// written before AngelScript became a plugin the languages its scripts use, as the editor opens it.
static class EditorProjectLanguageTests
{
	private static void Scratch(StringView name, String outPath)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), name, outPath);
		RemoveDirectoryRecursive(outPath);
	}

	/// The manifest's data version set back to `version`, as an older engine wrote it.
	private static void WrittenAt(StringView dir, uint32 version)
	{
		let path = PathJoin(dir, ProjectLayout.ManifestFile, .. scope .());
		let bytes = scope List<uint8>();
		Test.Assert(ReadFile(path, bytes) case .Ok);
		let text = scope String(StringView((char8*)bytes.Ptr, bytes.Count));
		let current = "<u32 name=\"version\">16</u32>";
		Test.Assert(text.Contains(current), text);
		text.Replace(current, scope $"<u32 name=\"version\">{version}</u32>");
		Test.Assert(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok);
	}

	/// Adds a script asset in `language` (empty: none recorded) to the project at `dir`.
	private static void AddScript(StringView dir, StringView name, StringView language)
	{
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let instance = project.SourceDb.RootGroup.CreateInstance(name, typeof(ScriptClassAsset).GetFullName(.. scope .()));
		Test.Assert(instance != null);
		let script = scope ScriptClassAsset();
		script.Language.Set(language);
		Test.Assert(instance.WriteObject(script) case .Ok);
	}

	private static int Count(ProjectSettings settings, StringView id)
	{
		int count = 0;
		for (let entry in settings.Plugins)
			if (entry.Id == id)
				count++;
		return count;
	}

	[Test]
	public static void ANewProjectEnablesAngelScriptUnlessGivenOtherLanguages()
	{
		let dir = Scratch("scratch_project_languages_new", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert((project.Settings.Plugins.Count == 1) && (Count(project.Settings, "angelscript") == 1));
		}
		let none = Scratch("scratch_project_languages_none", .. scope .());
		defer RemoveDirectoryRecursive(none);
		Test.Assert(EditorProject.Create(none, "Q", Span<StringView>()) case .Ok);
		let project = EditorProject.Open(none);
		Test.Assert(project != null);
		defer delete project;
		Test.Assert(project.Settings.Plugins.IsEmpty, "none asked for, none enabled");
	}

	/// A project written before AngelScript was a plugin (version 15) enables it as it opens when a
	/// script uses it, a script with no language recorded included, once; one with no AngelScript
	/// scripts does not; and a project written since keeps it off when its author turned it off.
	[Test]
	public static void AnOlderProjectEnablesAngelScriptWhenItsScriptsUseIt()
	{
		ScriptPipeline.RegisterAll();
		let dir = Scratch("scratch_project_languages_old", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Old", Span<StringView>()) case .Ok);
		AddScript(dir, "Coin", ""); // no language recorded: AngelScript
		WrittenAt(dir, 15);
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(Count(project.Settings, "angelscript") == 1, "its script uses it");
			Test.Assert(project.SaveSettings() case .Ok);
		}
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(Count(project.Settings, "angelscript") == 1, "saved, and not added twice");
		}

		// No AngelScript script: it stays off.
		let plain = Scratch("scratch_project_languages_plain", .. scope .());
		defer RemoveDirectoryRecursive(plain);
		Test.Assert(EditorProject.Create(plain, "Plain", Span<StringView>()) case .Ok);
		AddScript(plain, "Other", "cobol");
		WrittenAt(plain, 15);
		{
			let project = EditorProject.Open(plain);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(Count(project.Settings, "angelscript") == 0, "no script of its uses it");
		}

		// Written since, without it: its author's choice stands.
		let since = Scratch("scratch_project_languages_since", .. scope .());
		defer RemoveDirectoryRecursive(since);
		Test.Assert(EditorProject.Create(since, "Since", Span<StringView>()) case .Ok);
		AddScript(since, "Coin", "angelscript");
		let project = EditorProject.Open(since);
		Test.Assert(project != null);
		defer delete project;
		Test.Assert(Count(project.Settings, "angelscript") == 0);
	}
}
