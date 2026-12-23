using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using Sedulous.Scene;

namespace Sedulous.PropertyAnimation;

/// What a source does around a player's writes to one target, made before its first write. The
/// player keeps it for the play and calls Restored once it has put back the values it changed (a
/// restoring finish). Deleting it without Restored leaves things as the writes left them.
abstract class PropertyTargetWrites
{
	public abstract void Restored();
}

/// A property a source lists itself for a target with no type to walk: its path and the kind a
/// track of it writes.
class PropertyTargetProperty
{
	public String Path = new .() ~ delete _;
	public TrackValueKind Kind = .Float;
}

/// A target a source offers on a scene, for the editors: its name (a track's Target) and either
/// the reflected type whose animatable leaves its tracks can key, or the properties its source
/// lists itself (a material's, named by its shader).
class PropertyTargetInfo
{
	public String Name = new .() ~ delete _;
	public Type Type;
	public List<PropertyTargetProperty> Properties = new .() ~ DeleteContainerAndItems!(_);
}

/// Finds the targets of the tracks that name it. Property animation registers `component` and
/// `settings`; a domain or a plugin registers its own (PropertyTargetSources.Register) for what it
/// owns, and takes it back when it unloads.
abstract class PropertyTargetSource
{
	/// The stable name a track saves as its Source.
	public abstract StringView Id { get; }
	/// Whether a track of it is played on an entity (a sequence binds it to one of the cast).
	public abstract bool NeedsEntity { get; }
	/// Finds `target` on `scene`: sets `outTarget.Object` (what the source keeps to find the
	/// instance again, null when it needs nothing) and `outTarget.Type` (what the path walks).
	/// False when the scene has no such target.
	public abstract bool Resolve(Sedulous.Scene.Scene scene, StringView target, TrackTarget outTarget);
	/// Binds `propertyPath` on a resolved target into `target.Binding`: by default a walk of
	/// `target.Type`'s fields; a source whose properties are not fields binds a key. Leaves the
	/// binding unresolved for a path it does not know.
	public virtual void Bind(TrackTarget target, StringView propertyPath)
	{
		target.Binding.Clear();
		if (target.Type != null)
			PropertyBindingResolver.Resolve(target.Type, propertyPath, target.Binding);
	}
	/// The target's value through its binding; empty when there is none to read (the entity lacks
	/// the component).
	public abstract PropertyValue Read(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity);
	/// The value as the scene shows it, where that is not what Read gives (a settings block on a
	/// shared profile shows the profile's): what an editor keys a new track with. Read by default.
	public virtual PropertyValue ReadShown(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity) =>
		Read(scene, target, entity);
	/// Writes `value` to the target; false when nothing was written.
	public abstract bool Write(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyValue value);
	/// What happens around a player's writes to `target` (see PropertyTargetWrites), which the
	/// caller owns; none by default.
	public virtual PropertyTargetWrites BeginWrites(Sedulous.Scene.Scene scene, TrackTarget target) => null;
	/// The targets it offers on `scene` (for `entity`, when it needs one), for the editors. The
	/// caller owns what it adds.
	public abstract void Targets(Sedulous.Scene.Scene scene, EntityHandle entity, List<PropertyTargetInfo> outTargets);
}

/// The registered target sources: the two built in (never unregistered) and those domains and
/// plugins add. Registration runs as hosts and plugins load, on any thread.
static class PropertyTargetSources
{
	/// An entity's component, or its transform: what every track was before targets had sources.
	public const String cComponent = "component";
	/// A scene system's settings block, by its settings id (`environment`).
	public const String cSettings = "settings";

	private static ComponentTargetSource sComponent = new .() ~ delete _;
	private static SettingsTargetSource sSettings = new .() ~ delete _;
	private static Monitor sLock = new .() ~ delete _;
	private static List<Held> sAdded = new .() ~ DropAll(_);

	/// A registered source: owned (deleted when it is replaced or taken back), or borrowed from a
	/// domain that keeps it for the process.
	private struct Held
	{
		public PropertyTargetSource Source;
		public bool Owned;
	}

