using System;
using System.Collections;

namespace Sedulous.Render;

/// A run's per instance record in the pass's layout: sixteen bytes in every pass (the draw
/// offsets, the forward's with the material's row, or the pick's with the entity).
struct MergedInstance
{
	public uint32[4] Words = .();

	public this() {}
}

/// A pass's instanced runs, joined where they record the same commands. Meshes batch by material,
/// but many draws do not differ by it: the depth prepass, the shadows and the pick bind no material
/// for a plain opaque mesh, so objects each with a material of their own resolve to draws that
/// differ only in which instances they read, and are one draw here. What a run resolved to is
/// compared rather than its materials, so anything a material does change (its faces, a cut-out, a
/// depth program of its own) keeps its runs apart. The forward's runs join the same way where the
/// material's constants come from the material table: only its textures are bound.
///
/// Used from one thread, a pass at a time, and kept for its capacity: Clear, then for each run
/// Open, resolve its draws into the list Open answers (no instances yet), Join, and Add its
/// instances to the group; then Place each group's instances and Emit.
class InstancedDrawMerger
{
	private struct Group
	{
		public int FirstDraw = 0;
		public int DrawCount = 0;
		/// The next group whose draws hash alike, or -1.
		public int32 NextOfHash = -1;
		public uint32 Count = 0;
		public uint32 Written = 0;
		public uint32 ByteOffset = 0;
		public MergedInstance* At = null;

		public this() {}
	}

	private struct Entry
	{
		public int32 Group;
		public MergedInstance Instance;
	}

	private List<ResolvedDraw> mDraws = new .() ~ delete _;
	private List<Group> mGroups = new .() ~ delete _;
	private Dictionary<uint64, int32> mGroupByHash = new .() ~ delete _;
	private List<Entry> mEntries = new .() ~ delete _;
	private int mOpenFirst = 0;

	public void Clear()
	{
		mDraws.Clear();
		mGroups.Clear();
		mGroupByHash.Clear();
		mEntries.Clear();
		mOpenFirst = 0;
	}

	/// Starts a run: its draws (one per submesh range) are resolved into the returned list.
	public List<ResolvedDraw> Open()
	{
		mOpenFirst = mDraws.Count;
		return mDraws;
	}

	/// The group the opened run belongs to, a new one when none records the same; -1 when the run
	/// resolved to nothing.
	public int32 Join()
	{
		let length = mDraws.Count - mOpenFirst;
		if (length == 0)
			return -1;
		let hash = Hash(mOpenFirst, length);
		int32 head = -1;
		if (mGroupByHash.TryGetValue(hash, let found))
			head = found;
		for (var g = head; g >= 0; g = mGroups[g].NextOfHash)
		{
			let group = mGroups[g];
			if (Same(mOpenFirst, group.FirstDraw, length, group.DrawCount))
			{
				mDraws.RemoveRange(mOpenFirst, length); // the run is the group's already
				return g;
			}
		}
		var added = Group();
		added.FirstDraw = mOpenFirst;
		added.DrawCount = length;
		added.NextOfHash = head;
		mGroups.Add(added);
		let id = (int32)(mGroups.Count - 1);
		mGroupByHash[hash] = id;
		return id;
	}

	/// As Join, but only the group before it can take the run, so draws whose order is seen keep
	/// it: instances of one draw are drawn in theirs.
	public int32 JoinLast()
	{
		let length = mDraws.Count - mOpenFirst;
		if (length == 0)
			return -1;
		if (!mGroups.IsEmpty)
		{
			let last = mGroups.Back;
			if (Same(mOpenFirst, last.FirstDraw, length, last.DrawCount))
			{
				mDraws.RemoveRange(mOpenFirst, length); // the run is the group's already
				return (int32)(mGroups.Count - 1);
			}
		}
		var added = Group();
		added.FirstDraw = mOpenFirst;
		added.DrawCount = length;
		added.NextOfHash = -1;
		mGroups.Add(added);
		return (int32)(mGroups.Count - 1);
	}

	/// Adds an instance to a group, after those already in it: the depth prepass's and the
	/// shadows' record.
	public void Add(int32 group, MeshDrawOffsets record)
	{
		var copy = record;
		AddRecord(group, &copy, sizeof(MeshDrawOffsets));
	}

	/// Adds an instance to a group, after those already in it: the forward's record with its
	/// material's row.
	public void Add(int32 group, MeshTableDrawOffsets record)
	{
		var copy = record;
		AddRecord(group, &copy, sizeof(MeshTableDrawOffsets));
	}

