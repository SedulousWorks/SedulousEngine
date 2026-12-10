namespace Sedulous.Editor.Scene;

static class BuiltinGizmoRenderers
{
	/// Every renderer the scene page ships with.
	public static void Register(GizmoRendererRegistry registry)
	{
		registry.Register(new LightGizmoRenderer());
		registry.Register(new ReflectionProbeGizmoRenderer());
		registry.Register(new CameraGizmoRenderer());
		registry.Register(new DecalGizmoRenderer());
		registry.Register(new LodOverlayGizmoRenderer());
		registry.Register(new SplineGizmoRenderer());
		registry.Register(new TwoBoneIkGizmoRenderer());
		registry.Register(new AimIkGizmoRenderer());
		registry.Register(new FootIkGizmoRenderer());
	}
}
