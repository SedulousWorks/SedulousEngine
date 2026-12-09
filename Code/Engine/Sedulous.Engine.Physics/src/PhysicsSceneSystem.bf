using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Heightfield;
using Sedulous.Physics;
using Sedulous.Physics.Resource;
using Sedulous.Resource;
using Sedulous.Profiler;
using Sedulous.Scene;

namespace Sedulous.Engine.Physics;

/// The per scene physics runtime.
///
/// It owns the scene's world, builds the bodies, joints and characters when the scene starts,
/// steps on the FIXED clock, and hands the render frame interpolated poses.
///
/// SIMULATION ONLY: an editor's edit mode runs nothing.
class PhysicsSceneSystem : SceneSystem, ISceneRayQuery, IPhysicsReleaser, ISharedCookedShapes
{
	/// BORROWED: the scene outlives its systems.
	private Scene mScene = null;
	private PhysicsSceneSettings mSettings = new .() ~ delete _;
	/// From the active backend (PhysicsScene.ActiveBackend).
	private IPhysicsWorld mWorld = null ~ delete (Object)_;
	/// The backend the world came from, and what it supports: what it lacks is said and left out
	/// (PhysicsUnsupported), never half made.
	private String mBackendId = new .() ~ delete _;
	private PhysicsFeatures mFeatures = .();
	private List<ContactEvent> mEvents = new .() ~ delete _;

	/// Sample buffers held alive across ONE body build, because the backend copies them when
	/// the body is created rather than when the shape is described.
	private BodyBuffers mBodyBuffers = new .() ~ delete _;

	/// The static collider sources not ready at the last ask, asked again each step. BORROWED:
	/// they are the scene's systems.
	private List<IStaticColliderSource> mPendingCapsuleSources = new .() ~ delete _;
	/// How long they have been waited for, in seconds, and whether that was said.
	private float mCapsuleWait = 0.0f;
	private bool mWarnedCapsules = false;

	/// What removed components held (their entities destroyed, or the components taken off),
	/// dropped at the next reconcile.
	private List<BodyId> mReleasedBodies = new .() ~ delete _;
	private List<CharacterId> mReleasedCharacters = new .() ~ delete _;
	private List<JointId> mReleasedJoints = new .() ~ delete _;

	/// One world shape per collision shape resource, which every collider naming it uses. An
	/// entry keeps the resource's handle (a retained weak reference, which also keeps the resource
	/// loaded) beside the product it was made from, so a reloaded product is a new entry; one no
	/// body or collider in the scene names any more, or whose product was replaced, is let go at
	/// the next reconcile.
	private class SharedShape
	{
		public Object Product;
		public WeakRef<ResourceHandle> Handle;
		public ShapeHandle Shape;
	}
	private List<SharedShape> mSharedShapes = new .() ~ DeleteContainerAndItems!(_);

	public ~this()
	{
		// The entries' retained handles are given back; the world goes after with its shapes.
		ReleaseSharedShapes(true);
	}

	public override bool IsSimulationOnly => true;

	// ISharedCookedShapes.
	public ShapeHandle ShapeFor(CollisionShape shape, ResourceHandle handle)
	{
		if ((shape == null) || (handle == null) || (mWorld == null))
			return .();
		for (let entry in mSharedShapes)
		{
			if ((entry.Product === shape) && (entry.Handle.Get === handle))
				return entry.Shape;
		}
		var data = ShapeDesc();
		data.Kind = .Cooked;
		data.Geometry = shape.Geometry.View;
		data.Cache = shape.CacheFor(mWorld.BackendId);
		let id = mWorld.CreateShape(data);
		if (!id.IsValid)
			return .();
		let entry = new SharedShape();
		entry.Product = shape;
		entry.Handle = .(handle);
		entry.Handle.Retain();
		entry.Shape = id;
		mSharedShapes.Add(entry);
		return id;
	}

	/// The world shapes shared now, one per collision shape resource in use.
	public int SharedShapeCount => mSharedShapes.Count;

	/// Lets go of shared shapes whose resource no body or collider in the scene names any more
	/// (taken off, or pointed elsewhere) or whose product was replaced by a reload: the bodies made
	/// with them keep theirs. With `all`, every one (the world is going).
	private void ReleaseSharedShapes(bool all)
	{
		if (mSharedShapes.IsEmpty)
			return;
		let named = scope HashSet<ResourceHandle>();
		if (!all && (mScene != null))
		{
			if (let bodies = mScene.GetSystem<RigidBodyComponentManager>())
			{
				bodies.ForEach(scope [&] (component, entity) =>
					{
						if ((component.Shape == .Cooked) && (component.CollisionShape.Handle != null))
							named.Add(component.CollisionShape.Handle);
					});
			}
			if (let colliders = mScene.GetSystem<ColliderComponentManager>())
			{
				colliders.ForEach(scope [&] (component, entity) =>
					{
						if ((component.Shape == .Cooked) && (component.CollisionShape.Handle != null))
							named.Add(component.CollisionShape.Handle);
					});
			}
		}
		for (int i = mSharedShapes.Count - 1; i >= 0; i--)
		{
			let entry = mSharedShapes[i];
			let handle = entry.Handle.Get;
			if (!all && (handle != null) && (handle.Product === entry.Product) && named.Contains(handle))
				continue;
			if (mWorld != null)
				mWorld.DestroyShape(entry.Shape);
			entry.Handle.Forget();
			delete entry;
			mSharedShapes.RemoveAt(i);
		}
	}

	// IPhysicsReleaser: what a removed component held, queued for the next reconcile rather than
	// dropped now, because a joint still holding a released body has to go first.
	public void ReleaseBody(BodyId body) => mReleasedBodies.Add(body);
	public void ReleaseCharacter(CharacterId character) => mReleasedCharacters.Add(character);
	public void ReleaseJoint(JointId joint) => mReleasedJoints.Add(joint);

	public override void OnSceneCreate(Scene scene)
	{
		mScene = scene;
	}

	public override Type SettingsType => typeof(PhysicsSceneSettings);
	public override void* SettingsInstance => Internal.UnsafeCastToPtr(mSettings);
	public override StringView SettingsId => "physics";
	/// 2: the world's budgets.
	public override uint32 SettingsDataVersion => 2;
	public override uint32 SettingsMinReadDataVersion => 1;

