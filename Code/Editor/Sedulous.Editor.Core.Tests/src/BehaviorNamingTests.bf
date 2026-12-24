using System;
using System.Collections;
using System.IO;
using Sedulous.Core.IO;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Editor.Project;
using Sedulous.Script.Pipeline;

namespace Sedulous.Editor.Core.Tests;

/// A project made when its code was assets names its behaviors by key as it opens.
static class BehaviorNamingTests
{
	/// A behavior component record naming `id`, as a scene written at its version 1 holds it.
	static void Component(StringView id, String outText)
	{
		outText.AppendF("""
					<object>
						<string name="type">behavior</string>
						<object name="data">
							<array name="dataVersions" count="1">
								<u64 name="type">1</u64>
								<u32 name="version">1</u32>
							</array>
							<array name="behaviors" count="1">
								<string name="class">{}</string>
								<bool name="enabled">true</bool>
							</array>
						</object>
					</object>

			""", id);
	}

	/// A scene's entity behavior and its scene behavior, and the run behavior, each named its code
	/// asset's id, name the script's path within Code/ with its language; the asset goes and its
	/// file stays. A behavior that names an id no asset has is left as it was, and said. Run
	/// again, there is nothing to do.
	[Test]
	public static void AProjectMadeWhenCodeWasAssetsNamesItsBehaviorsByKey()
	{
		ScriptPipeline.RegisterAll();
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_editor_behavior_keys", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let coinFile = project.SourceFile("Code/Scripts/Coin.as", .. scope .());
		Test.Assert(CreateDirectory(PathParent(coinFile, .. scope .())));
		let coinText = "class Coin {}\n";
		Test.Assert(WriteFile(coinFile, .((uint8*)coinText.Ptr, coinText.Length)) case .Ok);

		let root = project.SourceDb.RootGroup;
		let coin = root.CreateGroup("Scripts").CreateInstance("Coin", typeof(ScriptClassAsset).GetFullName(.. scope .()));
		Test.Assert(coin != null);
		let asset = scope ScriptClassAsset();
		asset.FileName.Set("Code/Scripts/Coin.as");
		asset.Language.Set("angelscript");
		Test.Assert(coin.WriteObject(asset) case .Ok);
		let coinId = coin.Id;
		let coinGuid = coinId.ToString(.. scope .());

		let scene = root.CreateInstance("Level", "Sedulous.Scene.Resource.SceneDocument");
		Test.Assert(scene != null);
		let text = scope String();
		text.Append("<root>\n\t<array name=\"components\" count=\"2\">\n");
		Component(coinGuid, text);
		Component("00000000-0000-0000-0000-00000000beef", text);
		text.AppendF("""
				</array>
				<array name="systemSettings" count="1">
					<object>
						<string name="system">sceneBehavior</string>
						<array name="dataVersions" count="1">
							<u64 name="type">2</u64>
							<u32 name="version">1</u32>
						</array>
						<object name="settings">
							<string name="class">{}</string>
							<bool name="enabled">true</bool>
						</object>
					</object>
				</array>
			</root>
			""", coinGuid);
		Test.Assert(scene.WriteData("scene", .((uint8*)text.Ptr, text.Length), .Text) case .Ok);
		project.Settings.RunBehaviorIdBeforeKeys = coinId;

		let naming = scope BehaviorNaming();
		project.NameBehaviorsByKey(naming);
		Test.Assert(naming.SourcesRewritten == 1);
		Test.Assert(naming.AssetsRemoved == 1);
		Test.Assert(naming.RunBehaviorNamed);
		Test.Assert((naming.Unnamed.Count == 1) && naming.Unnamed[0].StartsWith("00000000-0000-0000-0000-00000000beef"));

		let stream = scene.ReadData("scene");
		Test.Assert(stream != null);
		let bytes = scope List<uint8>();
		bytes.Resize((int)stream.Size());
		Test.Assert(stream.Read(bytes) == bytes.Count);
		delete stream;
		let rewritten = StringView((char8*)bytes.Ptr, bytes.Count);
		// The entity's behavior and the scene's name the script by its path, with its language before.
		Test.Assert(rewritten.Contains("<string name=\"language\">angelscript</string>\n\t\t\t\t\t<string name=\"class\">Scripts/Coin.as</string>"), scope String(rewritten));
		Test.Assert(rewritten.Contains("<string name=\"language\">angelscript</string>\n\t\t\t\t<string name=\"class\">Scripts/Coin.as</string>"), "the scene behavior's");
		Test.Assert(rewritten.Contains("<u32 name=\"version\">2</u32>"));
		// The record naming an id no asset has is as it was.
		Test.Assert(rewritten.Contains("<string name=\"class\">00000000-0000-0000-0000-00000000beef</string>"));
		Test.Assert(rewritten.Contains("<u32 name=\"version\">1</u32>"));
		Test.Assert(!rewritten.Contains(coinGuid));

		Test.Assert((project.Settings.RunBehaviorLanguage == "angelscript") && (project.Settings.RunBehaviorClass == "Scripts/Coin.as"));
		Test.Assert(project.Settings.RunBehaviorIdBeforeKeys.IsNil);
		Test.Assert(project.SourceDb.GetInstance(coinId) == null, "the asset went");
		Test.Assert(File.Exists(coinFile), "its file is the code");

		let again = scope BehaviorNaming();
		project.NameBehaviorsByKey(again);
		Test.Assert((again.SourcesRewritten == 0) && (again.AssetsRemoved == 0));
	}
}
