using System;
using System.Collections;
using System.Reflection;
using Sedulous.Core;
using Sedulous.Engine.Project;
using Sedulous.Settings;

namespace Sedulous.Engine.Project.Tests;

/// The settings describe themselves: the dialog and the MCP tools read these, so a setting added
/// with a [Setting] is offered by both, and one without is offered by neither.
class SettingFieldsTests
{
	/// A setting that names no category, and a count with no range.
	private class Probe
	{
		[Setting("Unsorted")]
		public String Unsorted = new .() ~ delete _;
		[Setting("Any count")]
		public uint32 AnyCount = 0;
	}

	/// The player's window in a few words, and the settings that sum a project up, by their short
	/// labels in declaration order.
	[Test]
	public static void TheWindowInAFewWordsAndTheSettingsThatSumAProjectUp()
	{
		let settings = scope ProjectSettings();
		Test.Assert(settings.WindowSummary(.. scope .()) == "1280 × 720, windowed");
		settings.WindowWidth = 1920;
		settings.WindowHeight = 1080;
		settings.WindowMode = .Fullscreen;
		Test.Assert(settings.WindowSummary(.. scope .()) == "1920 × 1080, fullscreen");
		settings.WindowMode = .Borderless;
		Test.Assert(settings.WindowSummary(.. scope .()) == "borderless, the display's size", "the display's size, not the setting's");

		let fields = scope List<FieldInfo>();
		SettingFields.Of(typeof(ProjectSettings), fields);
		let summary = scope String();
		for (let field in fields)
		{
			if (let label = SettingFields.Summary(field))
				summary.AppendF("{}{}", summary.IsEmpty ? "" : ",", label);
		}
		Test.Assert(summary == "Default scene,Input map,Run behavior,UI font", summary);
	}

	/// Each setting names the group it shows in, the Project Settings dialog's tab; one that
	/// names none (an export preset's) is General.
	[Test]
	public static void EachSettingNamesItsCategoryAndNoneIsGeneral()
	{
		let fields = scope List<FieldInfo>();
		SettingFields.Of(typeof(ProjectSettings), fields);
		let order = scope String();
		for (let field in fields)
		{
			let category = SettingFields.Category(field);
			if (!order.Contains(category))
			{
				if (!order.IsEmpty)
					order.Append(",");
				order.Append(category);
			}
			if (field.Name == "RenderWidth")
				Test.Assert(category == "Display");
			if (field.Name == "UiFontIds")
				Test.Assert(category == "UI");
			if (field.Name == "GuiStyleSheetIds")
				Test.Assert(category == "UI");
			if (field.Name == "GuiLoadingDocumentId")
				Test.Assert(category == "Startup");
			if ((field.Name == "QualityLevelIds") || (field.Name == "DefaultQualityId"))
				Test.Assert(category == "Quality");
		}
		Test.Assert(order == "General,Startup,UI,Display,Quality", order);

		Test.Assert(SettingFields.cDefaultCategory == "General");
		var probed = false;
		for (let field in typeof(Probe).GetFields())
		{
			if (field.Name != "Unsorted")
				continue;
			Test.Assert(SettingFields.Category(field) == "General");
			probed = true;
		}
		Test.Assert(probed);
	}

