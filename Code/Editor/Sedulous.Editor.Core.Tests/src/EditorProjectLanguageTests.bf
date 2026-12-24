using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Engine.Project;
using Sedulous.Editor.Project;
using Sedulous.Runtime;
using Sedulous.Script.Pipeline;

namespace Sedulous.Editor.Core.Tests;

/// A linked part of a plugin whose manifest names it `id` and `name`.
class NamedLinkedPart : PluginPart
{
	private String mId = new .() ~ delete _;
	private String mManifest = new .() ~ delete _;
	private PluginPartKind mKind;

	public this(StringView id, StringView name, PluginPartKind kind)
	{
		mId.Set(id);
		mKind = kind;
		let manifest = scope PluginManifest();
		manifest.Id.Set(id);
		manifest.Name.Set(name);
		manifest.Version.Set("1.0.0");
		manifest.EngineVersion.Set(EngineVersion.String);
		Test.Assert(manifest.Write(mManifest) case .Ok);
	}

	public override StringView PluginId => mId;
	public override PluginPartKind Kind => mKind;
	public override StringView ManifestXml => mManifest;
	public override void Load(PluginContext context) {}
}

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
		let current = "<u32 name=\"version\">19</u32>";
		Test.Assert(text.Contains(current), text);
		text.Replace(current, scope $"<u32 name=\"version\">{version}</u32>");
		Test.Assert(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok);
	}

	/// Writes the file `file` (its path in the project's folder) into the project at `dir`.
	private static void AddFile(StringView dir, StringView file)
	{
		let path = PathJoin(dir, file, .. scope .());
		Directory.CreateDirectory(PathParent(path, .. scope .())).IgnoreError();
		let text = "// a file\n";
		Test.Assert(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok);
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
			// Physics and audio with their backends beside the language, as every new project has them.
			Test.Assert((project.Settings.Plugins.Count == 5) && (Count(project.Settings, "angelscript") == 1));
			Test.Assert((Count(project.Settings, "physics") == 1) && (Count(project.Settings, "physics_jolt") == 1));
			Test.Assert((Count(project.Settings, "audio") == 1) && (Count(project.Settings, "audio_miniaudio") == 1));
		}
		let none = Scratch("scratch_project_languages_none", .. scope .());
		defer RemoveDirectoryRecursive(none);
		Test.Assert(EditorProject.Create(none, "Q", Span<StringView>()) case .Ok);
		let project = EditorProject.Open(none);
		Test.Assert(project != null);
		defer delete project;
		Test.Assert((project.Settings.Plugins.Count == 4) && (Count(project.Settings, "angelscript") == 0), "none asked for, none enabled; physics and audio as ever");
	}

	/// A project written before AngelScript was a plugin (version 15) enables it as it opens when it
	/// has an AngelScript file, once, a script still in Sources/ (where an older project kept it)
	/// included; one with no AngelScript files does not; and a project written since keeps it off
	/// when its author turned it off. The language is the file's extension.
	[Test]
	public static void AnOlderProjectEnablesAngelScriptWhenItHasItsFiles()
	{
		let dir = Scratch("scratch_project_languages_old", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "Old", Span<StringView>()) case .Ok);
		AddFile(dir, "Code/Coin.as");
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

		// A script not yet moved under Code/.
		let sources = Scratch("scratch_project_languages_sources", .. scope .());
		defer RemoveDirectoryRecursive(sources);
		Test.Assert(EditorProject.Create(sources, "Sources", Span<StringView>()) case .Ok);
		AddFile(sources, "Sources/Scripts/Coin.as");
		WrittenAt(sources, 15);
		{
			let project = EditorProject.Open(sources);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(Count(project.Settings, "angelscript") == 1, "a script in Sources/ uses it");
		}

		// No AngelScript file: it stays off.
		let plain = Scratch("scratch_project_languages_plain", .. scope .());
		defer RemoveDirectoryRecursive(plain);
		Test.Assert(EditorProject.Create(plain, "Plain", Span<StringView>()) case .Ok);
		AddFile(plain, "Code/Other.cob");
		WrittenAt(plain, 15);
		{
			let project = EditorProject.Open(plain);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(Count(project.Settings, "angelscript") == 0, "no file of its is AngelScript");
		}

		// Written since, without it: its author's choice stands.
		let since = Scratch("scratch_project_languages_since", .. scope .());
		defer RemoveDirectoryRecursive(since);
		Test.Assert(EditorProject.Create(since, "Since", Span<StringView>()) case .Ok);
		AddFile(since, "Code/Coin.as");
		let project = EditorProject.Open(since);
		Test.Assert(project != null);
		defer delete project;
		Test.Assert(Count(project.Settings, "angelscript") == 0);
	}

	/// New Project offers the script languages among the plugins the editor links, once each by the
	/// name its manifest gives, and nothing else they link.
	[Test]
	public static void LinkedScriptLanguagesAreTheLanguagePluginsLinkedOnceEach()
	{
		let linked = scope List<PluginPart>();
		defer { ClearAndDeleteItems!(linked); }
		linked.Add(new NamedLinkedPart("meter", "Meter", .Engine)); // a plugin, not a language
		linked.Add(new NamedLinkedPart("angelscript", "AngelScript", .Engine));
		linked.Add(new NamedLinkedPart("angelscript", "AngelScript", .Pipeline));
		let languages = scope List<ScriptLanguageChoice>();
		defer { ClearAndDeleteItems!(languages); }
		EditorProject.LinkedScriptLanguages(linked, languages);
		Test.Assert(languages.Count == 1);
		Test.Assert(languages[0].Id == "angelscript");
		Test.Assert(languages[0].Name == "AngelScript");

		let none = scope List<ScriptLanguageChoice>();
		EditorProject.LinkedScriptLanguages(Span<PluginPart>(), none); // a build with no language
		Test.Assert(none.IsEmpty);
	}
}