	public override void SerializeSettings(ISerializer ar)
	{
		mSettings.Serialize(ar);
	}

	public PhysicsSceneSettings Settings => mSettings;
	public IPhysicsWorld World => mWorld;
	public Scene OwningScene => mScene;
	public Span<ContactEvent> Events => .(mEvents.Ptr, mEvents.Count);

	/// Launches a body, QUEUEING the impulse when the body does not exist yet.
	///
	/// Spawning a thing and throwing it in the same frame is the case: the world exists but
	/// this body is not assembled until the next step, and applying the impulse straight to a
	/// missing body would drop it silently and leave the thing to fall. The queue is flushed
	/// once, where the body is created.
	///
	/// It lives here rather than on a script facade, because it is the world that makes it
	/// possible and a facade would only forward.
	// ---- scene queries --------------------------------------------------------------------
	//
	// They live where the world does, and they are the script surface for asking the scene
	// about space: what is at a point, what a ray meets, how heavy the world is. Every one
	// answers something explicit rather than mutating state to read back.

	public void SetGravity(Float3 gravity)
	{
		if (mWorld != null)
			mWorld.SetGravity(gravity);
	}

	public Float3 Gravity => (mWorld != null) ? mWorld.Gravity : .(0, 0, 0);

	public int BodyCount => (mWorld != null) ? mWorld.BodyCount : 0;

	/// A ray against this scene's world, answering the CLOSEST hit. Direction must be unit
	/// length: Distance scales by its magnitude otherwise. A ray that starts inside a body (a
	/// character's own capsule) passes out of it; `ignore`'s bodies are passed over.
	public PhysicsHit RayCast(Float3 from, Float3 direction, float maxDistance,
		uint32 groupMask = 0xFFFFFFFF, EntityHandle ignore = .Invalid)
	{
		var result = PhysicsHit();
		if (mWorld == null)
			return result;
		if (mWorld.RayCast(from, direction, maxDistance, let hit, groupMask, false, IgnoredWord(ignore)))
			FillHit(ref result, hit, maxDistance);
		return result;
	}

	/// The user word of `entity`'s bodies, to pass them over in a query; none for an unassigned one.
	private static uint64? IgnoredWord(EntityHandle entity)
	{
		if (!entity.IsAssigned)
			return null;
		return PhysicsEntityPacking.PackEntity(entity);
	}

	/// Rays against the world's solid bodies for systems that do not depend on physics (foot
	/// IK finds the ground under a foot): triggers are skipped, a checkpoint is not a floor.
	public override ISceneRayQuery AsRayQuery => this;

	public bool CastRay(Float3 origin, Float3 direction, float maxDistance, uint32 groupMask, out SceneRayHit outHit)
	{
		outHit = .();
		if (mWorld == null)
			return false;
		if (!mWorld.RayCast(origin, direction, maxDistance, let hit, groupMask, true))
			return false;
		outHit.Distance = hit.Fraction * maxDistance;
		outHit.Position = hit.Position;
		outHit.Normal = hit.Normal;
		return true;
	}

	/// A swept SPHERE from `from` along `direction`, answering the closest hit. Like RayCast
	/// with a volume: the ray that slips through a gap a fat projectile cannot.
	public PhysicsHit SphereCast(Float3 from, Float3 direction, float maxDistance, float radius,
		uint32 groupMask = 0xFFFFFFFF, EntityHandle ignore = .Invalid)
	{
		var result = PhysicsHit();
		if (mWorld == null)
			return result;
		var shape = QueryShape();
		shape.Kind = .Sphere;
		shape.Radius = radius;
		if (mWorld.ShapeCast(shape, from, .Identity, direction, maxDistance, let hit, groupMask, IgnoredWord(ignore)))
			FillHit(ref result, hit, maxDistance);
		return result;
	}

	/// The body NEAREST `center` whose shape overlaps a sphere of `radius` there, or Hit false.
	///
	/// One handle rather than a list, because "act on the closest thing in range" is what a
	/// script asks far more often than "act on all of them", and the group mask does the
	/// category filtering. Nearest is by body ORIGIN, and Position is that origin; an overlap
	/// has no contact surface, so Normal is zero.
	public PhysicsHit NearestOverlap(Float3 center, float radius, uint32 groupMask = 0xFFFFFFFF)
	{
		var result = PhysicsHit();
		if (mWorld == null)
			return result;

		var shape = QueryShape();
		shape.Kind = .Sphere;
		shape.Radius = radius;
		let bodies = scope List<BodyId>();
		mWorld.ShapeOverlap(shape, center, .Identity, bodies, groupMask);

		var bestSq = float.MaxValue;
		for (let body in bodies)
		{
			mWorld.GetBodyTransform(body, let position, ?);
			let d = position - center;
			let dSq = Dot(d, d);
			if (dSq < bestSq)
			{
				bestSq = dSq;
				result.Hit = true;
				result.Entity = PhysicsEntityPacking.UnpackEntity(mWorld.UserData(body));
				result.Position = position;
			}
		}
		if (result.Hit)
		{
			result.Distance = Sqrt(bestSq);
			result.Material = MaterialOf(result.Entity);
		}
		return result;
	}

	/// Every entity whose body overlaps a sphere of `radius` at `center`, filtered to the
	/// group mask. Bodies carrying no live entity are left out rather than answered as Invalid.
	public void OverlapSphere(Float3 center, float radius, List<EntityHandle> outEntities,
		uint32 groupMask = 0xFFFFFFFF)
	{
		outEntities.Clear();
		if ((mWorld == null) || (mScene == null))
			return;

		var shape = QueryShape();
		shape.Kind = .Sphere;
		shape.Radius = radius;
		let bodies = scope List<BodyId>();
		mWorld.ShapeOverlap(shape, center, .Identity, bodies, groupMask);
		for (let body in bodies)
		{
			let entity = PhysicsEntityPacking.UnpackEntity(mWorld.UserData(body));
			if (mScene.IsValid(entity))
				outEntities.Add(entity);
		}
	}

	private void FillHit(ref PhysicsHit result, RayHit hit, float maxDistance)
	{
		result.Hit = true;
		result.Entity = PhysicsEntityPacking.UnpackEntity(hit.UserData);
		result.Distance = hit.Fraction * maxDistance;
		result.Position = hit.Position;
		result.Normal = hit.Normal;
		result.Surface = (int32)hit.Surface;
		result.Material = MaterialOf(result.Entity);
	}

