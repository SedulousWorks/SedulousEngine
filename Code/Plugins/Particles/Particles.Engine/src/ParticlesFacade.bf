using System;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Script;

namespace Particles;

/// `scene.Particles`: the effect on an entity.
[Scriptable, SceneFacade("Particles")]
class ParticlesFacade : SceneFacade
{
	private ParticleEffectComponentManager Effects => Scene.GetSystem<ParticleEffectComponentManager>();

	/// The effect by asset id: attached on the next tick, as a scene load's would be.
	[Scriptable]
	public void SetEffect(EntityHandle entity, Guid effect)
	{
		let manager = Effects;
		let component = manager?.Edit(entity);
		if (component == null)
			return;
		component.EffectAsset.SetId(effect);
		if (manager.Resources != null)
			component.EffectAsset.Rebind(manager.Resources);
		else
			component.EffectAsset.ClearBinding();
	}
	[Scriptable]
	public void Play(EntityHandle entity) => Effects?.Play(entity);
	[Scriptable]
	public void Stop(EntityHandle entity) => Effects?.Stop(entity);
	[Scriptable]
	public void Restart(EntityHandle entity) => Effects?.Restart(entity);
	[Scriptable]
	public void SetPaused(EntityHandle entity, bool paused) => Effects?.SetPaused(entity, paused);
	[Scriptable]
	public bool IsPlaying(EntityHandle entity) => Effects?.IsPlaying(entity) ?? false;

	/// Plays the effect `effect` once at `position` on an entity the scene's particles keep in a
	/// pool and use again once it has played out: move it while it plays, never keep it. An
	/// invalid entity when there is no effect to play.
	[Scriptable]
	public EntityHandle PlayAt(Guid effect, Float3 position) => PlayAt(effect, position, .Identity);

	/// The same, turned by `rotation`.
	[Scriptable]
	public EntityHandle PlayAt(Guid effect, Float3 position, Quaternion rotation)
	{
		let manager = Effects;
		if ((manager == null) || (manager.Resources == null))
			return .Invalid;
		return manager.PlayAt(manager.Resources, effect, position, rotation);
	}

	/// The same for the effect at content path `path` ("Effects/Spark"), as the project names it;
	/// a path that names no effect is warned of once.
	[Scriptable]
	public EntityHandle PlayAtPath(StringView path, Float3 position)
	{
		let manager = Effects;
		if ((manager == null) || (manager.Resources == null))
			return .Invalid;
		return manager.PlayAt(manager.Resources, path, position);
	}
}
