using System;
using Sedulous.Physics;

namespace Sedulous.Engine.Physics;

/// What a backend (with its features) cannot run of a component as authored, said for the log and
/// the inspector, appended; nothing when it runs all of it. A shape kind it lacks leaves the body
/// (or the collider) out; a body asking continuous collision of a backend without it runs without;
/// a character or a joint kind it lacks is not made, so the component does nothing and its script
/// calls return their failure values.
static class PhysicsUnsupported
{
	/// A shape kind only some backends have, which this one lacks.
	public static bool LacksShape(PhysicsFeatures features, ShapeKind shape) =>
		((shape == .Heightfield) && !features.Heightfields) || ((shape == .Plane) && !features.Planes);

	public static StringView ShapeName(ShapeKind shape) => (shape == .Plane) ? "plane" : "heightfield";

	public static StringView JointKindName(JointKind kind)
	{
		switch (kind)
		{
		case .Fixed: return "fixed";
		case .Point: return "point";
		case .Hinge: return "hinge";
		case .Slider: return "slider";
		case .Distance: return "distance";
		}
	}

	public static void RigidBody(StringView backend, PhysicsFeatures features, RigidBodyComponent* component, String outWhy)
	{
		if (LacksShape(features, component.Shape))
			outWhy.AppendF("The '{}' physics backend has no {} shape: this body is left out.", backend, ShapeName(component.Shape));
		else if (component.ContinuousCollision && !features.ContinuousCollision)
			outWhy.AppendF("The '{}' physics backend has no continuous collision: this body runs without it.", backend);
	}

	public static void Collider(StringView backend, PhysicsFeatures features, ColliderComponent* component, String outWhy)
	{
		if (LacksShape(features, component.Shape))
			outWhy.AppendF("The '{}' physics backend has no {} shape: this collider is left out.", backend, ShapeName(component.Shape));
	}

	public static void Joint(StringView backend, PhysicsFeatures features, JointComponent* component, String outWhy)
	{
		if (!features.HasJoint(component.Kind))
			outWhy.AppendF("The '{}' physics backend has no {} joint: this joint is not made.", backend, JointKindName(component.Kind));
	}

	public static void Character(StringView backend, PhysicsFeatures features, String outWhy)
	{
		if (!features.CharacterController)
			outWhy.AppendF("The '{}' physics backend has no character controller: this character is not made.", backend);
	}
}
