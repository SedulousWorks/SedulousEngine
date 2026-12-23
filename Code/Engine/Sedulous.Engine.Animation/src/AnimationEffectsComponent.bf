using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Resource;
using Sedulous.Scene;
using Sedulous.Scene.Resource;

namespace Sedulous.Engine.Animation;

/// One effect a clip event plays: the event by name, the prefab it spawns, and where.
/// Its default constructor is reflected: an agent's component_set makes the elements.
[Scriptable, Reflect(.DefaultConstructor)]
class AnimationEffect : ISerializable
{
	[Scriptable, Description("The clip event that plays it, by name.")]
	public String Event = new .() ~ delete _;
	[Scriptable, Description("The prefab it spawns. Give it a Transient component so it goes once it has played.")]
	public Ref<PrefabResource> Prefab = .(Guid());
	[Scriptable, BoneName, Description("The bone it plays at; empty plays it at this entity.")]
	public String Bone = new .() ~ delete _;
	[Scriptable, Description("Where it plays from the bone (or this entity), in the bone's space.")]
	public Float3 Offset = Float3.Zero;
	[Scriptable, Description("On: it moves with the bone (or this entity); off: it stays where it started.")]
	public bool Follow = false;
	/// A bone the skeleton lacks warns once; not saved.
	[Hidden]
	public bool Warned = false;

	public this() {}

	public void Serialize(ISerializer ar)
	{
		Sedulous.Core.Serialization.Serialize(ar, "event", Event);
		SerializeValue(ar, "prefab", ref Prefab.Id);
		Sedulous.Core.Serialization.Serialize(ar, "bone", Bone);
		SerializeValue(ar, "offset", ref Offset);
		SerializeValue(ar, "follow", ref Follow);
	}
}

/// The effects an animated entity's clip events play, as data: event "Hit" spawns the hit's
/// prefab at the hand's bone, with no game code. It sits on the entity whose animator plays the
/// clips (the one that hears the clip events). The clip names the moment; the entity says what it
/// looks like, so one clip serves creatures whose effects and bones differ.
[SerializableComponent("animation_effects")]
[DisplayName("Animation Effects")]
[Category("Animation")]
[Scriptable]
[Description("Plays effect prefabs when this entity's clips pass their events, at a bone or at the entity, with no game code.")]
struct AnimationEffectsComponent : ISerializable, IComponentResources
{
	/// OWNED, created and freed by the manager.
	[Scriptable, Description("Each an effect a clip event plays.")]
	public List<AnimationEffect> Effects = null;

	public this() {}

	public void Serialize(ISerializer ar) mut
	{
		ar.Key("effects");
		SerializeList(ar, Effects);
	}

	public void ResolveResources(ResourceManager manager) mut
	{
		for (let effect in Effects)
			effect.Prefab.Bind(manager);
	}
}

/// Spawns the prefabs clip events play, through the scene's runtime spawn system, as the
/// animation subsystem hands it the frame's events. An effect that follows a bone spawns under a
/// pivot that follows it (a bone attachment), so its offset holds in the bone's space; the pivot
/// goes once what it holds has gone. One that stays spawns at the scene's root where the bone
/// stood. Simulation only: clips pass events only while the scene runs.
class AnimationEffectsComponentManager : ResourceBindingComponentManager<AnimationEffectsComponent>
{
	/// BORROWED: the scene outlives its systems.
	private Scene mScene = null;
	/// The pivots of the effects that follow a bone, while they hold one.
	private List<EntityHandle> mPivots = new .() ~ delete _;

	public override void OnSceneCreate(Scene scene)
	{
		mScene = scene;
	}

	public override bool IsSimulationOnly => true;

	protected override void OnComponentCreated(AnimationEffectsComponent* component, EntityHandle entity)
	{
		component.Effects = new List<AnimationEffect>();
	}

	protected override void OnComponentDestroyed(AnimationEffectsComponent* component, EntityHandle entity)
	{
		DeleteContainerAndItems!(component.Effects);
		component.Effects = null;
	}

	/// The pivots of the effects that follow a bone, while they hold one.
	public int PivotCount => mPivots.Count;

	/// Plays the effects these clip events name, each on the entity whose clip passed it.
	public void Play(List<ClipEventFired> events)
	{
		if (mScene == null)
			return;
		for (let fired in events)
		{
			// By index, finding the component again each time: a spawn may add to this pool.
			for (int i = 0; ; i++)
			{
				let component = Get(fired.Entity);
				if ((component == null) || (i >= component.Effects.Count))
					break;
				let effect = component.Effects[i];
				if (effect.Event == fired.Name)
					Spawn(fired.Entity, effect);
			}
		}
	}

	public override void OnUpdate(ScenePhase phase, float deltaTime)
	{
		if ((phase != .PostUpdate) || (mScene == null))
			return;
		// A pivot whose effect has gone (removed by its transient, or never spawned) goes too.
		for (int i = mPivots.Count - 1; i >= 0; i--)
		{
			let pivot = mPivots[i];
			if (mScene.IsValid(pivot) && mScene.IsValid(mScene.GetFirstChild(pivot)))
				continue;
			if (mScene.IsValid(pivot))
				mScene.DestroyEntity(pivot);
			mPivots.RemoveAt(i);
		}
	}

	private void Spawn(EntityHandle owner, AnimationEffect effect)
	{
		let spawner = mScene.GetSystem<PrefabSpawnSystem>();
		if ((spawner == null) || (effect.Prefab.Id == Guid.Empty))
			return;
		var at = mScene.ComposeWorldMatrix(owner);
		bool atBone = false;
		let bones = mScene.GetSystem<BoneAttachmentComponentManager>();
		if (!effect.Bone.IsEmpty)
		{
			atBone = (bones != null) && bones.TryGetBoneWorld(owner, effect.Bone, out at);
			if (!atBone)
			{
				at = mScene.ComposeWorldMatrix(owner);
				if (!effect.Warned)
				{
					effect.Warned = true;
					GlobalLog(.Warning, "Animation: effect for '{}' on '{}' plays at the entity: no bone '{}' posed",
						effect.Event, mScene.GetEntityName(owner), effect.Bone);
				}
			}
		}
		if (!effect.Follow)
		{
			let placed = Transform.FromMatrix(Float4x4.Translation(effect.Offset) * at);
			spawner.Spawn(effect.Prefab, placed.Position, placed.Rotation);
			return;
		}
		if (!atBone)
		{
			spawner.Spawn(effect.Prefab, effect.Offset, .Identity, owner);
			return;
		}
		// A pivot on the bone, standing there already: its attachment moves it from the next
		// update on.
		let pivot = mScene.CreateEntity(effect.Bone);
		mScene.SetParent(pivot, owner);
		mScene.SetLocalTransform(pivot, Transform.FromMatrix(at * Inverse(mScene.ComposeWorldMatrix(owner))));
		bones.Add(pivot).Bone.Set(effect.Bone);
		mPivots.Add(pivot);
		spawner.Spawn(effect.Prefab, effect.Offset, .Identity, pivot);
	}
}
