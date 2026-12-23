using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Scene;

namespace Sedulous.Scene.Resource;

/// An entity that goes away on its own once it has played out, such as an effect spawned for a
/// hit: with no time set, it and its children are removed once nothing under it plays any more,
/// which every system with playing components (IScenePlayback) answers for its own; with a time,
/// they are removed when it has passed, whatever still plays. Something under it that never ends
/// (a looping effect) needs the time.
[SerializableComponent("transient")]
[DisplayName("Transient")]
[Category("Utility")]
[Description("Removes this entity and its children while the scene runs: once nothing under it plays any more, or after a set time.")]
struct TransientComponent : ISerializable
{
	[Description("Seconds it lasts; 0 lasts until nothing under it plays any more (an effect that ran out, a sound that ended).")]
	public float Seconds = 0.0f;
	/// Seconds it has been running; not saved.
	[Hidden]
	public float Elapsed = 0.0f;

	public this() {}

	public void Serialize(ISerializer ar) mut
	{
		SerializeValue(ar, "seconds", ref Seconds);
	}
}

/// Removes each transient entity once it has played out, late in the update so what plays under
/// it has stepped this frame. A removal waits for the end of the step, as every destroy asked for
/// during one does. Simulation only: an editor's scene keeps what the author placed.
class TransientComponentManager : SerializableComponentManager<TransientComponent>
{
	/// BORROWED: the scene outlives its systems.
	private Scene mScene = null;
	private List<IScenePlayback> mPlayback = new .() ~ delete _;
	private List<EntityHandle> mStack = new .() ~ delete _;

	public override void OnSceneCreate(Scene scene)
	{
		mScene = scene;
	}

	public override bool IsSimulationOnly => true;
	/// After the managers of the update phase it may share with what plays under it.
	public override int32 UpdateOrder => 100;

	public override void OnUpdate(ScenePhase phase, float deltaTime)
	{
		if ((phase != .PostUpdate) || (mScene == null) || (deltaTime <= 0.0f))
			return;
		mPlayback.Clear();
		for (let system in mScene.Systems)
		{
			if (let playback = system.AsPlayback)
				mPlayback.Add(playback);
		}
		// Unmarked: the elapsed time is runtime state, not an edit.
		ForEachUnmarked(scope (component, owner) =>
			{
				component.Elapsed += deltaTime;
				let done = (component.Seconds > 0.0f) ? (component.Elapsed >= component.Seconds) : !AnythingPlaysUnder(owner);
				if (done)
					mScene.DestroyEntity(owner);
			});
	}

	/// Whether the entity or anything below it has a component still playing.
	private bool AnythingPlaysUnder(EntityHandle root)
	{
		mStack.Clear();
		mStack.Add(root);
		while (!mStack.IsEmpty)
		{
			let entity = mStack.PopBack();
			for (let playback in mPlayback)
			{
				if (playback.IsPlaying(entity))
					return true;
			}
			for (var child = mScene.GetFirstChild(entity); mScene.IsValid(child); child = mScene.GetNextSibling(child))
				mStack.Add(child);
		}
		return false;
	}
}
