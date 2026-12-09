using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Render;
using Sedulous.Engine.Render;
using Sedulous.Engine.Physics;
using Sedulous.Editor.Scene;
using Sedulous.Editor.Physics;

namespace Sedulous.Editor.Physics.Tests;

/// The physics gizmos the scene editor draws under Show Colliders: a rigid body's shape, a
/// compound child's, a character's capsule and a joint, from component data with no world; and
/// what the physics editor registers with the scene editor.
class PhysicsGizmoTests
{
	/// Four renderers, one per physics component, and a provider the editor asks; the notes
	/// beside them; all taken out again.
	[Test]
	public static void FourRenderersOnePerPhysicsComponentAndAProviderTheEditorAsks()
	{
		let registry = scope GizmoRendererRegistry();
		PhysicsSceneEditor.AddGizmos(registry);
		Test.Assert(registry.Count == 4);
		Test.Assert(registry.Find(typeof(RigidBodyComponent)) != null);
		Test.Assert(registry.Find(typeof(ColliderComponent)) != null);
		Test.Assert(registry.Find(typeof(CharacterComponent)) != null);
		Test.Assert(registry.Find(typeof(JointComponent)) != null);
		Test.Assert(registry.Find(typeof(RigidBodyComponent)).DrawWhenUnselected);

		PhysicsSceneEditor.Register();
		PhysicsSceneEditor.Register(); // once, however often asked
		let page = scope GizmoRendererRegistry();
		GizmoRendererProviders.AddTo(page);
		Test.Assert(page.Find(typeof(RigidBodyComponent)) != null);
		int bodyExtras = 0;
		InspectorExtrasRegistry.ForEach(typeof(RigidBodyComponent), scope [&](provider) => { bodyExtras++; });
		Test.Assert(bodyExtras == 2); // the no-collider note and the backend note
		int groups = 0;
		InspectorExtrasRegistry.ForEach(typeof(PhysicsSceneSettings), scope [&](provider) => { groups++; });
		Test.Assert(groups == 1);
		PhysicsSceneEditor.Unregister();
		let after = scope GizmoRendererRegistry();
		GizmoRendererProviders.AddTo(after);
		Test.Assert(after.Find(typeof(RigidBodyComponent)) == null);
		bodyExtras = 0;
		InspectorExtrasRegistry.ForEach(typeof(RigidBodyComponent), scope [&](provider) => { bodyExtras++; });
		Test.Assert(bodyExtras == 0);
	}

	[Test]
	public static void ALightDrawsOnlyWhenSelectedAndAColliderRegardless()
	{
		let scene = scope Scene();
		let lights = scene.AddSystem<LightComponentManager>();
		let bodies = scene.AddSystem<RigidBodyComponentManager>();
		let e = scene.CreateEntity("Lamp");
		lights.Add(e).Type = .Point;
		bodies.Add(e).Shape = .Box;

		let registry = scope GizmoRendererRegistry();
		BuiltinGizmoRenderers.Register(registry);
		PhysicsSceneEditor.AddGizmos(registry);
		let dd = scope DebugDraw();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;
		ctx.ShowColliders = true;

		registry.DrawEntity(e, false, ctx);
		let unselected = dd.LineVertices.Length;
		Test.Assert(unselected > 0); // the collider outline
		dd.Clear();
		registry.DrawEntity(e, true, ctx);
		Test.Assert(dd.LineVertices.Length > unselected); // plus the light's range sphere
	}

	[Test]
	public static void PhysicsColliderGizmoDrawsABoxOnlyWhenShowCollidersIsOn()
	{
		let scene = scope Scene();
		let bodies = scene.AddSystem<RigidBodyComponentManager>();
		let e = scene.CreateEntity("Box");
		let body = bodies.Add(e);
		body.Shape = .Box;
		body.HalfExtents = .(1.0f, 2.0f, 0.5f);

		let dd = scope DebugDraw();
		let renderer = scope PhysicsColliderGizmoRenderer();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;

		ctx.ShowColliders = false;
		renderer.Draw(bodies.GetComponentAddress(e), e, ctx);
		Test.Assert(!dd.HasAnyDraws);

		ctx.ShowColliders = true;
		renderer.Draw(bodies.GetComponentAddress(e), e, ctx);
		Test.Assert(dd.LineVertices.Length > 0);
	}

