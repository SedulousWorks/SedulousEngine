using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Physics;

/// What a backend's worlds support. Anything not listed is what every backend has: bodies of the
/// three motion kinds, boxes, spheres, capsules, cooked hulls and meshes, compounds, triggers,
/// the queries and contact events.
struct PhysicsFeatures
{
	/// CreateCharacter and the calls on a character.
	public bool CharacterController = false;
	/// Bit JointKind: that kind of joint.
	public uint32 JointKinds = 0;
	/// BodyDesc.ContinuousCollision.
	public bool ContinuousCollision = false;
	/// ShapeKind.Heightfield.
	public bool Heightfields = false;
	/// ShapeKind.Plane.
	public bool Planes = false;
	/// A convex hull's most corners; nought is no limit.
	public uint32 MaxHullPoints = 0;
	/// A mesh's most material slots; nought is no limit.
	public uint32 MaxMaterialSlots = 0;

	public this() {}

	public bool HasJoint(JointKind kind) => ((JointKinds >> (uint32)kind) & 1) != 0;

	/// Every joint kind's bit.
	public static uint32 AllJoints => ((uint32)1 << ((uint32)JointKind.Distance + 1)) - 1;
}

/// A physics backend: a library that runs worlds (Jolt, Box3D). It says what it supports and
/// makes worlds. The engine asks a backend's features, never its id, before it relies on
/// something only some backends have.
interface IPhysicsBackend
{
	/// Its id ("jolt", "box3d"): what its worlds' BackendId and its cooked caches name.
	StringView Id { get; }
	PhysicsFeatures Features { get; }
	/// A new world, the caller's (deleted as an object); null when it cannot make one.
	IPhysicsWorld CreateWorld(PhysicsWorldSettings settings);
}

/// The backends registered; a scene's world comes from the active one.
static class PhysicsBackends
{
	/// Owned, in the order registered.
	private static List<IPhysicsBackend> sBackends = new .() ~ { for (let backend in _) delete (Object)backend; delete _; };
	private static String sActive = new .() ~ delete _;

	/// Adds `backend` and TAKES it, replacing (and deleting) one with its id. The first registered
	/// is active until another is chosen.
	public static void Register(IPhysicsBackend backend)
	{
		if (backend == null)
			return;
		for (int i < sBackends.Count)
		{
			if (sBackends[i].Id == backend.Id)
			{
				delete (Object)sBackends[i];
				sBackends[i] = backend;
				return;
			}
		}
		sBackends.Add(backend);
		if (sActive.IsEmpty)
			sActive.Set(backend.Id);
	}

	/// Removes and deletes the backend `id`; false when there is none. When it was active, the
	/// first left becomes active.
	public static bool Unregister(StringView id)
	{
		for (int i < sBackends.Count)
		{
			if (sBackends[i].Id == id)
			{
				let wasActive = sActive == id;
				delete (Object)sBackends[i];
				sBackends.RemoveAt(i);
				if (wasActive)
				{
					sActive.Clear();
					if (!sBackends.IsEmpty)
						sActive.Set(sBackends[0].Id);
				}
				return true;
			}
		}
		return false;
	}

	/// The backend `id`, or null.
	public static IPhysicsBackend Find(StringView id)
	{
		for (let backend in sBackends)
		{
			if (backend.Id == id)
				return backend;
		}
		return null;
	}

	/// Makes `id` the backend new worlds come from; false (nothing changes) when it is not
	/// registered.
	public static bool SetActive(StringView id)
	{
		if (Find(id) == null)
			return false;
		sActive.Set(id);
		return true;
	}

	/// The backend new worlds come from, or null when none is registered.
	public static IPhysicsBackend Active => Find(sActive);
}

/// The Jolt backend: PhysicsWorld's worlds, every feature.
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
