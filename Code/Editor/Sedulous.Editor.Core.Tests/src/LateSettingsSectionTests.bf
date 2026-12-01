using System;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Settings;
using Sedulous.VFS;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.Core.Tests.LateSections;

/// A plugin's preference section: its type is registered by hand, as a plugin's load would,
/// not by this project's registry (its own namespace keeps it out of that one).
[Serializable(1)]
class PluginPreferences
{
	public int32 Brush;
}

/// A settings file the editor read before a plugin registered its preference section's type:
/// the section is read when the plugin first asks for it, rather than standing at defaults.
static class LateSettingsSectionTests
{
	[Test]
	public static void APluginsSectionReadsAfterItsTypeRegisters()
	{
		let dir = PathJoin(Directory.GetCurrentDirectory(.. scope .()), "scratch_late_section", .. scope .());
		RemoveDirectoryRecursive(dir);
		defer RemoveDirectoryRecursive(dir);
		CreateDirectory(dir);
		let fs = scope NativeFileSystem(dir);

		GlobalSerializableRegistry.Register(PluginPreferences.TypeId, () => new PluginPreferences());
		{
			let store = scope Settings();
			store.Section<PluginPreferences>().Brush = 12;
			Test.Assert(EditorSettingsStore.Save(fs, store) case .Ok);
		}
		GlobalSerializableRegistry.Unregister(PluginPreferences.TypeId); // the editor starts without the plugin

		let loaded = scope Settings();
		Test.Assert(EditorSettingsStore.Load(fs, loaded) case .Ok);
		Test.Assert(loaded.UnknownSectionCount == 1, "kept while its type is unknown");

		GlobalSerializableRegistry.Register(PluginPreferences.TypeId, () => new PluginPreferences()); // the project opens
		defer GlobalSerializableRegistry.Unregister(PluginPreferences.TypeId);
		let found = loaded.Find<PluginPreferences>();
		Test.Assert((found != null) && (found.Brush == 12), "the file's value, not the default");
		Test.Assert(loaded.UnknownSectionCount == 0);
	}
}
