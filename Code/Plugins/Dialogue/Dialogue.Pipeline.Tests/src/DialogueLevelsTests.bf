using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.VFS;
using Dialogue;

namespace Dialogue.Tests;

/// The levels the cook checks a conversation's entities against, read from a real saved scene (the
/// check tests use a stand-in): its entities' names come back, each level is loaded once, and a
/// level that is not there is null.
class DialogueLevelsTests
{
	static bool Has(List<String> names, StringView name)
	{
		for (let held in names)
		{
			if (held == name)
				return true;
		}
		return false;
	}

	[Test]
	public static void ASavedScenesEntitiesByNameEachLevelLoadedOnceAMissingOneNull()
	{
		let dir = "scratch_dialogue_levels";
		RemoveDirectoryRecursive(dir);
		CreateDirectory(dir);
		defer RemoveDirectoryRecursive(dir);
		let serializables = scope SerializableRegistry();
		SceneResources.RegisterAll(serializables);
		let mount = scope NativeFileSystem(dir);
		SerializerFactory factory = new (stream, mode) => new BinarySerializerContext(stream, mode);
		defer delete factory;
		let db = scope ContentDatabase(mount, factory, "asset", serializables);

		let village = scope Scene("village");
		village.CreateEntity("Keeper");
		village.CreateEntity("Gate");
		let level = db.RootGroup.CreateInstance("village", "Sedulous.Scene.Resource.SceneDocument");
		Test.Assert(level != null);
		Test.Assert(SceneStorage.SaveScene(village, level) case .Ok);

		let levels = scope LoadedLevels(db);
		let names = levels.EntityNames(level.Id);
		Test.Assert(names != null);
		Test.Assert(names.Count == 2);
		Test.Assert(Has(names, "Keeper") && Has(names, "Gate"));
		Test.Assert(levels.EntityNames(level.Id) === names, "loaded once: the same names again");
		let missing = Guid(0x7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x7);
		Test.Assert(levels.EntityNames(missing) == null);
		Test.Assert(levels.EntityNames(missing) == null, "and remembered as missing");
	}
}
