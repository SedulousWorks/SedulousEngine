using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Render;
using Sedulous.Engine.Render;
using Sedulous.Engine.Animation;
using Sedulous.Animation;
using Sedulous.Engine.Physics;
using Sedulous.Engine.Navigation;

namespace Sedulous.Editor.Scene.Tests;

/// The component gizmo registry and the collider renderers' gates and shapes.
class ComponentGizmoTests
{
	[Test]
	public static void RenderersResolveByComponentTypeAndUnselectedEntitiesAreGated()
	{
		let registry = scope GizmoRendererRegistry();
		BuiltinGizmoRenderers.Register(registry);
		// The three inverse kinematics gizmos joined the eleven.
		Test.Assert(registry.Count == 14);
		Test.Assert(registry.Find(typeof(TwoBoneIkComponent)) != null);
		Test.Assert(registry.Find(typeof(AimIkComponent)) != null);
		Test.Assert(registry.Find(typeof(FootIkComponent)) != null);

		Test.Assert(registry.Find(typeof(LightComponent)) != null);
		Test.Assert(registry.Find(typeof(RigidBodyComponent)) != null);
		Test.Assert(registry.Find(typeof(ColliderComponent)) != null);
		Test.Assert(registry.Find(typeof(CharacterComponent)) != null);
		Test.Assert(registry.Find(typeof(JointComponent)) != null);
		Test.Assert(registry.Find(typeof(ReflectionProbeComponent)) != null);
		Test.Assert(registry.Find(typeof(CameraComponent)) != null);
		Test.Assert(registry.Find(typeof(DecalComponent)) != null);
		Test.Assert(registry.Find(typeof(NavMeshZoneComponent)) != null);
		Test.Assert(registry.Find(typeof(float)) == null);

		Test.Assert(!registry.Find(typeof(LightComponent)).DrawWhenUnselected);
		Test.Assert(!registry.Find(typeof(NavMeshZoneComponent)).DrawWhenUnselected);
		Test.Assert(registry.Find(typeof(RigidBodyComponent)).DrawWhenUnselected);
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

	[Test]
	public static void CameraProbeDecalAndZoneGizmosDrawTheirShapes()
	{
		let scene = scope Scene();
		let cameras = scene.AddSystem<CameraComponentManager>();
		let probes = scene.AddSystem<ReflectionProbeComponentManager>();
		let decals = scene.AddSystem<DecalComponentManager>();
		let zones = scene.AddSystem<NavMeshZoneComponentManager>();
		let e = scene.CreateEntity("All");
		cameras.Add(e);
		probes.Add(e);
		decals.Add(e);
		zones.Add(e);

		let registry = scope GizmoRendererRegistry();
		BuiltinGizmoRenderers.Register(registry);
		let dd = scope DebugDraw();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;

		registry.DrawEntity(e, false, ctx);
		Test.Assert(!dd.HasAnyDraws); // none of these show unselected
		registry.DrawEntity(e, true, ctx);
		Test.Assert(dd.LineVertices.Length > 0);
	}

	/// An IK component is seen before it runs: its chain where the bind pose stands (through the
	/// animator's model entity), its target, and an orange mark when a bone name is not in the
	/// skeleton.
	[Test]
	public static void ATwoBoneIkChainDrawsInItsBindPoseWithItsTarget()
	{
		let skeleton = scope Skeleton(3);
		StringView[3] names = .("Thigh", "Shin", "Foot");
		float[3] ys = .(1.0f, -0.5f, -0.5f);
		for (int32 i < 3)
		{
			let bone = skeleton.Bones[i];
			bone.Index = i;
			bone.Name.Set(names[i]);
			bone.ParentIndex = i - 1;
			bone.LocalBindPose.Position = .(0, ys[i], 0);
		}
		skeleton.BuildNameMap();
		skeleton.FindRootBones();
		skeleton.BuildChildIndices();
		skeleton.ComputeInverseBindPoses();

		let scene = scope Scene();
		scene.AddSystem<MeshComponentManager>();
		AnimationScene.AddAnimationSceneManagers(scene);
		let rider = scene.CreateEntity("Rider");
		scene.SetLocalPosition(rider, .(10, 0, 0));
		scene.GetSystem<SkeletalAnimationComponentManager>().Add(rider).Skeleton.SetDirect(skeleton);
		let leg = scene.CreateEntity("LegIk");
		scene.SetParent(leg, rider);
		let c = scene.GetSystem<TwoBoneIkComponentManager>().Add(leg);
		c.StartBone.Set("Thigh");
		c.MidBone.Set("Shin");
		c.EndBone.Set("Foot");
		scene.UpdateTransforms();

		let registry = scope GizmoRendererRegistry();
		BuiltinGizmoRenderers.Register(registry);
		let dd = scope DebugDraw();
		let ctx = scope GizmoContext();
		ctx.Scene = scene;
		ctx.Debug = dd;
		registry.DrawEntity(leg, true, ctx);
		// The chain's joints at x = 10, y 1, 0.5 and 0 (the bind pose through the rider).
		var sawThigh = false;
		var sawFoot = false;
		for (let v in dd.OverlayLineVertices)
		{
			sawThigh = sawThigh || ((Math.Abs(v.Position.X - 10.0f) < 1e-4f) && (Math.Abs(v.Position.Y - 1.0f) < 1e-4f));
			sawFoot = sawFoot || ((Math.Abs(v.Position.X - 10.0f) < 1e-4f) && (Math.Abs(v.Position.Y) < 1e-4f));
		}
		Test.Assert(sawThigh);
		Test.Assert(sawFoot);

		// A bone the skeleton lacks: the chain breaks and the entity is marked orange (R > G).
		c.MidBone.Set("Knee");
		let missing = scope DebugDraw();
		ctx.Debug = missing;
		registry.DrawEntity(leg, true, ctx);
		var orange = false;
		for (let v in missing.OverlayLineVertices)
			orange = orange || ((v.Color & 0xFF) > ((v.Color >> 8) & 0xFF) + 40);
		Test.Assert(orange);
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

	/// What a plugin's editor part registers for its component.
	private static void AddLightGizmo(GizmoRendererRegistry registry)
	{
		registry.Register(new LightGizmoRenderer());
	}

	/// A page asks each provider, and a removed one adds nothing. The list is process-wide:
	/// counts are relative, so test order does not matter.
	[Test]
	public static void APageAsksEachGizmoProviderAndARemovedOneAddsNothing()
	{
		let before = GizmoRendererProviders.Count;
		GizmoRendererProviders.Register(=> AddLightGizmo);
		GizmoRendererProviders.Register(=> AddLightGizmo); // the same one again: nothing
		Test.Assert(GizmoRendererProviders.Count == before + 1);
		let page = scope GizmoRendererRegistry();
		GizmoRendererProviders.AddTo(page);
		Test.Assert(page.Find(typeof(LightComponent)) != null);

		GizmoRendererProviders.Unregister(=> AddLightGizmo); // its plugin unloads
		Test.Assert(GizmoRendererProviders.Count == before);
		let later = scope GizmoRendererRegistry();
		GizmoRendererProviders.AddTo(later);
		Test.Assert(later.Find(typeof(LightComponent)) == null);
	}

	/// A type's inspector extras go together as its plugin unloads; another type's stay.
	[Test]
	public static void ATypesInspectorExtrasGoTogetherAndOthersStay()
	{
		// The registry is process-wide: a type of this test's own, so nothing else is touched.
		InspectorExtrasRegistry.Register(typeof(ExtrasProbeA), new (extras) => { });
		InspectorExtrasRegistry.Register(typeof(ExtrasProbeA), new (extras) => { });
		InspectorExtrasRegistry.Register(typeof(ExtrasProbeB), new (extras) => { });
		InspectorExtrasRegistry.Remove(typeof(ExtrasProbeA));
		int probeA = 0;
		int probeB = 0;
		InspectorExtrasRegistry.ForEach(typeof(ExtrasProbeA), scope [&](provider) => { probeA++; });
		InspectorExtrasRegistry.ForEach(typeof(ExtrasProbeB), scope [&](provider) => { probeB++; });
		Test.Assert(probeA == 0);
		Test.Assert(probeB == 1);
		InspectorExtrasRegistry.Remove(typeof(ExtrasProbeB));
	}

	private struct ExtrasProbeA {}
	private struct ExtrasProbeB {}
}
