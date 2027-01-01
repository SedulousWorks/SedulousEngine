using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Xml.Serialization;
using Sedulous.Engine.Project;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core.Tests;

/// An enabled plugin's content is the group Plugins/<id> of the project's source database: read
/// and written through the link, fixed in place, gone when the plugin is turned off, and second to
/// the project's own record of one guid.
class PluginContentTests
{
	private static void ScratchDir(StringView name, String outDir)
	{
		PathJoin(GetCurrentDirectory(.. scope .()), name, outDir);
		RemoveDirectoryRecursive(outDir);
	}

	/// A plugin package's content: one record, `name`, in `<package>/Content`, written as the
	/// project's source database writes its own. Its guid.
	private static Guid WritePackageRecord(StringView package, StringView name, int32 shininess)
	{
		let mount = scope NativeFileSystem(PathJoin(package, "Content", .. scope .()));
		let factory = XmlSerializerFactory();
		defer delete factory;
		let database = scope ContentDatabase(mount, factory, ProjectLayout.SourceAssetExtension);
		let record = database.RootGroup.CreateInstance(name, typeof(TestMaterial).GetFullName(.. scope .()));
		Test.Assert(record != null);
		let material = scope TestMaterial();
		material.Shininess = shininess;
		Test.Assert(record.WriteObject(material) case .Ok);
		return record.Id;
	}