	/// Registers `source` (taking it), replacing one of the same id. A domain or a plugin calls it
	/// as it loads; one under a built in id is refused, and deleted.
	public static void Register(PropertyTargetSource source)
	{
		if (source == null)
			return;
		if (IsBuiltIn(source.Id))
		{
			delete source;
			return;
		}
		Add(.() { Source = source, Owned = true });
	}

	/// Registers a source its domain keeps for the process (a static one), borrowed, not taken.
	public static void RegisterBorrowed(PropertyTargetSource source)
	{
		if ((source == null) || IsBuiltIn(source.Id))
			return;
		Add(.() { Source = source, Owned = false });
	}

	/// Takes back the source of `id` (as its domain or plugin unloads), deleting it when it was
	/// taken. The two built in stay.
	public static void Unregister(StringView id)
	{
		using (sLock.Enter())
		{
			for (int i < sAdded.Count)
			{
				if (sAdded[i].Source.Id == id)
				{
					Drop(sAdded[i]);
					sAdded.RemoveAt(i);
					return;
				}
			}
		}
	}

	private static void Add(Held held)
	{
		using (sLock.Enter())
		{
			for (int i < sAdded.Count)
			{
				if (sAdded[i].Source.Id == held.Source.Id)
				{
					if (sAdded[i].Source !== held.Source)
						Drop(sAdded[i]);
					sAdded[i] = held;
					return;
				}
			}
			sAdded.Add(held);
		}
	}

	private static void Drop(Held held)
	{
		if (held.Owned)
			delete held.Source;
	}

	private static void DropAll(List<Held> list)
	{
		for (let held in list)
			Drop(held);
		delete list;
	}

	/// The source registered under `id`, or null.
	public static PropertyTargetSource Find(StringView id)
	{
		if (id == cComponent)
			return sComponent;
		if (id == cSettings)
			return sSettings;
		using (sLock.Enter())
		{
			for (let held in sAdded)
			{
				if (held.Source.Id == id)
					return held.Source;
			}
		}
		return null;
	}

	/// Every registered source, the two built in first.
	public static void All(List<PropertyTargetSource> outSources)
	{
		outSources.Add(sComponent);
		outSources.Add(sSettings);
		using (sLock.Enter())
		{
			for (let held in sAdded)
				outSources.Add(held.Source);
		}
	}

	private static bool IsBuiltIn(StringView id) => (id == cComponent) || (id == cSettings);
}

/// An entity's component, by its type's reflected name, or the entity's own transform
/// (TrackTargets.cTransform), which is read and written through the scene so its world matrix
/// follows.
class ComponentTargetSource : PropertyTargetSource
{
	public override StringView Id => PropertyTargetSources.cComponent;
	public override bool NeedsEntity => true;

	public override bool Resolve(Sedulous.Scene.Scene scene, StringView target, TrackTarget outTarget)
	{
		if (target == TrackTargets.cTransform)
		{
			outTarget.Object = null;
			outTarget.Type = typeof(Transform);
			return true;
		}
		let manager = scene.FindManagerByComponentName(target);
		if ((manager == null) || (manager.ComponentType == null))
			return false;
		outTarget.Object = Internal.UnsafeCastToPtr(manager);
		outTarget.Type = manager.ComponentType;
		return true;
	}

	public override PropertyValue Read(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity)
	{
		if (target.Object == null)
		{
			var local = scene.GetLocalTransform(entity);
			return PropertyBindingResolver.Read(target.Binding, &local, typeof(Transform));
		}
		let manager = (ComponentManagerBase)Internal.UnsafeCastToObject(target.Object);
		let address = manager.GetComponentAddress(entity);
		if (address == null)
			return .Empty;
		return PropertyBindingResolver.Read(target.Binding, address, target.Type);
	}

