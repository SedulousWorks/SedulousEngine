using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.PropertyAnimation;

namespace Sedulous.Editor.PropertyAnimation;

/// A clip previewed on an entity of a scene: what Add Track offers on it, its targets read, and the
/// entity posed by the clip at a time, what it held first kept and put back when the preview ends.
/// Nothing it writes is anyone's step or unsaved edit: the writes are transient.
class ClipPreview
{
	/// The entity's own transform, animated by this name (it is the scene's, not a component).
	public const String cTransformName = TrackTargets.cTransform;

	/// Borrowed: the scene outlives it.
	private Sedulous.Scene.Scene mScene;
	private bool mPosing = false;
	private Guid mEntity = .Empty;
	/// Each target as it was before the preview.
	private List<PreviewSnapshotEntry> mKept = new .() ~ DeleteContainerAndItems!(_);
	/// The tracks it was kept for ("component|path" each).
	private List<String> mTracks = new .() ~ DeleteContainerAndItems!(_);

	public this(Sedulous.Scene.Scene scene)
	{
		mScene = scene;
	}

	public ~this()
	{
		Stop();
	}

	public bool IsPosing => mPosing;
	public Guid PosedEntity => mEntity;

	/// What Add Track offers on `entity`: its transform's, then each component's, then what any other
	/// source that needs an entity offers on it; appended (the list owns them).
	public void TrackSeeds(Guid entity, List<AnimatablePropertyInfo> outSeeds)
	{
		let handle = mScene.FindEntity(entity);
		if (!handle.IsAssigned)
			return;
		// Every entity has a transform (the scene's, not a reflected component): its TRS first.
		let component = PropertyTargetSources.cComponent;
		outSeeds.Add(new AnimatablePropertyInfo(component, cTransformName, "Position", .Float3));
		outSeeds.Add(new AnimatablePropertyInfo(component, cTransformName, "Rotation", .Quat));
		outSeeds.Add(new AnimatablePropertyInfo(component, cTransformName, "Scale", .Float3));
		mScene.ForEachManager(scope [&] (manager) =>
			{
				if (manager.HasComponent(handle) && (manager.ComponentType != null))
					AnimatableProperties.Collect(manager.ComponentType, outSeeds);
			});
		CollectFromSources(true, handle, outSeeds);
	}

	/// What Add Track offers on the scene itself, from every source that needs no entity (the
	/// scene's settings); appended (the list owns them).
	public void SceneSeeds(List<AnimatablePropertyInfo> outSeeds) => CollectFromSources(false, .Invalid, outSeeds);

	/// The seeds of every source that needs an entity (`entity`'s), or of every one that needs none;
	/// the components are offered above, the transform first.
	private void CollectFromSources(bool needsEntity, EntityHandle entity, List<AnimatablePropertyInfo> outSeeds)
	{
		let sources = scope List<PropertyTargetSource>();
		PropertyTargetSources.All(sources);
		let targets = scope List<PropertyTargetInfo>();
		defer { ClearAndDeleteItems!(targets); }
		for (let source in sources)
		{
			if ((source.NeedsEntity != needsEntity) || (source.Id == PropertyTargetSources.cComponent))
				continue;
			ClearAndDeleteItems!(targets);
			source.Targets(mScene, entity, targets);
			for (let target in targets)
			{
				// The properties a source lists itself (a material slot's), or its type's
				// animatable leaves.
				if (!target.Properties.IsEmpty)
				{
					for (let property in target.Properties)
						outSeeds.Add(new AnimatablePropertyInfo(source.Id, target.Name, property.Path, property.Kind));
				}
				else if (target.Type != null)
				{
					AnimatableProperties.Collect(source.Id, target.Name, target.Type, outSeeds);
				}
			}
		}
	}

	/// A track target's value as the scene shows it now (on `entity`, for a source that needs one;
	/// empty: no such entity, target or property).
	public PropertyValue Read(Guid entity, StringView source, StringView target, StringView propertyPath)
	{
		let resolved = scope TrackTarget();
		TrackTargets.Resolve(mScene, source, target, propertyPath, resolved);
		if (!resolved.IsResolved)
			return .Empty;
		let handle = (entity == .Empty) ? EntityHandle.Invalid : mScene.FindEntity(entity);
		if (resolved.Source.NeedsEntity && !handle.IsAssigned)
			return .Empty;
		return resolved.Source.ReadShown(mScene, resolved, handle);
	}

