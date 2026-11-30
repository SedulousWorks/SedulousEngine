using System;
using Sedulous.Core;
using recastnavigation_Beef;

namespace Sedulous.Navigation;

/// A crowd bound to ONE mesh: agents steer toward their own targets and avoid one another.
///
/// The mesh is BORROWED and must outlive the crowd. One crowd per mesh, because the backend
/// builds its internal query against a single one.
class NavigationCrowd
{
	/// How far around itself an agent looks for neighbours, and how far ahead it optimises
	/// its corridor, both as multiples of its own radius.
	private const float cCollisionQueryRadii = 12.0f;
	private const float cPathOptimizationRadii = 30.0f;
	/// How hard agents push apart, and which of the backend's avoidance presets they use.
	private const float cSeparationWeight = 2.0f;
	private const uint8 cObstacleAvoidanceType = 3;

	private dtCrowdHandle mCrowd = default;
	/// Each live agent's index in the backend's crowd. The backend gives a removed agent's index to
	/// the next one added, so callers hold these handles, never the index.
	private HandlePool<NavigationAgentTag, int32> mAgents = new .() ~ delete _;

	public this(NavigationMesh mesh, int32 maxAgents, float maxAgentRadius)
	{
		if ((mesh == null) || !mesh.IsValid || (maxAgents <= 0))
			return;

		let crowd = C_dtAllocCrowd();
		if (crowd == default)
			return;

		let radius = (maxAgentRadius > 0.0f) ? maxAgentRadius : 0.6f;
		if (C_dtCrowdInit(crowd, maxAgents, radius, mesh.NativeHandle) == 0)
		{
			C_dtFreeCrowd(crowd);
			return;
		}
		mCrowd = crowd;
	}

	public ~this()
	{
		if (mCrowd != default)
			C_dtFreeCrowd(mCrowd);
	}

	public bool IsValid => mCrowd != default;

	/// Adds an agent, SNAPPED to the nearest polygon. Invalid when the crowd is full, the spawn is
	/// off the mesh, or the crowd itself never came up.
	public NavigationAgentId AddAgent(Float3 position, NavigationAgentParams parameters)
	{
		if (mCrowd == default)
			return .Invalid;

		var ap = dtCrowdAgentParams();
		FillParams(ref ap, parameters);
		ap.separationWeight = cSeparationWeight;
		ap.obstacleAvoidanceType = cObstacleAvoidanceType;

		float[3] pos = .(position.X, position.Y, position.Z);
		let index = C_dtCrowdAddAgent(mCrowd, &pos[0], &ap);
		return (index >= 0) ? mAgents.Allocate(index) : .Invalid;
	}

	public void RemoveAgent(NavigationAgentId id)
	{
		let agentId = Find(id);
		if ((mCrowd != default) && (agentId >= 0))
		{
			C_dtCrowdRemoveAgent(mCrowd, agentId);
			mAgents.Free(id);
		}
	}

	/// The agent's index in the backend's crowd, or minus one for an id that is not live (removed,
	/// or another crowd's).
	private int32 Find(NavigationAgentId id)
	{
		let index = mAgents.Get(id);
		return (index != null) ? *index : -1;
	}

	/// Updates a LIVE agent's steering profile without removing and re-adding it, which is how
	/// a speed changes mid stride.
	///
	/// The avoidance preset the add configured is KEPT: only what the profile names is written,
	/// the behaviour flags included.
	public void SetAgentParams(NavigationAgentId id, NavigationAgentParams parameters)
	{
		let agentId = Find(id);
		if (!IsAgentValid(id))
			return;

		var ap = dtCrowdAgentParams();
		C_dtCrowdAgentGetParams(mCrowd, agentId, &ap);
		FillParams(ref ap, parameters);
		C_dtCrowdUpdateAgentParameters(mCrowd, agentId, &ap);
	}

	private static void FillParams(ref dtCrowdAgentParams ap, NavigationAgentParams parameters)
	{
		ap.radius = parameters.Radius;
		ap.height = parameters.Height;
		ap.maxSpeed = parameters.MaxSpeed;
		ap.maxAcceleration = parameters.MaxAcceleration;
		// Both ranges scale with the agent, so a large one looks further ahead than a small
		// one rather than every agent sharing one distance.
		ap.collisionQueryRange = parameters.Radius * cCollisionQueryRadii;
		ap.pathOptimizationRange = parameters.Radius * cPathOptimizationRadii;
		ap.updateFlags = UpdateFlags(parameters);
	}

	/// The crowd behaviours an agent runs: always the path smoothing, and the avoidance and
	/// separation unless it goes straight where it is sent.
	private static uint8 UpdateFlags(NavigationAgentParams parameters)
	{
		var flags = (int32)dtCrowdUpdateFlags.DT_CROWD_ANTICIPATE_TURNS
			| (int32)dtCrowdUpdateFlags.DT_CROWD_OPTIMIZE_VIS
			| (int32)dtCrowdUpdateFlags.DT_CROWD_OPTIMIZE_TOPO;
		if (parameters.AvoidOthers)
			flags |= (int32)dtCrowdUpdateFlags.DT_CROWD_OBSTACLE_AVOIDANCE
				| (int32)dtCrowdUpdateFlags.DT_CROWD_SEPARATION;
		return (uint8)flags;
	}

