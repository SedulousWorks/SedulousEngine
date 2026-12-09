using System;
using System.Diagnostics;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.VFS;
using Sedulous.Runtime.Client;
using Sedulous.Engine.Render;
using Sedulous.Pipeline.Registration;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;
using Sedulous.Editor.Scene;
using Sedulous.Editor.Play;
using Sedulous.Editor.Generic;
using Sedulous.Editor.Image;
using Sedulous.Editor.Heightfield;
using Sedulous.Editor.Texture;
using Sedulous.Editor.Fonts;
using Sedulous.Editor.Geometry;
using Sedulous.Editor.Physics;
using Sedulous.Editor.Materials;
using Sedulous.Editor.Render;
using Sedulous.Editor.Audio;
using Sedulous.Editor.Input;
using Sedulous.Editor.Script;
using Sedulous.Editor.Shaders;
using Sedulous.Editor.GUI;
using Sedulous.Editor.Spline;
using Sedulous.Editor.Animation;

namespace Sedulous.Editor.Main;

/// The ASSEMBLY point: every per subsystem editor module is linked here and registered on the
/// app's context, since the editor core and app libraries never link the engine subsystems.
/// Runs once during the app's startup, against the embedded host so every page resolves to the
/// runtime context.
///
/// Each page library's Register is called here, and with them the thumbnail generators they
/// fold in (counted below).
static class EditorRegistration
{
	/// The thumbnail generators the domains fold in: four drawn from an image (heightfield,
	/// texture, font, audio clip), seven staged in a scene (mesh, material, prefab, scene,
	/// skeleton, model manifest, collision shape). A plugin's come with it when a project enables
	/// it (the splat map's from the terrain plugin, the particle effect's from the particles one).
	private const int cThumbnailGenerators = 4;
	private const int cSceneThumbnailGenerators = 7;

	/// `meshScenes`: plain meshes drawn from retained mesh scenes (false: --no-mesh-scene).
	public static void RegisterEditors(EditorApplication app, IApplicationHost host, bool meshScenes = true)
	{
		let context = app.Context;
		let render = host.Subsystems.GetSubsystem<RenderSubsystem>();
		// Every page's scenes and every Game tab draw through this one render subsystem.
		if ((render != null) && !meshScenes)
		{
			render.MeshScenes = false;
			GlobalLog(.Information, "Editor: mesh scenes off: plain meshes draw from extraction");
		}
		app.SetSceneRenderer(render);

		// The pipeline's composition root first: every asset and product type, the script
		// backend and its cook, which the creators below enumerate.
		PipelineRegistration.RegisterPipelineTypes();

		// The scene editor: its pages, its actions, its MCP live tools, and its services (the
		// document types, the export's scene seams, a model import's prefab and scene).
		SceneEditor.Register(context, host, app);
		PhysicsSceneEditor.Register(); // the collider gizmos, the collision groups, physics' notes
		// Play in editor: the Game tabs (Play, Play New Instance), the game-audio preference, the
		// PIE tools.
		PlayInEditor.Register(context, host, app);
		// The scene view's tools by domain; the bar shows them in this order.
		SplineEditor.RegisterViewportTools(); // the spline control-point editor
		// The asset pages, each asking the application's one source for its services when it is
		// made; the fallback catches an asset with no page of its own, the bespoke ones win by type.
		let pageServices = app.PageServicesSource;
		ImageEditor.Register(context, pageServices);
		HeightfieldEditor.Register(context, pageServices); // and its thumbnails
		TextureEditor.Register(context, pageServices); // and its thumbnails
		FontEditor.Register(context, pageServices); // and its thumbnails
		MeshEditor.Register(context, pageServices); // static and skinned
		CollisionShapeEditor.Register(context, pageServices); // and its thumbnails
		MaterialEditor.Register(context, pageServices);
		SettingsProfileEditor.Register(context, pageServices); // every profile asset
		AudioEditor.Register(context, pageServices); // the clip and the cue, and the clip's thumbnails
		InputEditor.Register(context, pageServices);
		// The script page browses the engine facade surface the embedded runtime binds; its check
		// compiles through the script cooks the pipeline registered above.
		ScriptEditor.Register(context, pageServices, app.EmbeddedApplication.ScriptSurface);
		ShaderEditor.Register(context, pageServices, DataPath(app.DataRoot, "Engine/Shaders", .. scope .())); // a check's include path
		GuiEditor.Register(context, pageServices); // the GUI's documents and sheets
		AnimationClipEditor.Register(context, pageServices); // the animation clip
		SkeletonEditor.Register(context, pageServices); // the skeleton
		AnimationGraphEditor.Register(context, pageServices); // the animation graph
		GenericAssetPageFactory.Register(context, pageServices);
		// The thumbnail generators' tripwire: each domain's registration above registers its
		// generators too; bump a count when a domain gains one, so one that stops registering fails
		// here rather than as icons where pictures were.
		Debug.Assert((context.Thumbnails != null) && (context.Thumbnails.GeneratorCount == cThumbnailGenerators));
		Debug.Assert(context.Thumbnails.SceneGeneratorCount == cSceneThumbnailGenerators);

		// File > New: every pipeline domain's creators, the scripts' among them.
		PipelineRegistration.RegisterAllCreators(context.Creators);

		// The cook service routes through the same builder and importer sets the cook CLI has;
		// the importers are what a drop onto the editor and the MCP asset_import use.
		PipelineRegistration.RegisterAllBuilders(app.Builders, app.DataRoot);
		PipelineRegistration.RegisterAllImporters(context.Importers);
	}
}