	[Test]
	public static void JointGizmoIsGatedAnchorOnlyForANilTargetAndAHingeAddsTheAxis()
	{
		let scene = scope Scene();
		let joints = scene.AddSystem<JointComponentManager>();
		let e = scene.CreateEntity("Jointed");
		let joint = joints.Add(e);

		let dd = scope DebugDraw();
		let renderer = scope JointGizmoRenderer();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;

		ctx.ShowColliders = false;
		renderer.Draw(joints.GetComponentAddress(e), e, ctx);
		Test.Assert(!dd.HasAnyDraws);

		ctx.ShowColliders = true;
		renderer.Draw(joints.GetComponentAddress(e), e, ctx);
		Test.Assert(dd.HasAnyDraws);
		let anchorOnly = dd.LineVertices.Length;
		Test.Assert(anchorOnly > 0);

		dd.Clear();
		joint.Kind = .Hinge;
		renderer.Draw(joints.GetComponentAddress(e), e, ctx);
		Test.Assert(dd.LineVertices.Length > anchorOnly);

		// A target draws the link to it.
		dd.Clear();
		let target = scene.CreateEntity("Target");
		scene.SetLocalPosition(target, .(3, 0, 0));
		joint.TargetEntity = .(scene.GetEntityId(target));
		renderer.Draw(joints.GetComponentAddress(e), e, ctx);
		let withTarget = dd.LineVertices.Length;
		Test.Assert(withTarget > anchorOnly);
	}

	[Test]
	public static void CharacterCapsuleDrawsOnlyWhenShowCollidersIsOn()
	{
		let scene = scope Scene();
		let characters = scene.AddSystem<CharacterComponentManager>();
		let e = scene.CreateEntity("Hero");
		characters.Add(e); // defaults: radius 0.35, half height 0.55

		let dd = scope DebugDraw();
		let renderer = scope CharacterColliderGizmoRenderer();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;

		ctx.ShowColliders = false;
		renderer.Draw(characters.GetComponentAddress(e), e, ctx);
		Test.Assert(!dd.HasAnyDraws);

		ctx.ShowColliders = true;
		renderer.Draw(characters.GetComponentAddress(e), e, ctx);
		Test.Assert(dd.HasAnyDraws);
		Test.Assert(dd.LineVertices.Length > 0);
	}

	[Test]
	public static void ChildColliderDrawsItsWireframeOnlyWhenShowCollidersIsOn()
	{
		let scene = scope Scene();
		let colliders = scene.AddSystem<ColliderComponentManager>();
		let parent = scene.CreateEntity("Body");
		let child = scene.CreateEntity("Fist");
		scene.SetParent(child, parent);
		let collider = colliders.Add(child);
		collider.Shape = .Box;
		collider.HalfExtents = .(0.25f, 0.25f, 0.25f);

		let dd = scope DebugDraw();
		let renderer = scope ChildColliderGizmoRenderer();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;

		ctx.ShowColliders = false;
		renderer.Draw(colliders.GetComponentAddress(child), child, ctx);
		Test.Assert(!dd.HasAnyDraws);

		ctx.ShowColliders = true;
		renderer.Draw(colliders.GetComponentAddress(child), child, ctx);
		Test.Assert(dd.HasAnyDraws);
		Test.Assert(dd.LineVertices.Length > 0);
	}

	[Test]
	public static void AnInactiveEntitysColliderDrawsDimmedGrayNotSkipped()
	{
		let scene = scope Scene();
		let bodies = scene.AddSystem<RigidBodyComponentManager>();
		let e = scene.CreateEntity("Box");
		let body = bodies.Add(e);
		body.Shape = .Box;
		body.Motion = .Dynamic; // the active colour is green: R != G

		let registry = scope GizmoRendererRegistry();
		BuiltinGizmoRenderers.Register(registry);
		PhysicsSceneEditor.AddGizmos(registry);
		let dd = scope DebugDraw();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;
		ctx.ShowColliders = true;

		scene.SetActive(e, false);
		registry.DrawEntity(e, true, ctx);
		Test.Assert(dd.LineVertices.Length > 0); // dimmed, NOT skipped
		let packed = dd.LineVertices[0].Color;
		let r = packed & 0xFF;
		let g = (packed >> 8) & 0xFF;
		let b = (packed >> 16) & 0xFF;
		Test.Assert(r == g); // a uniform grey: the dim colour, not the dynamic green
		Test.Assert(g == b);

		scene.SetActive(e, true);
		let dd2 = scope DebugDraw();
		ctx.Debug = dd2;
		registry.DrawEntity(e, true, ctx);
		Test.Assert(dd2.LineVertices.Length > 0);
		let active = dd2.LineVertices[0].Color;
		Test.Assert((active & 0xFF) != ((active >> 8) & 0xFF)); // green: R != G
	}

