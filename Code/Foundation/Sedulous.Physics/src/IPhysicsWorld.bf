using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Physics;

/// A physics world: what a backend's world does, whatever library runs it (PhysicsWorld is the
/// Jolt backend's). Bodies, shapes, joints and characters are handles the world made; only it
/// reads their bits. The owner deletes it as an object (`delete (Object)world`).
interface IPhysicsWorld
{
	/// The id of the backend that made the world ("jolt"), as a cooked shape's cache names it.
	StringView BackendId { get; }

	void SetGravity(Float3 gravity);
	Float3 Gravity { get; }
	void Step(float deltaTime, int32 collisionSteps = 1);

	ShapeHandle CreateShape(ShapeDesc desc);
	void DestroyShape(ShapeHandle id);
	int ShapeCount { get; }

	BodyId CreateBody(BodyDesc desc);
	void DestroyBody(BodyId id);
	int BodyCount { get; }
	float BodyMass(BodyId id);
	void GetBodyTransform(BodyId id, out Float3 outPosition, out Quaternion outRotation);
	bool IsBodyActive(BodyId id);
	void SetBodyTransform(BodyId id, Float3 position, Quaternion rotation);
	void MoveKinematic(BodyId id, Float3 position, Quaternion rotation, float deltaTime);
	MotionKind MotionOf(BodyId id);
	void SetLinearVelocity(BodyId id, Float3 velocity);
	Float3 LinearVelocity(BodyId id);
	void AddImpulse(BodyId id, Float3 impulse);
	void AddForce(BodyId id, Float3 force);
	bool IsActive(BodyId id);
	uint64 UserData(BodyId id);

	bool RayCast(Float3 from, Float3 direction, float maxDistance, out RayHit outHit,
		uint32 groupMask = 0xFFFFFFFF, bool skipTriggers = false, uint64? ignoreUserData = null);
	void QueryPoint(Float3 point, List<BodyId> outBodies, uint32 groupMask = 0xFFFFFFFF);
	void ShapeOverlap(QueryShape shape, Float3 position, Quaternion rotation,
		List<BodyId> outBodies, uint32 groupMask = 0xFFFFFFFF);
	bool ShapeCast(QueryShape shape, Float3 from, Quaternion rotation, Float3 direction,
		float maxDistance, out RayHit outHit, uint32 groupMask = 0xFFFFFFFF, uint64? ignoreUserData = null);

	void DrainContacts(List<ContactEvent> outEvents);

	CharacterId CreateCharacter(CharacterDesc desc);
	void DestroyCharacter(CharacterId id);
	void SetCharacterVelocity(CharacterId id, Float3 velocity);
	Float3 CharacterVelocity(CharacterId id);
	void SetCharacterStrength(CharacterId id, float strength);
	void UpdateCharacter(CharacterId id, float deltaTime);
	Float3 CharacterPosition(CharacterId id);
	void SetCharacterPosition(CharacterId id, Float3 position);
	Float3 CharacterGroundNormal(CharacterId id);
	CharacterGround GetCharacterGround(CharacterId id);

	JointId CreateJoint(JointDesc desc);
	void DestroyJoint(JointId id);
	bool JointHolds(JointId id, BodyId body);
	void SetJointMotor(JointId id, bool enabled, float targetVelocity);
}