	/// The physical material an entity's rigid body names, or nil without one.
	private Guid MaterialOf(EntityHandle entity)
	{
		let bodies = (mScene != null) ? mScene.GetSystem<RigidBodyComponentManager>() : null;
		let component = (bodies != null) ? bodies.Get(entity) : null;
		return (component != null) ? component.Material.Id : Guid();
	}

	public void ApplyImpulse(EntityHandle entity, Float3 impulse)
	{
		let bodies = (mScene != null) ? mScene.GetSystem<RigidBodyComponentManager>() : null;
		let component = (bodies != null) ? bodies.Edit(entity) : null;
		if (component == null)
			return;

		if ((mWorld != null) && component.Body.IsValid)
		{
			mWorld.AddImpulse(component.Body, impulse);
			return;
		}

		component.PendingImpulse += impulse;
	}

	/// Sets the entity's body moving at `velocity` (m/s) now: a launch, a dash, a hard stop. A
	/// body not built yet (spawned this frame) takes it when it is, as an impulse does.
	public void SetVelocity(EntityHandle entity, Float3 velocity)
	{
		let component = BodyOf(entity);
		if (component == null)
			return;
		if ((mWorld != null) && component.Body.IsValid)
		{
			mWorld.SetLinearVelocity(component.Body, velocity);
			return;
		}
		component.PendingVelocity = velocity;
		component.HasPendingVelocity = true;
	}

	/// The body's velocity in m/s; zero without a built body.
	public Float3 Velocity(EntityHandle entity)
	{
		let component = BodyOf(entity);
		return ((component != null) && (mWorld != null) && component.Body.IsValid)
			? mWorld.LinearVelocity(component.Body) : .(0, 0, 0);
	}

	/// Holds a steady force (newtons) on the entity's dynamic body, every physics step until it
	/// is set again (zero lets go): thrust, wind, a tractor beam. Holding it is what makes it
	/// right at any frame rate; a per frame push would land on whichever step came next, or none.
	public void SetForce(EntityHandle entity, Float3 force)
	{
		if (let component = BodyOf(entity))
			component.HeldForce = force;
	}

	private RigidBodyComponent* BodyOf(EntityHandle entity)
	{
		let bodies = (mScene != null) ? mScene.GetSystem<RigidBodyComponentManager>() : null;
		return (bodies != null) ? bodies.Edit(entity) : null;
	}

	// ---- the play lifecycle ----

	public override void OnSceneStarted()
	{
		// The world matrices are current before this fires, so the bodies build from the
		// AUTHORED layout rather than from identity matrices no update has touched yet.
		let settings = scope PhysicsWorldSettings();
		settings.Gravity = mSettings.Gravity;
		settings.MaxBodies = Math.Max(mSettings.MaxBodies, (uint32)1);
		settings.MaxBodyPairs = Math.Max(mSettings.MaxBodyPairs, (uint32)1);
		settings.MaxContactConstraints = Math.Max(mSettings.MaxContactConstraints, (uint32)1);

		let rows = Math.Min(mSettings.GroupCollides.Count, PhysicsWorldSettings.CollisionGroupCount);
		for (int i < rows)
			settings.GroupCollides[i] = mSettings.GroupCollides[i];

		let backend = PhysicsScene.ActiveBackend();
		if (backend == null)
		{
			GlobalLog(.Error, "Physics: no physics backend is registered: the scene runs without physics");
			return;
		}
		mWorld = backend.CreateWorld(settings);
		mBackendId.Set(backend.Id);
		mFeatures = backend.Features;
		if (mWorld == null)
		{
			GlobalLog(.Error, "Physics: the '{}' physics backend made no world: the scene runs without physics", backend.Id);
			return;
		}
		// A component removed while the world runs gives back what it held.
		SetReleasers(this);

		BuildBodies();
		BuildStaticCapsules();
		BuildJoints();
		BuildCharacters();
	}

	public override void OnSceneStopped()
	{
		// What the world held goes with it.
		SetReleasers(null);
		mReleasedBodies.Clear();
		mReleasedCharacters.Clear();
		mReleasedJoints.Clear();

		if (mScene != null)
		{
			if (let bodies = mScene.GetSystem<RigidBodyComponentManager>())
			{
				bodies.ForEachEdit(scope (component, entity) =>
					{
						component.Body = .();
						component.SimActive = false;
						// The queue belongs to the RUN: an impulse queued in the last frame
						// before a stop must not fire as an unexplained kick at the next play.
						component.PendingImpulse = .(0, 0, 0);
						component.HasPendingVelocity = false;
						component.HeldForce = .(0, 0, 0);
					});
			}

			if (let joints = mScene.GetSystem<JointComponentManager>())
			{
				joints.ForEachEdit(scope (component, entity) =>
					{
						component.Joint = .();
						component.SimActive = false;
					});
			}

			if (let characters = mScene.GetSystem<CharacterComponentManager>())
			{
				characters.ForEachEdit(scope (component, entity) =>
					{
						component.Character = .();
						component.SimActive = false;
					});
			}
		}

		mEvents.Clear();
		// The capsule bodies drop with the world.
		mPendingCapsuleSources.Clear();
		mCapsuleWait = 0.0f;
		mWarnedCapsules = false;
		ReleaseSharedShapes(true); // the world's shapes go with it
		delete (Object)mWorld;
		mWorld = null;
	}

	// ---- the fixed step ----