	[Test]
	public static void AnEnabledPackagesContentIsLinkedEditedInThePackageAndUnlinkedWhenOff()
	{
		TestSerializables.RegisterAll();
		let dir = ScratchDir("scratch_editor_plugin_content", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let package = PathJoin(dir, "Plugins/Lamp", .. scope .());
		let id = WritePackageRecord(package, "Shade", 3);
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(project.SourceDb.GetInstance(id) == null, "not enabled yet");
			project.Settings.EnablePlugin("lamp").Path.Set("Plugins/Lamp");
			Test.Assert(project.SaveSettings() case .Ok);
			let changes = scope ContentChanges();
			project.RelinkPluginContent(changes);
			Test.Assert((changes.Added.Count == 1) && (changes.Added[0] == id));
		}

		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		Test.Assert(project.PluginLinks.Length == 1);
		Test.Assert(!project.PluginLinks[0].ReadOnly);
		let record = project.SourceDb.GetInstance(id);
		Test.Assert(record != null);
		Test.Assert(record.GetPath(.. scope .()) == "Plugins/lamp/Shade");
		Test.Assert(project.SourceDb.GetInstanceByPath("Plugins/lamp/Shade") === record);

		// An edit writes into the package; nothing appears under the project's own Content/.
		let edited = scope TestMaterial();
		edited.Shininess = 9;
		Test.Assert(record.WriteObject(edited) case .Ok);
		let written = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(package, scope $"Content/Shade.{ProjectLayout.SourceAssetExtension}", .. scope .()), written) case .Ok);
		Test.Assert(StringView((char8*)written.Ptr, written.Count).Contains("9"));
		Test.Assert(!DirectoryExists(PathJoin(dir, "Content/Plugins", .. scope .())));

		// The link's group and the one above it stay where they are.
		let plugins = project.SourceDb.RootGroup.GetGroup("Plugins");
		Test.Assert(plugins != null);
		let lamp = plugins.GetGroup("lamp");
		Test.Assert(lamp != null);
		Test.Assert(project.SourceDb.RenameGroup(lamp, "torch") case .Err(.NotSupported));
		Test.Assert(project.SourceDb.DeleteGroup(lamp) case .Err(.NotSupported));
		Test.Assert(project.SourceDb.DeleteGroup(plugins) case .Err(.NotSupported));
		Test.Assert(FileExists(PathJoin(package, scope $"Content/Shade.{ProjectLayout.SourceAssetExtension}", .. scope .())));

		// Turned off, its records leave; turned on again, they come back.
		Test.Assert(project.Settings.DisablePlugin("lamp"));
		let off = scope ContentChanges();
		project.RelinkPluginContent(off);
		Test.Assert(off.Removed.Count == 1);
		Test.Assert(project.SourceDb.GetInstance(id) == null);
		project.Settings.EnablePlugin("lamp");
		let on = scope ContentChanges();
		project.RelinkPluginContent(on);
		Test.Assert(on.Added.Count == 1);
		Test.Assert(project.SourceDb.GetInstance(id) != null);
	}

	/// The recipe salt every cook of the project is given: a plugin's content is salted with its
	/// plugin's version, the project's own records with 0, which folds nothing.
	[Test]
	public static void TheRecipeSaltSaltsAPluginsContentAndNotTheProjectsOwn()
	{
		TestSerializables.RegisterAll();
		let dir = ScratchDir("scratch_editor_plugin_salt", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let shade = WritePackageRecord(PathJoin(dir, "Plugins/Lamp", .. scope .()), "Shade", 3);
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		project.Settings.EnablePlugin("lamp").Path.Set("Plugins/Lamp");
		project.RelinkPluginContent(scope ContentChanges());
		let own = project.SourceDb.RootGroup.CreateInstance("Own", typeof(TestMaterial).GetFullName(.. scope .()));
		Test.Assert(own != null);
		let plugin = project.SourceDb.GetInstance(shade);
		Test.Assert(plugin != null);

		let salt = project.RecipeSalt();
		defer delete salt;
		Test.Assert(salt(own) == 0);
		Test.Assert(salt(plugin) != 0);
		let again = project.RecipeSalt();
		defer delete again;
		Test.Assert(again(plugin) == salt(plugin), "the same for every cook");
	}

	/// A record of the project's own and a plugin's with one guid: a reference reaches the
	/// project's, whichever the scan reads first, and the clash is named.
	[Test]
	public static void TheProjectsOwnRecordAnswersAGuidAPluginsRecordHoldsToo()
	{
		TestSerializables.RegisterAll();
		let dir = ScratchDir("scratch_editor_plugin_clash", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let package = PathJoin(dir, "Plugins/Lamp", .. scope .());
		let id = WritePackageRecord(package, "Shade", 3);
		let bytes = scope List<uint8>();
		Test.Assert(ReadFile(PathJoin(package, scope $"Content/Shade.{ProjectLayout.SourceAssetExtension}", .. scope .()), bytes) case .Ok);
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			project.Settings.EnablePlugin("lamp").Path.Set("Plugins/Lamp");
			Test.Assert(project.SaveSettings() case .Ok);
		}
		// The project's copy in a group the scan reads before Plugins, and in one it reads after.
		for (let group in StringView[?]("Alder", "Zinc"))
		{
			let copy = PathJoin(dir, scope $"Content/{group}/Shade.{ProjectLayout.SourceAssetExtension}", .. scope .());
			Test.Assert(CreateDirectory(PathJoin(dir, scope $"Content/{group}", .. scope .())));
			Test.Assert(WriteFile(copy, bytes) case .Ok);
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			let answering = project.SourceDb.GetInstance(id);
			Test.Assert(answering != null);
			Test.Assert(answering.GetPath(.. scope .()) == scope $"{group}/Shade", answering.GetPath(.. scope .()));
			Test.Assert(project.SourceDb.DuplicateIds.Length == 1);
			Test.Assert(project.SourceDb.DuplicateIds[0].Other == "Plugins/lamp/Shade", project.SourceDb.DuplicateIds[0].Other);
			Test.Assert(DeleteFile(copy));
		}

		// The project's copy arriving after the plugin's record was read (an edit seen by the
		// watcher): it answers all the same.
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			Test.Assert(project.SourceDb.GetInstance(id).GetPath(.. scope .()) == "Plugins/lamp/Shade");
			let name = scope $"Late/Shade.{ProjectLayout.SourceAssetExtension}";
			Test.Assert(CreateDirectory(PathJoin(dir, "Content/Late", .. scope .())));
			Test.Assert(WriteFile(PathJoin(dir, scope $"Content/{name}", .. scope .()), bytes) case .Ok);
			let changes = scope ContentChanges();
			StringView[1] changed = .(name);
			project.SourceDb.Refresh(changed, changes);
			Test.Assert(project.SourceDb.GetInstance(id).GetPath(.. scope .()) == "Late/Shade", project.SourceDb.GetInstance(id).GetPath(.. scope .()));
		}
	}

	/// A project with a content group of its own named Plugins: enabling a plugin with content is
	/// refused, naming the group, and nothing is linked over it; one with no content is not refused.
	[Test]
	public static void APluginWithContentIsNotEnabledWhileTheProjectHasItsOwnPluginsGroup()
	{
		TestSerializables.RegisterAll();
		let dir = ScratchDir("scratch_editor_plugin_own_group", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		WritePackageRecord(PathJoin(dir, "Plugins/Lamp", .. scope .()), "Shade", 3);
		Test.Assert(CreateDirectory(PathJoin(dir, "Plugins/Bare", .. scope .()))); // a package with no content
		Test.Assert(CreateDirectory(PathJoin(dir, "Content/Plugins", .. scope .())));

		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			let refusal = project.PluginEnableRefusal("lamp", "Plugins/Lamp", .. scope .());
			Test.Assert(refusal.Contains("'lamp'") && refusal.Contains("'Plugins'"), refusal);
			Test.Assert(project.PluginEnableRefusal("bare", "Plugins/Bare", .. scope .()).IsEmpty);

			// An older project that enabled it already opens with nothing linked over its group.
			project.Settings.EnablePlugin("lamp").Path.Set("Plugins/Lamp");
			Test.Assert(project.SaveSettings() case .Ok);
		}
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		Test.Assert(project.PluginLinks.IsEmpty);
	}

	/// An official plugin's content in an editor distribution is linked read-only: renaming one of
	/// its records is refused, saying it is a plugin's read-only content, and nothing changes.
	[Test]
	public static void ARenameOfAReadOnlyPluginRecordIsRefusedSayingSo()
	{
		TestSerializables.RegisterAll();
		let dir = ScratchDir("scratch_editor_plugin_readonly", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		let package = PathJoin(dir, "Torch", .. scope .());
		let id = WritePackageRecord(package, "Flame", 3);

		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		// Linked as a distribution links an official plugin's copy.
		let mount = project.SourceDb.Mount as NativeFileSystem;
		mount.Link("Plugins/torch", PathJoin(package, "Content", .. scope .()), true);
		let changes = scope ContentChanges();
		StringView[1] envelope = .(scope $"Plugins/torch/Flame.{ProjectLayout.SourceAssetExtension}");
		project.SourceDb.Refresh(envelope, changes);
		Test.Assert(project.SourceDb.GetInstance(id) != null);

		let refused = scope String();
		Test.Assert(!project.RenameAsset(id, "Ember", refused));
		Test.Assert(refused.Contains("read-only"), refused);
		Test.Assert(project.SourceDb.GetInstance(id).Name == "Flame");
		Test.Assert(FileExists(PathJoin(package, scope $"Content/Flame.{ProjectLayout.SourceAssetExtension}", .. scope .())));
	}

	/// A plugin's sources are linked at Plugins/<id> too: a source name there resolves into its
	/// package's Sources/, for the project and for an import into the plugin's group.
	[Test]
	public static void ASourceNameUnderAPluginsGroupResolvesIntoItsPackagesSources()
	{
		let dir = ScratchDir("scratch_editor_plugin_sources", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		Test.Assert(EditorProject.Create(dir, "P") case .Ok);
		Test.Assert(CreateDirectory(PathJoin(dir, "Plugins/Lamp/Content", .. scope .())));
		Test.Assert(CreateDirectory(PathJoin(dir, "Plugins/Lamp/Sources", .. scope .())));
		{
			let project = EditorProject.Open(dir);
			Test.Assert(project != null);
			defer delete project;
			project.Settings.EnablePlugin("lamp").Path.Set("Plugins/Lamp");
			Test.Assert(project.SaveSettings() case .Ok);
		}
		let project = EditorProject.Open(dir);
		Test.Assert(project != null);
		defer delete project;
		let expected = PathJoin(dir, "Plugins/Lamp/Sources/Shades/red.css", .. scope .());
		Test.Assert(project.SourceFile("Plugins/lamp/Shades/red.css", .. scope .()) == expected);
		Test.Assert(project.SourceFile("Models/a.glb", .. scope .()) == PathJoin(dir, "Sources/Models/a.glb", .. scope .()));
		let context = scope Sedulous.Pipeline.Importer.ImportContext(project.SourcesMount);
		Test.Assert(context.FileOf("Plugins/lamp/Shades/red.css", .. scope .()) == expected);
	}
}
