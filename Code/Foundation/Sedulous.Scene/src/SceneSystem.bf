using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Resource;

namespace Sedulous.Scene;

/// The base for a per scene system: the unit a scene owns, ticks per phase, and notifies
/// of entity lifecycle.
///
/// A component manager is the most common kind, but a system need not own components at
/// all: a spatial index, a physics world or an audio listener are plain systems.
///
/// BEHAVIOUR LIVES HERE, not on the components. That is what lets a component be plain
/// value data in a contiguous pool.
///
/// Scripts hold a system weakly (`scene.Physics` kept in a member): it goes with its scene, and
/// a handle kept past it does nothing.
abstract class SceneSystem : IScriptWeaklyHeld
{
	/// Where scripts' handles to this system resolve: taken the first time one names it.
	private ScriptWeakSlot mScriptSlot;

	public ~this()
	{
		mScriptSlot.Free();
	}

	public ScriptWeakRef TakeScriptWeak() => mScriptSlot.Take(this);

	/// The capability query. A system that IS a component manager returns itself, so the
	/// scene can drive component initialisation and lookup without asking what type it is.
	/// A plain system returns null.
	public virtual ComponentManagerBase AsComponentManager => null;

	/// The same query for a system that owns static level geometry; null for the rest.
	public virtual IStaticGeometrySource AsStaticGeometrySource => null;

	/// And for a system that answers rays against solid surfaces; null for the rest.
	public virtual ISceneRayQuery AsRayQuery => null;

	/// And for one that moves characters; null for the rest.
	public virtual ISceneCharacterMotion AsCharacterMotion => null;

	/// And for one with static content to make solid (IStaticColliderSource); null for the rest.
	public virtual IStaticColliderSource AsStaticColliderSource => null;

	/// And for one that measures entities (ISceneEntityBounds); null for the rest.
	public virtual ISceneEntityBounds AsEntityBounds => null;

	/// And for one that poses skinned meshes (ISkinningPaletteSource); null for the rest.
	public virtual ISkinningPaletteSource AsSkinningPaletteSource => null;

	/// And for one that answers rays against what it draws (ISceneSurfaceQuery); null for the
	/// rest.
	public virtual ISceneSurfaceQuery AsSurfaceQuery => null;

	/// And for one whose components play and end (IScenePlayback); null for the rest.
	public virtual IScenePlayback AsPlayback => null;

	/// And for a component manager with networked state of its own (IReplicatedStateSource);
	/// null for the rest.
	public virtual IReplicatedStateSource AsReplicatedStateSource => null;

	/// The scene this system was added to. BORROWED: the scene outlives its systems. Set
	/// by the scene before OnSceneCreate, so a system need not keep its own.
	public Scene Scene { get; private set; } = null;

	/// The scene's to call, when it adds the system; nothing else has a reason to.
	public void AttachScene(Scene scene)
	{
		Scene = scene;
	}

	// ---- lifecycle, driven by the scene ----

	public virtual void OnSceneCreate(Scene scene) {}
	public virtual void OnSceneStarted() {}
	public virtual void OnSceneStopped() {}
	public virtual void OnEntityDestroyed(EntityHandle entity) {}
	public virtual void OnEntityActiveChanged(EntityHandle entity, bool active) {}

	// ---- per frame ----

	/// Called for EACH phase this system takes part in, so a system switches on `phase`.
	/// The scene runs phases in ScenePhase order and, within a phase, systems in
	/// UpdateOrder.
	public virtual void OnUpdate(ScenePhase phase, float deltaTime) {}
	public virtual void OnFixedUpdate(float fixedDeltaTime) {}

	// ---- scene level settings ----