	public override void OnFixedUpdate(float fixedDeltaTime)
	{
		if (mWorld == null)
			return;

		// A source still resolving at the start is solid once it is ready.
		RetryStaticCapsules(fixedDeltaTime);

		let bodies = mScene.GetSystem<RigidBodyComponentManager>();
		if (bodies == null)
			return;

		using (ProfileScope("Physics.Step"))
		{
			// The active edges settle BEFORE this step simulates, so a body that just went
			// away does not take one more step first.
			ReconcileActiveState();

			// A dynamic body whose entity was moved by someone else since the last write (a
			// script, the editor's gizmo) is moved there: a teleport, its velocity kept.
			bodies.ForEachEdit(scope (component, entity) =>
				{
					if (!component.Body.IsValid || (component.EffectiveMotion != .Dynamic))
						return;
					if (!Decompose(mScene.GetWorldMatrix(entity), let position, let rotation, ?))
						return;
					let moved = position - component.WrittenPosition;
					let turn = Math.Abs(Dot(rotation, component.WrittenRotation)); // 1: the same rotation
					if ((Dot(moved, moved) <= 1e-6f) && (turn >= 0.99999f))
						return;
					mWorld.SetBodyTransform(component.Body, position, rotation);
					component.PrevPosition = position;
					component.CurrPosition = position;
					component.WrittenPosition = position;
					component.PrevRotation = rotation;
					component.CurrRotation = rotation;
					component.WrittenRotation = rotation;
				});

			// A KINEMATIC body follows the scene, moved by velocity toward this step's target
			// rather than teleported, so what it pushes is pushed rather than penetrated.
			bodies.ForEach(scope (component, entity) =>
				{
					if (!component.Body.IsValid || (component.EffectiveMotion != .Kinematic))
						return;

					if (Decompose(mScene.GetWorldMatrix(entity), let position,
						let rotation, ?))
						mWorld.MoveKinematic(component.Body, position, rotation, fixedDeltaTime);
				});

			// Held forces (SetForce): the world clears a force after each step, so a force a
			// script holds is added again before every step it should act in.
			bodies.ForEach(scope (component, entity) =>
				{
					if (component.Body.IsValid && (component.EffectiveMotion == .Dynamic)
						&& ((component.HeldForce.X != 0.0f) || (component.HeldForce.Y != 0.0f) || (component.HeldForce.Z != 0.0f)))
						mWorld.AddForce(component.Body, component.HeldForce);
				});

			// The motor fields are LIVE, so an inspector edit or a gameplay change applies on
			// the next step rather than at the next rebuild.
			if (let joints = mScene.GetSystem<JointComponentManager>())
			{
				joints.ForEach(scope (component, entity) =>
					{
						if (component.Joint.IsValid)
							mWorld.SetJointMotor(component.Joint, component.MotorEnabled,
								component.MotorTargetVelocity);
					});
			}

			mWorld.Step(fixedDeltaTime, (mSettings.CollisionSteps < 1) ? 1
				: mSettings.CollisionSteps);

			mEvents.Clear();
			mWorld.DrainContacts(mEvents);
			// Posted here, at the tick. The list clears every substep, so a frame with several
			// substeps would lose all but the last if it were read once a frame. A safe top level,
			// not nested in any script call: the sinks only queue.
			PostContacts();

			StepCharacters(fixedDeltaTime);

			// The dynamic poses into the double buffer, which is what the interpolation reads.
			bodies.ForEachEdit(scope (component, entity) =>
				{
					if (!component.Body.IsValid || (component.EffectiveMotion != .Dynamic))
						return;

					component.PrevPosition = component.CurrPosition;
					component.PrevRotation = component.CurrRotation;
					mWorld.GetBodyTransform(component.Body, out component.CurrPosition,
						out component.CurrRotation);
				});
		}
	}

	/// The standard recipe: grounded is a planar move plus a one shot jump, and airborne keeps
	/// the fall gravity has integrated while still steering horizontally.
	private void StepCharacters(float fixedDeltaTime)
	{
		let characters = mScene.GetSystem<CharacterComponentManager>();
		if (characters == null)
			return;

		let gravity = mWorld.Gravity;
		characters.ForEachEdit(scope (component, entity) =>
			{
				if (!component.Character.IsValid)
					return;

				// A teleport snaps the character, drops its momentum and SKIPS this step's
				// integration so the snap is exact. The interpolation snaps with it, both ends
				// of the buffer being the destination, and the ground re-evaluates next step.
				if (component.TeleportPending)
				{
					mWorld.SetCharacterPosition(component.Character, component.TeleportTo);
					mWorld.SetCharacterVelocity(component.Character, .(0, 0, 0));
					component.MoveVelocity = .(0, 0, 0);
					component.DriveVelocity = .(0, 0, 0);
					component.Velocity = .(0, 0, 0);
					component.GroundNormal = .(0, 1, 0);
					component.JumpSpeed = 0.0f;
					component.LaunchPending = false;
					component.PrevPosition = component.TeleportTo;
					component.CurrPosition = component.TeleportTo;
					component.Ground = .InAir;
					component.TeleportPending = false;
					return;
				}

				let current = mWorld.CharacterVelocity(component.Character);
				var velocity = Float3(component.MoveVelocity.X, 0.0f, component.MoveVelocity.Z);

				if (component.Driving)
				{
					// The script's velocity as it is: it integrates gravity itself.
					velocity = component.DriveVelocity;
					component.LaunchPending = false;
					component.JumpSpeed = 0.0f;
				}
				else if (component.LaunchPending)
				{
					// A launch sets the vertical speed wherever the character is.
					velocity.Y = component.LaunchSpeed;
					component.LaunchPending = false;
					component.JumpSpeed = 0.0f;
				}
				else if (component.Ground == .OnGround)
				{
					if (component.JumpSpeed > 0.0f)
					{
						velocity.Y = component.JumpSpeed;
						component.JumpSpeed = 0.0f;
					}
				}
				else
				{
					velocity.Y = current.Y + gravity.Y * fixedDeltaTime;
				}

				// The push force is live as well.
				mWorld.SetCharacterStrength(component.Character, component.MaxStrength);
				mWorld.SetCharacterVelocity(component.Character, velocity);
				mWorld.UpdateCharacter(component.Character, fixedDeltaTime);

				component.Ground = mWorld.GetCharacterGround(component.Character);
				component.PrevPosition = component.CurrPosition;
				component.CurrPosition = mWorld.CharacterPosition(component.Character);
				component.GroundNormal = mWorld.CharacterGroundNormal(component.Character);
				component.Velocity = (component.CurrPosition - component.PrevPosition) * (1.0f / fixedDeltaTime);
			});
	}

