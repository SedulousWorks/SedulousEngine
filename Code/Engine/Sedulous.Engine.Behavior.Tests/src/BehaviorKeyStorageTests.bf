using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Script.Resource;
using Sedulous.Engine.Behavior;

namespace Sedulous.Engine.Behavior.Tests;

/// A scene saved when a behavior was its asset's id (the component and the scene's behavior at
/// version 1) still reads: the id is its class's, with no key, for the editor to name by its key.
/// Setting the same key again keeps the class it has bound.
static class BehaviorKeyStorageTests
{
	/// A behavior as version 1 wrote it: its class asset's id.
	private class VersionOneBehavior : ISerializable
	{
		public Guid Class;

		public void Serialize(ISerializer ar)
		{
			SerializeValue(ar, "class", ref Class);
			var enabled = true;
			SerializeValue(ar, "enabled", ref enabled);
			var interval = 0.0f;
			SerializeValue(ar, "updateInterval", ref interval);
			ar.Key("overrides");
			let overrides = scope List<BehaviorPropertyOverride>();
			SerializeList(ar, overrides);
		}
	}

	[Test]
	public static void ABehaviorStoredByItsAssetsIdReadsIntoItsClassWithNoKey()
	{
		let asset = Guid.Create();
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("behavior"), 1);
			writer.Key("behaviors");
			let old = scope List<VersionOneBehavior>();
			defer { ClearAndDeleteItems!(old); }
			old.Add(new VersionOneBehavior() { Class = asset });
			SerializeList(writer, old);
			EndVersionedPayload(writer);
			Test.Assert(writer.IsOk);
		}
		let scene = scope Scene();
		BehaviorScene.AddBehaviorSceneManagers(scene);
		let components = scene.GetSystem<BehaviorComponentManager>();
		let entity = scene.CreateEntity("old");
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		components.ReadComponent(reader, entity);
		Test.Assert(reader.IsOk, "a version 1 record loads");
		let read = components.Get(entity).Behaviors;
		Test.Assert(read.Count == 1);
		Test.Assert(read[0].BehaviorClass.Id == asset);
		Test.Assert(read[0].ClassKey.IsEmpty);

		let settings = scope MemoryStream();
		{
			let writer = scope BinarySerializer(settings, .Write);
			BeginVersionedPayload(writer, TypeIdOf("sceneBehavior"), 1);
			var id = asset;
			SerializeValue(writer, "class", ref id);
			var enabled = false;
			SerializeValue(writer, "enabled", ref enabled);
			writer.Key("overrides");
			let overrides = scope List<BehaviorPropertyOverride>();
			SerializeList(writer, overrides);
			EndVersionedPayload(writer);
			Test.Assert(writer.IsOk);
		}
		let system = scene.GetSystem<BehaviorSystem>();
		settings.Seek(0, .Begin);
		{
			let settingsReader = scope BinarySerializer(settings, .Read);
			BeginVersionedPayload(settingsReader, TypeIdOf("sceneBehavior"), system.SettingsDataVersion, system.SettingsMinReadDataVersion);
			system.SerializeSettings(settingsReader);
			EndVersionedPayload(settingsReader);
			Test.Assert(settingsReader.IsOk, "a version 1 block loads");
		}
		Test.Assert(system.Settings.BehaviorClass.Id == asset);
		Test.Assert(system.Settings.ClassKey.IsEmpty);
		Test.Assert(!system.Settings.Enabled);
	}

	/// The same key again (a re-read, an undo) keeps the class the behavior has bound; another
	/// key names another class.
	[Test]
	public static void SettingTheSameKeyKeepsTheBoundClass()
	{
		let behavior = scope AttachedBehavior();
		behavior.SetClass("angelscript", "Scripts/Coin.as");
		let bound = scope BehaviorClass();
		behavior.BehaviorClass.SetDirect(bound);
		behavior.SetClass("angelscript", "Scripts/Coin.as");
		Test.Assert(behavior.BehaviorClass.Get == bound, "kept");
		behavior.SetClass("angelscript", "Scripts/Gem.as");
		Test.Assert(behavior.BehaviorClass.Get == null, "another key drops it");
		Test.Assert(behavior.BehaviorClass.Id == BehaviorKeys.BehaviorClassId("angelscript", "Scripts/Gem.as"));
	}
}