	public override bool Write(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyValue value)
	{
		if (target.Object == null)
		{
			// Read, change, write back: SetLocalTransform marks the world matrix dirty, which a
			// write into the field would not.
			var local = scene.GetLocalTransform(entity);
			if (!(PropertyBindingResolver.Write(target.Binding, &local, typeof(Transform), value) case .Ok))
				return false;
			scene.SetLocalTransform(entity, local);
			return true;
		}
		let manager = (ComponentManagerBase)Internal.UnsafeCastToObject(target.Object);
		let address = manager.EditComponentAddress(entity);
		if (address == null)
			return false;
		return PropertyBindingResolver.Write(target.Binding, address, target.Type, value) case .Ok;
	}

	public override void Targets(Sedulous.Scene.Scene scene, EntityHandle entity, List<PropertyTargetInfo> outTargets)
	{
		let transform = new PropertyTargetInfo();
		transform.Name.Set(TrackTargets.cTransform);
		transform.Type = typeof(Transform);
		outTargets.Add(transform);
		scene.ForEachManager(scope (manager) =>
			{
				if ((manager.ComponentType == null) || (manager.GetComponentAddress(entity) == null))
					return;
				let info = new PropertyTargetInfo();
				manager.ComponentType.GetName(info.Name);
				info.Type = manager.ComponentType;
				outTargets.Add(info);
			});
	}
}

/// A scene system's settings block, by its settings id. Writes go to the scene's own block, never
/// a shared profile; a system on a profile is given the profile's values as its own before the
/// first write (BeginWrites), and the profile back when the player restores.
class SettingsTargetSource : PropertyTargetSource
{
	public override StringView Id => PropertyTargetSources.cSettings;
	public override bool NeedsEntity => false;

	public override bool Resolve(Sedulous.Scene.Scene scene, StringView target, TrackTarget outTarget)
	{
		let system = scene.FindSystemBySettingsId(target);
		if ((system == null) || (system.SettingsType == null))
			return false;
		outTarget.Object = Internal.UnsafeCastToPtr(system);
		outTarget.Type = system.SettingsType;
		return true;
	}

	public override PropertyValue Read(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity)
	{
		let system = (SceneSystem)Internal.UnsafeCastToObject(target.Object);
		let block = system.SettingsInstance;
		if (block == null)
			return .Empty;
		return PropertyBindingResolver.Read(target.Binding, block, target.Type);
	}

	/// The values in effect: the profile's while the system is on one.
	public override PropertyValue ReadShown(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity)
	{
		let system = (SceneSystem)Internal.UnsafeCastToObject(target.Object);
		let block = system.EffectiveSettingsInstance;
		if (block == null)
			return .Empty;
		return PropertyBindingResolver.Read(target.Binding, block, target.Type);
	}

	public override bool Write(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyValue value)
	{
		let system = (SceneSystem)Internal.UnsafeCastToObject(target.Object);
		let block = system.SettingsInstance;
		if (block == null)
			return false;
		return PropertyBindingResolver.Write(target.Binding, block, target.Type, value) case .Ok;
	}

	public override PropertyTargetWrites BeginWrites(Sedulous.Scene.Scene scene, TrackTarget target)
	{
		let system = (SceneSystem)Internal.UnsafeCastToObject(target.Object);
		let profile = system.SettingsProfile;
		if (profile.IsNil)
			return null; // the scene's own values already: nothing to give back
		system.CopySettingsProfileIntoScene();
		return new ProfileGivenBack(system, profile);
	}

	public override void Targets(Sedulous.Scene.Scene scene, EntityHandle entity, List<PropertyTargetInfo> outTargets)
	{
		for (let system in scene.Systems)
		{
			if ((system.SettingsType == null) || system.SettingsId.IsEmpty)
				continue;
			let info = new PropertyTargetInfo();
			info.Name.Set(system.SettingsId);
			info.Type = system.SettingsType;
			outTargets.Add(info);
		}
	}

	/// The profile a system was on before a player's first write, put back once it restores.
	private class ProfileGivenBack : PropertyTargetWrites
	{
		private SceneSystem mSystem;
		private Guid mProfile;

		public this(SceneSystem system, Guid profile)
		{
			mSystem = system;
			mProfile = profile;
		}

		public override void Restored() => mSystem.UseSettingsProfile(mProfile);
	}
}