	/// The render frame's interpolation, driven by the subsystem with the scene's own alpha.
	///
	/// It writes WORLD poses converted back to local against the current parent, because the
	/// scene stores local transforms and physics works in world.
	public void ApplyInterpolation(float alpha)
	{
		if ((mWorld == null) || (mScene == null) || !mScene.SimulationEnabled)
			return;

		let bodies = mScene.GetSystem<RigidBodyComponentManager>();
		if (bodies == null)
			return;

		bodies.ForEachEdit(scope (component, entity) =>
			{
				if (!component.Body.IsValid || (component.EffectiveMotion != .Dynamic))
					return;

				let position = Lerp(component.PrevPosition, component.CurrPosition, alpha);
				let rotation = Slerp(component.PrevRotation, component.CurrRotation,
					alpha);
				// What the entity holds now: the teleport check's base.
				component.WrittenPosition = position;
				component.WrittenRotation = rotation;
				WriteWorldPose(entity, position, rotation, true);
			});

		if (let characters = mScene.GetSystem<CharacterComponentManager>())
		{
			characters.ForEach(scope (component, entity) =>
				{
					if (!component.Character.IsValid)
						return;

					let position = Lerp(component.PrevPosition, component.CurrPosition, alpha);
					// The ROTATION stays the scene's: which way a character faces is gameplay.
					WriteWorldPose(entity, position, mScene.GetLocalTransform(entity).Rotation,
						false);
				});
		}
	}

	/// Writes a world pose back as a local one against the current parent. The SCALE is left
	/// as authored: physics never scales a body, so taking it from here would quietly reset it.
	private void WriteWorldPose(EntityHandle entity, Float3 position, Quaternion rotation,
		bool writeRotation)
	{
		var local = mScene.GetLocalTransform(entity);
		let parent = mScene.GetParent(entity);

		if (parent.IsAssigned)
		{
			let world = Transform(position, rotation, .(1, 1, 1)).ToMatrix();
			let parentInverse = Inverse(mScene.GetWorldMatrix(parent));
			if (Decompose(world * parentInverse, let localPosition,
				let localRotation, ?))
			{
				local.Position = localPosition;
				if (writeRotation)
					local.Rotation = localRotation;
			}
		}
		else
		{
			local.Position = position;
			if (writeRotation)
				local.Rotation = rotation;
		}

		mScene.SetLocalTransform(entity, local);
	}

	// ---- building ----

	private void BuildBodies()
	{
		let bodies = mScene.GetSystem<RigidBodyComponentManager>();
		if (bodies == null)
			return;

		bodies.ForEachEdit(scope (component, entity) =>
			{
				// An effectively inactive entity enters the world with NO body: the reconcile
				// creates one on the activation edge, so a scene that starts with the entity
				// inactive never simulates it at all.
				if (!mScene.IsEffectivelyActive(entity))
				{
					component.SimActive = false;
					return;
				}

				component.SimActive = true;
				CreateBodyForEntity(component, entity);
			});
	}

	/// Static content without an entity per piece (a forest's trunks): every system that is an
	/// IStaticColliderSource gives its capsules, one static body each in its group, owned by no
	/// entity. A source not ready yet is asked again each step.
	private void BuildStaticCapsules()
	{
		for (let system in mScene.Systems)
		{
			if (let source = system.AsStaticColliderSource)
				CollectCapsules(source);
		}
	}

	private void CollectCapsules(IStaticColliderSource source)
	{
		let capsules = scope List<StaticCapsule>();
		if (!source.CollectStaticCapsules(mScene, capsules))
		{
			mPendingCapsuleSources.Add(source);
			return;
		}
		for (let capsule in capsules)
			CreateCapsuleBody(capsule);
	}

	private void RetryStaticCapsules(float fixedDeltaTime)
	{
		if (mPendingCapsuleSources.IsEmpty)
			return;
		let pending = scope List<IStaticColliderSource>();
		pending.AddRange(mPendingCapsuleSources);
		mPendingCapsuleSources.Clear();
		for (let source in pending)
			CollectCapsules(source);

		mCapsuleWait += fixedDeltaTime;
		if (!mPendingCapsuleSources.IsEmpty && (mCapsuleWait > 5.0f) && !mWarnedCapsules)
		{
			mWarnedCapsules = true;
			GlobalLog(.Warning,
				"Physics: {} static collider source(s) still not ready after 5 s: their content is not solid until it is",
				mPendingCapsuleSources.Count);
		}
	}

	/// An upright capsule from its foot up its height (the whole capsule; the cylinder between
	/// the caps is height - 2 radius, at least 0: a short one is a sphere sitting on the foot).
	/// It carries no entity, so a query that finds it reports none.
	private void CreateCapsuleBody(StaticCapsule capsule)
	{
		if (capsule.Radius <= 0.0f)
			return;
		let desc = scope BodyDesc();
		desc.Motion = .Static;
		desc.Layer = .Static;
		desc.Group = capsule.Group;
		// The invalid handle says "none" outright. Nought would unpack as (0, 0), which no live
		// entity holds only because a slot's generation is bumped before its first use.
		desc.UserData = PhysicsEntityPacking.PackEntity(.Invalid);
		let cylinder = Max(capsule.Height - 2.0f * capsule.Radius, 0.0f);
		var shape = ShapeDesc();
		shape.Kind = (cylinder > 0.0f) ? .Capsule : .Sphere;
		shape.Radius = capsule.Radius;
		shape.HalfHeight = cylinder * 0.5f;
		desc.Shapes.Add(shape);
		desc.Position = capsule.Foot + Float3(0.0f, capsule.Radius + cylinder * 0.5f, 0.0f);
		mWorld.CreateBody(desc);
	}

	/// The entity's world scale, the body built at.
	private Float3 WorldScale(EntityHandle entity)
	{
		if (Decompose(mScene.GetWorldMatrix(entity), ?, ?, let scale))
			return scale;
		return .(1, 1, 1);
	}

	/// Whether the entity's scale moved off the one the body was built at. Compared with a
	/// tolerance: a decomposed matrix's scale wavers in its last bits from frame to frame (1.0,
	/// then 0.9999999), and a body rebuilt for that lost its joints, made again at the body's pose
	/// then, so a hinged flag slid down its pole a little each time.
	private bool Rescaled(RigidBodyComponent* component, EntityHandle entity)
	{
		let scale = WorldScale(entity);
		let built = component.BuiltScale;
		return Moved(scale.X, built.X) || Moved(scale.Y, built.Y) || Moved(scale.Z, built.Z);
	}

