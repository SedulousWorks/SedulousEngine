using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Sprites;
using Sedulous.Sprites.Resource;

namespace Sedulous.Engine.Render.Tests;

/// Each event heard as its name and its string arguments, spaced.
class HeardSpriteEvents : IEntityEventSink
{
	public List<String> Events = new .() ~ DeleteContainerAndItems!(_);

	public void OnEntityEvent(Scene scene, EntityEvent entityEvent)
	{
		let line = new String(entityEvent.Name);
		for (let arg in entityEvent.Args)
		{
			line.Append(" ");
			if (arg.Kind == .String)
				line.Append(arg.String);
		}
		Events.Add(line);
	}

	public void Clear() => ClearAndDeleteItems!(Events);

	public void Joined(String outText)
	{
		for (let line in Events)
		{
			if (!outText.IsEmpty)
				outText.Append("; ");
			outText.Append(line);
		}
	}
}

/// A sprite animator playing its sprite's atlas clips, raising their events and their end.
class SpriteAnimatorTests
{
	private static SpriteFrame Frame(StringView name, int32 x) => new .(name, x, 0, 8, 8, .(0.0f, 0.0f), 8, 8, false);

	private static void FillAtlas(SpriteAtlas atlas)
	{
		let source = scope SpriteAtlasSource();
		source.Frames.Add(Frame("w0", 0));
		source.Frames.Add(Frame("w1", 8));
		source.Frames.Add(Frame("w2", 16));
		source.Frames.Add(Frame("w3", 24));
		source.Frames.Add(Frame("idle", 32));
		let attack = new SpriteClip();
		attack.Name.Set("attack");
		StringView[4] walk = .("w0", "w1", "w2", "w3");
		for (int i < walk.Count)
			attack.Frames.Add(new .(walk[i]));
		attack.SecondsPerFrame = 0.25f;
		attack.Loop = false;
		attack.Events.Add(new .(0, "swing"));
		attack.Events.Add(new .(2, "hit"));
		source.Clips.Add(attack);
		let idle = new SpriteClip();
		idle.Name.Set("idle");
		idle.Frames.Add(new .("idle"));
		idle.SecondsPerFrame = 0.5f;
		source.Clips.Add(idle);
		atlas.Adopt(source);
	}

	private static StringView FrameOf(SpriteComponentManager manager, EntityHandle entity) => manager.Get(entity).Frame;

	private static bool Heard(HeardSpriteEvents heard, StringView expected)
	{
		let joined = heard.Joined(.. scope .());
		return joined == expected;
	}

	[Test]
	public static void PlaysItsClipOnTheSpriteRaisingItsEventsAndItsEnd()
	{
		let atlas = scope SpriteAtlas();
		FillAtlas(atlas);
		let scene = scope Scene("world");
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let animators = scene.AddSystem<SpriteAnimatorComponentManager>();
		let heard = scope HeardSpriteEvents();
		scene.AddEntityEventSink(heard);
		defer scene.RemoveEntityEventSink(heard);

		let hero = scene.CreateEntity("Hero");
		sprites.Add(hero).Atlas.SetDirect(atlas);
		animators.Add(hero).Clip.Set("attack");

		// Still: nothing plays, the sprite keeps what it was given.
		scene.SetSimulationEnabled(false);
		scene.Update(0.1f);
		Test.Assert(FrameOf(sprites, hero).IsEmpty);
		Test.Assert(!animators.IsPlaying(hero));

		scene.SetSimulationEnabled(true);
		scene.Update(0.1f);
		Test.Assert(animators.IsPlaying(hero));
		Test.Assert(animators.PlayingClip(hero) == "attack");
		Test.Assert(FrameOf(sprites, hero) == "w0");
		Test.Assert(Heard(heard, "spriteEvent swing attack"));

		scene.Update(0.5f);
		Test.Assert(FrameOf(sprites, hero) == "w0", "the frame the tick began on");
		Test.Assert(Heard(heard, "spriteEvent swing attack; spriteEvent hit attack"));

		heard.Clear();
		scene.Update(0.5f);
		Test.Assert(animators.HasEnded(hero));
		Test.Assert(FrameOf(sprites, hero) == "w3");
		Test.Assert(Heard(heard, "spriteFinished attack"));

		// Ended, it holds.
		heard.Clear();
		scene.Update(0.5f);
		Test.Assert(FrameOf(sprites, hero) == "w3");
		Test.Assert(heard.Events.IsEmpty);

		// Another clip by name, looping.
		animators.Play(hero, "idle");
		scene.Update(2.0f);
		scene.Update(2.0f);
		Test.Assert(animators.IsPlaying(hero));
		Test.Assert(FrameOf(sprites, hero) == "idle");

		animators.Stop(hero);
		Test.Assert(animators.StateOf(hero) == .Idle);

		// A clip the atlas does not have stops the animator.
		animators.Play(hero, "dance");
		scene.Update(0.1f);
		Test.Assert(!animators.IsPlaying(hero));
		Test.Assert(FrameOf(sprites, hero) == "idle");
	}

	[Test]
	public static void OneNotToPlayOnStartWaitsForPlay()
	{
		let atlas = scope SpriteAtlas();
		FillAtlas(atlas);
		let scene = scope Scene("world");
		let sprites = scene.AddSystem<SpriteComponentManager>();
		let animators = scene.AddSystem<SpriteAnimatorComponentManager>();
		let hero = scene.CreateEntity("Hero");
		sprites.Add(hero).Atlas.SetDirect(atlas);
		let animator = animators.Add(hero);
		animator.Clip.Set("attack");
		animator.PlayOnStart = false;
		animator.Speed = 2.0f;

		scene.Update(0.1f);
		Test.Assert(!animators.IsPlaying(hero));

		animators.Play(hero);
		scene.Update(0.3f);
		scene.Update(0.1f);

		// Twice as fast: 0.6 seconds of clip in, the third frame.
		Test.Assert(FrameOf(sprites, hero) == "w2");
	}
}
