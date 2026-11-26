using System;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Script;
using Sedulous.Engine.Behavior;

namespace NativeSample;

/// Bobs its entity up and down about where it stood when it started: a whole bob Period seconds
/// long, Height metres from the middle to either end. An entity's behavior written in native code,
/// with no script; its asset is a Native Behavior named Bobber.
[NativeBehavior]
class Bobber : EntityBehavior
{
	[BehaviorProperty, Description("Metres from the middle of the bob to either end")]
	public float Height = 0.25f;
	[BehaviorProperty, Description("Seconds for one whole bob")]
	public float Period = 2.0f;

	private Float3 mBase;
	private float mTime = 0.0f;

	public void OnStart()
	{
		let scene = Scene;
		if (scene != null)
			mBase = scene.GetLocalTransform(Entity).Position;
		mTime = 0.0f;
	}

	public void OnUpdate(float deltaTime)
	{
		let scene = Scene;
		if ((scene == null) || (Period <= 0.0f))
			return;
		mTime += deltaTime;
		let rise = Height * Math.Sin(TwoPi * mTime / Period);
		var local = scene.GetLocalTransform(Entity);
		local.Position = .(mBase.X, mBase.Y + rise, mBase.Z);
		scene.SetLocalTransform(Entity, local);
	}
}

/// The scene's own behavior: it says what the scene shows as it starts, and keeps how long it has
/// run. Its asset is a Native Behavior named Showcase.
[NativeBehavior]
class Showcase : SceneBehavior
{
	[BehaviorProperty]
	public String Title = new .("Spinners") ~ delete _;
	public float Seconds = 0.0f;

	public void OnStart()
	{
		GlobalLog(.Information, scope $"{Title}: the scene starts (a native scene behavior)");
	}

	public void OnUpdate(float deltaTime)
	{
		Seconds += deltaTime;
	}
}

/// The game's own object, for the whole run: it counts the frames it has seen. Its asset is a
/// Native Behavior named NativeGame.
[NativeBehavior]
class NativeGame : RunBehavior
{
	public int32 Frames = 0;

	public void OnStart()
	{
		GlobalLog(.Information, "NativeSample: the game starts (a native run behavior)");
	}

	public void OnUpdate(float deltaTime)
	{
		Frames++;
	}
}