	private static bool Moved(float now, float built)
	{
		return Math.Abs(now - built) > 1e-4f * Math.Max(Math.Abs(built), 1.0f);
	}

	/// What a body is built from besides its entity's scale: its authored fields and resources.
	private static uint64 BuiltSignature(RigidBodyComponent* component)
	{
		var hash = 1469598103934665603UL;
		Mix(ref hash, component.Motion);
		Mix(ref hash, component.Layer);
		Mix(ref hash, component.Shape);
		Mix(ref hash, component.HalfExtents);
		Mix(ref hash, component.Radius);
		Mix(ref hash, component.HalfHeight);
		Mix(ref hash, component.PlaneHalfExtent);
		Mix(ref hash, component.Friction);
		Mix(ref hash, component.Restitution);
		Mix(ref hash, component.LinearDamping);
		Mix(ref hash, component.AngularDamping);
		Mix(ref hash, component.IsTrigger);
		Mix(ref hash, component.ContinuousCollision);
		Mix(ref hash, component.Mass);
		Mix(ref hash, component.CollisionGroup);
		Mix(ref hash, Internal.UnsafeCastToPtr(component.CollisionShape.Get));
		Mix(ref hash, Internal.UnsafeCastToPtr(component.Heightfield.Get));
		Mix(ref hash, Internal.UnsafeCastToPtr(component.Material.Get));
		return hash;
	}

	/// Folds a value's bytes into an FNV-1a hash.
	private static void Mix<T>(ref uint64 hash, T value)
	{
		var value;
		let bytes = (uint8*)&value;
		for (int i < sizeof(T))
			hash = (hash ^ bytes[i]) * 1099511628211UL;
	}

	/// One entity's body, shared by the scene's start and the activation edge.
	///
	/// It reads the entity's CURRENT world transform, so a body rebuilt on reactivation starts
	/// where the entity is NOW and with no velocity.
	private void CreateBodyForEntity(RigidBodyComponent* component, EntityHandle entity)
	{
		// The sample buffers live until the body is created, which is where the backend
		// copies them.
		mBodyBuffers.Clear();
		let unsupported = PhysicsUnsupported.RigidBody(mBackendId, mFeatures, component, .. scope .());
		if (!unsupported.IsEmpty)
		{
			GlobalLog(.Warning, "Physics: '{}': {}", mScene.GetEntityName(entity), unsupported);
			if (PhysicsUnsupported.LacksShape(mFeatures, component.Shape))
				return; // its own shape is one the backend lacks
		}
		let desc = scope BodyDesc();
		if (!PhysicsBodies.Describe(mScene, component, entity, desc, mBodyBuffers, this, &mFeatures))
			return;
		if (!mFeatures.ContinuousCollision)
			desc.ContinuousCollision = false;
		let position = desc.Position;
		let rotation = desc.Rotation;

		component.Body = mWorld.CreateBody(desc);
		component.EffectiveMotion = mWorld.MotionOf(component.Body); // static for a moving body over a static only shape
		component.PrevPosition = position;
		component.CurrPosition = position;
		component.WrittenPosition = position;
		component.PrevRotation = rotation;
		component.CurrRotation = rotation;
		component.WrittenRotation = rotation;
		component.BuiltSignature = BuiltSignature(component);
		component.BuiltScale = WorldScale(entity);

		if (!component.Body.IsValid)
		{
			GlobalLog(.Warning, "Physics: the body for '{}' could not be created",
				mScene.GetEntityName(entity));
			return;
		}

		// Flush an impulse queued BEFORE the body existed, which is what spawning a thing and
		// launching it in the same frame produces.
		if ((component.PendingImpulse.X != 0.0f) || (component.PendingImpulse.Y != 0.0f)
			|| (component.PendingImpulse.Z != 0.0f))
		{
			mWorld.AddImpulse(component.Body, component.PendingImpulse);
			component.PendingImpulse = .(0, 0, 0);
		}
		if (component.HasPendingVelocity)
		{
			mWorld.SetLinearVelocity(component.Body, component.PendingVelocity);
			component.HasPendingVelocity = false;
		}
	}

	private void BuildCharacters()
	{
		let characters = mScene.GetSystem<CharacterComponentManager>();
		if (characters == null)
			return;

		characters.ForEachEdit(scope (component, entity) =>
			{
				if (!mScene.IsEffectivelyActive(entity))
				{
					// Built on the activation edge instead.
					component.SimActive = false;
					return;
				}

				component.SimActive = true;
				CreateCharacterForEntity(component, entity);
			});
	}

	/// A rebuilt character starts at the CURRENT pose with no momentum, which is the same
	/// toggle behaviour a body has.
	private void CreateCharacterForEntity(CharacterComponent* component, EntityHandle entity)
	{
		let unsupported = PhysicsUnsupported.Character(mBackendId, mFeatures, .. scope .());
		if (!unsupported.IsEmpty)
		{
			GlobalLog(.Warning, "Physics: '{}': {}", mScene.GetEntityName(entity), unsupported);
			return;
		}
		if (!Decompose(mScene.GetWorldMatrix(entity), let position, ?, ?))
			return;

		var desc = CharacterDesc();
		desc.CapsuleRadius = component.Radius;
		desc.CapsuleHalfHeight = component.HalfHeight;
		desc.MaxSlopeDegrees = component.MaxSlopeDegrees;
		desc.Mass = component.Mass;
		desc.MaxStrength = component.MaxStrength;
		desc.StepUp = component.StepUp;
		desc.StepDown = component.StepDown;
		desc.Position = position;
		desc.UserData = PhysicsEntityPacking.PackEntity(entity);

		component.Character = mWorld.CreateCharacter(desc);
		component.Ground = .InAir;
		component.PrevPosition = position;
		component.CurrPosition = position;
		component.MoveVelocity = .(0, 0, 0);
		component.JumpSpeed = 0.0f;
		component.LaunchPending = false;
		component.TeleportPending = false;
	}

	/// AFTER the bodies: a joint references bodies that already exist.
	private void BuildJoints()
	{
		let joints = mScene.GetSystem<JointComponentManager>();
		if ((joints == null) || (mScene.GetSystem<RigidBodyComponentManager>() == null))
			return;

		joints.ForEachEdit(scope (component, entity) =>
			{
				if (!mScene.IsEffectivelyActive(entity))
				{
					component.SimActive = false;
					return;
				}

				component.SimActive = true;
				CreateJointForEntity(component, entity, true);
			});
	}