	/// `entity` posed by `clip` at `time` (what it held first kept, to be put back).
	public void Pose(Guid entity, PropertyAnimationClip clip, float time)
	{
		let handle = mScene.FindEntity(entity);
		if (!handle.IsAssigned)
		{
			Stop();
			return;
		}
		// Kept again when the entity or the tracks changed: what was kept may name targets gone.
		let tracks = scope List<String>();
		defer { ClearAndDeleteItems!(tracks); }
		for (let track in clip.Tracks)
			tracks.Add(new $"{track.Source}|{track.Target}|{track.PropertyPath}");
		var same = mPosing && (mEntity == entity) && (tracks.Count == mTracks.Count);
		for (int i = 0; same && (i < tracks.Count); i++)
			same = tracks[i] == mTracks[i];
		if (!same)
		{
			Stop();
			for (let track in clip.Tracks)
			{
				let value = ReadTarget(handle, track.Source, track.Target, track.PropertyPath);
				if (!value.HasValue)
					continue;
				let kept = new PreviewSnapshotEntry();
				kept.Source.Set(track.Source);
				kept.Target.Set(track.Target);
				kept.PropertyPath.Set(track.PropertyPath);
				kept.Value = value;
				mKept.Add(kept);
				// After the value is kept: a scene's settings on a profile take its values as their
				// own here.
				let resolved = scope TrackTarget();
				TrackTargets.Resolve(mScene, track.Source, track.Target, track.PropertyPath, resolved);
				if (resolved.IsResolved)
					kept.Writes = resolved.Source.BeginWrites(mScene, resolved);
			}
			for (let track in tracks)
				mTracks.Add(new String(track));
			mEntity = entity;
			mPosing = true;
		}
		for (let track in clip.Tracks)
		{
			// A channel with no keys keeps what the entity has (an X-only track leaves Y and Z be).
			let current = ReadTarget(handle, track.Source, track.Target, track.PropertyPath);
			WriteTarget(handle, track.Source, track.Target, track.PropertyPath, track.SampleMerged(time, current));
		}
	}

	/// What the preview wrote put back; it ends.
	public void Stop()
	{
		if (!mPosing)
			return;
		let handle = mScene.FindEntity(mEntity);
		// Last first, so a target two tracks wrote ends as it was before both, and a profile given back
		// after every value of its system.
		for (int i = mKept.Count - 1; i >= 0; i--)
		{
			let kept = mKept[i];
			let source = PropertyTargetSources.Find(kept.Source);
			if (handle.IsAssigned || ((source != null) && !source.NeedsEntity))
				WriteTarget(handle, kept.Source, kept.Target, kept.PropertyPath, kept.Value);
			if (kept.Writes != null)
				kept.Writes.Restored();
		}
		ClearAndDeleteItems!(mKept);
		ClearAndDeleteItems!(mTracks);
		mEntity = .Empty;
		mPosing = false;
	}

	private PropertyValue ReadTarget(EntityHandle entity, StringView source, StringView target, StringView propertyPath)
	{
		let resolved = scope TrackTarget();
		TrackTargets.Resolve(mScene, source, target, propertyPath, resolved);
		return TrackTargets.Read(mScene, resolved, entity);
	}

	private void WriteTarget(EntityHandle entity, StringView source, StringView target, StringView propertyPath, PropertyValue value)
	{
		let resolved = scope TrackTarget();
		TrackTargets.Resolve(mScene, source, target, propertyPath, resolved);
		TrackTargets.Write(mScene, resolved, entity, value);
	}
}

/// The transport's clock over a clip's length.
class ClipTransport
{
	private float mTime = 0.0f;
	private bool mPlaying = false;
	private bool mPaused = false;
	/// As a new animator loops.
	private bool mLooping = true;

	public float Time => mTime;
	public bool IsPlaying => mPlaying && !mPaused;
	public bool IsPaused => mPlaying && mPaused;
	public bool IsLooping => mLooping;

	/// From where it stands (from the start when it stands at the end).
	public void Play(float length)
	{
		if (mTime >= length - 1e-4f)
			mTime = 0.0f;
		mPlaying = true;
		mPaused = false;
	}

	public void Pause()
	{
		if (mPlaying)
			mPaused = true;
	}

	/// Stopped, back at the start.
	public void Stop()
	{
		mPlaying = false;
		mPaused = false;
		mTime = 0.0f;
	}

	/// A scrub: the time set where it is shown, playing or not.
	public void SetTime(float time) { mTime = Math.Max(0.0f, time); }

	public void SetLooping(bool looping) { mLooping = looping; }

	/// Moves on by `dt` while playing; true when the time moved. At the end it wraps when looping,
	/// else stops there.
	public bool Advance(float dt, float length)
	{
		if (!mPlaying || mPaused || (dt <= 0.0f))
			return false;
		let span = Math.Max(length, 1e-3f);
		mTime += dt;
		if (mTime >= span)
		{
			if (mLooping)
			{
				while (mTime >= span)
					mTime -= span;
			}
			else
			{
				mTime = span;
				mPlaying = false;
			}
		}
		return true;
	}
}
