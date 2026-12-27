using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Sprites;
using Sedulous.Sprites.Resource;

namespace Sedulous.Engine.Render;

/// The entity events a sprite animator posts to its scene (Scene.PostEntityEvent), which an
/// entity's listeners hear by name: a clip event it passed, with the event's name and the clip's,
/// and a clip played once that ended, with the clip's name.
static class SpriteEntityEvents
{
	public const String ClipEvent = "spriteEvent";
	public const String Finished = "spriteFinished";
}

/// Where a sprite animator is in its clip.
enum SpriteAnimatorState : uint8
{
	/// Nothing playing: never started, or stopped.
	Idle,
	Playing,
	/// A clip played once reached its end and holds its last frame.
	Ended
}

/// Plays a clip of its sprite's atlas: each frame the clip shows becomes the sprite's frame, the
/// clip's events go to the entity as they pass, and a clip played once tells the entity it ended.
[SerializableComponent("spriteAnimator")]
[DisplayName("Sprite Animator")]
[Category("Rendering")]
[Scriptable]
[Description("Plays a clip of the sprite's atlas, raising the clip's events and its end.")]
struct SpriteAnimatorComponent : ISerializable
{
	/// The atlas clip played when the scene starts, and by Play without a name. OWNED, created
	/// and freed by the manager.
	[Scriptable]
	public String Clip = null;
	/// How fast the clip runs: one as authored, two twice as fast.
	[Scriptable]
	public float Speed = 1.0f;
	[Scriptable, DisplayName("Play on Start")]
	public bool PlayOnStart = true;

	/// The clip playing now, which Play may have changed. Runtime only, never saved; OWNED by
	/// the manager.
	[Hidden]
	public String Playing = null;
	/// Seconds into the playing clip.
	[Hidden]
	public float Time = 0.0f;
	[Hidden]
	public SpriteAnimatorState State = .Idle;
	/// Whether the start's play has been made.
	[Hidden]
	public bool Started = false;

	public this() {}

	public void Serialize(ISerializer ar) mut
	{
		Sedulous.Core.Serialization.Serialize(ar, "clip", Clip);
		SerializeValue(ar, "speed", ref Speed);
		SerializeValue(ar, "playOnStart", ref PlayOnStart);
	}
}

/// The pool of sprite animators, which plays each one's clip on its entity's sprite. A clip plays
/// only while the scene simulates, so an editor's still scene keeps the frame its sprite was
/// given. An animator waits while its sprite's atlas loads; one whose atlas has no clip of the
/// name says so once and stops.
class SpriteAnimatorComponentManager : SerializableComponentManager<SpriteAnimatorComponent>
{
	/// BORROWED: the scene outlives its systems.
	private Scene mScene = null;
	private List<SpriteClipEvent> mPassed = new .() ~ delete _;
	/// The clip names already said to be missing.
	private HashSet<String> mWarned = new .() ~ DeleteContainerAndItems!(_);

	public override bool IsSimulationOnly => true;

	public override void OnSceneCreate(Scene scene)
	{
		mScene = scene;
	}

	protected override void OnComponentCreated(SpriteAnimatorComponent* component, EntityHandle entity)
	{
		component.Clip = new String();
		component.Playing = new String();
	}

	protected override void OnComponentDestroyed(SpriteAnimatorComponent* component, EntityHandle entity)
	{
		DeleteAndNullify!(component.Clip);
		DeleteAndNullify!(component.Playing);
	}

	/// Plays `clip` of the sprite's atlas from its start, or the animator's own clip when none is
	/// named. Playing the clip already playing starts it over.
	public void Play(EntityHandle entity, StringView clip = default)
	{
		let animator = Edit(entity);
		if (animator == null)
			return;
		animator.Playing.Set(clip.IsEmpty ? animator.Clip : clip);
		animator.Time = 0.0f;
		animator.State = .Playing;
		animator.Started = true;
	}

	/// Stops where it is, the sprite keeping the frame it shows.
	public void Stop(EntityHandle entity)
	{
		let animator = Edit(entity);
		if (animator == null)
			return;
		animator.State = .Idle;
		animator.Started = true;
	}

	public bool IsPlaying(EntityHandle entity) => StateOf(entity) == .Playing;
	/// Whether a clip played once has reached its end.
	public bool HasEnded(EntityHandle entity) => StateOf(entity) == .Ended;

	/// The clip playing or last played; empty when none has.
	public StringView PlayingClip(EntityHandle entity)
	{
		let animator = Get(entity);
		return (animator != null) ? animator.Playing : default;
	}

	public SpriteAnimatorState StateOf(EntityHandle entity)
	{
		let animator = Get(entity);
		return (animator != null) ? animator.State : .Idle;
	}

	public override void OnUpdate(ScenePhase phase, float deltaTime)
	{
		if ((phase != .PostUpdate) || (mScene == null))
			return;
		let sprites = mScene.GetSystem<SpriteComponentManager>();
		if (sprites == null)
			return;
		ForEachEdit(scope (animator, owner) => Tick(sprites, animator, owner, deltaTime));
	}

	private void Tick(SpriteComponentManager sprites, SpriteAnimatorComponent* animator, EntityHandle owner, float deltaTime)
	{
		if (!animator.Started)
		{
			animator.Started = true;
			if (animator.PlayOnStart && !animator.Clip.IsEmpty)
			{
				animator.Playing.Set(animator.Clip);
				animator.Time = 0.0f;
				animator.State = .Playing;
			}
		}
		if ((animator.State != .Playing) || !mScene.IsEffectivelyActive(owner))
			return;
		let sprite = sprites.Edit(owner);
		if (sprite == null)
			return;

		// Its atlas still loading: the clip waits rather than running unseen.
		let atlas = sprite.Atlas.Get;
		if (atlas == null)
			return;
		let clip = atlas.FindClip(animator.Playing);
		if (clip == null)
		{
			if (!mWarned.ContainsAlt(StringView(animator.Playing)))
			{
				mWarned.Add(new String(animator.Playing));
				GlobalLog(.Warning, "Render: sprite animator on '{}': its atlas has no clip '{}'", mScene.GetEntityName(owner), animator.Playing);
			}
			animator.State = .Idle;
			return;
		}

		let from = animator.Time;
		let to = from + deltaTime * Math.Max(animator.Speed, 0.0f);
		bool ended = false;
		let frame = SpriteClipClock.FrameAt(clip, from, out ended);
		mPassed.Clear();
		SpriteClipClock.EventsBetween(clip, from, to, mPassed);

		// The frame on screen for this tick is the one the tick began on, so the first tick shows
		// the first frame and a frame's events come with it.
		if (frame >= 0)
			sprite.Frame.Set(clip.Frames[frame]);
		animator.Time = to;
		SpriteClipClock.FrameAt(clip, to, out ended);
		if (ended)
		{
			animator.State = .Ended;
			if (!clip.Frames.IsEmpty)
				sprite.Frame.Set(clip.Frames.Back);
		}

		if (!mScene.WantsEntityEvents)
			return;
		var clipName = EntityEventArg.FromString(clip.Name);
		for (let passed in mPassed)
		{
			EntityEventArg[2] args = .(EntityEventArg.FromString(passed.Name), clipName);
			mScene.PostEntityEvent(.(owner, SpriteEntityEvents.ClipEvent, .(&args[0], 2)));
		}
		if (ended)
			mScene.PostEntityEvent(.(owner, SpriteEntityEvents.Finished, .(&clipName, 1)));
	}
}
