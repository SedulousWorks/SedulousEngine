using System;
using Sedulous.Core;
using Sedulous.Scene;

namespace Sedulous.PropertyAnimation;

/// Why a track target is not resolved.
enum TrackTargetStatus
{
	Resolved,
	/// No target source of the track's source id is registered (a plugin's, not loaded).
	UnknownSource,
	/// The source finds nothing of that name on the scene.
	UnknownTarget,
	/// The path names no property of it.
	UnknownProperty,
	/// The property's type is not the one the track's kind writes.
	KindMismatch
}

/// A track's target bound on one scene by its source: what the source found (Object, stable for
/// the scene's life: a component's manager, a scene system; null for the transform), the type its
/// path walks and the property chain. A component itself is found again on every read and write,
/// never kept, since its pool moves components.
class TrackTarget
{
	/// BORROWED: the registered source that resolved it.
	public PropertyTargetSource Source = null;
	/// The target's name as the track gives it (a component's, a material slot's).
	public String Name = new .() ~ delete _;
	/// BORROWED, the source's to read.
	public void* Object = null;
	public Type Type = null;
	public PropertyBinding Binding = new .() ~ delete _;
	public TrackTargetStatus Status = .UnknownProperty;

	public bool IsResolved => Status == .Resolved;
}

/// A track's target on a scene: bound once (Resolve), then read and written on any entity there.
/// What every player of tracks needs (the animator, the sequencer, the editor's preview), so none
/// of them keeps its own copy.
static class TrackTargets
{
	/// The component type under which a track animates the entity's own transform (position,
	/// rotation, scale). The transform belongs to the scene, not to a component, so it is read and
	/// written through Get/SetLocalTransform, which keeps the world matrix in step. Reserved: a real
	/// component may not take this name.
	public const String cTransform = "Transform";

	/// The reflected type a track of `kind` writes.
	public static Type LeafTypeOf(TrackValueKind kind)
	{
		switch (kind)
		{
		case .Float: return typeof(float);
		case .Float3: return typeof(Float3);
		case .Color: return typeof(Color);
		case .Quat: return typeof(Quaternion);
		}
	}

	/// Binds `target` and `propertyPath` through the source `source` (`component` when empty) on
	/// `scene` into `outTarget`. Not resolved when the source, the target or the path is unknown.
	public static void Resolve(Sedulous.Scene.Scene scene, StringView source, StringView target, StringView propertyPath,
		TrackTarget outTarget)
	{
		outTarget.Binding.Clear();
		outTarget.Name.Set(target);
		outTarget.Object = null;
		outTarget.Type = null;
		outTarget.Source = PropertyTargetSources.Find(source.IsEmpty ? PropertyTargetSources.cComponent : source);
		if (outTarget.Source == null)
		{
			outTarget.Status = .UnknownSource;
			return;
		}
		if (!outTarget.Source.Resolve(scene, target, outTarget))
		{
			outTarget.Object = null;
			outTarget.Type = null;
			outTarget.Status = .UnknownTarget;
			return;
		}
		outTarget.Source.Bind(outTarget, propertyPath);
		outTarget.Status = outTarget.Binding.IsResolved ? .Resolved : .UnknownProperty;
	}

	/// Binds `track`'s target on `scene`, and checks that its property's type is the one its kind
	/// writes (KindMismatch otherwise, since every write would fail).
	public static void Resolve(Sedulous.Scene.Scene scene, PropertyTrack track, TrackTarget outTarget)
	{
		Resolve(scene, track.Source, track.Target, track.PropertyPath, outTarget);
		if (!outTarget.IsResolved)
			return;
		// A key whose type varies by entity has none here; its source refuses a wrong write.
		let leaf = outTarget.Binding.LeafType;
		if ((leaf != null) && (leaf != LeafTypeOf(track.Kind)))
			outTarget.Status = .KindMismatch;
	}

	/// The target's value (on `entity`, for a source that needs one); empty when it is not
	/// resolved, or there is nothing to read (the entity has no such component).
	public static PropertyValue Read(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity)
	{
		if ((target.Source == null) || !target.Binding.IsResolved)
			return .Empty;
		return target.Source.Read(scene, target, entity);
	}

	/// Writes `value` to the target; false when nothing was written. The transform goes through
	/// SetLocalTransform, so its world matrix follows.
	public static bool Write(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyValue value)
	{
		if ((target.Source == null) || !target.Binding.IsResolved)
			return false;
		return target.Source.Write(scene, target, entity, value);
	}

	/// Samples `track` at `time` over the target's live value (channels without keys keep it) and
	/// writes it: one track's step for a player. False when nothing was written.
	public static bool Apply(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyTrack track, float time)
	{
		if (!target.IsResolved)
			return false;
		let current = Read(scene, target, entity);
		return Write(scene, target, entity, track.SampleMerged(time, current));
	}
}