	/// One entity's joint.
	///
	/// `logFailures` is on for the scene's start only. The reconcile retries SILENTLY, because
	/// a missing endpoint there usually means the target is inactive right now, which is a
	/// state rather than a mistake.
	private void CreateJointForEntity(JointComponent* component, EntityHandle entity,
		bool logFailures)
	{
		let unsupported = PhysicsUnsupported.Joint(mBackendId, mFeatures, component, .. scope .());
		if (!unsupported.IsEmpty)
		{
			if (logFailures)
				GlobalLog(.Warning, "Physics: '{}': {}", mScene.GetEntityName(entity), unsupported);
			return;
		}

		let bodies = mScene.GetSystem<RigidBodyComponentManager>();
		if (bodies == null)
			return;

		let own = bodies.Get(entity);
		if (own == null)
		{
			if (logFailures)
				GlobalLog(.Warning, "Physics: '{}' has a joint but no rigid body on its entity",
					mScene.GetEntityName(entity));
			return;
		}

		// The body is pending, so the reconcile will retry.
		if (!own.Body.IsValid)
			return;

		// An invalid target is an attachment to the WORLD.
		var target = BodyId();

		if (!component.TargetEntity.IsNil)
		{
			let named = mScene.FindEntity(component.TargetEntity.Id);
			let targetBody = named.IsAssigned ? bodies.Get(named) : null;
			if (targetBody == null)
			{
				if (logFailures)
					GlobalLog(.Warning,
						"Physics: '{}' names a joint target with no rigid body, so the joint was skipped",
						mScene.GetEntityName(entity));
				return;
			}

			// Inactive right now, so it is rebuilt when the target returns.
			if (!targetBody.Body.IsValid)
				return;

			target = targetBody.Body;
		}
		else
		{
			// The nearest ANCESTOR with a body, or the world.
			var parent = mScene.GetParent(entity);
			while (parent.IsAssigned)
			{
				let parentBody = bodies.Get(parent);
				if ((parentBody != null) && parentBody.Body.IsValid)
				{
					target = parentBody.Body;
					break;
				}
				parent = mScene.GetParent(parent);
			}
		}

		let world = mScene.GetWorldMatrix(entity);

		var desc = JointDesc();
		desc.Kind = component.Kind;
		desc.BodyA = own.Body;
		desc.BodyB = target;
		desc.Anchor = TransformPoint(component.LocalAnchor, world);
		desc.Axis = Decompose(world, ?, let rotation, ?)
			? RotateVector(rotation, component.LocalAxis) : component.LocalAxis;
		desc.LimitMin = component.LimitMin;
		desc.LimitMax = component.LimitMax;
		desc.MinDistance = component.MinDistance;
		desc.MaxDistance = component.MaxDistance;
		desc.MotorEnabled = component.MotorEnabled;
		desc.MotorTargetVelocity = component.MotorTargetVelocity;
		desc.MotorLimit = component.MotorLimit;

		component.Joint = mWorld.CreateJoint(desc);
		if (!component.Joint.IsValid && logFailures)
			GlobalLog(.Warning, "Physics: the joint on '{}' could not be created",
				mScene.GetEntityName(entity));
	}

	/// Whether the joint's own body is there and live: its rigid body may have been taken off.
	private bool JointBodyReady(EntityHandle entity)
	{
		let bodies = mScene.GetSystem<RigidBodyComponentManager>();
		let own = (bodies != null) ? bodies.Get(entity) : null;
		return (own != null) && own.Body.IsValid;
	}

	/// Whether the joint holds a body released this reconcile. An explicit target or the joint's
	/// own body is caught by the readiness checks, its component being gone; an ANCESTOR the
	/// joint resolved to is not, so it is asked of the world.
	/// Destroys the joints that hold `body`, leaving their components without one: the joint
	/// pass makes each again once its bodies are ready.
	private void DropJointsHolding(BodyId body)
	{
		let joints = mScene.GetSystem<JointComponentManager>();
		if (joints == null)
			return;
		joints.ForEachEdit(scope (component, entity) =>
			{
				if (component.Joint.IsValid && mWorld.JointHolds(component.Joint, body))
				{
					mWorld.DestroyJoint(component.Joint);
					component.Joint = .();
				}
			});
	}

	private bool JointHoldsReleasedBody(JointId joint)
	{
		if (!joint.IsValid)
			return false;
		for (let body in mReleasedBodies)
		{
			if (mWorld.JointHolds(joint, body))
				return true;
		}
		return false;
	}

	/// The managers hand back what removed components held to `releaser`: this while the world
	/// runs, null when there is none.
	private void SetReleasers(IPhysicsReleaser releaser)
	{
		if (mScene == null)
			return;
		if (let bodies = mScene.GetSystem<RigidBodyComponentManager>())
			bodies.SetReleaser(releaser);
		if (let characters = mScene.GetSystem<CharacterComponentManager>())
			characters.SetReleaser(releaser);
		if (let joints = mScene.GetSystem<JointComponentManager>())
			joints.SetReleaser(releaser);
	}

	/// Whether an explicitly named target is ready.
	///
	/// The EFFECTIVE ACTIVE term matters because joints reconcile BEFORE bodies: on the tick a
	/// target deactivates, its body is still alive during the joint pass, so gating on the
	/// body alone would keep the joint one tick past the body it references. Activation is the
	/// mirror image: the rebuilt body appears a pass later, so the joint returns on the tick
	/// after, through the silent retry.
	private bool JointTargetReady(JointComponent* component)
	{
		if (component.TargetEntity.IsNil)
			return true;

		let target = mScene.FindEntity(component.TargetEntity.Id);
		if (!target.IsAssigned || !mScene.IsEffectivelyActive(target))
			return false;

		let bodies = mScene.GetSystem<RigidBodyComponentManager>();
		let body = (bodies != null) ? bodies.Get(target) : null;
		return (body != null) && body.Body.IsValid;
	}

