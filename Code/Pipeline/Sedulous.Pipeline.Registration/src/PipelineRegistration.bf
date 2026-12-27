using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Script;
using Sedulous.Animation.Resource;
using Sedulous.Fonts.Resource;
using Sedulous.Geometry;
using Sedulous.Heightfield.Resource;
using Sedulous.Image.Resource;
using Sedulous.Input.Resource;
using Sedulous.Materials.Resource;
using Sedulous.Model.Resource;
using Sedulous.Engine.Animation;
using Sedulous.Engine.Render;
using Sedulous.PropertyAnimation.Resource;
using Sedulous.Sequence.Resource;
using Sedulous.Scene.Resource;
using Sedulous.Script.Resource;
using Sedulous.Shaders.Resource;
using Sedulous.Sprites.Resource;
using Sedulous.Texture.Resource;
using Sedulous.GUI.Resources;
using Sedulous.VG.Resource;
using Sedulous.Animation.Pipeline;
using Sedulous.Fonts.Pipeline;
using Sedulous.Geometry.Pipeline;
using Sedulous.Heightfield.Pipeline;
using Sedulous.Image.Pipeline;
using Sedulous.Input.Pipeline;
using Sedulous.Materials.Pipeline;
using Sedulous.ModelImporter;
using Sedulous.Render.Pipeline;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.ScriptSurface;
using Sedulous.PropertyAnimation.Pipeline;
using Sedulous.Sequence.Pipeline;
using Sedulous.Script.Pipeline;
using Sedulous.Scene.Pipeline;
using Sedulous.Shaders.Pipeline;
using Sedulous.Sprites.Pipeline;
using Sedulous.Texture.Pipeline;
using Sedulous.GUI.Pipeline;
using Sedulous.VG.Pipeline;

namespace Sedulous.Pipeline.Registration;

/// The pipeline's COMPOSITION ROOT as a library.
///
/// Every host that cooks or imports, the cooker, the export packager, the editor, the
/// headless MCP server, needs the SAME set of builders, importers and type registrations.
/// Restating that set in each host's main duplicates it verbatim, and a builder added to two
/// of three copies is a silent gap: the cook works in the editor and is missing from the
/// export. This library links every pipeline module, which is its whole job and the
/// deliberate fan in point, and the hosts call its three entry points instead of keeping a
/// list.
///
/// The counts are tripwires the tests assert against: a new builder or importer bumps the
/// matching constant DELIBERATELY, and a lost registration then fails the test loudly.
static class PipelineRegistration
{
	/// The GUI's asset kinds: a document and a style sheet (Sedulous.GUI.Pipeline).
	public const int cGuiAssetKinds = 2;
	/// 31 and 13: the old UI's document and theme builders and its importer gone with it, a
	/// Render Quality's builder added, and a script project's builder and importer; 32 with the
	/// sequence's; 33 with the Native Behavior's; 28 and 11 with the particle effect's, the
	/// terrain's three and their two importers, and the navigation zone's builders their plugins'.
	public const int cBuilderCount = 24 + cGuiAssetKinds; // 26: particles, terrain, navigation and physics became plugins; 23: audio's clip, cue and bus layout its plugin's; 24: the sprite atlas
	public const int cImporterCount = 9; // code is files, not imported; the sound file importer is the audio plugin's; the sprite sheet's
	/// The creators every build has. Code is no asset: a script is made as a file.
	public const int cCreatorCount = 23 + cGuiAssetKinds; // 31: the old UI's document and theme gone, a Render Quality added; 32: a Sequence; 33: a Native Behavior; 28: the particle effect, the terrain's three and the navigation zone their plugins'; 26: the collision shape and the physical material physics'; 24: the bus layout and the sound cue audio'; 23: a native behavior needs none

	/// The pipeline surface the script cooks compile against, made by the type registration
	/// and released by Teardown.
	private static ScriptSurface sSurface = null;

	public static ScriptSurface Surface => sSurface;

	/// Registers every asset, product and resource type, the script backend and the per
	/// language cooks, into the global serializable and cook registries. A headless cook
	/// needs these because reading constructs a cooked product BY TYPE NAME. Once at
	/// startup, before a cook is planned. Touches no BuilderRegistry, which is
	/// RegisterAllBuilders, and registers nothing editor only, which stays host side.
	public static void RegisterPipelineTypes()
	{
		// The resource tier: every product a cooked file names.
		AnimationResources.RegisterAll();
		FontResources.RegisterAll();
		GeometryResources.RegisterAll();
		HeightfieldResources.RegisterAll();
		ImageResources.RegisterAll();
		InputResources.RegisterAll();
		MaterialResources.RegisterAll();
		ModelResources.RegisterAll();
		PropertyAnimationResources.RegisterAll();
		SequenceResources.RegisterAll();
		RenderProfileResources.RegisterAll();
		RenderSequenceTracks.Register();
		RenderPropertyTargets.Register();
		AnimationSequenceTracks.Register();
		SceneResources.RegisterAll();
		ScriptResources.RegisterAll();
		ShaderResources.RegisterAll();
		SpriteResources.RegisterAll();
		TextureResources.RegisterAll();
		VGResources.RegisterAll();
		GuiResources.RegisterAll();

		// The pipeline tier: every asset a source file is.
		AnimationPipeline.RegisterAll();
		FontsPipeline.RegisterAll();
		GeometryPipeline.RegisterAll();
		HeightfieldPipeline.RegisterAll();
		ImagePipeline.RegisterAll();
		InputPipeline.RegisterAll();
		MaterialsPipeline.RegisterAll();
		ModelImporterPipeline.RegisterAll();
		PropertyAnimationPipeline.RegisterAll();
		SequencePipeline.RegisterAll();
		RenderPipeline.RegisterAll();
		ScriptPipeline.RegisterAll();
		ShadersPipeline.RegisterAll();
		SpritesPipeline.RegisterAll();
		TexturePipeline.RegisterAll();
		VGPipeline.RegisterAll();
		GuiPipeline.RegisterAll();

		// The pipeline surface the script cooks compile against. A language is a plugin: its cook
		// registers against this surface as the host loads it.
		if (sSurface == null)
		{
			sSurface = new ScriptSurface();
			PipelineScriptSurface.Populate(sSurface);
			ScriptSurfaces.Register(sSurface); // the plugins' own types join it while they are enabled
		}
		ScriptLanguageCooks.CookSurface = sSurface;
	}

