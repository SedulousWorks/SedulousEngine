using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Xml;
using Sedulous.Xml.Serialization;

namespace Sedulous.Scene.Resource.Tests;

/// An instance override of a component type this build has no manager for.
///
/// The failure this guards against is the quiet one: a designer customises an instance, a
/// build without that plugin opens and saves the scene, and the customisation is gone with
/// nothing to say so. The op is kept verbatim and re-emitted instead, and applied the
/// moment the manager turns up.
class PrefabUnresolvedOpTests
{
	private static Guid PrefabId => .(0xABCD, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1);

	private static void CapturePayload(MemoryStream payload)
	{
		let template = scope Scene();
		let manager = template.AddSystem<HealthManager>();
		let root = template.CreateEntity("Turret");
		manager.Add(root).Value = 200.0f;
		Test.Assert(PrefabCapture.Capture(template, root, payload, .Binary) case .Ok);
		payload.Seek(0, .Begin);
	}

	/// An op whose manager is absent is PARKED on the instance rather than dropped.
	[Test]
	public static void AnOpOfAnAbsentTypeIsParkedOnTheInstance()
	{
		let payload = scope MemoryStream();
		CapturePayload(payload);

		let scene = scope Scene();
		scene.AddSystem<HealthManager>();
		let spawned = PrefabSpawn.Spawn(scene, payload, PrefabId);
		let state = scene.FindPrefabInstanceByRoot(scene.GetEntityId(spawned));

		// A delta carrying an override of a type nothing here can decode.
		let delta = scope PendingPrefabInstance();
		delta.PrefabId = PrefabId;
		delta.SourceIds.AddRange(state.SourceIds);
		delta.LiveIds.AddRange(state.LiveIds);
		let op = new PendingPrefabComponentOp();
		op.SourceEntity = state.SourceIds[0];
		op.TypeId.Set("plugin.Shield");
		op.Op = .Modify;
		op.Blob.AddRange(scope uint8[](7, 7, 7));
		delta.ComponentOps.Add(op);

		PrefabDeltas.Apply(scene, state, delta);

		Test.Assert(state.UnresolvedComponentOps.Count == 1, "kept rather than discarded");
		Test.Assert(state.UnresolvedComponentOps[0].TypeId == "plugin.Shield");
		Test.Assert(state.UnresolvedComponentOps[0].Blob.Count == 3);
	}

	/// And it comes back out on save, so a build without the plugin round trips the scene
	/// without losing what somebody customised.
	[Test]
	public static void AParkedOpIsWrittenBackBySaving()
	{
		let payload = scope MemoryStream();
		CapturePayload(payload);

		let scene = scope Scene();
		scene.AddSystem<HealthManager>();
		let spawned = PrefabSpawn.Spawn(scene, payload, PrefabId);
		let state = scene.FindPrefabInstanceByRoot(scene.GetEntityId(spawned));

		let delta = scope PendingPrefabInstance();
		delta.PrefabId = PrefabId;
		delta.SourceIds.AddRange(state.SourceIds);
		delta.LiveIds.AddRange(state.LiveIds);
		let op = new PendingPrefabComponentOp();
		op.SourceEntity = state.SourceIds[0];
		op.TypeId.Set("plugin.Shield");
		op.Op = .Modify;
		op.Blob.AddRange(scope uint8[](7, 7, 7));
		delta.ComponentOps.Add(op);
		PrefabDeltas.Apply(scene, state, delta);

		// Save and load in a build that still has no such plugin.
		let buffer = scope MemoryStream();
		{
			let writer = scope BinarySerializer(buffer, .Write);
			SceneSerializer.SerializeScene(writer, scene, .Referenced, true, .Binary);
		}
		buffer.Seek(0, .Begin);

		let loaded = scope Scene();
		loaded.AddSystem<HealthManager>();
		let reader = scope BinarySerializer(buffer, .Read);
		SceneSerializer.SerializeScene(reader, loaded, .Referenced, true, .Binary);

		Test.Assert(loaded.PendingPrefabInstanceCount == 1);

		var sawOp = false;
		loaded.ForEachPendingPrefabInstance(scope [&](descriptor) =>
		{
			for (let saved in descriptor.ComponentOps)
			{
				if (saved.TypeId != "plugin.Shield")
					continue;
				sawOp = true;
				Test.Assert(saved.Op == .Modify);
				Test.Assert(saved.Blob.Count == 3, "the payload came through untouched");
				Test.Assert(saved.Blob[0] == 7);
			}
		});
		Test.Assert(sawOp, "the override of the absent type survived the save");
	}