	/// Reconciles the world against the effective active EDGES, one latch per component.
	///
	/// Latching per component makes this order independent and self healing: it does not
	/// matter which pass runs first or whether a component arrived before the scene loaded.
	///
	/// Deactivation DESTROYS the body, character or joint rather than skipping its sync: the
	/// backend steps everything in its world, so a skipped sync would leave the thing
	/// simulating invisibly. Activation rebuilds from the current pose with no momentum.
	private void ReconcileActiveState()
	{
		// What removed components held: the joints now, the bodies and characters after the
		// joint pass below has let go of any joint still holding one.
		for (let joint in mReleasedJoints)
			mWorld.DestroyJoint(joint);
		mReleasedJoints.Clear();

		// JOINTS FIRST, which is the reverse of the start's build order: a joint whose
		// referenced body dies THIS reconcile must go while both bodies are still alive, so
		// the surviving side gets its wake.
		if (let joints = mScene.GetSystem<JointComponentManager>())
		{
			// A joint reconciles on the full comparison rather than on its own entity's edge
			// alone: an ACTIVE entity's joint must also drop when its explicit target
			// deactivates, because that body is gone, and return when the target does.
			joints.ForEachEdit(scope (component, entity) =>
				{
					let effective = mScene.IsEffectivelyActive(entity);
					component.SimActive = effective;

					// A joint kind the backend lacks is never made (said once, at start).
					let want = effective && mFeatures.HasJoint(component.Kind) && JointBodyReady(entity)
						&& JointTargetReady(component) && !JointHoldsReleasedBody(component.Joint);
					let have = component.Joint.IsValid;
					if (want == have)
						return;

					if (!want)
					{
						mWorld.DestroyJoint(component.Joint);
						component.Joint = .();
					}
					else
					{
						CreateJointForEntity(component, entity, false);
					}
				});
		}

		for (let body in mReleasedBodies)
			mWorld.DestroyBody(body);
		mReleasedBodies.Clear();
		for (let character in mReleasedCharacters)
			mWorld.DestroyCharacter(character);
		mReleasedCharacters.Clear();
		ReleaseSharedShapes(false);

		if (let bodies = mScene.GetSystem<RigidBodyComponentManager>())
		{
			bodies.ForEachEdit(scope (component, entity) =>
				{
					let effective = mScene.IsEffectivelyActive(entity);
					if ((effective == component.SimActive) && component.Body.IsValid
						&& ((BuiltSignature(component) != component.BuiltSignature) || Rescaled(component, entity)))
					{
						// Edited while live (an inspector field, a script, a rescale): built
						// again from what it is now, keeping its motion.
						let velocity = mWorld.LinearVelocity(component.Body);
						// A joint on the old body goes first, which the backend needs, and is made
						// again on the new body by the next reconcile's joint pass.
						DropJointsHolding(component.Body);
						mWorld.DestroyBody(component.Body);
						component.Body = .();
						CreateBodyForEntity(component, entity);
						if (component.Body.IsValid && (component.EffectiveMotion == .Dynamic))
							mWorld.SetLinearVelocity(component.Body, velocity);
						return;
					}
					if (effective == component.SimActive)
					{
						// A queued impulse lives only until the assembly right after it was
						// queued. If the body is STILL not valid here, the build failed or the
						// entity is inactive, so the queue drops: a script calling this every
						// frame would otherwise accumulate an unbounded launch that fires
						// whenever the body finally appears.
						if (!component.Body.IsValid)
						{
							component.PendingImpulse = .(0, 0, 0);
							component.HasPendingVelocity = false;
						}
						return;
					}

					component.SimActive = effective;

					if (!effective)
					{
						if (component.Body.IsValid)
						{
							mWorld.DestroyBody(component.Body);
							component.Body = .();
						}
						// An impulse queued while active dies with the body, so coming back
						// does not launch a sum accumulated across the dark window.
						component.PendingImpulse = .(0, 0, 0);
						component.HasPendingVelocity = false;
					}
					else if (!component.Body.IsValid)
					{
						CreateBodyForEntity(component, entity);
					}
				});
		}

		if (let characters = mScene.GetSystem<CharacterComponentManager>())
		{
			characters.ForEachEdit(scope (component, entity) =>
				{
					let effective = mScene.IsEffectivelyActive(entity);
					if (effective == component.SimActive)
						return;

					component.SimActive = effective;

					if (!effective)
					{
						if (component.Character.IsValid)
						{
							mWorld.DestroyCharacter(component.Character);
							component.Character = .();
						}
					}
					else if (!component.Character.IsValid)
					{
						CreateCharacterForEntity(component, entity);
					}
				});
		}
	}

	/// Resolves each drained contact's packed word back to a live entity and pushes the result
	/// to every listener.
	///
	/// A side that does not resolve, because its body was destroyed or its slot went stale,
	/// arrives unassigned; a contact with NEITHER side live is dropped, having nothing to say.
	private void PostContacts()
	{
		if ((mScene == null) || !mScene.WantsEntityEvents)
			return;

		for (let contact in mEvents)
		{
			let unpackedA = PhysicsEntityPacking.UnpackEntity(contact.UserA);
			let unpackedB = PhysicsEntityPacking.UnpackEntity(contact.UserB);
			let a = mScene.IsValid(unpackedA) ? unpackedA : EntityHandle();
			let b = mScene.IsValid(unpackedB) ? unpackedB : EntityHandle();
			StringView name;
			bool trigger = false;
			switch (contact.Kind)
			{
			case .Begin: name = PhysicsEntityEvents.ContactBegin;
			case .End: name = PhysicsEntityEvents.ContactEnd;
			case .TriggerEnter: name = PhysicsEntityEvents.TriggerEnter; trigger = true;
			case .TriggerExit: name = PhysicsEntityEvents.TriggerExit; trigger = true;
			}
			PostContactSide(a, b, name, contact, trigger);
			PostContactSide(b, a, name, contact, trigger);
		}
	}

	/// One side's event: a side that does not resolve (a destroyed body, a stale slot) gets none
	/// and is the other side's unassigned entity.
	private void PostContactSide(EntityHandle self, EntityHandle other, StringView name, ContactEvent contact, bool trigger)
	{
		if (!self.IsAssigned)
			return;
		var args = EntityEventArg[4](.FromEntity(other), .FromFloat3(contact.Point), .FromFloat3(contact.Normal),
			.FromFloat(contact.Speed));
		mScene.PostEntityEvent(.(self, name, .(&args[0], trigger ? 1 : 4)));
	}
}
