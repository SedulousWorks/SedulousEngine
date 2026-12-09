using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Render;
using Sedulous.Engine.Render;
using Sedulous.Engine.Animation;
using Sedulous.Animation;

namespace Sedulous.Editor.Scene.Tests;

/// The component gizmo registry, its providers, and the built-in renderers' shapes.
class ComponentGizmoTests
{
	[Test]
	public static void RenderersResolveByComponentTypeAndUnselectedEntitiesAreGated()
	{
		let registry = scope GizmoRendererRegistry();
		BuiltinGizmoRenderers.Register(registry);
		// The three inverse kinematics gizmos among them (physics' and the zone's are their own
		// modules').
		Test.Assert(registry.Count == 9);
		Test.Assert(registry.Find(typeof(TwoBoneIkComponent)) != null);
		Test.Assert(registry.Find(typeof(AimIkComponent)) != null);
		Test.Assert(registry.Find(typeof(FootIkComponent)) != null);

		Test.Assert(registry.Find(typeof(LightComponent)) != null);
		Test.Assert(registry.Find(typeof(ReflectionProbeComponent)) != null);
		Test.Assert(registry.Find(typeof(CameraComponent)) != null);
		Test.Assert(registry.Find(typeof(DecalComponent)) != null);
		Test.Assert(registry.Find(typeof(float)) == null);

		Test.Assert(!registry.Find(typeof(LightComponent)).DrawWhenUnselected);
		Test.Assert(!registry.Find(typeof(CameraComponent)).DrawWhenUnselected);
	}

	[Test]
	public static void CameraProbeAndDecalGizmosDrawTheirShapes()
	{
		let scene = scope Scene();
		let cameras = scene.AddSystem<CameraComponentManager>();
		let probes = scene.AddSystem<ReflectionProbeComponentManager>();
		let decals = scene.AddSystem<DecalComponentManager>();
		let e = scene.CreateEntity("All");
		cameras.Add(e);
		probes.Add(e);
		decals.Add(e);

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