	/// When the manager joins (a plugin loading into a live scene), a parked op is applied:
	/// the override lands on the instance's member, and its references to the prefab's own
	/// members (source ids, as a generator writes them) name the instance's copies.
	[Test]
	public static void AParkedOpIsAppliedWhenItsManagerJoins()
	{
		let payload = scope MemoryStream();
		CapturePayload(payload);

		// The plugin is absent when the instance spawns.
		let scene = scope Scene();
		let spawned = PrefabSpawn.Spawn(scene, payload, PrefabId);
		let state = scene.FindPrefabInstanceByRoot(scene.GetEntityId(spawned));

		// The override: a health of 50 aimed at the prefab's own root, by its source id.
		let blob = scope List<uint8>();
		let typeId = scope String();
		{
			let scratch = scope Scene();
			let manager = scratch.AddSystem<HealthManager>();
			let entity = scratch.CreateEntity("x");
			let health = manager.Add(entity);
			health.Value = 50.0f;
			health.Target = .(state.SourceIds[0]);
			SceneStreamFormat.ComponentToBlob(manager, entity, blob);
			typeId.Set(manager.SerializationTypeId);
		}
		let delta = scope PendingPrefabInstance();
		delta.PrefabId = PrefabId;
		delta.SourceIds.AddRange(state.SourceIds);
		delta.LiveIds.AddRange(state.LiveIds);
		let op = new PendingPrefabComponentOp();
		op.SourceEntity = state.SourceIds[0];
		op.TypeId.Set(typeId);
		op.Op = .Modify;
		op.Blob.AddRange(blob);
		delta.ComponentOps.Add(op);
		PrefabDeltas.Apply(scene, state, delta);
		Test.Assert(state.UnresolvedComponentOps.Count == 1, "parked: no manager yet");

		// The manager joins, as a plugin's does, and the scene resolves what was parked.
		let healthManager = scene.AddSystem<HealthManager>();
		SceneResolve.ResolveAllUnresolvedRecords(scene);
		Test.Assert(state.UnresolvedComponentOps.IsEmpty, "applied, no longer pending");
		let health = healthManager.Get(spawned);
		Test.Assert(health != null);
		Test.Assert(health.Value == 50.0f, "the override, over the prefab's 200");
		Test.Assert(health.Target.Id == state.LiveIds[0], "the reference names the instance's member");
	}

	/// A scene saved in `encoding` with the instance's root overridden to a health of 50, its
	/// prefab's own 200 underneath.
	private static void SaveOverridden(MemoryStream payload, MemoryStream outBuffer, SceneStreamEncoding encoding)
	{
		let scene = scope Scene();
		let manager = scene.AddSystem<HealthManager>();
		let spawned = PrefabSpawn.Spawn(scene, payload, PrefabId);
		manager.Get(spawned).Value = 50.0f;
		Save(scene, outBuffer, encoding);
	}

	/// The scene in `encoding` into `outBuffer`: text as a source scene is stored, its XML.
	private static void Save(Scene scene, MemoryStream outBuffer, SceneStreamEncoding encoding)
	{
		if (encoding == .Text)
		{
			let serializer = scope XmlSerializer();
			SceneSerializer.SerializeScene(serializer, scene, .Referenced, true, .Text);
			Test.Assert(serializer.IsOk);
			let text = serializer.GetOutput(.. scope String());
			outBuffer.Write(Span<uint8>((uint8*)text.Ptr, text.Length));
		}
		else
		{
			let writer = scope BinarySerializer(outBuffer, .Write);
			SceneSerializer.SerializeScene(writer, scene, .Referenced, true, encoding);
		}
		outBuffer.Seek(0, .Begin);
	}

	private static void Load(MemoryStream buffer, Scene scene, SceneStreamEncoding encoding)
	{
		if (encoding == .Text)
		{
			let text = scope String();
			text.Append(StringView((char8*)buffer.Bytes.Ptr, buffer.Bytes.Length));
			let document = scope XmlDocument();
			Test.Assert(document.Parse(text) == .Ok);
			let reader = scope XmlSerializer(document);
			SceneSerializer.SerializeScene(reader, scene, .Referenced, true, .Text);
			return;
		}
		let reader = scope BinarySerializer(buffer, .Read);
		SceneSerializer.SerializeScene(reader, scene, .Referenced, true, encoding);
	}

	private static int OpsOf(Scene scene, StringView typeId)
	{
		int count = 0;
		scene.ForEachPendingPrefabInstance(scope [&](descriptor) =>
		{
			for (let op in descriptor.ComponentOps)
			{
				if (op.TypeId == typeId)
					count++;
			}
		});
		return count;
	}

	/// An override of a type whose plugin is absent, saved and read back in `encoding` by a
	/// build without it, then read by a build with it: the override still lands. Text keeps the
	/// override's fields inline, which only the manager can decode, so a build without it keeps
	/// the element verbatim instead.
	private static void CheckOverridePreservation(SceneStreamEncoding encoding)
	{
		let payload = scope MemoryStream();
		CapturePayload(payload);
		let typeId = scope String();
		{
			let probe = scope Scene();
			typeId.Set(probe.AddSystem<HealthManager>().SerializationTypeId);
		}
		let first = scope MemoryStream();
		SaveOverridden(payload, first, encoding);

		// A build without the plugin opens the scene and saves it again.
		let bare = scope Scene();
		Load(first, bare, encoding);
		Test.Assert(OpsOf(bare, typeId) == 1, "the override kept, not dropped");
		let second = scope MemoryStream();
		Save(bare, second, encoding);

		// A build with the plugin: the override is still there, and lands on the instance.
		let full = scope Scene();
		let manager = full.AddSystem<HealthManager>();
		Load(second, full, encoding);
		Test.Assert(OpsOf(full, typeId) == 1, "the override survived the save without its plugin");
		ScenePrefabs.PayloadResolver resolver = scope [&](prefabId) =>
		{
			if (prefabId != PrefabId)
				return null;
			let copy = new MemoryStream();
			copy.Write(payload.Bytes);
			copy.Seek(0, .Begin);
			return (IStream)copy;
		};
		ScenePrefabs.ResolveScenePrefabs(full, resolver);
		Test.Assert(full.PrefabInstanceCount == 1);
		var root = EntityHandle.Invalid;
		for (let state in full.PrefabInstances)
			root = full.FindEntity(state.LiveIds[0]);
		Test.Assert(root.IsAssigned);
		Test.Assert(manager.Get(root).Value == 50.0f, "the override, over the prefab's 200");
	}

