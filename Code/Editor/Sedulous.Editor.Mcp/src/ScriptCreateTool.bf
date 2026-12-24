using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Pipeline.Core;
using Sedulous.Script.Pipeline;
using Sedulous.Script;
using Sedulous.VFS;

namespace Sedulous.Editor.Mcp;

/// script_create: a new script file from the chosen backend's own starter for the kind of
/// behavior, never hand written text, at Code/<folder>/<name>.<ext>, its class named after the
/// file. A script is its file: there is no asset. The name uniquifies rather than overwrites. A first
/// script of a language whose classes build together into a project gets that project's file too.
/// The description teaches the loop: edit the FILE, script_validate, attach it by the key it answers.
static class ScriptCreateTool
{
	private static StringView[3] cKinds = .("entity", "scene", "run");

	/// The kind of behavior `name` names (entity, scene, run); an entity's for any other.
	public static BehaviorKind ParseKind(StringView name)
	{
		switch (name)
		{
		case "scene": return .Scene;
		case "run": return .Run;
		default: return .Entity;
		}
	}

	/// The name script_create takes for `kind`.
	public static StringView KindName(BehaviorKind kind) => (kind == .Scene) ? "scene" : ((kind == .Run) ? "run" : "entity");

	public static void Register(McpServer server, ProjectSession session)
	{
		let schema = scope SchemaBuilder();
		schema.Str("name", "the file's stem, which names the class", true);
		schema.Str("language", "the script language: one whose plugin the project enables (angelscript); an unknown one is refused with the list", true);
		schema.Enum("kind", cKinds, "the kind of behavior whose starter it seeds (default entity)");
		schema.Str("folder", "the folder within Code/ to write it in (slash-joined; default Code/ itself)");
		server.RegisterTool("script_create",
			"""
			Create a new script file from the backend's starter template: writes Code/<folder>/<name>.<ext> with the kind's starter source, its class named after the file. Kinds: 'entity' (an EntityBehavior, set on an entity's Behavior component), 'scene' (a SceneBehavior, set in the scene's Scene Behavior settings), 'run' (a RunBehavior, the game's own object, set as the project's run behavior). Returns the behavior's key (what behavior_add and the settings name it by) and the file - edit the FILE to write your gameplay code and use script_validate as the loop. No cook is needed to attach it. For a language whose classes build together into a project, the first script with no project file in its folder or one above also gets one at the top of Code/, answered as projectFile.
			""",
			schema.Build(), .Creates,
			new (arguments, outResult, outError) => Create(session, arguments, outResult, outError));
	}

	private static bool Create(ProjectSession session, JsonValue arguments, JsonValue outResult, String outError)
	{
		if (!session.IsOpen)
		{
			outError.Append(McpTools.cNoProject);
			return false;
		}
		let requestedName = McpTools.ArgString(arguments, "name", .. scope .());
		if (requestedName.IsEmpty)
		{
			outError.Append("name must not be empty");
			return false;
		}
		let language = McpTools.ArgString(arguments, "language", .. scope .());
		let cook = ScriptLanguageCooks.Find(language);
		let suffix = ScriptLanguageCooks.ExtensionOf(language, .. scope .());
		if ((cook == null) || suffix.IsEmpty)
		{
			ScriptValidateTool.NoLanguage(language, outError);
			return false;
		}
		let kind = ParseKind(McpTools.ArgString(arguments, "kind", .. scope .()));
		let folder = McpTools.ArgString(arguments, "folder", .. scope .());
		if (!folder.IsEmpty && !PathStaysInside(folder))
		{
			outError.AppendF("folder '{}' is not a path within Code/", folder);
			return false;
		}

		// A language whose classes build together needs a project file holding the script: with none
		// in its folder or one above, one goes at the top of Code/, named for the project.
		let projectFile = scope String();
		if (cook.BuildsInAssembly && !ProjectFileHolds(session.Project.SourcesMount, language, folder))
		{
			let projectName = PathIsPlainComponent(session.Project.Name) ? session.Project.Name : "Game";
			if (!ScriptCreators.CreateScriptProjectFile(session.Project.SourcesMount, language, "", projectName, projectFile))
			{
				outError.AppendF("could not write a {} project file at the top of '{}' (log_read says why)", language,
					session.Project.CodeRoot(.. scope .()));
				return false;
			}
		}
		let fileName = scope String();
		if (!ScriptCreators.CreateScriptFile(session.Project.SourcesMount, language, folder, requestedName, kind, fileName))
		{
			outError.AppendF("could not create '{}': the name is not one plain file name, or the file under '{}' did not write (log_read says which)",
				requestedName, session.Project.CodeRoot(.. scope .()));
			return false;
		}
		// The key the code gives it: its path within Code/.
		let key = scope String();
		{
			let records = scope List<CodeRecord>();
			defer { ClearAndDeleteItems!(records); }
			session.Project.ListCode(records);
			for (let record in records)
			{
				if ((record.Asset != null) && (record.Asset.FileName.Value == fileName) && !record.Key.IsEmpty)
				{
					key.Set(record.Key);
					break;
				}
			}
		}

		outResult.Set("key", JsonValue.MakeString(key));
		outResult.Set("language", JsonValue.MakeString(language));
		outResult.Set("kind", JsonValue.MakeString(KindName(kind)));
		outResult.Set("sourceFile", JsonValue.MakeString(session.Project.SourceFile(fileName, .. scope .())));
		outResult.Set("fileName", JsonValue.MakeString(fileName));
		if (!projectFile.IsEmpty)
			outResult.Set("projectFile", JsonValue.MakeString(projectFile));
		return true;
	}

	/// Whether a project file of `language` is in `folder` (a path within Code/) or a folder above
	/// it, up to Code/ itself.
	private static bool ProjectFileHolds(IFileSystem sources, StringView language, StringView folder)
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
			ScriptAssemblies.ListSourcesUnder(sources, inCode, build.ProjectExtension, files);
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
}
