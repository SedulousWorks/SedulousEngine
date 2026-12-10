using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Editor.Project;
using Sedulous.Engine.Project;
using Sedulous.Editor.Mcp;
using static Sedulous.Integration.Mcp.McpCalls;

namespace Sedulous.Integration.Mcp;

/// project_create's script languages: AngelScript by default, the ones named otherwise ([] for
/// none), and a name that is no official language refused with the list.
static class ProjectCreateLanguagesTests
{
	/// project_create's arguments with `languages` the list given.
	static JsonValue Create(StringView dir, StringView name, Span<StringView> languages)
	{
		let arguments = With(With(Obj(), "directory", dir), "name", name);
		let list = JsonValue.MakeArray();
		for (let language in languages)
			list.Add(JsonValue.MakeString(language));
		arguments.Set("languages", list);
		return arguments;
	}

	static bool Enables(StringView dir, StringView id, out int count)
	{
		count = 0;
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		count = project.Settings.Plugins.Count;
		return project.Settings.FindPlugin(id) != null;
	}

	[Test]
	public static void ProjectCreateEnablesTheLanguagesItIsGiven()
	{
		let server = scope McpServer();
		AllowScratch(server);
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		ProjectOpenTools.Register(server, session, owner);

		let plain = Scratch("mcp_create_languages_default", .. scope .());
		defer RemoveDirectoryRecursive(plain);
		delete CallOk(server, "project_create", With(With(Obj(), "directory", plain), "name", "Default"));
		// Physics and audio with their backends come with every new project, beside its languages.
		Test.Assert(Enables(plain, "angelscript", let count) && (count == 5), "AngelScript by default");
		Test.Assert(Enables(plain, "physics", ?) && Enables(plain, "physics_jolt", ?));
		Test.Assert(Enables(plain, "audio", ?) && Enables(plain, "audio_miniaudio", ?));

		let none = Scratch("mcp_create_languages_none", .. scope .());
		defer RemoveDirectoryRecursive(none);
		delete CallOk(server, "project_create", Create(none, "None", Span<StringView>()));
		Test.Assert(!Enables(none, "angelscript", let noneCount) && (noneCount == 4), "[] is none; physics and audio as ever");

		let named = Scratch("mcp_create_languages_named", .. scope .());
		defer RemoveDirectoryRecursive(named);
		delete CallOk(server, "project_create", Create(named, "Named", scope StringView[]("angelscript")));
		Test.Assert(Enables(named, "angelscript", let namedCount) && (namedCount == 5));

		let wrong = Scratch("mcp_create_languages_wrong", .. scope .());
		defer RemoveDirectoryRecursive(wrong);
		let refused = CallResponse(server, "project_create", Create(wrong, "Wrong", scope StringView[]("cobol")));
		defer delete refused;
		let text = refused.Get("result").Get("content").At(0).Get("text").AsString();
		Test.Assert(refused.Get("result").Get("isError").AsBool(), scope String(text));
		Test.Assert(text.Contains("no script language 'cobol'") && text.Contains("angelscript"), scope String(text));
		Test.Assert(!System.IO.File.Exists(PathJoin(wrong, ProjectLayout.ManifestFile, .. scope .())), "nothing created");
	}
}
