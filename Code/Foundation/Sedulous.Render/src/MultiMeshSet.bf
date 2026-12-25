using System.Collections;
using Sedulous.RHI;

namespace Sedulous.Render;

/// One instanced SET's persistent GPU state, keyed by the component's own stable id.
///
/// The instance data is N BUFFERED, one region per frame in flight, so a runtime change can
/// rewrite this frame's region while the GPU still reads the previous frame's. That is what
/// makes even a per frame dynamic crowd hazard free without a wait. Each region has set one bind
/// groups of its own; a draw binds this frame's, at its offsets part by a dynamic offset.
///
/// A static set uploads once and then costs nothing per frame, which is the whole point of
/// keeping the buffer rather than filling one each frame.
class MultiMeshSet
{
	/// An upper bound on the frames in flight, for the per region arrays.
	public const int cMaxFramesInFlight = 4;

	public BufferHandle InstanceBuffer = .Invalid;
	/// Its InstanceSet blocks (the fade window, the instance count, the pick id, the material's
	/// row), rewritten each frame the set draws: `Blocks` view slots per region, the first for the
	/// set's own material and one for each of its submesh slots (MeshRenderer.SetBlockMaterial),
	/// which differ by the row alone. Each block has a bind group.
	public BufferHandle SetBuffer = .Invalid;
	public uint32 Blocks = 0;
	/// Region by block, then block.
	public List<BindGroupHandle> Groups = new .() ~ delete _;
	/// The material row each block holds this frame.
	public List<uint32> Rows = new .() ~ delete _;
	/// This frame's region.
	public uint32 Region = 0;

	/// This frame's group for `block`: invalid when there is none.
	public BindGroupHandle Group(uint32 block)
	{
		let at = (int)Region * (int)Blocks + (int)block;
		return (at < Groups.Count) ? Groups[at] : .Invalid;
	}

	/// Instances per region.
	public uint32 Capacity = 0;
	/// Live instances this frame.
	public uint32 Count = 0;

	/// PER REGION: the component version its bytes hold, nought meaning never, versions
	/// starting at one, and how many instances were written with it.
	///
	/// A region is rewritten when either falls behind what the frame's item asks for: a new
	/// version, or a draw count that has grown past what this region holds, which a distance
	/// fade opening up within the rounded capacity does. Without the count, the tail draws
	/// whatever that region held before, and since it differs per region, the set flickers.
	public uint32[cMaxFramesInFlight] RegionVersion;
	public uint32[cMaxFramesInFlight] RegionCount;
	/// The last frame this set was extracted, for eviction.
	public uint32 LastFrame = 0;

	/// A skinned crowd needs a PER SET offsets buffer, refilled each frame with the per
	/// instance bone bases; the shared ramp's are always nought. Only allocated when skinned.
	/// Each frame in flight's region holds the forward's offsets, then the same instances in the
	/// pick pass's layout ({i, bone base, nought, nought}: the ids nought, so the set picks as its
	/// InstanceSet's entity), OffsetsCapacity entries each: a multiple of sixteen, so every part
	/// starts on the strictest storage offset alignment.
	public BufferHandle OffsetsBuffer = .Invalid;
	/// Instances in each part of a region.
	public uint32 OffsetsCapacity = 0;
	/// This frame's forward part's byte offset, rewritten every frame.
	public uint32 OffsetsByteOffset = 0;
	/// Whether it drew skinned this frame, which is to say whether it has a pose pool.
	public bool Skinned = false;
	/// The offsets buffer and window the bind groups bind (the set's own offsets when skinned,
	/// the shared ramp when not): the groups are made again when either changes.
	public BufferHandle GroupsOffsets = .Invalid;
	/// The material table they bind, likewise.
	public BufferHandle GroupsMaterials = .Invalid;
	public uint64 GroupsWindow = 0;
}
