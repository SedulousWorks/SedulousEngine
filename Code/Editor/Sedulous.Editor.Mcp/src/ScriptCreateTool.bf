using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Script.Pipeline;
using Sedulous.Script;

namespace Sedulous.Editor.Mcp;

/// script_create: the editor's New Asset recipe, headless. The chosen backend's own starter
/// for the kind of behavior, never hand written text, goes to Code/<group>/<name>.<ext>, and a script asset
/// envelope names it. The name uniquifies rather than overwrites. The description teaches
/// the loop: edit the FILE, script_validate, asset_cook to make the class attachable.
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
		let languages = scope List<String>();
		defer { ClearAndDeleteItems(languages); }
		ScriptValidateTool.LanguageChoices(languages);
		let choices = scope List<StringView>();
		for (let language in languages)
			choices.Add(language);

		let schema = scope SchemaBuilder();
		schema.Str("name", "the asset name (also the source file stem)", true);
		schema.Enum("language", choices, "the script backend", true);
		schema.Enum("kind", cKinds, "the kind of behavior whose starter it seeds (default entity)");
		schema.Str("group", "source-DB group path to place it in (slash-joined; default root)");
		server.RegisterTool("script_create",
			"""
			Create a new script asset from the backend's starter template: writes Code/<group>/<name>.<ext> (the project's code folder, in the group's folder there) with the kind's starter source, its class named after the asset, and creates the script asset referencing it. Kinds: 'entity' (an EntityBehavior, set on an entity's Behavior component), 'scene' (a SceneBehavior, set in the scene's Scene Behavior settings), 'run' (a RunBehavior, the game's own object, set as the project's run behavior). Returns the asset guid and the source file path - edit the FILE to write your gameplay code, use script_validate as the loop, then asset_cook to make the class attachable.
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
			outError.AppendF("the '{}' backend is not available in this host (it may be disabled in this build)", language);
			return false;
		}
		let kind = ParseKind(McpTools.ArgString(arguments, "kind", .. scope .()));

		// The same creation File > New and asset_create run: the starter written to the project's
		// Code/ folder, a behaviour's class named after the asset, the asset pointing at the file.
		let root = session.Project.SourceDb.RootGroup;
		let group = McpTools.ResolveGroupPath(root, McpTools.ArgString(arguments, "group", .. scope .()));
		let sourcesRoot = session.Project.SourcesRoot(.. scope .());
		let codeRoot = session.Project.CodeRoot(.. scope .());
		let instance = ScriptCreators.CreateScript(.(group, root, sourcesRoot, requestedName, default, codeRoot), language, suffix, kind,
			ScriptCreators.BaseNameOf(kind));
		if (instance == null)
		{
			outError.AppendF("could not create '{}': the source file under '{}' or the asset did not write (log_read says which)", requestedName, codeRoot);
			return false;
		}
		let name = instance.Name;
		// The file it wrote, as its asset names it (Code/<group>/<name>.<ext>, or .2 on a clash).
		let fileName = scope String();
		{
			let written = instance.ReadObject();
			defer delete written;
			if (let asset = written as ScriptClassAsset)
				fileName.Set(asset.FileName.Value);
		}
		let path = session.Project.SourceFile(fileName, .. scope .());

		outResult.Set("guid", McpTools.GuidToJson(instance.Id));
		outResult.Set("name", JsonValue.MakeString(name));
		outResult.Set("language", JsonValue.MakeString(language));
		outResult.Set("kind", JsonValue.MakeString(KindName(kind)));
		outResult.Set("sourceFile", JsonValue.MakeString(path));
		outResult.Set("fileName", JsonValue.MakeString(fileName));
		return true;
	}
}
