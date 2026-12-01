using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Resource;
using Sedulous.Xml;
using Sedulous.Xml.Serialization;

namespace Sedulous.Scene.Resource;

/// The passes that run AFTER a scene is read.
///
/// Loading deliberately leaves two things undone. Resources are not bound, because binding
/// needs a manager over the database the scene came from and the loader has no business
/// knowing about one. Records whose code was absent are parked rather than dropped,
/// because the code may arrive later and until it does the bytes are all that stands
/// between a plugin's data and losing it.
static class SceneResolve
{
	/// Binds every resource reference the scene holds.
	///
	/// EVERY system, not only the component managers: a plain system's settings block holds
	/// references too, an environment's sky texture being the obvious one. Idempotent, so
	/// re binding something already bound is a cache hit rather than a fault.
	public static void ResolveSceneResources(Scene scene, ResourceManager resources)
	{
		for (let system in scene.Systems)
			system.ResolveResources(resources);
	}

	/// Binds the references held by `root` and everything under it: what a subtree spawned
	/// into a resolved scene needs, without re-walking the whole scene for it.
	public static void ResolveEntityResources(Scene scene, EntityHandle root, ResourceManager resources)
	{
		if (!scene.IsValid(root))
			return;
		for (let system in scene.Systems)
			system.ResolveEntityResources(root, resources);
		var child = scene.GetFirstChild(root);
		while (child.IsAssigned)
		{
			ResolveEntityResources(scene, child, resources);
			child = scene.GetNextSibling(child);
		}
	}

	/// Turns the parked records of `manager`'s type into real components.
	///
	/// Called when a manager JOINS a live scene, which is what a plugin loading does, or
	/// for every manager at once after a load.
	public static void ResolveUnresolvedComponents(Scene scene, ComponentManagerBase manager)
	{
		let pending = scope List<UnresolvedComponent>();
		defer { ClearAndDeleteItems!(pending); }
		scene.TakeUnresolvedComponents(manager.SerializationTypeId, pending);

		for (let record in pending)
		{
			let owner = scene.FindEntity(record.Owner);
			if (!owner.IsAssigned)
				continue; // its entity is gone, so there is nothing to attach to

			if (!record.Text)
			{
				SceneStreamFormat.ComponentFromBlob(manager, owner, record.Payload);
				continue;
			}
			ComponentFromText(manager, owner, record.Payload);
		}
	}

	/// A record kept as text while its type had no manager: the captured <data> element,
	/// replayed through the XML serializer now that the manager exists.
	public static bool ComponentFromText(ComponentManagerBase manager, EntityHandle owner, List<uint8> payload)
	{
		let document = scope XmlDocument();
		if (!ReparseFragment(document, payload))
		{
			GlobalLog(.Warning, "SceneResolve: a kept record of type '{}' would not re-parse",
				manager.SerializationTypeId);
			return false;
		}
		let ar = scope XmlSerializer(document);
		ar.Key("data");
		ar.BeginObject();
		manager.ReadComponent(ar, owner);
		ar.EndObject();
		return true;
	}

	/// A modify or add op's payload read onto `owner`, in whichever form it was kept.
	public static void ComponentFromOp(ComponentManagerBase manager, EntityHandle owner, PendingPrefabComponentOp op)
	{
		if (op.Text)
			ComponentFromText(manager, owner, op.Blob);
		else
			SceneStreamFormat.ComponentFromBlob(manager, owner, op.Blob);
	}

	/// The same for a system's settings block. At most one record per system, so this
	/// takes it or finds nothing.
	public static void ResolveUnresolvedSettings(Scene scene, SceneSystem system)
	{
		if (system.SettingsType == null)
			return;

		let record = scene.TakeUnresolvedSettings(system.SettingsId);
		if (record == null)
			return;
		defer delete record;

		let typeId = TypeIdOf(system.SettingsId);

		if (!record.Text)
		{
			let buffer = scope MemoryStream();
			buffer.Write(record.Payload);
			buffer.Seek(0, .Begin);
			let ar = scope BinarySerializer(buffer, .Read);
			ReadSettingsPayload(ar, system, typeId);
			return;
		}

		let document = scope XmlDocument();
		if (!ReparseFragment(document, record.Payload))
		{
			GlobalLog(.Warning,
				"SceneResolve: the unresolved settings of system '{}' would not re-parse",
				record.SystemId);
			return;
		}

		let ar = scope XmlSerializer(document);
		ReadSettingsPayload(ar, system, typeId);
	}

	/// A prefab instance's overrides of a type the scene had no manager for when it spawned
	/// (its plugin absent), applied now that one has joined: the override on the member, and
	/// its references to the prefab's own members remapped to the instance's copies, as at
	/// spawn. An op still without a manager stays parked for the next arrival or the next save.
	public static void ResolveUnresolvedPrefabOps(Scene scene)
	{
		let liveBySource = scope Dictionary<Guid, Guid>();
		for (let state in scene.PrefabInstances)
		{
			if (state.UnresolvedComponentOps.IsEmpty)
				continue;
			liveBySource.Clear();
			for (int i = 0; (i < state.SourceIds.Count) && (i < state.LiveIds.Count); i++)
				liveBySource[state.SourceIds[i]] = state.LiveIds[i];

			for (int i = 0; i < state.UnresolvedComponentOps.Count;)
			{
				let op = state.UnresolvedComponentOps[i];
				let manager = scene.FindManagerBySerializationId(op.TypeId);
				if (manager == null)
				{
					i++;
					continue;
				}
				let entity = liveBySource.TryGetValue(op.SourceEntity, let live) ? scene.FindEntity(live) : EntityHandle.Invalid;
				if (entity.IsAssigned)
				{
					if (op.Op == .Remove)
					{
						if (manager.HasComponent(entity))
							manager.RemoveComponent(entity);
					}
					else
					{
						ComponentFromOp(manager, entity, op);
						PrefabEntityRefs.Remap(manager, entity, liveBySource);
					}
				}
				// Applied, or its member is gone: either way it is no longer pending.
				delete op;
				state.UnresolvedComponentOps.RemoveAt(i);
			}
		}
	}

	/// Every parked record, against everything the scene now has.
	public static void ResolveAllUnresolvedRecords(Scene scene)
	{
		if (!scene.UnresolvedComponents.IsEmpty)
		{
			scene.ForEachManager(scope (manager) =>
			{
				if (manager.IsSerializable)
					ResolveUnresolvedComponents(scene, manager);
			});
		}

		ResolveUnresolvedPrefabOps(scene);

		if (!scene.UnresolvedSettingsRecords.IsEmpty)
		{
			for (let system in scene.Systems)
				ResolveUnresolvedSettings(scene, system);
		}
	}

	private static void ReadSettingsPayload(ISerializer ar, SceneSystem system, uint64 typeId)
	{
		BeginVersionedPayload(ar, typeId, system.SettingsDataVersion, system.SettingsMinReadDataVersion);
		ar.Key("settings");
		ar.BeginObject();
		system.SerializeSettings(ar);
		ar.EndObject();
		EndVersionedPayload(ar);
	}

	/// A captured text payload is an element FRAGMENT rather than a document, so it is
	/// wrapped before parsing: a parser needs one root and the capture kept only what sat
	/// inside the record.
	private static bool ReparseFragment(XmlDocument document, List<uint8> payload)
	{
		let wrapped = scope String();
		wrapped.Append("<root>");
		wrapped.Append(StringView((char8*)payload.Ptr, payload.Count));
		wrapped.Append("</root>");
		return document.Parse(wrapped) == .Ok;
	}
}