	[Test]
	public static void TheProjectSettingsListTheirSettingsInDeclarationOrderEachWithItsKind()
	{
		let fields = scope List<FieldInfo>();
		SettingFields.Of(typeof(ProjectSettings), fields);
		let keys = scope String();
		for (let field in fields)
		{
			if (!keys.IsEmpty)
				keys.Append(",");
			SettingFields.Key(field, keys);
		}
		// The engine stamp, the path mirrors and an older manifest's MSAA count are not settings.
		Test.Assert(keys == "name,defaultSceneId,defaultInputMapId,runBehaviorClass,runBehaviorLanguage,defaultUiFontId,uiFontIds,renderWidth,renderHeight,renderFit,windowWidth,windowHeight,windowMode,windowResizable,presentMode,orientation,guiStyleSheetIds,guiReferenceWidth,guiReferenceHeight,guiLoadingDocumentId,qualityLevelIds,defaultQualityId,mcpFolders", keys);

		SettingKind Kind(StringView name)
		{
			for (let field in fields)
			{
				if (field.Name == name)
				{
					SettingFields.KindOf(field, let kind);
					return kind;
				}
			}
			Test.FatalError(scope $"no setting {name}");
			return .Text;
		}
		Test.Assert(Kind("Name") == .Text);
		Test.Assert(Kind("DefaultSceneId") == .Asset);
		Test.Assert(Kind("UiFontIds") == .AssetList);
		Test.Assert(Kind("GuiStyleSheetIds") == .AssetList);
		Test.Assert(Kind("GuiLoadingDocumentId") == .Asset);
		Test.Assert(Kind("QualityLevelIds") == .AssetList);
		Test.Assert(Kind("DefaultQualityId") == .Asset);
		Test.Assert(Kind("RenderWidth") == .Count);
		Test.Assert(Kind("McpFolders") == .TextList);
		Test.Assert(Kind("RenderFit") == .Choice);
		Test.Assert(Kind("WindowResizable") == .Flag);
		Test.Assert(Kind("Orientation") == .Choice);
		Test.Assert(Kind("PresentMode") == .Choice);
		Test.Assert(Kind("RunBehaviorClass") == .Text, "a behavior's key");

		for (let field in fields)
		{
			let setting = SettingFields.Setting(field).Value;
			Test.Assert(!setting.Label.IsEmpty);
			if (field.Name == "GuiLoadingDocumentId")
			{
				Test.Assert(setting.Label == "Loading screen");
				Test.Assert(setting.AssetType == "GuiDocumentAsset");
				Test.Assert(setting.EmptyText == "(built-in)");
			}
			if (field.Name == "GuiStyleSheetIds")
				Test.Assert((setting.AssetType == "GuiStyleSheetAsset") && (setting.EmptyText == "(none)"));
			if (field.Name == "WindowWidth")
			{
				SettingFields.CountRange(field, let least, let most);
				Test.Assert((least == 1) && (most == 16384));
			}
			if (field.Name == "RenderWidth")
			{
				SettingFields.CountRange(field, let least, let most);
				Test.Assert((least == 0) && (most == 16384), "nought: the output's own size");
			}
		}
		// A count with no range takes every uint32.
		var unbounded = false;
		for (let field in typeof(Probe).GetFields())
		{
			if (field.Name != "AnyCount")
				continue;
			SettingFields.CountRange(field, let least, let most);
			Test.Assert((least == 0) && (most == uint32.MaxValue));
			unbounded = true;
		}
		Test.Assert(unbounded);
	}

	[Test]
	public static void AChoiceIsReadAndWrittenByItsCaseAndNamesItsCases()
	{
		let settings = scope ProjectSettings();
		let fields = scope List<FieldInfo>();
		SettingFields.Of(typeof(ProjectSettings), fields);
		for (let field in fields)
		{
			if (field.Name == "WindowMode")
			{
				Test.Assert(SettingFields.ReadChoice(settings, field) == (int64)WindowMode.Windowed);
				SettingFields.WriteChoice(settings, field, (int64)WindowMode.Borderless);
				Test.Assert(settings.WindowMode == .Borderless);
				Test.Assert(SettingFields.ReadChoice(settings, field) == (int64)WindowMode.Borderless);
				let names = SettingFields.ChoiceNames(field.FieldType, .. scope .());
				Test.Assert(names == "Windowed, Fullscreen, Borderless", names);
			}
			if (field.Name == "RenderFit")
			{
				SettingFields.WriteChoice(settings, field, (int64)FitMode.IntegerScale);
				Test.Assert(settings.RenderFit == .IntegerScale);
			}
			if (field.Name == "WindowWidth")
			{
				*(uint32*)SettingFields.Address(settings, field) = 800;
				Test.Assert(settings.WindowWidth == 800);
			}
		}
	}

	[Test]
	public static void ThePathMirrorsFollowTheirGuids()
	{
		let settings = scope ProjectSettings();
		let scene = Guid.Create();
		settings.DefaultSceneId = scene;
		settings.RefreshPathMirrors(scope (id, outPath) =>
			{
				if (id == scene)
					outPath.Append("Scenes/Main.scene");
			});
		Test.Assert(settings.DefaultScene == "Scenes/Main.scene");
		settings.DefaultSceneId = .Empty;
		settings.RefreshPathMirrors(scope (id, outPath) => { });
		Test.Assert(settings.DefaultScene.IsEmpty, "an unset guid clears its mirror");
	}
}
