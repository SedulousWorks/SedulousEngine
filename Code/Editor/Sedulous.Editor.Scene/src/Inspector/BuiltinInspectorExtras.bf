using System;
using Sedulous.Core;
using Sedulous.Editor.Core;
using Sedulous.Engine.Physics;
using Sedulous.Physics;
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Animation; // PropertyAnimatorComponent (its Edit Clip)
using Sedulous.Engine.Sequence; // SequenceComponent (its Edit Sequence)

namespace Sedulous.Editor.Scene;

// The inspector's extras for the engine's own components and settings blocks, registered by type
// into the inspector's registry by
// SceneEditor.Register:
//   - a rigid body whose shape is Cooked with no collision shape set has no collider: said under
//     its header while it is so (it follows an edit, not only a rebuild);
//   - a physics component the active backend cannot run as authored (a character with no
//     character controller, a joint kind, a plane or heightfield shape, continuous collision) has
//     a note saying what happens to it instead;
//   - a behavior component's behaviours, a source of their own (BehaviorsSource);
//   - a navigation zone's Bake: the in-zone static geometry baked and written into the zone's
//     asset, the outcome said. It runs at once on the main thread, as the bake's interface is one
//     call; a bake as a job waits for that call to be split (collect here, bake on a worker);
//   - the physics block's collision groups and the scene behavior block's level properties, sources
//     of their own (SettingsExtraSources);
//   - a property animator's Edit Clip: its clip in the page's animation panel, animating its entity.
static class BuiltinInspectorExtras
{
	public const String cNoColliderText = "Shape is Cooked but no collision shape is set - this body has no collider. Assign one (import a mesh with Generate collision, or create a Collision Shape asset).";

	private static bool sRegistered = false;

	/// Registers them once (the registry is the editor's one, a test's host asks again).
	public static void Register()
	{
		if (sRegistered)
			return;
		sRegistered = true;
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
		InspectorExtrasRegistry.Register(typeof(BehaviorComponent), new (extras) => { AddBehaviors(extras); });
		InspectorExtrasRegistry.Register(typeof(PhysicsSceneSettings), new (extras) => { AddCollisionGroups(extras); });
		InspectorExtrasRegistry.Register(typeof(SceneBehaviorSettings), new (extras) => { AddLevelProperties(extras); });
		InspectorExtrasRegistry.Register(typeof(PropertyAnimatorComponent), new (extras) => { AddEditClip(extras); });
		InspectorExtrasRegistry.Register(typeof(SequenceComponent), new (extras) => { AddEditSequence(extras); });
	}

	// A behavior component's behaviours: a source of their own (reflection does not show them).
	private static void AddBehaviors(InspectorExtras extras)
	{
		let source = new BehaviorsSource(extras.Edit, extras.Context, extras.Entities);
		extras.AddSection(source, new [=source] () => { source.Refresh(); });
	}

	// The physics block's collision groups (reflection does not show them).
	private static void AddCollisionGroups(InspectorExtras extras)
	{
		let source = new CollisionGroupsSource(extras.Edit);
		extras.AddSection(source, new [=source] () => { source.Refresh(); });
	}

	// The scene script block's Level class's properties (its overrides are not reflected).
	private static void AddLevelProperties(InspectorExtras extras)
	{
		let source = new LevelScriptSource(extras.Edit, extras.Context);
		extras.AddSection(source, new [=source] () => { source.Refresh(); });
	}

	// An animator's clip in the page's animation panel, animating its entity (no clip: the panel bound
	// to it, to make one).
	private static void AddEditClip(InspectorExtras extras)
	{
		extras.AddAction("Animation", "Edit Clip", "Open the clip in the animation panel under the viewport, animating this entity",
			new [=extras] () =>
			{
				let context = extras.Context;
				let page = (context != null) ? (context.ActivePage as ISceneEditorPage) : null;
				if ((page == null) || extras.Entities.IsEmpty)
					return;
				let edit = extras.Edit;
				let entity = extras.Entities[0];
				let animators = edit.Scene.GetSystem<PropertyAnimatorComponentManager>();
				let handle = edit.Resolve(entity);
				let animator = ((animators != null) && handle.IsAssigned) ? animators.Get(handle) : null;
				page.EditAnimationClip((animator != null) ? animator.Clip.Id : .Empty, entity);
			});
	}

	// A sequence component's sequence in the page's sequence panel, its cast filled from the
	// component's.
	private static void AddEditSequence(InspectorExtras extras)
	{
		extras.AddAction("Sequence", "Edit Sequence", "Open the sequence in the sequence panel under the viewport, cast as this component casts it",
			new [=extras] () =>
			{
				let context = extras.Context;
				let page = (context != null) ? (context.ActivePage as ISceneEditorPage) : null;
				if ((page == null) || extras.Entities.IsEmpty)
					return;
				let edit = extras.Edit;
				let entity = extras.Entities[0];
				let components = edit.Scene.GetSystem<SequenceComponentManager>();
				let handle = edit.Resolve(entity);
				let component = ((components != null) && handle.IsAssigned) ? components.Get(handle) : null;
				page.EditSequence((component != null) ? component.Sequence.Id : .Empty, entity);
			});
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

	/// The note's name.
	public const String cBackendNoticeName = "Physics backend";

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
