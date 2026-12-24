using System;
using System.Collections;
using Sedulous.Core.Serialization;
using Sedulous.Resource;
using Sedulous.Script;
using Sedulous.Script.Resource;

namespace Sedulous.Engine.Behavior;

/// One behavior attached to an entity: its class, named by its language and key, whether it runs, how often, and the
/// property values the author changed from the class's defaults. The runtime state (the
/// live instance and where it is in its lifecycle) is transient and never serialized.
///
/// Because the overrides live in the component's payload, the prefab delta machinery
/// covers them with no new code: an override is data like any other field.
class AttachedBehavior : ISerializable
{
	// ---- authored ----

	/// The behavior, by its language and key (BehaviorKeys).
	public BehaviorClassKey ClassKey = new .() ~ delete _;
	/// Its cooked class, under the id its key makes (a stored version 1 named the id alone).
	public Ref<BehaviorClass> BehaviorClass = .(Guid());
	public bool Enabled = true;
	/// Seconds between onUpdate calls; zero or less is every tick. The delivered dt is the
	/// ACCUMULATED time, so movement integrates correctly at the lower rate.
	public float UpdateInterval = 0.0f;
	public List<BehaviorPropertyOverride> Overrides = new .() ~ DeleteContainerAndItems!(_);

	// ---- runtime, transient ----

	/// The live object, the runtime's; null until the first simulated tick builds it.
	public BehaviorObject Instance = null;
	/// The product the instance was built from, BORROWED: a reload swaps the product and
	/// the instance is rebuilt.
	public BehaviorClass BoundClass = null;
	/// Keeps BoundClass's resource loaded while the instance lives; null with no instance.
	public ResourceHold BoundHold = null ~ _?.Release();
	/// onStart delivered.
	public bool Started = false;
	/// The last delivered enable state: the onEnable/onDisable edges.
	public bool Active = false;
	/// Frozen by an inactive entity.
	public bool EntitySuspended = false;
	/// A fault disabled this one behaviour, until a reload.
	public bool Faulted = false;
	/// Time banked toward the next throttled onUpdate.
	public float UpdateAccumulator = 0.0f;

	/// Names the behavior `key` of `language`: its class is the one under the id the key makes
	/// (unbound).
	public void SetClass(StringView language, StringView key)
	{
		let id = key.IsEmpty ? Guid.Empty : BehaviorKeys.BehaviorClassId(language, key);
		// The same key keeps the class it has bound (a re-read, an undo), which a reset would drop.
		if ((ClassKey.Language == language) && (ClassKey.Key == key) && (BehaviorClass.Id == id))
			return;
		BehaviorClass = .(id);
		ClassKey.Set(language, key);
	}

	public BehaviorPropertyOverride FindOverride(uint64 hash)
	{
		for (let entry in Overrides)
		{
			if (entry.Hash == hash)
				return entry;
		}
		return null;
	}

	/// Sets an override, taking the value's Text if it has one.
	public void SetOverride(uint64 hash, BehaviorPropertyValue value)
	{
		var existing = FindOverride(hash);
		if (existing == null)
		{
			existing = new BehaviorPropertyOverride();
			existing.Hash = hash;
			Overrides.Add(existing);
		}
		if (existing.Value.Text != null)
			delete existing.Value.Text;
		existing.Value = value;
	}

	public void RemoveOverride(uint64 hash)
	{
		for (int i = 0; i < Overrides.Count; i++)
		{
			if (Overrides[i].Hash == hash)
			{
				delete Overrides[i];
				Overrides.RemoveAt(i);
				return;
			}
		}
	}

	// Version 2 names the behavior by its language and key; version 1 named its class asset's id,
	// which reads into the class alone, for the editor to name by its key.
	public void Serialize(ISerializer ar)
	{
		if ((ar.Mode == .Read) && (ar.Version == 1))
		{
			SerializeValue(ar, "class", ref BehaviorClass.Id);
		}
		else
		{
			let language = scope String(ClassKey.Language);
			let key = scope String(ClassKey.Key);
			Sedulous.Core.Serialization.Serialize(ar, "language", language);
			Sedulous.Core.Serialization.Serialize(ar, "class", key);
			if (ar.Mode == .Read)
				SetClass(language, key);
		}
		SerializeValue(ar, "enabled", ref Enabled);
		SerializeValue(ar, "updateInterval", ref UpdateInterval);
		ar.Key("overrides");
		SerializeList(ar, Overrides);
	}
}
