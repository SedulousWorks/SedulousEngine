using System;
using Sedulous.Core;

namespace Sedulous.Physics;

/// The Jolt backend: PhysicsWorld's worlds, every feature, Jolt's cook.
class JoltPhysicsBackend : IPhysicsBackend
{
	public StringView Id => JoltPhysics.BackendId;

	public PhysicsFeatures Features
	{
		get
		{
			var features = PhysicsFeatures();
			features.CharacterController = true;
			features.JointKinds = PhysicsFeatures.AllJoints;
			features.ContinuousCollision = true;
			features.Heightfields = true;
			features.Planes = true;
			return features;
		}
	}

	public IPhysicsWorld CreateWorld(PhysicsWorldSettings settings) => new PhysicsWorld(settings);

	public bool CookConvexHull(Span<Float3> points, float tolerance, CookedShape outShape) =>
		ShapeCooking.CookConvexHull(points, outShape, tolerance);

	public bool CookTriangleMesh(Span<Float3> positions, Span<uint32> indices, Span<uint32> slots, CookedShape outShape) =>
		ShapeCooking.CookTriangleMesh(positions, indices, slots, outShape);
}

static class JoltPhysics
{
	/// The Jolt backend's id, as its worlds and the caches its cook makes name it.
	public const String BackendId = "jolt";

	/// Registers the Jolt backend (idempotent).
	public static void Register()
	{
		if (PhysicsBackends.Find(BackendId) == null)
			PhysicsBackends.Register(new JoltPhysicsBackend());
	}

	/// Takes it out again.
	public static void Unregister() => PhysicsBackends.Unregister(BackendId);
}