	/// A system with ONE per scene settings block, as opposed to per entity state, exposes
	/// it here: an editor inspects it when no entity is selected, and saving a scene
	/// persists it alongside. All four members go together or not at all.
	///
	/// SettingsType is the block's type, null when there is none; SettingsInstance is the
	/// live block, which a property edit writes straight into; SettingsId is its stable id
	/// on disk; SerializeSettings writes the fields, with the caller wrapping it in the
	/// versioned payload so a body can gate on the version.
	public virtual Type SettingsType => null;
	public virtual void* SettingsInstance => null;
	public virtual StringView SettingsId => default;

	/// The settings block's own data version. Bumping it REFUSES what was written under the
	/// old one rather than migrating it, unless SettingsMinReadDataVersion says otherwise.
	/// There is no reflected data version to read it off, so a system states it.
	public virtual uint32 SettingsDataVersion => 1;

	/// The oldest stored version the block's legacy reader still accepts, nought meaning the
	/// current one alone: set it alongside a bump when SerializeSettings branches on
	/// `ar.Version` for the layout before, as a component's MinReadDataVersion does.
	public virtual uint32 SettingsMinReadDataVersion => 0;

	public virtual void SerializeSettings(ISerializer ar) {}

	/// A settings block that can take its values from a shared asset (a render profile) says
	/// so, and answers which values are in effect and which asset gives them, so a tool edits
	/// what is in effect without naming the block's type.
	///
	/// SettingsProfileType is the profile's product type, null when the block has none;
	/// EffectiveSettingsInstance the values in effect, in SettingsType's layout; SettingsProfile
	/// the profile in use, nil for the block's own values. UseSettingsProfile takes the values
	/// from that profile (nil for the block's own) and CopySettingsProfileIntoScene makes the
	/// values in effect the block's own, in use.
	public virtual Type SettingsProfileType => null;
	public virtual void* EffectiveSettingsInstance => SettingsInstance;
	public virtual Guid SettingsProfile => .();
	public virtual void UseSettingsProfile(Guid profile) {}
	public virtual void CopySettingsProfileIntoScene() {}

	/// Binds every resource reference this system holds, settings blocks included: the
	/// post load resolve pass. A component manager overrides it for its pools, and a plain
	/// system with resource bearing settings overrides it too.
	public virtual void ResolveResources(ResourceManager manager) {}

	/// Adds the resource ids this system's data references to `outIds`: its settings block's
	/// Ref<T> fields (the block's own values and those in effect) and the profile it takes them
	/// from. What a resource manager asks before it releases anything, so a scene's resources stay
	/// loaded while the scene is. A component manager adds its components' too; a system holding
	/// a resource another way overrides it.
	public virtual void CollectResourceIds(HashSet<Guid> outIds)
	{
		let type = SettingsType;
		if (type == null)
			return;
		ReferenceIds.Collect(type, SettingsInstance, outIds);
		let effective = EffectiveSettingsInstance;
		if (effective != SettingsInstance)
			ReferenceIds.Collect(type, effective, outIds);
		let profile = SettingsProfile;
		if (profile != Guid.Empty)
			outIds.Add(profile);
	}

	/// Binds the references ONE entity's component of this system holds, for a subtree
	/// that arrived after the scene was resolved. A system with no per entity data does
	/// nothing.
	public virtual void ResolveEntityResources(EntityHandle entity, ResourceManager manager) {}

	/// The asset ids this system's data names WITHOUT binding them, appended to `outIds`: a
	/// script property holding an asset, which the script binds only if and when it uses it.
	/// Binding those in ResolveResources would load every one with the scene, so they are
	/// reported here instead, for what follows references without loading them (a pruned
	/// export's reach). A system that names nothing it does not bind adds nothing.
	public virtual void CollectUnboundReferences(List<Guid> outIds) {}

	/// Lower runs EARLIER within a phase.
	public virtual int32 UpdateOrder => 0;

	/// When true, the update hooks are skipped while the scene's simulation is paused, as
	/// in edit mode. A system with mixed work leaves this false and asks the scene instead.
	public virtual bool IsSimulationOnly => false;
}