	/// Steers an agent toward a target, SNAPPED to the nearest polygon. False when the agent
	/// is not live or the target has no polygon within the search box.
	public bool SetTarget(NavigationAgentId id, Float3 target)
	{
		let agentId = Find(id);
		if ((mCrowd == default) || (agentId < 0))
			return false;

		// The CROWD'S OWN query and filter, so the snap lands on exactly the polygon the crowd
		// will then steer against: a separate query could round differently at a tile seam.
		let query = C_dtCrowdGetNavMeshQuery(mCrowd);
		let filter = C_dtCrowdGetFilter(mCrowd, 0);
		if ((query == default) || (filter == default))
			return false;

		float[3] halfExtents = .();
		C_dtCrowdGetQueryHalfExtents(mCrowd, &halfExtents[0]);

		float[3] pos = .(target.X, target.Y, target.Z);
		float[3] nearest = .();
		dtPolyRef reference = 0;
		let status = C_dtNavMeshQueryFindNearestPoly(query, &pos[0], &halfExtents[0], filter,
			&reference, &nearest[0]);
		if ((C_dtStatusFailed(status) != 0) || (reference == 0))
			return false;

		return C_dtCrowdRequestMoveTarget(mCrowd, agentId, reference, &nearest[0]) != 0;
	}

	/// Drives the agent at `velocity` (metres a second, the crowd's space) instead of to a
	/// point: no path, the crowd keeps it on the navmesh and, if it avoids others, out of their
	/// way (a player's stick). False when the agent is not live.
	public bool SetVelocity(NavigationAgentId id, Float3 velocity)
	{
		let agentId = Find(id);
		if ((mCrowd == default) || (agentId < 0))
			return false;
		float[3] v = .(velocity.X, velocity.Y, velocity.Z);
		return C_dtCrowdRequestMoveVelocity(mCrowd, agentId, &v[0]) != 0;
	}

	public void ClearTarget(NavigationAgentId id)
	{
		let agentId = Find(id);
		if ((mCrowd != default) && (agentId >= 0))
			C_dtCrowdResetMoveTarget(mCrowd, agentId);
	}

	/// A step of no time is skipped: the backend divides by it.
	public void Update(float deltaTime)
	{
		if ((mCrowd != default) && (deltaTime > 0.0f))
			C_dtCrowdUpdate(mCrowd, deltaTime, null);
	}

	public bool IsAgentValid(NavigationAgentId id)
	{
		let agentId = Find(id);
		if ((mCrowd == default) || (agentId < 0))
			return false;
		return C_dtCrowdAgentIsActive(mCrowd, agentId) != 0;
	}

	public Float3 AgentPosition(NavigationAgentId id)
	{
		let agentId = Find(id);
		if (!IsAgentValid(id))
			return .(0, 0, 0);
		float[3] pos = .();
		C_dtCrowdAgentGetPosition(mCrowd, agentId, &pos[0]);
		return .(pos[0], pos[1], pos[2]);
	}

	public Float3 AgentVelocity(NavigationAgentId id)
	{
		let agentId = Find(id);
		if (!IsAgentValid(id))
			return .(0, 0, 0);
		float[3] vel = .();
		C_dtCrowdAgentGetVelocity(mCrowd, agentId, &vel[0]);
		return .(vel[0], vel[1], vel[2]);
	}

	/// The agent's internals, remapped onto OUR stable contract: the state machine, how far
	/// its move request has got, what speed the crowd intends, and how much path is left.
	///
	/// This is the debugging window into why an agent is or is not moving.
	public NavigationAgentState AgentState(NavigationAgentId id)
	{
		let agentId = Find(id);
		var state = NavigationAgentState();
		if (!IsAgentValid(id))
			return state;

		state.Valid = true;

		switch ((dtCrowdAgentState)C_dtCrowdAgentGetState(mCrowd, agentId))
		{
		case .DT_CROWDAGENT_STATE_WALKING: state.State = .Walking;
		case .DT_CROWDAGENT_STATE_OFFMESH: state.State = .OffMesh;
		default: state.State = .Invalid;
		}

		switch ((dtMoveRequestState)C_dtCrowdAgentGetTargetState(mCrowd, agentId))
		{
		case .DT_CROWDAGENT_TARGET_NONE: state.TargetState = .None;
		case .DT_CROWDAGENT_TARGET_VALID: state.TargetState = .Valid;
		case .DT_CROWDAGENT_TARGET_VELOCITY: state.TargetState = .Velocity;
		case .DT_CROWDAGENT_TARGET_FAILED: state.TargetState = .Failed;
		// Requesting, waiting for the queue and waiting for the path are all IN FLIGHT: the
		// difference between them is the backend's business rather than a caller's.
		default: state.TargetState = .Requesting;
		}

		state.DesiredSpeed = C_dtCrowdAgentGetDesiredSpeed(mCrowd, agentId);
		state.CornerCount = C_dtCrowdAgentGetCornerCount(mCrowd, agentId);
		return state;
	}
}
