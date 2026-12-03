using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Render;
using Sedulous.Scene;

namespace Sedulous.Engine.Animation;

/// What the animation managers share: naming the meshes a player poses.
///
/// Both the clip and the graph managers do exactly this, and the instanced one does its own
/// version over the instanced pool, so the target list lives here rather than being written
/// out twice.
static class AnimationFeed
{
	/// The target list, by stable id. The same shape for every animation component, so a
	/// scene written by one reads the same as a scene written by the other; the instanced one
	/// keys it "targets", as its field is named.
	public static void SerializeTargets(ISerializer ar, List<EntityRef> targets,
		String key = "meshEntities")
	{
		ar.Key(key);
		uint32 count = (uint32)targets.Count;
		ar.BeginArray(ref count);
		if (ar.Mode == .Read)
		{
			targets.Clear();
			targets.Reserve((int)count);
			for (uint32 i < count)
			{
				var id = Guid();
				SerializeValue(ar, ref id);
				targets.Add(EntityRef(id));
			}
		}
		else
		{
			for (int i < targets.Count)
			{
				var id = targets[i].Id;
				SerializeValue(ar, ref id);
			}
		}
		ar.EndArray();
	}
}

/// Which animator posed each mesh at its last update: what an animator manager answers
/// ISkinningPaletteSource from, so a mesh holds no pointer into the animator's player.
/// Recorded afresh each frame (Begin, Record, End); its Version changes when the meshes posed
/// differ from the last frame's, or a posed mesh's palette comes or goes with its animator's
/// player evaluating (ISkinningPaletteSource.PosedVersion).
class PosedMeshes
{
	private struct Posed
	{
		public EntityHandle Mesh;
		public EntityHandle Animator;
		/// Its animator's player has matrices to give: until it first evaluates (its skeleton or
		/// clips still loading) the mesh is posed with no palette, which reads as not posed.
		public bool Evaluated;

		public this(EntityHandle mesh, EntityHandle animator, bool evaluated)
		{
			Mesh = mesh;
			Animator = animator;
			Evaluated = evaluated;
		}
	}

	/// By the mesh's entity index; the whole handle kept, so a reused slot reads as unposed.
	private Dictionary<uint32, Posed> mByMesh = new .() ~ delete _;
	/// Last frame's, while this frame's are recorded.
	private Dictionary<uint32, Posed> mPrevious = new .() ~ delete _;
	/// This frame's that last frame posed too.
	private int mKept = 0;
	private uint64 mVersion = 0;

	/// Changes whenever a mesh starts or stops being posed, or its palette comes or goes; the
	/// same meshes posed again (by whichever animator) leave it.
	public uint64 Version => mVersion;

	/// Starts a frame's recording: last frame's meshes are kept aside to compare with.
	public void Begin()
	{
		Swap!(mByMesh, mPrevious);
		mByMesh.Clear();
		mKept = 0;
	}

	/// `evaluated`: the animator's player has matrices to give (Posed.Evaluated).
	public void Record(EntityHandle mesh, EntityHandle animator, bool evaluated = true)
	{
		// A second animator naming it this frame.
		let again = mByMesh.TryGetValue(mesh.Index, let now) && (now.Mesh == mesh);
		mByMesh[mesh.Index] = Posed(mesh, animator, evaluated);
		if (again)
			return;
		if (mPrevious.TryGetValue(mesh.Index, let was) && (was.Mesh == mesh))
		{
			mKept++;
			if (was.Evaluated != evaluated)
				mVersion++; // its palette arrived (or went) with no mesh starting or stopping
		}
		else
			mVersion++; // starts being posed
	}

	/// Ends the frame's recording.
	public void End()
	{
		if (mKept < mPrevious.Count)
			mVersion++; // one of last frame's is posed no longer
	}

	/// The animator that posed `mesh` at its last update, or Invalid.
	public EntityHandle AnimatorOf(EntityHandle mesh)
	{
		if (mByMesh.TryGetValue(mesh.Index, let posed) && (posed.Mesh == mesh))
			return posed.Animator;
		return EntityHandle.Invalid;
	}

	/// Records the meshes the animator on `owner` poses: its own entity's when it names none,
	/// otherwise every named target resolved afresh (an id becomes a live handle each frame, so
	/// a target destroyed and respawned is picked up).
	/// `evaluated`: the animator's player has matrices to give.
	public void RecordAll(Scene scene, MeshComponentManager meshes, EntityHandle owner, List<EntityRef> targets,
		bool evaluated)
	{
		if (targets.IsEmpty)
		{
			RecordOne(meshes, owner, owner, evaluated);
			return;
		}
		for (let target in targets)
			RecordOne(meshes, scene.FindEntity(target.Id), owner, evaluated);
	}

	private void RecordOne(MeshComponentManager meshes, EntityHandle mesh, EntityHandle owner, bool evaluated)
	{
		if (mesh.IsAssigned && meshes.Has(mesh))
			Record(mesh, owner, evaluated);
	}
}