	/// Releases what RegisterPipelineTypes made: the cooks and the surface they borrow.
	public static void Teardown()
	{
		ScriptLanguageCooks.Clear();
		ScriptAssemblyCooks.Clear();
		ScriptLanguageCooks.CookSurface = null;
		ScriptSurfaces.Unregister(sSurface);
		delete sSurface;
		sSurface = null;
	}

	/// Fills `registry` with every asset builder the engine ships. Independent of
	/// RegisterPipelineTypes, though a cook needs both. `dataRoot` is the engine's data root:
	/// a custom shader's cook compiles against its shader library (`Shaders/`).
	public static void RegisterAllBuilders(BuilderRegistry registry, StringView dataRoot)
	{
		registry.Register(new TextureAssetBuilder());
		registry.Register(new RenderTextureAssetBuilder());
		registry.Register(new FontAssetBuilder());
		registry.Register(new ImageAssetBuilder());
		registry.Register(new HeightfieldAssetBuilder());
		registry.Register(new SpriteAtlasAssetBuilder());
		registry.Register(new StaticMeshAssetBuilder());
		registry.Register(new SkinnedMeshAssetBuilder());
		registry.Register(new SkeletonAssetBuilder());
		registry.Register(new AnimationClipAssetBuilder());
		registry.Register(new AnimationGraphAssetBuilder());
		registry.Register(new PropertyAnimationClipAssetBuilder());
		registry.Register(new SequenceAssetBuilder());
		registry.Register(new MaterialAssetBuilder());
		registry.Register(new ShaderAssetBuilder(dataRoot));
		registry.Register(new InputMapAssetBuilder());
		registry.Register(new ModelManifestAssetBuilder());
		registry.Register(new EnvironmentProfileAssetBuilder());
		registry.Register(new PostProcessProfileAssetBuilder());
		registry.Register(new RenderQualityAssetBuilder());
		registry.Register(new VectorImageAssetBuilder());
		registry.Register(new GuiDocumentAssetBuilder());
		registry.Register(new GuiStyleSheetAssetBuilder());
		registry.Register(new ScriptAssemblyBuilder());
		registry.Register(new ScriptClassBuilder());
		registry.Register(new NativeBehaviorBuilder());

		// Scenes and prefabs are not built: their streams ship as the sources hold them.
		registry.RegisterStaged(typeof(SceneDocument));
		registry.RegisterStaged(typeof(PrefabDocument));
	}

	/// What the pipeline makes once an import has landed, beyond what the importer itself
	/// made: a model's prefab (and its scene, when asked). A host without the editor's import
	/// listeners (the stdio MCP host) runs this after every import so a model gets the same
	/// assets there as in the editor, whose scene module runs the same generation.
	public static void AfterImport(Sedulous.Content.Instance primary, ImportOptions options)
	{
		ModelPrefab.GenerateForImport(primary, options, let prefab, let scene);
	}

	/// Fills `registry` with every New Asset creator the engine ships, each pipeline domain its
	/// own. After RegisterPipelineTypes: the script creators enumerate the registered cooks.
	/// Registration order is the menus' order: the uncategorised items first, then each
	/// category's in turn.
	public static void RegisterAllCreators(AssetCreatorRegistry registry)
	{
		SceneCreators.Register(registry);
		InputCreators.Register(registry);
		MaterialCreators.Register(registry);
		AnimationCreators.Register(registry);
		PropertyAnimationCreators.Register(registry);
		SequenceCreators.Register(registry);
		GeometryCreators.Register(registry);
		RenderCreators.Register(registry);
		GuiCreators.Register(registry);
		ShaderCreators.Register(registry);
		HeightfieldCreators.Register(registry);
		TextureCreators.Register(registry);
	}

	/// Fills `registry` with every OS file importer the engine ships, the drag and drop
	/// and MCP import surface.
	public static void RegisterAllImporters(ImporterRegistry registry)
	{
		registry.Register(new TextureFileImporter());
		registry.Register(new ModelFileImporter());
		registry.Register(new VectorImageFileImporter());
		registry.Register(new GuiFileImporter());
		registry.Register(new ShaderFileImporter());
		registry.Register(new FontAssetImporter());
		registry.Register(new ImageFileImporter());
		registry.Register(new HeightfieldFileImporter());
		registry.Register(new SpriteAtlasFileImporter());
	}
}
