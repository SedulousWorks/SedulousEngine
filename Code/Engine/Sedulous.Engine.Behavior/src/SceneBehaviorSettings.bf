using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Resource;
using Sedulous.Script.Resource;

namespace Sedulous.Engine.Behavior;

/// The scene's own script: one `Level` class per scene, an enable flag, and the property
/// values the author changed from the class's defaults. Serialized with the scene through
/// the system settings seam.
// The inspector writes a field through RUNTIME reflection, so every field needs its
// data emitted; an attribute on a field forces that, a bare field has nothing to.
[Reflect(.Type | .NonStaticFields)]
[DisplayName("Scene Behavior")]
[Scriptable]
class SceneBehaviorSettings : ISerializable
{
	/// The scene behavior (a SceneBehavior class), by its language and key; empty is none. The
	/// scene-settings inspector picks it through its own row.
	[Hidden]
	public BehaviorClassKey ClassKey = new .() ~ delete _;
	/// Its cooked class, under the id its key makes (a stored version 1 named the id alone).
	[Hidden]
	public Ref<BehaviorClass> BehaviorClass = .(Guid());
	[Scriptable]
	public bool Enabled = true;
	[Hidden]
	public List<BehaviorPropertyOverride> Overrides = new .() ~ DeleteContainerAndItems!(_);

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
		ar.Key("overrides");
		SerializeList(ar, Overrides);
	}
}