	[Test]
	public static void AnOverrideOfAnAbsentTypeSurvivesASaveWithoutItInBinary()
	{
		CheckOverridePreservation(.Binary);
	}

	[Test]
	public static void AnOverrideOfAnAbsentTypeSurvivesASaveWithoutItInText()
	{
		CheckOverridePreservation(.Text);
	}

	/// Kept as text while its plugin is absent, the override is applied when the plugin's
	/// manager joins the live scene; a binary save cannot re-encode it meanwhile, and drops it
	/// as it does a whole record of an absent type.
	[Test]
	public static void AnOverrideKeptAsTextIsAppliedWhenItsManagerJoinsAndDroppedFromABinarySave()
	{
		let payload = scope MemoryStream();
		CapturePayload(payload);
		let typeId = scope String();
		{
			let probe = scope Scene();
			typeId.Set(probe.AddSystem<HealthManager>().SerializationTypeId);
		}
		let saved = scope MemoryStream();
		SaveOverridden(payload, saved, .Text);

		let bare = scope Scene();
		Load(saved, bare, .Text);
		var kept = false;
		bare.ForEachPendingPrefabInstance(scope [&](descriptor) =>
		{
			for (let op in descriptor.ComponentOps)
				kept = kept || ((op.TypeId == typeId) && op.Text);
		});
		Test.Assert(kept, "kept as its text");

		// Saved as binary while the plugin is still absent: the override cannot be encoded.
		let asBinary = scope MemoryStream();
		Save(bare, asBinary, .Binary);
		let reread = scope Scene();
		Load(asBinary, reread, .Binary);
		Test.Assert(OpsOf(reread, typeId) == 0, "dropped from the binary save");

		ScenePrefabs.PayloadResolver resolver = scope [&](prefabId) =>
		{
			if (prefabId != PrefabId)
				return null;
			let copy = new MemoryStream();
			copy.Write(payload.Bytes);
			copy.Seek(0, .Begin);
			return (IStream)copy;
		};

		// Its plugin arrives before the instance spawns: a binary save re-encodes what was kept
		// as text.
		let late = scope Scene();
		Load(saved, late, .Text);
		late.AddSystem<HealthManager>();
		let lateBinary = scope MemoryStream();
		Save(late, lateBinary, .Binary);
		let lateRead = scope Scene();
		let lateManager = lateRead.AddSystem<HealthManager>();
		Load(lateBinary, lateRead, .Binary);
		Test.Assert(OpsOf(lateRead, typeId) == 1);

		ScenePrefabs.ResolveScenePrefabs(lateRead, resolver);
		var lateRoot = EntityHandle.Invalid;
		for (let instance in lateRead.PrefabInstances)
			lateRoot = lateRead.FindEntity(instance.LiveIds[0]);
		Test.Assert(lateManager.Get(lateRoot).Value == 50.0f, "re-encoded as binary, the override lands");

		// Spawned without the plugin: parked on the instance. Its manager joins: applied.
		ScenePrefabs.ResolveScenePrefabs(bare, resolver);
		Test.Assert(bare.PrefabInstanceCount == 1);
		PrefabInstanceState state = null;
		for (let instance in bare.PrefabInstances)
			state = instance;
		Test.Assert((state.UnresolvedComponentOps.Count == 1) && state.UnresolvedComponentOps[0].Text);
		let manager = bare.AddSystem<HealthManager>();
		SceneResolve.ResolveAllUnresolvedRecords(bare);
		Test.Assert(state.UnresolvedComponentOps.IsEmpty, "applied, no longer pending");
		let root = bare.FindEntity(state.LiveIds[0]);
		Test.Assert(manager.Get(root).Value == 50.0f, "the override, over the prefab's 200");

		// The manager here now, a binary save re-encodes what was kept as text.
		let live = scope MemoryStream();
		Save(bare, live, .Binary);
		let again = scope Scene();
		let againManager = again.AddSystem<HealthManager>();
		Load(live, again, .Binary);
		ScenePrefabs.ResolveScenePrefabs(again, resolver);
		var againRoot = EntityHandle.Invalid;
		for (let instance in again.PrefabInstances)
			againRoot = again.FindEntity(instance.LiveIds[0]);
		Test.Assert(againManager.Get(againRoot).Value == 50.0f);
	}
}