	[Test]
	public static void TheCapsuleColliderDrawsCapSpheresAndSideLinesNotABox()
	{
		let scene = scope Scene();
		let bodies = scene.AddSystem<RigidBodyComponentManager>();
		let e = scene.CreateEntity("Cap");
		let body = bodies.Add(e);
		body.Shape = .Capsule;
		body.Radius = 0.5f;
		body.HalfHeight = 1.0f;

		let dd = scope DebugDraw();
		let renderer = scope PhysicsColliderGizmoRenderer();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;
		ctx.ShowColliders = true;
		renderer.Draw(bodies.GetComponentAddress(e), e, ctx);

		Test.Assert(dd.LineVertices.Length > 100);
		var sideVerts = 0;
		for (let v in dd.LineVertices)
		{
			let atCapY = (Abs(v.Position.Y - 1.0f) < 0.001f) || (Abs(v.Position.Y + 1.0f) < 0.001f);
			let onRim = (Abs(Abs(v.Position.X) - 0.5f) < 0.001f) || (Abs(Abs(v.Position.Z) - 0.5f) < 0.001f);
			if (atCapY && onRim)
				sideVerts++;
		}
		Test.Assert(sideVerts >= 8); // the four side lines' endpoints, plus coincident ring verts
	}

	/// DrawScene, what the viewport draws a scene's gizmos with: the selection's every gizmo, and
	/// the rest's only from the renderers that draw unselected and are on, each over its own
	/// component's owners. A renderer whose toggle is off is never asked, which is what keeps a
	/// scene of forty thousand meshes from paying for gizmos it does not draw.
	[Test]
	public static void DrawSceneDrawsEachColliderOnceAndNoneWithShowCollidersOff()
	{
		let scene = scope Scene();
		let bodies = scene.AddSystem<RigidBodyComponentManager>();
		let boxes = scope List<EntityHandle>();
		for (int i < 3)
		{
			let e = scene.CreateEntity("Box");
			bodies.Add(e).Shape = .Box;
			boxes.Add(e);
		}
		for (int i < 50)
			scene.CreateEntity("Empty"); // entities with nothing to draw

		let registry = scope GizmoRendererRegistry();
		BuiltinGizmoRenderers.Register(registry);
		PhysicsSceneEditor.AddGizmos(registry);
		let ctx = scope GizmoContext();
		ctx.ShowColliders = true;

		// One box's wireframe, as the selection path draws it.
		let one = scope DebugDraw();
		ctx.Scene = scene;
		ctx.Debug = one;
		registry.DrawEntity(boxes[0], true, ctx);
		let perBox = one.LineVertices.Length;
		Test.Assert(perBox > 0);

		// Nothing selected: every box from the unselected pass.
		let all = scope DebugDraw();
		ctx.Debug = all;
		registry.DrawScene(scene, .(), ctx);
		Test.Assert(all.LineVertices.Length == 3 * perBox);

		// One selected: drawn by the selection's pass and passed by in the other, so still once.
		Guid[1] chosen = .(scene.GetEntityId(boxes[1]));
		let withSelection = scope DebugDraw();
		ctx.Debug = withSelection;
		registry.DrawScene(scene, chosen, ctx);
		Test.Assert(withSelection.LineVertices.Length == 3 * perBox);

		// An inactive one still draws (dimmed): the pass sets EntityEffectivelyActive per owner.
		scene.SetActive(boxes[2], false);
		let dimmed = scope DebugDraw();
		ctx.Debug = dimmed;
		registry.DrawScene(scene, .(), ctx);
		Test.Assert(dimmed.LineVertices.Length == 3 * perBox);
		scene.SetActive(boxes[2], true);

		// Show Colliders off: nothing, selected or not.
		ctx.ShowColliders = false;
		let none = scope DebugDraw();
		ctx.Debug = none;
		registry.DrawScene(scene, chosen, ctx);
		Test.Assert(!none.HasAnyDraws);
	}
}