	/// Adds an instance to a group, after those already in it: the depth prepass's and the
	/// shadows' record with its material's row and cut-out threshold.
	public void Add(int32 group, MeshDepthTableDrawOffsets record)
	{
		var copy = record;
		AddRecord(group, &copy, sizeof(MeshDepthTableDrawOffsets));
	}

	/// Adds an instance to a group, after those already in it: a record already in its sixteen
	/// bytes.
	public void Add(int32 group, MergedInstance record)
	{
		var copy = record;
		AddRecord(group, &copy, sizeof(MergedInstance));
	}

	/// Adds an instance to a group, after those already in it: the pick's record.
	public void Add(int32 group, MeshPickDrawOffsets record)
	{
		var copy = record;
		AddRecord(group, &copy, sizeof(MeshPickDrawOffsets));
	}

	public uint32 GroupCount => (uint32)mGroups.Count;

	public uint32 CountOf(int32 group) => mGroups[group].Count;

	/// Where the group's instances go: room for CountOf records, and their offset in the buffer the
	/// draws bind. A group given none is not drawn.
	public void Place(int32 group, void* at, uint32 byteOffset)
	{
		mGroups[group].At = (MergedInstance*)at;
		mGroups[group].ByteOffset = byteOffset;
	}

	/// Writes every placed group's instances and appends its draws, each reading the group's
	/// instances. Answers how many draws it appended.
	public uint32 Emit(List<ResolvedDraw> outDraws)
	{
		for (let entry in mEntries)
		{
			let group = &mGroups[entry.Group];
			if (group.At != null)
				group.At[group.Written++] = entry.Instance;
		}
		uint32 emitted = 0;
		for (let group in mGroups)
		{
			if (group.At == null)
				continue;
			for (int d < group.DrawCount)
			{
				var draw = mDraws[group.FirstDraw + d];
				draw.DrawOffset = group.ByteOffset;
				draw.InstanceCount = group.Count;
				outDraws.Add(draw);
				emitted++;
			}
		}
		return emitted;
	}

	private void AddRecord(int32 group, void* record, int size)
	{
		Runtime.Assert(size == sizeof(MergedInstance), "a pass's instance record is sixteen bytes");
		var entry = Entry();
		entry.Group = group;
		Internal.MemCpy(&entry.Instance, record, size);
		mEntries.Add(entry);
		mGroups[group].Count++;
	}

	private uint64 Hash(int first, int length)
	{
		uint64 hash = 1469598103934665603UL;
		void Mix(uint64 value)
		{
			hash = (hash ^ value) &* 1099511628211UL;
		}
		for (int i = first; i < first + length; i++)
		{
			let d = mDraws[i];
			Mix(d.Pso.Key);
			Mix(d.MaterialSet.Key);
			Mix(d.VertexBuffer0.Key);
			Mix(d.VertexOffset0);
			Mix(d.IndexBuffer.Key);
			Mix(d.IndexOffset);
			Mix(d.IndexCount);
		}
		return hash;
	}

	private bool Same(int a, int b, int lengthA, int lengthB)
	{
		if (lengthA != lengthB)
			return false;
		for (int i < lengthA)
		{
			if (!SameButInstances(mDraws[a + i], mDraws[b + i]))
				return false;
		}
		return true;
	}

	/// Every field of a draw but the instances it reads (DrawOffset and InstanceCount).
	private static bool SameButInstances(ResolvedDraw a, ResolvedDraw b)
	{
		return (a.Pso == b.Pso) && (a.ViewSet == b.ViewSet) && (a.ViewOffset == b.ViewOffset)
			&& (a.ViewDynamic == b.ViewDynamic) && (a.DrawSet == b.DrawSet) && (a.DrawDynamic == b.DrawDynamic)
			&& (a.MaterialSet == b.MaterialSet) && (a.ClusterSet == b.ClusterSet)
			&& (a.AlphaThreshold == b.AlphaThreshold) && (a.VertexBuffer0 == b.VertexBuffer0)
			&& (a.VertexOffset0 == b.VertexOffset0) && (a.VertexBuffer1 == b.VertexBuffer1)
			&& (a.VertexOffset1 == b.VertexOffset1) && (a.IndexBuffer == b.IndexBuffer)
			&& (a.IndexOffset == b.IndexOffset) && (a.IndexFormat == b.IndexFormat) && (a.IndexCount == b.IndexCount);
	}
}
