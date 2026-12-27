using System;
using Sedulous.Mcp;
using Sedulous.Mcp.Reflection;
using Sedulous.Mcp.Script;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Mcp;

/// The engine tool surface EVERY MCP host serves, listed ONCE, so the stdio host and the
/// editor host compose through it and cannot drift.
///
/// Reflection (type_list, type_info), script_api, project_info, the asset tools (list, info,
/// import, cook, uses, creators, create, delete, data read and write), project_health, the log tools (log_read, log_write, known_issues), the
/// scene and prefab tools, script_validate and script_create, shader_validate, gui_validate, material_set_shader, the plugin
/// tools (list, enable, disable, settings), the save tools (list, read, write, delete: play in
/// editor's saves), export_presets and
/// export_preset_set, project_export, the docs://
/// and project:// resources, and the generated scene format reference (docs://generated/*
/// and component_schema). A host adds what only it can serve on top: the stdio host
/// project_create and project_open, the editor its live tools, and each its own host_info.
static class EngineTools
{
	/// How many tools Register registers. A new engine tool bumps this DELIBERATELY, and a
	/// lost registration fails its test loudly. host_info and the stdio host's project_create
	/// and project_open are not in it: each host registers its own.
	public const int cEngineToolCount = 49;

	/// The pipeline's types, builders and script surface must already be registered: the
	/// script tools read that surface, the asset tools the two registries. The operations are
	/// how THIS host runs the cook, import and export behind their tools (IProjectOperations).
	public static void Register(McpServer server, ProjectSession session, BuilderRegistry builders,
		ImporterRegistry importers, AssetCreatorRegistry creators, EditorLogBuffer logBuffer, EngineToolPaths paths,
		IProjectOperations operations)
	{
		ReflectionTools.Register(server);
		ScriptTools.Register(server, PipelineRegistration.Surface);
		ProjectInfoTool.Register(server, session, builders);
		PluginTools.Register(server, session, builders);
		AssetTools.Register(server, session);
		AssetWriteTools.Register(server, session, importers, operations);
		AssetCreateTools.Register(server, session, creators, operations);
		AssetDeleteTool.Register(server, session, builders, operations);
		AssetRenameTool.Register(server, session, operations);
		AssetDataTools.Register(server, session);
		SequenceTools.Register(server, session);
		SpriteAtlasTools.Register(server, session); // sprite_atlas_read, sprite_atlas_edit
		AssetUsesTool.Register(server, session, builders);
		ProjectHealthTool.Register(server, session, builders);
		LogTools.Register(server, logBuffer, paths.KnownIssues, session);
		SceneTools.Register(server, session);
		if (!paths.ShippingDocsDir.IsEmpty)
			ShippingDocResources.Register(server, paths.ShippingDocsDir);
		ProjectResources.Register(server, session);
		ScriptValidateTool.Register(server, session);
		ShaderValidateTool.Register(server, paths.ShaderLibrary);
		GuiValidateTool.Register(server);
		MaterialShaderTool.Register(server, session, paths.ShaderLibrary);
		ScriptCreateTool.Register(server, session);
		NativeBehaviorTools.Register(server);
		SaveTools.Register(server, session); // save_list, save_read, save_write, save_delete
		ExportPresetTools.Register(server, session, builders);
		ProjectExportTool.Register(server, session, operations);

		// The scene format reference, generated from this host's own registrations (a game's
		// enabled plugins' scene managers among them) each time it is read: docs://generated/*
		// and component_schema.
		SceneReference.RegisterResources(server, builders);
		SceneReference.RegisterComponentSchemaTool(server, builders);
	}
}
