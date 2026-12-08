using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Pipeline.Importer;

namespace Sedulous.ModelImporter.Tests;

/// What the import dialog offers, and what turning it off actually stops.
class ModelImportOptionTests
{
	[Test]
	public static void TheDefaultsImportEverythingAndTheRestAreOptIn()
	{
		let importer = scope ModelFileImporter();
		let created = importer.CreateOptions();
		Test.Assert(created != null);
		defer delete created;

		let options = created as ModelImportOptions;
		Test.Assert(options != null);
		Test.Assert(options.ImportTextures);
		Test.Assert(options.ImportMaterials);
		Test.Assert(options.ImportAnimations);
		Test.Assert(options.GeneratePrefab);
		Test.Assert(options.GenerateLods);
		Test.Assert(!options.GenerateScene);
		Test.Assert(!options.GenerateCollision);
		Test.Assert(!options.CollisionConvex);
		Test.Assert(!options.RootMotion);

		let settings = options.GetSettings(.. scope .());
		Test.Assert(settings.Count == 11); // Scale and Up axis first, then Root motion and Generate LODs among the rest
		Test.Assert(ImportOptions.SettingLabel(settings[0].Field, .. scope .()) == "Scale");
		Test.Assert(ImportOptions.SettingLabel(settings[2].Field, .. scope .()) == "Textures");
		Test.Assert(options.Scale == 1.0f);
		Test.Assert(options.UpAxis == .Y);
		Test.Assert(options.FindSetting("Generate collision", ?));
		Test.Assert(options.FindSetting("convex collision", let convex));
		Test.Assert(convex.Field.GetCustomAttribute<VisibleWhenAttribute>() case .Ok, "shown only while Generate collision is on");
	}

	/// The settings as text, a line each, read back into fresh options; a line naming nothing, or a
	/// value that does not read, is skipped.
	[Test]
	public static void TheSettingsAsTextALineEachReadBackALineNamingNothingSkipped()
	{
		let from = scope ModelImportOptions();
		from.Scale = 0.01f;
		from.UpAxis = .Z;
		from.GenerateScene = true;
		from.ImportTextures = false;
		let text = from.SettingsText(.. scope .());
		Test.Assert(text.StartsWith("Scale="), scope String(text));
		Test.Assert(text.Contains("\nUpAxis=Z\n"));
		Test.Assert(text.Contains("\nGenerateScene=true\n"));
		Test.Assert(text.Contains("\nImportTextures=false\n"));
		Test.Assert(!text.Contains("Selection"), "the plan is not a setting");

		let to = scope ModelImportOptions();
		to.ReadSettingsText(text);
		Test.Assert(Math.Abs(to.Scale - 0.01f) < 1e-6f);
		Test.Assert(to.UpAxis == .Z);
		Test.Assert(to.GenerateScene);
		Test.Assert(!to.ImportTextures);
		Test.Assert(to.ImportMaterials, "as recorded: on");

		// What an older or another importer recorded: unknown names and bad values change nothing.
		let kept = scope ModelImportOptions();
		kept.ReadSettingsText("NoSuchSetting=true\nScale=wide\nUpAxis=Sideways\nGeneratePrefab=false\nRootMotion=yes\n");
		Test.Assert(kept.Scale == 1.0f);
		Test.Assert(kept.UpAxis == .Y);
		Test.Assert(!kept.GeneratePrefab);
		Test.Assert(!kept.RootMotion);
	}

	/// Textures, materials and the skeleton with its clips each have a setting that leaves them out,
	/// one its options have, a bool on by default.
	[Test]
	public static void TexturesMaterialsAndTheSkeletonWithItsClipsEachHaveASettingThatLeavesThemOut()
	{
		let importer = scope ModelFileImporter();
		let options = importer.CreateOptions();
		defer delete options;
		for (let kind in ImportResourceKind[4](.Texture, .Material, .Skeleton, .AnimationClip))
		{
			let name = importer.KindSetting(kind);
			Test.Assert(!name.IsEmpty);
			let setting = options.FindBoolSetting(name);
			Test.Assert(setting != null);
			Test.Assert(*setting, "on by default");
		}
		Test.Assert(importer.KindSetting(.Skeleton) == importer.KindSetting(.AnimationClip), "one setting for both");
		Test.Assert(importer.KindSetting(.Mesh).IsEmpty);
		Test.Assert(options.FindBoolSetting("Scale") == null, "not a bool");
		Test.Assert(options.FindBoolSetting("NoSuchSetting") == null);
		// What it reads is the setting itself.
		*options.FindBoolSetting("ImportTextures") = false;
		Test.Assert(!(options as ModelImportOptions).ImportTextures);
	}

	/// Geometry ALWAYS imports; the three toggles gate everything else, and nothing of those
	/// types is left in the group.
	[Test]
	public static void TurningTheTogglesOffLeavesGeometryAlone()
	{
		let fixture = scope ImportFixture("scratch_model_options");
		let dropped = scope String();
		fixture.WriteDroppedFile("character.glb", "x", dropped);

		let prepared = scope LoadedModel();
		ModelFixture.Character(prepared.Model);

		let options = scope ModelImportOptions();
		options.ImportTextures = false;
		options.ImportMaterials = false;
		options.ImportAnimations = false;

		let importer = scope ModelFileImporter();
		let imported = importer.Import(dropped, fixture.Context, fixture.RootGroup, options,
			prepared, null);
		Test.Assert(imported case .Ok);

		let manifest = ImportFixture.ReadManifest(imported.Value);
		Test.Assert(manifest != null);
		defer delete manifest;
		Test.Assert(manifest.Manifest.MeshGuid.Count == 2);
		Test.Assert(manifest.Manifest.MaterialGuid.IsEmpty);
		Test.Assert(manifest.Manifest.SkeletonGuid == Guid.Empty);
		Test.Assert(manifest.Manifest.AnimationGuid.IsEmpty);

		for (let instance in imported.Value.OwningGroup.Instances)
		{
			Test.Assert(instance.TypeName != "Sedulous.Texture.Pipeline.TextureAsset");
			Test.Assert(instance.TypeName != "Sedulous.Materials.Pipeline.MaterialAsset");
			Test.Assert(instance.TypeName != "Sedulous.Animation.Pipeline.SkeletonAsset");
			Test.Assert(instance.TypeName != "Sedulous.Animation.Pipeline.AnimationClipAsset");
		}
	}
}
