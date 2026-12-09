using System;
using Sedulous.Core;
using Sedulous.Physics;
using Sedulous.Engine.Physics;
using Sedulous.Editor.Scene;

namespace Sedulous.Editor.Physics;

/// What physics adds to the scene editor, registered through the editor's gizmo providers and
/// inspector extras so the scene editor names no physics:
///   - the collider gizmos under Show Colliders: a rigid body's shape, a compound child's, a
///     character's capsule and a joint's anchor and axis, drawn from component data with no world;
///   - the physics block's collision groups, a section of the scene's settings
///     (CollisionGroupsSource);
///   - notes under a component's header: a rigid body whose shape is Cooked with no collision
///     shape set has no collider, and a physics component the active backend cannot run as
///     authored (a character with no character controller, a joint kind, a plane or heightfield
///     shape, continuous collision) says what happens to it instead. Each follows an edit, not
///     only a rebuild.
static class PhysicsSceneEditor
{
	/// The note under a rigid body whose shape is Cooked with no collision shape set.
	public const String cNoColliderText = "Shape is Cooked but no collision shape is set - this body has no collider. Assign one (import a mesh with Generate collision, or create a Collision Shape asset).";
	/// The name of the note on what the active backend cannot run.
	public const String cBackendNoticeName = "Physics backend";

	private static bool sRegistered = false;

	/// Registers what physics adds to the scene editor (idempotent): the gizmo provider and the
	/// inspector extras, in the editor's own registries.
	public static void Register()
	{
		if (sRegistered)
			return;
		sRegistered = true;
		GizmoRendererProviders.Register(=> AddGizmos);
		RegisterInspectorExtras();
	}

	/// Takes it out again.
	public static void Unregister()
	{
		if (!sRegistered)
			return;
		sRegistered = false;
		GizmoRendererProviders.Unregister(=> AddGizmos);
		RemoveInspectorExtras();
	}

	/// The physics gizmos, into a scene page's registry (a GizmoRendererProviders provider).
	public static void AddGizmos(GizmoRendererRegistry registry)
	{
		registry.Register(new PhysicsColliderGizmoRenderer());
		registry.Register(new ChildColliderGizmoRenderer());
		registry.Register(new CharacterColliderGizmoRenderer());
		registry.Register(new JointGizmoRenderer());
	}

	/// The physics notes and the collision groups section, into the inspector's registry.
	public static void RegisterInspectorExtras()
	{
		InspectorExtrasRegistry.Register(typeof(RigidBodyComponent), new (extras) => { AddNoCollider(extras); });
		InspectorExtrasRegistry.Register(typeof(RigidBodyComponent), new (extras) => { AddUnsupported(extras, new (scene, e, backend, features, outWhy) =>
			{
				if (let c = scene.GetSystem<RigidBodyComponentManager>()?.Get(e))
					PhysicsUnsupported.RigidBody(backend, features, c, outWhy);
			}); });
		InspectorExtrasRegistry.Register(typeof(ColliderComponent), new (extras) => { AddUnsupported(extras, new (scene, e, backend, features, outWhy) =>
			{
				if (let c = scene.GetSystem<ColliderComponentManager>()?.Get(e))
					PhysicsUnsupported.Collider(backend, features, c, outWhy);
			}); });
		InspectorExtrasRegistry.Register(typeof(JointComponent), new (extras) => { AddUnsupported(extras, new (scene, e, backend, features, outWhy) =>
			{
				if (let c = scene.GetSystem<JointComponentManager>()?.Get(e))
					PhysicsUnsupported.Joint(backend, features, c, outWhy);
			}); });
		InspectorExtrasRegistry.Register(typeof(CharacterComponent), new (extras) => { AddUnsupported(extras, new (scene, e, backend, features, outWhy) =>
			{
				if (scene.GetSystem<CharacterComponentManager>()?.Get(e) != null)
					PhysicsUnsupported.Character(backend, features, outWhy);
			}); });
		InspectorExtrasRegistry.Register(typeof(PhysicsSceneSettings), new (extras) => { AddCollisionGroups(extras); });
	}

	/// Takes them out of the inspector's registry again.
	public static void RemoveInspectorExtras()
	{
		InspectorExtrasRegistry.Remove(typeof(RigidBodyComponent));
		InspectorExtrasRegistry.Remove(typeof(ColliderComponent));
		InspectorExtrasRegistry.Remove(typeof(JointComponent));
		InspectorExtrasRegistry.Remove(typeof(CharacterComponent));
		InspectorExtrasRegistry.Remove(typeof(PhysicsSceneSettings));
	}

	// The physics block's collision groups (reflection does not show them).
	private static void AddCollisionGroups(InspectorExtras extras)
	{
		let source = new CollisionGroupsSource(extras.Edit);
		extras.AddSection(source, new [=source] () => { source.Refresh(); });
	}

	private static void AddNoCollider(InspectorExtras extras)
	{
		extras.AddNotice("Collision", new [=extras] (outMessage) =>
			{
				let edit = extras.Edit;
				let bodies = edit.Scene.GetSystem<RigidBodyComponentManager>();
				for (let id in extras.Entities)
				{
					let e = edit.Resolve(id);
					let body = ((bodies != null) && e.IsAssigned) ? bodies.Get(e) : null;
					if ((body != null) && (body.Shape == .Cooked) && body.CollisionShape.Id.IsNil)
					{
						outMessage.Set(cNoColliderText);
						return;
					}
				}
			});
	}

	/// What one entity's component of a kind is that the backend cannot run, appended.
	public delegate void UnsupportedCheck(Sedulous.Scene.Scene scene, Sedulous.Scene.EntityHandle e, StringView backend,
		PhysicsFeatures features, String outWhy);

	// What the active physics backend cannot run of the component, while that holds. TAKES `check`.
	private static void AddUnsupported(InspectorExtras extras, UnsupportedCheck check)
	{
		extras.AddNotice(cBackendNoticeName, new [=extras, =check] (outMessage) =>
			{
				let backend = PhysicsScene.ActiveBackend();
				if (backend == null)
					return;
				let features = backend.Features;
				let edit = extras.Edit;
				for (let id in extras.Entities)
				{
					let e = edit.Resolve(id);
					if (!e.IsAssigned)
						continue;
					check(edit.Scene, e, backend.Id, features, outMessage);
					if (!outMessage.IsEmpty)
						return;
				}
			} ~ delete check);
	}
}
