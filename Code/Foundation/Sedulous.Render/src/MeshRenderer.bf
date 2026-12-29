using System;
using Sedulous.Profiler;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.RHI;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// The renderer for the mesh categories.
///
/// It owns the forward shader's permutations, the GPU rings and the mesh cache, and records
/// draws for the mesh items it is handed.
///
/// EVERY MESH DRAWS INSTANCED. A run of consecutive draws sharing one mesh and material is issued
/// as one instanced draw, and a lone draw as an instanced draw of one. Each reads the view from a
/// shared per view block and its instances from the instance table (every mesh's record, kept
/// across frames) indexed by the draw's offsets, a storage buffer bound at the draw's own run and
/// read at SV_InstanceID: every instanced draw starts at instance nought, where that index counts
/// from nought on every backend. A transparent draw joins only the one sorted just before it,
/// because its back to front order has to dominate.
class MeshRenderer : Renderer
{
	/// The dynamic offset alignment, which is what a shadow view slot costs.
	private const uint64 cViewSlot = 256;
	/// The view block is larger than one alignment unit, the cascades seeing to that.
	private const uint64 cViewDataSlot = 1024;
	/// The view ring's start; it grows to the frame's views.
	private const uint32 cMinViewSlots = 8;
	/// The per view light budget, the clustering doing the narrowing.
	private const uint32 cMaxLights = RenderLimits.MaxLightsPerView;
	/// One per shadow pass and category run, sized with headroom since a slot is tiny.
	private const uint32 cMaxShadowPasses = 256;
	/// A set not extracted for this many upload frames releases its buffers and bind groups
	/// (the device keeps them for frames in flight), and leaves the pool: per chunk vegetation
	/// sets come and go with the camera, and a set seen once must not pin its buffer for the
	/// rest of the run.
	public const uint32 cMultiMeshEvictFrames = 120;

	/// The instances a set's per region slice holds for `count` live ones: rounded up to a
	/// multiple of 16, so every region's byte offset, capacity times the instance stride, is a
	/// multiple of 16 strides, which covers the strictest storage buffer offset alignment any
	/// backend asks for. An odd count bound region one unaligned and WebGPU refused the bind
	/// group where Vulkan had accepted it.
	public static uint32 MultiMeshRegionCapacity(uint32 count) => (count + 15) & ~15;

	/// The variant flags a material's active effects turn on: an effect group is active while its
	/// gate is above nought in the material's values, and an active effect adds its flag (WIND
	/// for the Wind group). The renderer knows that rule, not what any effect does. A material
	/// with no active effect keeps the variants it had, so a scene without one renders exactly as
	/// it did before effects existed. Read from the shared material: a per entity override of a
	/// gate does not switch the variant (the pipeline is chosen per material), it only changes the
	/// values an already active effect draws with.
	public static ShaderFlags MaterialEffectFlags(Material material)
	{
		ShaderFlags flags = .None;
		if (material == null)
			return flags;
		for (let group in material.EffectGroups)
		{
			if (group.IsActive)
				flags |= group.Flag;
		}
		return flags;
	}
	private const uint32 cMaxLocalShadows = RenderLimits.MaxLocalShadowEntries;
	/// The skinning pool: the staging ring and its device mirror START here and GROW, by
	/// powers of two up to the cap, the first frame that needs more.
	///
	/// Reserving the cap up front cost 128 MB of staging plus 128 MB of VRAM unconditionally,
	/// in a pool that is EMPTY in any scene without skinning. Growth happens in UploadSkinning
	/// before anything has referenced this frame's ring or mirror, so the frame that grows
	/// still skins everything. Each caster's bones are re-emitted per pass, so the usage is the
	/// caster count times its bones times the passes, and the cap is what a stress test needs
	/// at once.
	private const uint32 cInitialBoneMatrices = 1 << 12;
	private const uint32 cMaxBoneMatrices = 1 << 20;

	private const uint64 cShBytes = sizeof(float) * 4 * 9;
	private const uint64 cProbeBufferBytes = 64 * RenderLimits.MaxReflectionProbes;

	private const int cMaxFramesInFlight = 8;

	/// A material instance whose material has not been drawn for this many frames is dropped,
	/// so a stale group stops holding destroyed texture views alive.
	public const uint32 cInstanceEvictFrames = 240;

	private static uint16[4] sCategories = .(RenderCategories.Opaque, RenderCategories.Masked,
		RenderCategories.Transparent, RenderCategories.Distortion);

	/// Where one skinning palette landed in the shared pool, in MATRIX units.
	private struct BoneSlot
	{
		public uint32 Base;
		public uint32 PrevBase;
	}

	/// A palette to upload. The current and previous pointers, and how many matrices the
	/// current holds. A per entity caster writes a current and a previous slab, for the
	/// motion vectors; a crowd's POSE POOL writes only its palettes.
	private struct SkinnedRef
	{
		public Float4x4* Current;
		public Float4x4* Previous;
		public uint32 Count;
		public bool HasPrevious;
	}

	/// The depth prepass's filled instance range, for the forward to reuse.
	private struct InstShare
	{
		public uint64 OffsetsByteOffset;
		public uint32 Count;
	}

	/// One view's set nought group and everything it was built against.
	private struct ViewBindGroupSlot
	{
		public BindGroupHandle Group;
		public uint32 ViewGeneration;
		public uint32 LightGeneration;
		public uint32 LocalGeneration;
		public uint32 BoneGeneration;
		public TextureViewHandle Shadow;
		public uint64 ShadowGeneration;
		public TextureViewHandle Atlas;
		public uint64 AtlasGeneration;
		public uint64 IblGeneration;
		public TextureViewHandle Prefilter;
		public TextureViewHandle ProbeCube;
		public BufferHandle ProbeBuffer;
	}

	/// A material instance and when it was last drawn.
	private struct InstanceEntry
	{
		public MaterialInstance Instance;
		public uint32 LastFrame;
	}

	/// A mesh's own instance of the material in one of its slots, for the properties it sets
	/// for itself alone (MeshRenderData.Overrides).
	private struct OverrideInstance
	{
		public uint64 Scene;
		public uint64 EntityId;
		public uint32 Slot;
		public uint64 MaterialUid;
		/// The overrides' version last applied; meaningless until Applied.
		public uint32 Version;
		public bool Applied;
		/// mFrameClock when a draw last used it.
		public uint32 LastFrame;
		public MaterialInstance Instance;
	}

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private PipelineStateCache mPsoCache;
	private MaterialSystem mMaterials;
	private GpuMeshCache mMeshes ~ delete _;

	private uint32 mFramesInFlight;
	private uint32 mFrameIndex = 0;
	/// A monotonically rising count of frames prepared, which the instance eviction clocks on.
	private uint32 mFrameClock = 0;


	private BindGroupLayoutHandle mViewLayout = .Invalid;
	private BindGroupLayoutHandle mInstanceLayout = .Invalid;
	private BindGroupLayoutHandle mClusterLayout = .Invalid;
	private BindGroupLayoutHandle mShadowViewLayout = .Invalid;

	private PipelineLayoutHandle mShadowPipelineLayoutInstanced = .Invalid;

	/// Built on demand per material set layout, so each material's own layout drives its
	/// pipeline and a custom shader needs no change here at all.
	private Dictionary<uint64, PipelineLayoutHandle> mPipelineLayouts = new .() ~ delete _;
	private Dictionary<uint64, PipelineLayoutHandle> mShadowMaskedLayouts = new .() ~ delete _;

	/// A standard material, used by any draw that carries none. It flows through the same
	/// data driven path as any other, so there is nothing special about the case.
	private Material mDefaultMaterial = null ~ delete _;
	/// Keyed by the material's IDENTITY, never its reference: a reloaded material can land at
	/// the freed address, and a reference keyed instance would serve the dead one's textures.
	private Dictionary<uint64, InstanceEntry> mInstances = new .() ~ delete _;
	/// By (scene, entity, slot), mixed into one key; the entry's own fields tell a collision apart.
	private Dictionary<uint64, OverrideInstance> mOverrideInstances = new .() ~ delete _;

	/// One slot per distinct view block a frame: a view's runs and passes share one.
	private ViewUniformRing mViewRing ~ delete _;
	private DynamicUniformRing mShadowViewRing ~ delete _;
	private DynamicUniformRing mOffsetsRing ~ delete _;
	private DynamicUniformRing mLightRing ~ delete _;
	private DynamicUniformRing mLocalShadowRing ~ delete _;
	/// The skinning STAGING ring, written once a frame and copied to the device.
	private DynamicUniformRing mBoneRing ~ delete _;
	/// The per frame slots the pool is currently sized for.
	private uint32 mBoneSlotsWanted = cInitialBoneMatrices;

	/// A device local mirror of the staging ring. Skinning is read across many passes, the
	/// forward and every cascade, so a host visible buffer would stream the same matrices over
	/// the bus once per read; one copy a frame makes the rest land at device bandwidth.
	private BufferHandle mBoneDevice = .Invalid;
	private uint64 mBoneDeviceBytes = 0;
	/// Bumped on recreation, which invalidates the groups that bind it.
	private uint32 mBoneDeviceGeneration = 0;

	/// This frame's palettes, keyed by their address.
	private Dictionary<int, BoneSlot> mBoneStart = new .() ~ delete _;
	private List<SkinnedRef> mSkinnedScratch = new .() ~ delete _;
	/// A depth like draw's ranges, reused.
	private List<DepthLikeRange> mDepthRanges = new .() ~ delete _;
	/// The pass's runs, joined where they draw alike.
	private InstancedDrawMerger mDrawMerger = new .() ~ delete _;

	/// Every plain mesh's record (world, last frame's world, tint), written once a frame before
	/// any pass and only when it changed; its CPU mirror is the motion history. Every mesh draw
	/// reads it by slot (MeshDrawOffsets.InstanceIndex).
	private InstanceTable mInstanceTable ~ delete _;
	/// Every drawn material's constants, for the shaders that read them there (MATERIAL_TABLE).
	private MaterialTable mMaterialTable ~ delete _;
	/// What set one binds as the material table before the table has a buffer.
	private BufferHandle mNoMaterialsBuffer = .Invalid;
	/// A material's constants, encoded.
	private List<uint8> mConstants = new .() ~ delete _;
	/// The run being resolved.
	private List<MeshDrawOffsets> mRunRecords = new .() ~ delete _;
	/// And in a depth like pass: its draws, what each reads of its material (none for a pick),
	/// and its instances' records.
	private List<ResolvedDraw> mDepthDraws = new .() ~ delete _;
	private List<DepthTableRead> mDepthReads = new .() ~ delete _;
	private List<MergedInstance> mDepthRecords = new .() ~ delete _;
	private uint32 mViewCount = 1;
	/// The offsets ring's slots for this frame's draws (PrepareFrame).
	private uint32 mDrawSlots = 0;
	/// Above this many items whose records the table already held, they refresh across the job
	/// system.
	private const int32 cParallelRefreshItems = 4096;
	/// This frame's items whose records the table already held, refreshed across the job system,
	/// and the slot each wrote (InstanceTable.cNoSlot for none). Kept between frames for their
	/// capacity.
	private List<MeshRenderData> mRefreshItems = new .() ~ delete _;
	private List<uint32> mRefreshed = new .() ~ delete _;
	/// A run whose item has no slot (resolved outside a frame's upload) cannot draw; said once.
	private bool mNoSlotLogged = false;

	/// The camera prepass fills each opaque run's draw offsets (its records' table slots, its
	/// bone bases) once and records the range here; the forward looks it up and REUSES it rather than filling it again.
	/// Keyed by the view and the run's first item: runs of one mesh and material split by their
	/// slot materials, skinning or fade are apart, and each finds its own. Cleared each frame.
	private Dictionary<uint64, InstShare> mInstShareCache = new .() ~ delete _;

	/// This frame's light uploads, one per scene's light list (keyed by the list's address):
	/// every view and pass of a scene reads the same range, so the ring holds each scene's
	/// lights once. Cleared each frame.
	private struct LightUpload
	{
		public uint32 Offset;
		public uint32 Count;
	}
	private Dictionary<int, LightUpload> mLightUploads = new .() ~ delete _;
	/// SetSceneLights: what the light ring is sized for.
	private uint32 mSceneLights = 0;
	/// The first overflow is said once.
	private bool mLightOverflowLogged = false;

	/// The last level selected per view and item, persisted ACROSS frames, which is the point
	/// of hysteresis. Bounded by a cap: on overflow it clears wholesale, which costs at worst
	/// one frame of unsmoothed selection.
	private Dictionary<uint64, uint32> mLodLast = new .() ~ delete _;


	/// One slot per view: views of different scenes bind different environments in one frame.
	private List<ViewBindGroupSlot> mViewBindGroups = new .() ~ delete _;
	/// The CURRENT view's, borrowed from its slot.
	private BindGroupHandle mViewBindGroup = .Invalid;

	/// The frame's writes for the GPU as profiler counters, registered on first use.
	private bool mFrameBytesCounters = false;
	private uint32 mOffsetsBytesCounter = 0;
	private uint32 mInstanceBytesCounter = 0;
	private uint32 mViewBytesCounter = 0;
	private uint32 mLightBytesCounter = 0;
	private uint32 mBoneBytesCounter = 0;
	private uint32 mSceneBytesCounter = 0;
	private uint32 mSceneDrawsCounter = 0;
	/// The frame's mesh scene uploads.
	private uint64 mSceneBytes = 0;
	/// The frame's draws from mesh scenes' batches, every pass.
	private uint32 mSceneDraws = 0;

	private BindGroupHandle mShadowViewBindGroup = .Invalid;
	private uint32 mShadowViewBindGroupGeneration = 0;
	private uint32 mShadowViewBindGroupBoneGeneration = 0;
	private BindGroupHandle mInstanceBindGroup = .Invalid;
	/// The InstanceSet a per frame instanced batch binds: no fade, each instance its own id.
	private BufferHandle mNoFadeSetBuffer = .Invalid;
	private uint32 mInstanceBindGroupGeneration = 0;
	/// The offsets ring's generation mInstanceBindGroup binds.
	private uint32 mInstanceBindGroupOffsetsGeneration = 0;
	/// The material table mInstanceBindGroup binds.
	private BufferHandle mInstanceBindGroupMaterials = .Invalid;

	/// A retained mesh scene's records on the GPU (UploadMeshScene).
	private class RetainedInstances
	{
		public GpuInstanceBuffer Gpu ~ delete _;
		public BindGroupHandle Group = .Invalid;
		public uint32 GroupGeneration = 0;
		/// The offsets ring's, which the group binds too.
		public uint32 GroupOffsetsGeneration = 0;
		/// The material table's, likewise.
		public BufferHandle GroupMaterials = .Invalid;
		public InstanceTableFrameStats Stats = .();
		/// A posed object's bone bases this frame, by object index, valid where `BonesFrame` holds
		/// this frame's clock (UploadSkinning).
		public List<BoneSlot> Bones = new .() ~ delete _;
		public List<uint32> BonesFrame = new .() ~ delete _;

		public this(IDevice device, uint32 framesInFlight)
		{
			Gpu = new .(device, framesInFlight, "mesh.scene.instances");
		}
	}
	/// Each retained mesh scene's records, by its scene (BORROWED keys).
	private Dictionary<MeshScene, RetainedInstances> mMeshScenes = new .() ~ delete _;
	/// The mesh scenes this frame uploads (UploadMeshScenes), whose poses UploadSkinning slots.
	/// BORROWED, and cleared when the frame finishes: a scene forgotten between frames is never
	/// read again.
	private List<MeshScene> mFrameMeshScenes = new .() ~ delete _;
	/// GroupMeshScene's scratch for a skinned batch's level: the members with bones, and those
	/// without.
	private List<uint32> mSceneSkinnedSlots = new .() ~ delete _;
	private List<uint32> mSceneSkinnedObjects = new .() ~ delete _;
	private List<uint32> mSceneBindSlots = new .() ~ delete _;
	private List<uint32> mSceneBindObjects = new .() ~ delete _;
	/// GroupMeshScene's levels of detail, at most.
	private const uint32 cMaxSceneLods = 8;
	/// GroupMeshScene's scratch: the slots and objects of a batch's visible members at one level.
	private List<uint32> mSceneSlots = new .() ~ delete _;
	private List<uint32> mSceneObjects = new .() ~ delete _;
	/// A pass's grouping of a mesh scene: each drawn batch's visible members as member keys
	/// (DrawItemSorter.MemberKey), sorted, every batch in a region of one array.
	private class MeshSceneGrouping
	{
		public struct Run
		{
			/// The scene's batch index.
			public uint32 Batch;
			/// Its region's first key.
			public uint32 Base;
			/// Its visible members.
			public uint32 Count;

			public this(uint32 batch, uint32 regionBase, uint32 count)
			{
				Batch = batch;
				Base = regionBase;
				Count = count;
			}
		}
		/// A part of a run's members culled together (on one thread), and what it kept.
		public struct Chunk
		{
			/// Its run's index in Runs.
			public uint32 RunIndex;
			/// Its first member, and where in the run's region it writes.
			public uint32 First;
			public uint32 Members;
			/// The members it kept, from `First`.
			public uint32 Visible;
			/// The levels it would remember, from `First` in Remembered.
			public uint32 Remembered;

			public this(uint32 run, uint32 first, uint32 members)
			{
				RunIndex = run;
				First = first;
				Members = members;
				Visible = 0;
				Remembered = 0;
			}
		}
		/// A level a batch's member would have remembered (ChooseLod), written once every chunk is
		/// done.
		public struct RememberedLevel
		{
			public uint64 Key;
			public uint32 Level;

			public this(uint64 key, uint32 level)
			{
				Key = key;
				Level = level;
			}
		}
		public List<uint64> Keys = new .() ~ delete _;
		public List<uint64> Scratch = new .() ~ delete _;
		public List<RememberedLevel> Remembered = new .() ~ delete _;
		public List<Run> Runs = new .() ~ delete _;
		public List<Chunk> Chunks = new .() ~ delete _;
		/// The runs as jobs of about cGroupChunkMembers visible members
		/// (DrawItemSorter.SplitByWeight): each job's first, then the count.
		public List<uint32> RunJobs = new .() ~ delete _;
		/// What it was grouped for (a camera view's, shared by its prepass and forward): the
		/// frame's mFrameClock, the view, the scene (BORROWED) and both matrices.
		public uint32 Frame = uint32.MaxValue;
		public RenderView View = null;
		public MeshScene Scene = null;
		public Float4x4 ViewProj = .Identity();
		public Float4x4 ViewMatrix = .Identity();
	}
	/// A mesh scene's batches the batch path draws, each with its region of keys and its chunks:
	/// the same for every pass of a frame, so the frame's first grouping finds them (BatchesFor)
	/// and every other copies them, rather than asking each batch's materials and mesh again.
	private class MeshSceneBatches
	{
		/// Each drawn batch with its region; Count stays 0 (a grouping counts its own).
		public List<MeshSceneGrouping.Run> Runs = new .() ~ delete _;
		public List<MeshSceneGrouping.Chunk> Chunks = new .() ~ delete _;
		/// The chunks as jobs of about cGroupChunkMembers members (DrawItemSorter.SplitByWeight):
		/// each job's first, then the count.
		public List<uint32> ChunkJobs = new .() ~ delete _;
		/// The runs' members, together.
		public uint32 Members = 0;
		/// The mFrameClock they were found in.
		public uint32 Frame = uint32.MaxValue;
		/// What each run's draws differ by from another's of its kind: its materials' places in
		/// the material table, a slot each from FirstValue. By run.
		public List<RunKind> Kinds = new .() ~ delete _;
		public List<SlotValue> SlotValues = new .() ~ delete _;
	}
	/// A run's kinds (BatchKindOf), for the forward and for the depth like passes.
	private struct RunKind
	{
		public uint32 Forward = cNoKind;
		public uint32 Depth = cNoKind;
		public uint32 FirstValue = 0;

		public this() {}
	}
	/// What a slot's material puts in its draws' records: its row and its cut-off.
	private struct SlotValue
	{
		public uint32 Row = 0;
		public float Cutoff = 0.0f;

		public this() {}

		public this(uint32 row, float cutoff)
		{
			Row = row;
			Cutoff = cutoff;
		}
	}
	/// Batches of one kind resolve to the same draws in a pass, but for the instances and the
	/// material rows their records carry: the same mesh, drawn the same way, with materials that
	/// differ by their values alone. Found once a frame, so a pass resolves its first batch of a
	/// kind and adds every other's instances to what that one made. No kind: a material of it
	/// binds a set of its own, and it is resolved by itself.
	private const uint32 cNoKind = 0xFFFFFFFF;
	/// How a material draws, its values apart (MaterialKindOf): kept between frames and checked
	/// against the material each time, as its pipeline can change unannounced.
	private class MaterialKind
	{
		/// Its shader name empty, kept below.
		public PipelineConfig Config;
		public String ShaderName = new .() ~ delete _;
		public String DepthShaderName = new .() ~ delete _;
		public ShaderFlags Effects = .None;
		public BindGroupHandle Textures = .Invalid;
		public bool Depth = false;
		/// DepthKindOf a material of this kind.
		public uint32 DepthKind = cNoKind;
		public uint32 NextOfHash = cNoKind;
	}
	/// The depth kinds below it bind no material (DepthKindOf).
	private const uint32 cPlainDepthKinds = 256;
	/// Material kinds past which they are found anew.
	private const int cMaxMaterialKinds = 4096;
	/// A frame's batch kind (BatchKindOf): the mesh, how it is drawn, and each slot's material
	/// kind with the first slot that has the same material (a depth pass draws a mesh of one
	/// material whole).
	private struct BatchKind
	{
		public StaticMesh Mesh;
		public uint32 Flags;
		/// Into mBatchKindSlots.
		public uint32 FirstSlot;
		public uint32 SlotCount;
		public uint32 NextOfHash;
	}
	/// What a pass's first batch of a kind resolved to: a group of mDrawMerger, and the slot whose
	/// material its records read from the table (`Table`), else the records as they are.
	private struct KindDraw
	{
		public int32 Group;
		public uint32 Slot;
		public bool Table;

		public this(int32 group, uint32 slot, bool table)
		{
			Group = group;
			Slot = slot;
			Table = table;
		}
	}
	/// A kind's draws at one level of detail, category and skinning, in mKindDraws.
	private struct KindDraws
	{
		public uint32 Level;
		public uint16 Category;
		public bool Skinned;
		public uint32 First;
		public uint32 Count;
		/// The kind's draws at another level, category or skinning.
		public uint32 Next;
	}
	/// Members of one batch a pass draws together: at one level of detail, in one category, and
	/// all with bones this frame (`Skinned`) or none.
	private struct SceneBatchDraw
	{
		/// The batch's run, in MeshSceneBatches, and its index in the scene.
		public uint32 Run;
		public uint32 Batch;
		public uint32 Level;
		public uint16 Category;
		/// Its slots draw in several categories: this one's alone.
		public bool Split;
		public bool Skinned;
		public bool Faded;
		/// The members' instance slots, and their objects.
		public Span<uint32> Slots;
		public Span<uint32> Objects;
	}
	/// The kinds (MaterialKindOf, BatchKindOf), each found by a hash and compared whole.
	private List<MaterialKind> mMaterialKinds = new .() ~ DeleteContainerAndItems!(_);
	private Dictionary<uint64, uint32> mMaterialKindByHash = new .() ~ delete _;
	private List<BatchKind> mBatchKinds = new .() ~ delete _;
	private List<uint64> mBatchKindSlots = new .() ~ delete _;
	private Dictionary<uint64, uint32> mBatchKindByHash = new .() ~ delete _;
	/// The last forward and depth kinds found: batches made together are mostly alike.
	private uint32[2] mLastBatchKind = .(cNoKind, cNoKind);
	/// PrepareMeshMaterials' last mesh's instances, by slot (BORROWED).
	private List<MaterialInstance> mSlotInstances = new .() ~ delete _;
	/// FindRunKinds' scratch.
	private List<uint64> mKindSlots = new .() ~ delete _;
	/// What this pass has resolved of each kind (KindDraws): the first by kind, then linked.
	private List<uint32> mKindDrawsOf = new .() ~ delete _;
	private List<KindDraws> mKindDrawsKept = new .() ~ delete _;
	private List<KindDraw> mKindDraws = new .() ~ delete _;
	/// A mesh scene's pass is resolving: its draws note their groups (KindDraw).
	private bool mKeepKindDraws = false;
	/// Each mesh scene's batches this frame, by its scene (BORROWED keys); dropped with the
	/// scene's records (ForgetMeshScene).
	private Dictionary<MeshScene, MeshSceneBatches> mSceneBatches = new .() ~ DeleteDictionaryAndValues!(_);
	/// The camera views' groupings, reused by their own view's other pass in a frame (and kept
	/// between frames for their capacity), and the one every other pass groups into.
	private List<MeshSceneGrouping> mViewGroupings = new .() ~ DeleteContainerAndItems!(_);
	private MeshSceneGrouping mPassGrouping = new .() ~ delete _;
	/// Visible members below which a grouping sorts on one thread: a job costs more than it saves.
	private const uint32 cParallelGroupMembers = 4096;
	/// Members a grouping culls in one job: a large batch splits into chunks of this many.
	private const uint32 cGroupChunkMembers = 4096;
	/// GroupMeshScene's stand in for a batch's level as it is drawn. (A member's level is picked
	/// with a stand in of each grouping job's own.)
	private MeshRenderData mSceneHead = new .() ~ delete _;
	/// PrepareMaterials' stand-in head for a mesh scene's batch.
	private MeshRenderData mPrepareHead = new .() ~ delete _;
	/// The device's storage buffer offset alignment, in bytes: where each draw's offsets run
	/// starts, since a draw binds its run as a dynamic offset into the instance set.
	private uint32 mOffsetsAlign = 16;

	private SamplerHandle mShadowSampler = .Invalid;
	private TextureHandle mDummyShadowTexture = .Invalid;
	private TextureViewHandle mDummyShadowView = .Invalid;
	private TextureViewHandle mActiveShadowView = .Invalid;
	private uint64 mActiveShadowGeneration = 0;

	/// The dummy depth textures are bound, and statically sampled by the shader, on a frame
	/// with no real caster, but they live OUTSIDE the graph, so the barrier solver never moves
	/// them out of their undefined initial state. They are transitioned once, the first time
	/// the encoder is held, so the layout always matches what the descriptor expects.
	private bool mDummyDepthInit = false;

	private TextureHandle mDummyAtlasTexture = .Invalid;
	private TextureViewHandle mDummyAtlasView = .Invalid;
	private TextureViewHandle mActiveAtlasView = .Invalid;
	private uint64 mActiveAtlasGeneration = 0;

	private uint32 mLocalShadowBase = 0;
	private uint32 mLocalShadowPassCount = 0;
	private uint32 mCaptureFacePasses = 0;
	/// The pick passes re-emitting the draws this frame.
	private uint32 mPickPasses = 0;
	/// The shadow passes' caster draws this frame, every view's together.
	private uint32 mShadowCasterDraws = 0;
	/// How many dropped-batch warnings have been given; they stop at cMaxRingWarnings.
	private static uint32 sRingWarnings = 0;
	private const uint32 cMaxRingWarnings = 8;

	private SamplerHandle mEnvSampler = .Invalid;
	private BufferHandle mDummyShBuffer = .Invalid;
	private TextureHandle mDummyCube = .Invalid;
	private TextureViewHandle mDummyCubeView = .Invalid;
	private TextureHandle mDummyBrdf = .Invalid;
	private TextureViewHandle mDummyBrdfView = .Invalid;

	private TextureHandle mDummyProbeCube = .Invalid;
	private TextureViewHandle mDummyProbeCubeView = .Invalid;
	private BufferHandle mDummyProbeBuffer = .Invalid;
	private TextureViewHandle mActiveProbeCube = .Invalid;
	private BufferHandle mActiveProbeBuffer = .Invalid;
	private uint32 mActiveProbeCount = 0;

	private Dictionary<uint64, MultiMeshSet> mMultiMeshSets = new .() ~ delete _;
	/// The shared offsets ramp, which serves EVERY set: the first component indexes that set's
	/// own buffer, so one static ramp does for all of them. Bound for the depth prepass, the
	/// forward and every shadow cascade. {i, nought, nought, nought} for mRampCapacity instances,
	/// then the same in the pick pass's layout (its ids nought, so a set picks as its
	/// InstanceSet's entity), mRampCapacity entries further on: a multiple of sixteen, so the
	/// pick part starts on the strictest storage offset alignment.
	private BufferHandle mRampBuffer = .Invalid;
	private uint32 mRampCapacity = 0;
	private uint32 mMultiMeshFrame = 0;

	private BufferHandle mDummyClusterOffsets = .Invalid;
	private BufferHandle mDummyClusterIndices = .Invalid;
	private BindGroupHandle mDummyClusterBindGroup = .Invalid;
	/// A view's set three group for one frame in flight, and what it was built over.
	private struct ClusterSlot
	{
		public BindGroupHandle Group;
		public BufferHandle Offsets;
		public uint32 Version;
	}
	/// Per (view, frame in flight), grown to the most views one frame draws.
	private ViewSlots<ClusterSlot> mClusterSlots = new .() ~ delete _;

	private bool mReady = false;

	public this(IDevice device, ShaderSystem shaderSystem, PipelineStateCache psoCache,
		MaterialSystem materialSystem, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaderSystem;
		mPsoCache = psoCache;
		mMaterials = materialSystem;
		mFramesInFlight = (framesInFlight < 1) ? 1 : framesInFlight;
		mClusterSlots.SetFramesInFlight(mFramesInFlight);
		mMeshes = new .(device, mFramesInFlight);

		mViewRing = new .(device, framesInFlight, cViewDataSlot, cMinViewSlots, "mesh.view");
		mShadowViewRing = new .(device, framesInFlight, cViewSlot, .Uniform | .CopyDst,
			"mesh.shadowView");
		mInstanceTable = new .(device, framesInFlight);
		mMaterialTable = new .(device, framesInFlight);
		mOffsetsRing = new .(device, framesInFlight, sizeof(MeshDrawOffsets),
			.StorageRead | .CopyDst, "mesh.offsets");
		mLightRing = new .(device, framesInFlight, sizeof(GpuLight), .StorageRead | .CopyDst,
			"mesh.lights");
		mLocalShadowRing = new .(device, framesInFlight, sizeof(GpuLocalShadow),
			.StorageRead | .CopyDst, "mesh.localShadows");
		mBoneRing = new .(device, framesInFlight, sizeof(Float4x4), .CopySrc, "mesh.bones.staging");
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// Set nought is the frame contract every material plugs into: the view block at a
		// dynamic offset, the light list, the shadow maps and their comparison sampler, the
		// skinning pool, the environment products and the probes. Shadows fold in here rather
		// than taking a set of their own, the budget being four SETS and not four bindings.
		var viewEntry = BindGroupLayoutEntry.UniformBuffer(0, .Vertex | .Fragment);
		viewEntry.HasDynamicOffset = true;

		var lightEntry = BindGroupLayoutEntry.StorageBuffer(0, .Fragment, true, sizeof(GpuLight));

		var shadowTexEntry = BindGroupLayoutEntry.SampledTexture(1, .Fragment, .Texture2DArray);
		shadowTexEntry.TextureSampleType = .Depth;

		var atlasTexEntry = BindGroupLayoutEntry.SampledTexture(2, .Fragment, .Texture2DArray);
		atlasTexEntry.TextureSampleType = .Depth;

		var localShadowEntry = BindGroupLayoutEntry.StorageBuffer(3, .Fragment, true,
			sizeof(GpuLocalShadow));

		var shadowSamplerEntry = BindGroupLayoutEntry();
		shadowSamplerEntry.Binding = 0;
		shadowSamplerEntry.Visibility = .Fragment;
		shadowSamplerEntry.Type = .ComparisonSampler;

		var boneEntry = BindGroupLayoutEntry.StorageBuffer(4, .Vertex, true, sizeof(Float4x4));
		var iblShEntry = BindGroupLayoutEntry.StorageBuffer(5, .Fragment, true, 16);
		var prefilterEntry = BindGroupLayoutEntry.SampledTexture(6, .Fragment, .TextureCube);
		var brdfEntry = BindGroupLayoutEntry.SampledTexture(7, .Fragment, .Texture2D);
		var envSamplerEntry = BindGroupLayoutEntry.Sampler(1, .Fragment);
		var probeEntry = BindGroupLayoutEntry.SampledTexture(8, .Fragment, .TextureCubeArray);
		var probeBufferEntry = BindGroupLayoutEntry.StorageBuffer(9, .Fragment, true,
			sizeof(GpuProbe));

		var set0 = BindGroupLayoutEntry[13](
			viewEntry, lightEntry, shadowTexEntry, atlasTexEntry, localShadowEntry,
			shadowSamplerEntry, boneEntry, iblShEntry, prefilterEntry, brdfEntry,
			envSamplerEntry, probeEntry, probeBufferEntry);

		var set0Desc = BindGroupLayoutDesc();
		set0Desc.Entries = .(&set0[0], 13);
		if (!(mDevice.CreateBindGroupLayout(set0Desc) case .Ok(let viewLayout)))
			return .Err;
		mViewLayout = viewLayout;

		// Set one: the per instance structured buffer, the draw's InstanceSet block (its fade
		// window, instance count and set pick id), and the draw's per instance offsets, bound at
		// the draw's own run by a dynamic offset (DrawOffsets, read at SV_InstanceID: every
		// instanced draw starts at instance nought, where SV_InstanceID counts from nought on
		// every backend).
		mOffsetsAlign = Math.Max((uint32)16, mDevice.Features.MinStorageBufferOffsetAlignment);
		mOffsetsRing.SetDynamicWindow(true);
		{
			var offsetsEntry = BindGroupLayoutEntry.StorageBuffer(2, .Vertex, true, sizeof(MeshDrawOffsets));
			offsetsEntry.HasDynamicOffset = true;
			BindGroupLayoutEntry[4] instanceEntries = .(
				BindGroupLayoutEntry.StorageBuffer(0, .Vertex, true, sizeof(MeshInstanceData)),
				BindGroupLayoutEntry.UniformBuffer(1, .Vertex),
				offsetsEntry,
				BindGroupLayoutEntry.StorageBuffer(3, .Vertex | .Fragment, true, MaterialTable.cRowBytes)); // MaterialRows
			var desc = BindGroupLayoutDesc();
			desc.Entries = .(&instanceEntries[0], 4);
			if (!(mDevice.CreateBindGroupLayout(desc) case .Ok(let layout)))
				return .Err;
			mInstanceLayout = layout;
		}
		// The InstanceSet every per frame instanced batch binds: no fade, each instance its own id.
		{
			var desc = BufferDesc();
			desc.Size = sizeof(MeshInstanceSetData);
			desc.Usage = .Uniform | .CopyDst;
			desc.Memory = .CpuToGpu;
			desc.Label = "mesh.instance-set.unfaded";
			if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
				return .Err;
			mNoFadeSetBuffer = buffer;
			let mapped = (MeshInstanceSetData*)mDevice.Map(buffer);
			if (mapped != null)
			{
				*mapped = MeshInstanceSetData();
				mDevice.Unmap(buffer);
			}
		}
		// The material table's place in set one while the table has no buffer: nothing reads it.
		{
			var desc = BufferDesc();
			desc.Size = MaterialTable.cRowBytes;
			desc.Usage = .StorageRead | .CopyDst;
			desc.Memory = .CpuToGpu;
			desc.Label = "mesh.materials.none";
			if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
				return .Err;
			mNoMaterialsBuffer = buffer;
		}

		// Set two, the material, is NOT a fixed layout here: it is derived per material from
		// that material's own property list, and the pipeline layout assembled around it. That
		// is what makes the renderer material driven, a custom shader with a different
		// property set getting its own layout and pipeline with no change to this file.

		// Set three, the clustered light lists.
		var clusterOffsetsEntry = BindGroupLayoutEntry.StorageBuffer(0, .Fragment, true, 8);
		var clusterIndicesEntry = BindGroupLayoutEntry.StorageBuffer(1, .Fragment, true, 4);
		var set3 = BindGroupLayoutEntry[2](clusterOffsetsEntry, clusterIndicesEntry);

		var set3Desc = BindGroupLayoutDesc();
		set3Desc.Entries = .(&set3[0], 2);
		if (!(mDevice.CreateBindGroupLayout(set3Desc) case .Ok(let clusterLayout)))
			return .Err;
		mClusterLayout = clusterLayout;

		// The depth only path: a vertex stage and a two set layout, the light's view and the
		// SAME object or instance layouts the forward uses, so those groups are reused. The view
		// is the pixel stage's too: a masked surface's depth and pick pixel stages run its
		// Surface() at the view's camera position and time (ShadowCamera and SceneTime,
		// PickCamera and SceneTime).
		var shadowViewEntry = BindGroupLayoutEntry.UniformBuffer(0, .Vertex | .Fragment);
		shadowViewEntry.HasDynamicOffset = true;
		// Its set nought carries the skinning pool too, so a skinned caster deforms its shadow.
		let shadowBoneEntry = BindGroupLayoutEntry.StorageBuffer(4, .Vertex, true,
			sizeof(Float4x4));
		var shadowSet0 = BindGroupLayoutEntry[2](shadowViewEntry, shadowBoneEntry);

		var shadowSet0Desc = BindGroupLayoutDesc();
		shadowSet0Desc.Entries = .(&shadowSet0[0], 2);
		if (!(mDevice.CreateBindGroupLayout(shadowSet0Desc) case .Ok(let shadowViewLayout)))
			return .Err;
		mShadowViewLayout = shadowViewLayout;

		mShadowPipelineLayoutInstanced = MakePipelineLayout2(mShadowViewLayout, mInstanceLayout);
		if (!mShadowPipelineLayoutInstanced.IsValid)
			return .Err;

		mDefaultMaterial = MaterialPresets.CreatePbr("__default_pbr");
		if (mDefaultMaterial == null)
			return .Err;

		if (CreateShadowResources() case .Err)
			return .Err;

		return CreateDummyClusters();
	}

	// ==================== The frame contract ====================

	public override Span<uint16> SupportedCategories => .(&sCategories[0], 4);

	/// This frame's directional shadow map, or null for the single pixel stand in.
	public override void SetShadowMap(TextureViewHandle view, uint64 generation)
	{
		mActiveShadowView = (view.IsValid) ? view : mDummyShadowView;
		// The stand in never changes.
		mActiveShadowGeneration = (view.IsValid) ? generation : 0;
	}

	/// This frame's local light atlas, under the same contract. Each tile re-emits the casters,
	/// so the pass count feeds the ring sizing.
	public override void SetShadowAtlas(TextureViewHandle view, uint64 generation, uint32 passCount)
	{
		mActiveAtlasView = (view.IsValid) ? view : mDummyAtlasView;
		mActiveAtlasGeneration = (view.IsValid) ? generation : 0;
		mLocalShadowPassCount = (view.IsValid) ? passCount : 0;
	}

	/// Each probe capture face is a forward pass of its own, so they count into the rings.
	public override void SetPickPasses(uint32 passes)
	{
		mPickPasses = passes;
	}

	/// The view slots this frame has used (distinct view blocks).
	public uint32 ViewSlotsUsed => mViewRing.FrameSlots;

	public override void SetCaptureFacePasses(uint32 passes)
	{
		mCaptureFacePasses = passes;
	}

	public override void SetShadowCasterDraws(uint32 draws)
	{
		mShadowCasterDraws = draws;
	}

	public override void SetSceneLights(uint32 lights)
	{
		mSceneLights = lights;
	}

	public override void SetViewCount(uint32 views)
	{
		mViewCount = Math.Max(views, 1);
	}

	/// The per frame slots the draw offsets ring needs. Each camera pass (the
	/// depth prepass, the forward, a probe face, a pick) re-emits at most the views' draws;
	/// each shadow pass (a cascade, a local tile) at most its scene's casters, which the camera
	/// does not cull. Sized for the larger of the two in every pass, so neither can starve the
	/// other.
	public static uint32 InstanceSlotsPerFrame(uint32 maxDraws, uint32 casterDraws,
		uint32 shadowPasses, uint32 extraCameraPasses)
	{
		let largest = Math.Max(casterDraws, maxDraws);
		return largest * (2 + shadowPasses + extraCameraPasses);
	}

	/// The draw offsets slots one storage offset alignment spans: a run may skip up to this many
	/// less one to start on it.
	private uint32 OffsetsAlignSlots
	{
		get
		{
			let entry = (uint32)sizeof(MeshDrawOffsets);
			return Math.Max((uint32)1, (mOffsetsAlign + entry - 1) / entry);
		}
	}

	/// A batch the draw offsets ring could not take is dropped; say so, a few times, rather than
	/// leave a mesh silently missing from a pass.
	private void WarnInstanceRingFull(StringView pass, uint32 wanted)
	{
		if (sRingWarnings >= cMaxRingWarnings)
			return;
		sRingWarnings++;
		GlobalLog(.Warning, "MeshRenderer: the draw offsets ring is full: a {} batch of {} instances was dropped ({} slots already used this frame).{}",
			pass, wanted, mOffsetsRing.FrameAllocatedSlots,
			(sRingWarnings == cMaxRingWarnings) ? " Further such warnings suppressed." : "");
	}

	/// This frame's probes. A null view falls back to the stand ins and a count of nought,
	/// which keeps the shading on the global environment's reflection.
	public override void SetProbes(TextureViewHandle cubeArray, BufferHandle probeBuffer, uint32 count)
	{
		let has = (cubeArray.IsValid) && (probeBuffer.IsValid) && (count > 0);
		mActiveProbeCube = has ? cubeArray : mDummyProbeCubeView;
		mActiveProbeBuffer = has ? probeBuffer : mDummyProbeBuffer;
		mActiveProbeCount = has ? count : 0;
	}

	/// Uploads this frame's local shadow entries, bound whole: the shader reads them at the
	/// base stamped into each view's block.
	public override void UploadLocalShadows(Span<GpuLocalShadow> shadows, uint32 frameIndex)
	{
		mLocalShadowBase = 0;
		if (shadows.IsEmpty || !mReady)
			return;

		var count = (uint32)shadows.Length;
		if (count > cMaxLocalShadows)
			count = cMaxLocalShadows;

		let range = mLocalShadowRing.AllocateRange(count);
		if (range.Ok)
		{
			Internal.MemCpy(range.Ptr, shadows.Ptr, (int)count * sizeof(GpuLocalShadow));
			mLocalShadowBase = range.SlotIndex;
		}
	}

	/// Sizes every ring for the WHOLE frame's draws once, and opens this frame's region.
	public override void PrepareFrame(uint32 maxDraws, uint32 frameIndex)
	{
		mReady = false;
		mFrameClock++;
		PruneStaleMaterialInstances();
		PruneOverrideInstances();
		// And the streams of meshes gone or rebuilt in place.
		mMeshes.Tick();

		if (maxDraws == 0)
			return;

		// The capacity covers every pass that RE-EMITS draws: the depth prepass and the forward,
		// one per cascade, one per local shadow tile, one per probe capture face and pick. Under
		// counting overflows the rings, and an allocation that fails is a draw that disappears:
		// sizing the shadow passes by the VIEW'S draws let a scene's off camera casters starve the
		// camera's own, so meshes vanished with their shadows still drawn. Each run starts on the
		// storage offset alignment, so a run may skip up to that many slots less one: room for
		// every run to skip them (each run at least one slot).
		mDrawSlots = InstanceSlotsPerFrame(maxDraws, mShadowCasterDraws,
			(uint32)ShadowCascades.Count + mLocalShadowPassCount, mCaptureFacePasses + mPickPasses);
		let drawCap = mDrawSlots * OffsetsAlignSlots;
		// A pick pass takes a shadow view slot each, as a shadow pass does.
		let shadowViewCap = cMaxShadowPasses + mPickPasses;

		if (!mShadowViewRing.Reserve(shadowViewCap)
			|| !mOffsetsRing.Reserve(drawCap) || !mLightRing.Reserve(Math.Max(cMaxLights, mSceneLights))
			|| !mLocalShadowRing.Reserve(cMaxLocalShadows) || !mBoneRing.Reserve(mBoneSlotsWanted))
			return;

		if (!EnsureBoneDevice())
			return;

		if (!EnsureShadowViewBindGroup())
			return;

		// The view ring holds the views the last frame drew, and a probe's faces when one captures
		// this frame: a face missing its slot would bake an empty probe.
		if (!mViewRing.BeginFrame(frameIndex, mCaptureFacePasses))
			return;
		mFrameIndex = frameIndex;
		mShadowViewRing.BeginFrame(frameIndex);
		mOffsetsRing.BeginFrame(frameIndex);
		mLightRing.BeginFrame(frameIndex);
		mLightUploads.Clear();
		mLocalShadowRing.BeginFrame(frameIndex);
		mBoneRing.BeginFrame(frameIndex);

		// Per frame: the prepass fills it and the forward reuses it, the offsets being scoped
		// to this frame's region of the ring.
		mInstShareCache.Clear();
		mReady = true;
	}

	/// What this frame wrote for the GPU, per kind, as profiler counters (a measurement reads
	/// them): the rings are mapped memory the device's own counters never see.
	private void PublishFrameBytes()
	{
		if (!HasGlobalProfiler())
			return;
		let profiler = GlobalProfiler();
		if (!profiler.Armed)
			return;
		if (!mFrameBytesCounters)
		{
			mOffsetsBytesCounter = profiler.RegisterCounter("mesh.offsets bytes", .Bytes);
			mInstanceBytesCounter = profiler.RegisterCounter("mesh.instances bytes", .Bytes);
			mViewBytesCounter = profiler.RegisterCounter("mesh.views bytes", .Bytes);
			mLightBytesCounter = profiler.RegisterCounter("mesh.lights bytes", .Bytes);
			mBoneBytesCounter = profiler.RegisterCounter("mesh.bones bytes", .Bytes);
			mSceneBytesCounter = profiler.RegisterCounter("mesh.scene bytes", .Bytes);
			mSceneDrawsCounter = profiler.RegisterCounter("mesh.scene draws", .Count);
			mFrameBytesCounters = true;
		}
		profiler.SetCounter(mOffsetsBytesCounter, RingBytes(mOffsetsRing));
		profiler.SetCounter(mInstanceBytesCounter, (double)mInstanceTable.FrameStats.Bytes);
		profiler.SetCounter(mViewBytesCounter, (double)mViewRing.FrameSlots * (double)cViewDataSlot
			+ RingBytes(mShadowViewRing));
		profiler.SetCounter(mLightBytesCounter, RingBytes(mLightRing) + RingBytes(mLocalShadowRing));
		profiler.SetCounter(mBoneBytesCounter, RingBytes(mBoneRing));
		profiler.SetCounter(mSceneBytesCounter, (double)mSceneBytes);
		profiler.SetCounter(mSceneDrawsCounter, (double)mSceneDraws);
	}

	private static double RingBytes(DynamicUniformRing ring) => (double)ring.FrameAllocatedSlots * (double)ring.SlotSize;

	public override void FinishFrame()
	{
		PublishFrameBytes();
		mFrameMeshScenes.Clear(); // a scene forgotten between frames is never read again
		mSceneBytes = 0;
		mSceneDraws = 0;
		// Scoped per ring: unmapping is where the backend flushes its shadow, and on a
		// backend that emulates mapping that is the most expensive thing in the frame.
		// Split so the report names WHICH ring rather than just the total.
		using (ProfileScope("Finish.ViewRing")) { mViewRing.EndFrame(); }
		using (ProfileScope("Finish.ShadowViewRing")) { mShadowViewRing.EndFrame(); }
		using (ProfileScope("Finish.BoneRing")) { mBoneRing.EndFrame(); }
		using (ProfileScope("Finish.OffsetsRing")) { mOffsetsRing.EndFrame(); }

		mReady = false;
	}

	// ==================== Skinning and the instanced sets ====================

	/// Grows the pool to hold this many matrices per frame: the next power of two, capped.
	///
	/// Safe mid frame ONLY here, before this frame's block is allocated. The ring has not
	/// mapped yet, mapping being lazy; the old buffers are destroyed (the device keeps them for
	/// frames in flight); and the mirror's generation bump makes every set 0 bind group rebuild
	/// at record time.
	private bool GrowBonePool(uint32 needed)
	{
		if (needed > cMaxBoneMatrices)
			return false;

		var wanted = Max(mBoneSlotsWanted, cInitialBoneMatrices);
		while (wanted < needed)
			wanted = (wanted >= (cMaxBoneMatrices >> 1)) ? cMaxBoneMatrices : wanted * 2;

		mBoneSlotsWanted = wanted;
		if (!mBoneRing.Reserve(wanted))
			return false;

		mBoneRing.BeginFrame(mFrameIndex); // the region base moved with the capacity
		return EnsureBoneDevice();
	}

	/// The per frame slots the pool holds. It grows on demand, and the tests pin that.
	public uint32 BonePoolSlotsPerFrame => mBoneRing.SlotsPerFrame;
	/// Whether the skeleton whose matrices are at `boneMatrices` was uploaded this frame (its meshes
	/// draw skinned; else in their bind pose).
	public bool IsSkinUploaded(Float4x4* boneMatrices) => mBoneStart.ContainsKey((int)(void*)boneMatrices);
	public static uint32 InitialBonePoolSlots => cInitialBoneMatrices;
	/// Light slots the ring holds per frame, and those this frame's uploads took.
	public uint32 LightSlotsPerFrame => mLightRing.SlotsPerFrame;
	public uint32 LightSlotsUsed => mLightRing.FrameAllocatedSlots;

	/// The device local mirror of the staging ring, recreated when the ring's capacity moves.
	private bool EnsureBoneDevice()
	{
		let want = mBoneRing.ByteCapacity;
		if ((mBoneDevice.IsValid) && (mBoneDeviceBytes == want))
			return true;

		if (mBoneDevice.IsValid)
			mDevice.DestroyBuffer(ref mBoneDevice);

		var desc = BufferDesc();
		desc.Size = want;
		desc.Usage = .Storage | .CopyDst;
		desc.Memory = .GpuOnly;
		desc.Label = "mesh.bones.device";

		if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
		{
			mBoneDeviceBytes = 0;
			return false;
		}

		mBoneDevice = buffer;
		mBoneDeviceBytes = want;
		// Invalidate the groups that bind it.
		mBoneDeviceGeneration++;
		return true;
	}

	/// The frame's items into the instance table, each given its slot, then the copy into it.
	private void UploadInstances(Span<ExtractedScene> scenes, ICommandEncoder encoder)
	{
		using (ProfileScope("mesh.instances"))
		{
			mInstanceTable.BeginFrame(mFrameIndex);
			using (ProfileScope("mesh.instances.claim"))
			{
				for (let scene in scenes)
				{
					if (scene == null)
						continue;
					for (let data in scene.Items)
					{
						if ((data == null) || (data.RendererId != RendererId))
							continue;
						let md = (MeshRenderData)data;
						if (md.MultiMesh)
							continue; // a set keeps its own instances
						let claimed = mInstanceTable.Claim(md.Scene, md.EntityId, md.World, md.Color);
						md.InstanceSlot = claimed.Slot;
						if (claimed.Refresh)
							mRefreshItems.Add(md);
					}
				}
			}
			// The records of the meshes the table already held, compared and written across the
			// job system (each slot is one item's), then marked in item order so the copy makes few
			// runs.
			let count = (int32)mRefreshItems.Count;
			mRefreshed.Count = count;
			using (ProfileScope("mesh.instances.refresh"))
			{
				if ((count >= cParallelRefreshItems) && HasGlobalJobSystem())
				{
					GlobalJobs().ParallelFor(count, scope [&] (i) => RefreshItem(i), cParallelRefreshItems / 4);
				}
				else
				{
					for (int32 i < count)
						RefreshItem(i);
				}
			}
			using (ProfileScope("mesh.instances.mark"))
			{
				// The written slots from a flat array: through the items it was a cache miss each.
				for (let slot in mRefreshed)
				{
					if (slot != InstanceTable.cNoSlot)
						mInstanceTable.MarkChanged(slot);
				}
			}
			mRefreshItems.Clear();
			using (ProfileScope("mesh.instances.end"))
				mInstanceTable.EndScenes();
			using (ProfileScope("mesh.instances.upload"))
				mInstanceTable.Upload(encoder);
			EnsureInstanceBindGroup();
		}
	}

	private void RefreshItem(int32 i)
	{
		let md = mRefreshItems[i];
		mRefreshed[i] = mInstanceTable.Refresh(md.InstanceSlot, md.World, md.Color) ? md.InstanceSlot : InstanceTable.cNoSlot;
	}

	/// Set one of the instanced draws over the instance table and the draw offsets ring, made
	/// again when either is.
	private bool EnsureInstanceBindGroup()
	{
		let table = mInstanceTable.Buffer;
		if (!table.IsValid)
			return false;
		let offsets = mOffsetsRing.Buffer;
		if (!offsets.IsValid)
			return false;
		let materials = MaterialRows;
		if ((mInstanceBindGroup.IsValid) && (mInstanceBindGroupGeneration == mInstanceTable.Generation)
			&& (mInstanceBindGroupOffsetsGeneration == mOffsetsRing.Generation) && (mInstanceBindGroupMaterials == materials))
			return true;
		// The old one may still be referenced by a frame in flight: the device keeps it.
		if (mInstanceBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mInstanceBindGroup);
		BindGroupEntry[4] entries = .(
			BindGroupEntry.BufferEntry(table, 0, (uint64)mInstanceTable.Capacity * (uint64)sizeof(MeshInstanceData)),
			BindGroupEntry.BufferEntry(mNoFadeSetBuffer, 0, mDevice.Describe(mNoFadeSetBuffer).Size),
			// A frame region's bytes, at each draw's own run (the dynamic offset).
			BindGroupEntry.BufferEntry(offsets, 0, mOffsetsRing.RegionBytes),
			BindGroupEntry.BufferEntry(materials, 0, mDevice.Describe(materials).Size));
		var desc = BindGroupDesc();
		desc.Layout = mInstanceLayout;
		desc.Entries = .(&entries[0], 4);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return false;
		mInstanceBindGroup = created;
		mInstanceBindGroupGeneration = mInstanceTable.Generation;
		mInstanceBindGroupOffsetsGeneration = mOffsetsRing.Generation;
		mInstanceBindGroupMaterials = materials;
		return true;
	}

	/// Whether every item of a run has its table slot (and the table its bind group).
	private bool RunHasSlots(Span<DrawItem> items, int first, uint32 count)
	{
		for (uint32 k < count)
		{
			let md = (MeshRenderData)items[first + (int)k].Data;
			if (md.InstanceSlot == MeshRenderData.cNoInstanceSlot)
			{
				if (!mNoSlotLogged)
				{
					mNoSlotLogged = true;
					GlobalLog(.Error, "Render: a mesh resolved with no instance table slot (no upload this frame); not drawn");
				}
				return false;
			}
		}
		return mInstanceBindGroup.IsValid;
	}

	/// The instance table, the frame's per object records (the instances at set one).
	public InstanceTable InstanceRecords => mInstanceTable;

	/// A retained mesh scene's instance records on the GPU, in a buffer of its own laid out as
	/// the instance table is, with an instance bind group over it (set one): its batches draw
	/// from it, their offsets naming its slots. Called once a frame for each mesh scene the frame
	/// draws, after the scene's sync; only the records it changed are copied.
	public void UploadMeshScene(MeshScene scene, ICommandEncoder encoder)
	{
		var uploadScope = ProfileScope("mesh.scene.upload");
		defer uploadScope.Dispose();
		RetainedInstances retained;
		if (!mMeshScenes.TryGetValue(scene, out retained))
		{
			retained = new RetainedInstances(mDevice, mFramesInFlight);
			mMeshScenes[scene] = retained;
		}
		retained.Stats = .();
		retained.Gpu.Upload(encoder, mFrameIndex, scene.Records, scene.ChangedSlots, ref retained.Stats);
		mSceneBytes += retained.Stats.Bytes;
		EnsureMeshSceneGroup(retained);
	}

	/// Set one over a mesh scene's records, made again when a buffer it binds is.
	private void EnsureMeshSceneGroup(RetainedInstances retained)
	{
		let buffer = retained.Gpu.Buffer;
		let offsets = mOffsetsRing.Buffer;
		let materials = MaterialRows;
		if (!buffer.IsValid || !offsets.IsValid || !materials.IsValid
			|| (retained.Group.IsValid && (retained.GroupGeneration == retained.Gpu.Generation)
				&& (retained.GroupOffsetsGeneration == mOffsetsRing.Generation) && (retained.GroupMaterials == materials)))
			return;
		// The same layout as the instance table's group: the shaders index the instances by the
		// offsets' slot, here a slot of the mesh scene, and read the offsets from the shared ring
		// at each draw's own run (the dynamic offset).
		ReleaseBindGroup(retained.Group);
		retained.Group = .Invalid;
		BindGroupEntry[4] entries = .(
			BindGroupEntry.BufferEntry(buffer, 0, (uint64)retained.Gpu.Capacity * (uint64)sizeof(MeshInstanceData)),
			BindGroupEntry.BufferEntry(mNoFadeSetBuffer, 0, mDevice.Describe(mNoFadeSetBuffer).Size),
			BindGroupEntry.BufferEntry(offsets, 0, mOffsetsRing.RegionBytes),
			BindGroupEntry.BufferEntry(materials, 0, mDevice.Describe(materials).Size));
		var desc = BindGroupDesc();
		desc.Layout = mInstanceLayout;
		desc.Entries = .(&entries[0], 4);
		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return;
		retained.Group = created;
		retained.GroupGeneration = retained.Gpu.Generation;
		retained.GroupOffsetsGeneration = mOffsetsRing.Generation;
		retained.GroupMaterials = materials;
	}

	/// What set one binds as the material table: a row nothing reads until there is one.
	private BufferHandle MaterialRows
	{
		get
		{
			let table = mMaterialTable.Buffer;
			return table.IsValid ? table : mNoMaterialsBuffer;
		}
	}

	/// Every drawn material's constants, as the shaders read them (for tests and measures).
	public MaterialTable Materials => mMaterialTable;

	/// The instance bind group over a mesh scene's records: invalid before its first upload.
	public BindGroupHandle MeshSceneInstances(MeshScene scene)
		=> mMeshScenes.TryGetValue(scene, let retained) ? retained.Group : .Invalid;

	/// What the mesh scene's last upload did (for tests and measures).
	public InstanceTableFrameStats MeshSceneUploadStats(MeshScene scene)
		=> mMeshScenes.TryGetValue(scene, let retained) ? retained.Stats : .();

	/// Lets go of a mesh scene's buffer and bind group: its scene is gone. The device keeps
	/// both for the frames in flight.
	public void ForgetMeshScene(MeshScene scene)
	{
		if (mMeshScenes.GetAndRemove(scene) case .Ok(let pair))
		{
			ReleaseBindGroup(pair.value.Group);
			delete pair.value;
		}
		if (mSceneBatches.GetAndRemove(scene) case .Ok(let found))
			delete found.value;
	}

	public override void UploadMeshScenes(Span<MeshScene> scenes, ICommandEncoder encoder)
	{
		mFrameMeshScenes.Clear();
		for (let scene in scenes)
		{
			if (scene != null)
			{
				UploadMeshScene(scene, encoder);
				mFrameMeshScenes.Add(scene); // its poses get bones in UploadSkinning
			}
		}
	}

	/// A mesh scene's records on the GPU, or null before its first upload.
	private RetainedInstances RetainedOf(MeshScene scene)
		=> mMeshScenes.TryGetValue(scene, let retained) ? retained : null;

	/// A mesh scene object's bone slot this frame, or null (not posed, or the pool was full).
	private BoneSlot* SceneBones(RetainedInstances retained, uint32 objectIndex)
	{
		if ((retained == null) || (objectIndex >= (uint32)retained.BonesFrame.Count)
			|| (retained.BonesFrame[(int)objectIndex] != mFrameClock))
			return null;
		return &retained.Bones[(int)objectIndex];
	}

	/// The grouping for the context's pass: a camera view's from earlier this frame when it has
	/// one, else grouped now (BuildGrouping).
	private MeshSceneGrouping GroupingFor(RenderRecordContext context, MeshScene scene, bool castersOnly)
	{
		if (castersOnly || (context.View == null))
		{
			// Casters are culled per cascade or tile, and a pass with no view has nothing to share
			// with: grouped again each time, in one grouping kept for its capacity.
			mPassGrouping.View = null;
			BuildGrouping(context, scene, castersOnly, mPassGrouping);
			return mPassGrouping;
		}
		// A camera view's prepass and forward cull, choose levels and sort the same way: the first
		// of them this frame groups, the other reuses it. The same view matrix and projection are
		// part of the match, so a pass that sees differently groups for itself.
		var viewProj = context.ViewProj;
		var viewMatrix = context.ViewMatrix;
		MeshSceneGrouping stale = null;
		for (let grouping in mViewGroupings)
		{
			if ((grouping.Frame == mFrameClock) && (grouping.View === context.View) && (grouping.Scene === scene)
				&& (Internal.MemCmp(&grouping.ViewProj, &viewProj, sizeof(Float4x4)) == 0)
				&& (Internal.MemCmp(&grouping.ViewMatrix, &viewMatrix, sizeof(Float4x4)) == 0))
				return grouping;
			if ((stale == null) && (grouping.Frame != mFrameClock))
				stale = grouping;
		}
		if (stale == null)
		{
			stale = new MeshSceneGrouping();
			mViewGroupings.Add(stale);
		}
		BuildGrouping(context, scene, false, stale);
		stale.Frame = mFrameClock;
		stale.View = context.View;
		stale.Scene = scene;
		stale.ViewProj = viewProj;
		stale.ViewMatrix = viewMatrix;
		return stale;
	}

	/// The mesh scene's batches the batch path draws, with their regions, chunks and chunk jobs:
	/// found by the frame's first grouping of the scene (a batch's materials asked whether the
	/// batch path draws it, its mesh looked up) and returned as they are to every other pass of
	/// the same frame (mFrameClock), since none of that differs between passes.
	private MeshSceneBatches BatchesFor(MeshScene scene)
	{
		MeshSceneBatches batches;
		if (!mSceneBatches.TryGetValue(scene, out batches))
		{
			batches = new MeshSceneBatches();
			mSceneBatches[scene] = batches;
		}
		if (batches.Frame == mFrameClock)
			return batches;
		batches.Frame = mFrameClock;
		// Each batch the batch path draws gets a region as long as its members, at the end of the
		// last.
		batches.Runs.Clear();
		uint32 total = 0;
		for (uint32 b < scene.BatchIndexEnd)
		{
			if (!scene.IsBatch(b))
				continue;
			let batch = scene.Batch(b);
			if ((batch.Mesh == null) || !MeshScene.BatchPathDraws(batch) || (mMeshes.GetOrUpload(batch.Mesh) case .Err))
				continue;
			batches.Runs.Add(.(b, total, 0));
			total += (uint32)scene.BatchMembers(b).Length;
		}
		// Each batch's members in chunks of cGroupChunkMembers, so one large batch spreads across
		// the job system too. A chunk writes its visible members into its own part of its batch's
		// region, from the part's start.
		batches.Chunks.Clear();
		for (uint32 r < (uint32)batches.Runs.Count)
		{
			let members = (uint32)scene.BatchMembers(batches.Runs[(int)r].Batch).Length;
			for (uint32 first = 0; first < members; first += cGroupChunkMembers)
				batches.Chunks.Add(.(r, first, Math.Min((uint32)cGroupChunkMembers, (uint32)(members - first))));
		}
		// A job per chunk would cost a job per batch where every batch has one member (each object
		// its own material): the chunks go in jobs of about cGroupChunkMembers members instead.
		DrawItemSorter.SplitByWeight((uint32)batches.Chunks.Count, cGroupChunkMembers,
			scope [&] (c) => batches.Chunks[(int)c].Members, batches.ChunkJobs);
		batches.Members = total;
		// None until their materials are prepared (PrepareMaterials).
		batches.Kinds.Clear();
		batches.Kinds.Resize(batches.Runs.Count, RunKind()); // Resize alone zeroes them, which is a kind
		batches.SlotValues.Clear();
		return batches;
	}

	/// Culls, chooses levels of detail for and sorts (DrawItemSorter.SortMemberKeys) the members
	/// of a mesh scene's batches the batch path draws, for the context's view.
	///
	/// Both halves go across the job system. Each batch's members split into chunks of
	/// cGroupChunkMembers, and a chunk's job culls them, chooses their levels (ChooseLod, which
	/// only reads the hysteresis map) and takes their view depth, writing only its own part of
	/// the keys and of Remembered (the part starting at its first member within its batch's
	/// region, as long as its members, so no two chunks' parts overlap) and its own Chunk entry.
	/// It reads the scene, the context and the hysteresis map, which nothing writes meanwhile.
	/// This thread then closes each batch's chunks up to the start of its region and remembers
	/// their levels (RememberLod), and each batch's sort touches only its own region of the keys
	/// and the scratch (regions never overlap: each starts where the one before it ends, as long
	/// as its batch's members). Consecutive chunks, and consecutive batches' sorts, share a job up
	/// to about cGroupChunkMembers members (DrawItemSorter.SplitByWeight), so a scene of one
	/// member batches does not cost a job per batch; a job runs its own range of them alone.
	private void BuildGrouping(RenderRecordContext context, MeshScene scene, bool castersOnly,
		MeshSceneGrouping grouping)
	{
		using (ProfileScope("mesh.scene.group"))
		{
			let frustum = BoundingFrustum(context.ViewProj);
			let spheres = scene.Spheres;
			// The frame's batches, regions and chunks, copied: this grouping counts and keeps its
			// own visible members in them.
			let batches = BatchesFor(scene);
			grouping.Runs.Clear();
			grouping.Runs.AddRange(Span<MeshSceneGrouping.Run>(batches.Runs.Ptr, batches.Runs.Count));
			grouping.Chunks.Clear();
			grouping.Chunks.AddRange(Span<MeshSceneGrouping.Chunk>(batches.Chunks.Ptr, batches.Chunks.Count));
			let total = batches.Members;
			grouping.Keys.Count = (int)total;
			grouping.Scratch.Count = (int)total;
			grouping.Remembered.Count = (int)total;
			// Each visible member at its own level of detail, chosen as an item's is (by the view's
			// coverage of its sphere, with the same hysteresis, keyed by its entity), and in a
			// camera pass its view depth. The hysteresis is only read here; what a chunk would
			// remember waits in its own part and is written after, on this thread.
			let byDepth = !castersOnly;
			delegate void(int32) groupChunk = scope [&] (c) =>
				{
					// By pointer: the chunk is this job's alone, and a write through the list's
					// indexer would touch the list itself.
					let chunk = &grouping.Chunks.Ptr[c];
					let run = grouping.Runs[(int)chunk.RunIndex];
					let batch = scene.Batch(run.Batch);
					let members = scene.BatchMembers(run.Batch);
					let keys = grouping.Keys.Ptr + (int)(run.Base + chunk.First);
					let remembered = grouping.Remembered.Ptr + (int)(run.Base + chunk.First);
					// Counted locally and stored once: chunks sit side by side, and a count bumped
					// in place per member would bounce their shared cache lines between the threads.
					uint32 count = 0;
					uint32 rememberedCount = 0;
					for (uint32 k = chunk.First; k < chunk.First + chunk.Members; k++)
					{
						let objectIndex = members[(int)k];
						let description = scene.Description(objectIndex);
						let sphere = spheres[(int)objectIndex];
						let center = Float3(sphere.X, sphere.Y, sphere.Z);
						// A directional cascade draws the casters chosen for it (RenderRecordContext.CascadeBit).
						let cascadeSkips = castersOnly && !context.MeshSceneCascades.IsEmpty
							&& ((objectIndex >= (uint32)context.MeshSceneCascades.Length)
								|| ((context.MeshSceneCascades[(int)objectIndex] & context.CascadeBit) == 0));
						if ((sphere.W < 0.0f) || cascadeSkips
							|| (castersOnly && !description.CastShadows)
							|| !Intersects(frustum, BoundingSphere(center, sphere.W)))
							continue;
						let choice = ChooseLod(context, LodSubject(batch.Mesh, center, sphere.W, description.LodBias,
							description.ForceLod, description.EntityId));
						if (choice.Remember)
							remembered[(int)rememberedCount++] = .(choice.Key, choice.Level);
						keys[(int)count++] = DrawItemSorter.MemberKey(Math.Min(choice.Level, cMaxSceneLods - 1), k,
							byDepth ? DrawItemSorter.MemberDepthBits(sphere, context.ViewMatrix) : 0);
					}
					chunk.Visible = count;
					chunk.Remembered = rememberedCount;
				};
			// Each batch's visible members by level and, in a camera pass, nearest first, as the
			// view's sorted items draw (a shadow pass's casters are not sorted by depth, as the
			// items' are not).
			delegate void(int32) sortRun = scope [&] (r) =>
				{
					let run = grouping.Runs[r];
					DrawItemSorter.SortMemberKeys(.(grouping.Keys.Ptr + (int)run.Base, (int)run.Count),
						.(grouping.Scratch.Ptr + (int)run.Base, (int)run.Count), byDepth);
				};
			let chunkCount = (int32)grouping.Chunks.Count;
			let runCount = (int32)grouping.Runs.Count;
			let parallel = (total >= cParallelGroupMembers) && HasGlobalJobSystem();
			// The chunks in the frame's jobs of about cGroupChunkMembers members (BatchesFor).
			let chunkJobCount = (chunkCount > 0) ? (int32)batches.ChunkJobs.Count - 1 : 0;
			if (parallel && (chunkJobCount > 1))
			{
				GlobalJobs().ParallelFor(chunkJobCount, scope [&] (j) =>
					{
						for (uint32 c = batches.ChunkJobs[j]; c < batches.ChunkJobs[j + 1]; c++)
							groupChunk((int32)c);
					}, 1);
			}
			else
			{
				for (int32 c < chunkCount)
					groupChunk(c);
			}
			// Each batch's chunks closed up to the start of its region; the remembered levels
			// written.
			for (var run in ref grouping.Runs)
				run.Count = 0;
			for (let chunk in grouping.Chunks)
			{
				var run = ref grouping.Runs[(int)chunk.RunIndex];
				let keys = grouping.Keys.Ptr + (int)run.Base;
				if (chunk.First != run.Count)
				{
					for (uint32 i < chunk.Visible)
						keys[(int)(run.Count + i)] = keys[(int)(chunk.First + i)];
				}
				run.Count += chunk.Visible;
				let remembered = grouping.Remembered.Ptr + (int)(run.Base + chunk.First);
				for (uint32 i < chunk.Remembered)
					RememberLod(remembered[(int)i].Key, remembered[(int)i].Level);
			}
			// The sorts likewise, a job holding runs of about cGroupChunkMembers visible members.
			DrawItemSorter.SplitByWeight((uint32)runCount, cGroupChunkMembers,
				scope [&] (r) => grouping.Runs[(int)r].Count, grouping.RunJobs);
			let runJobCount = (runCount > 0) ? (int32)grouping.RunJobs.Count - 1 : 0;
			if (parallel && (runJobCount > 1))
			{
				GlobalJobs().ParallelFor(runJobCount, scope [&] (j) =>
					{
						for (uint32 r = grouping.RunJobs[j]; r < grouping.RunJobs[j + 1]; r++)
							sortRun((int32)r);
					}, 1);
			}
			else
			{
				for (int32 r < runCount)
					sortRun(r);
			}
		}
	}

	/// A mesh scene's stand-in head for a batch, into `head`: the batch's mesh and materials, and
	/// its one member's overrides when it draws alone; the rest as a plain mesh's.
	private static void FillBatchHead(MeshScene scene, uint32 index, MeshRenderData head)
	{
		let batch = scene.Batch(index);
		head.EntityId = 0;
		head.Scene = 0;
		head.Fade = batch.Faded ? 1.0f : 0.0f; // a faded batch draws dithered (ConfigFor)
		head.Mesh = batch.Mesh;
		head.Material = batch.Materials.IsEmpty ? null : batch.Materials[0];
		head.SubmeshMaterials = (batch.Materials.Length > 1) ? batch.Materials.Ptr : null;
		head.SubmeshMaterialCount = (batch.Materials.Length > 1) ? (uint32)batch.Materials.Length : 0;
		head.Overrides = null;
		head.OverrideCount = 0;
		head.OverrideVersion = 0;
		let members = scene.BatchMembers(index);
		if (batch.Alone && !members.IsEmpty)
		{
			// Its one member's own properties: the forward draws with instances of its own
			// (InstanceFor), kept by its scene and entity, as its item's would be.
			let only = scene.Description(members[0]);
			head.Overrides = only.Overrides.Ptr;
			head.OverrideCount = (uint32)only.Overrides.Length;
			head.OverrideVersion = only.OverrideVersion;
			head.Scene = only.Scene;
			head.EntityId = only.EntityId;
		}
		head.BoneMatrices = null;
		head.PreviousBoneMatrices = null;
		head.BoneCount = 0;
		head.BoneSlotted = false;
		head.LodBias = 0.0f;
		head.ForceLod = -1;
		head.MultiMesh = false;
	}

	/// The same for members of a batch drawn together, into `head`: its level forced, its
	/// category's slots alone.
	private void FillBatchHead(MeshScene scene, SceneBatchDraw draw, MeshRenderData head)
	{
		FillBatchHead(scene, draw.Batch, head);
		head.RendererId = RendererId;
		head.ForceLod = (int32)draw.Level;
		head.Category = draw.Category;
		head.CategorySlots = draw.Split;
	}

	/// A mesh scene's batches the batch path draws (MeshScene.BatchPathDraws), culled against the
	/// context's view (shadow casters alone when castersOnly): each batch's visible members by
	/// level of detail and by the opaque or masked category its slots draw in, nearest first in a
	/// camera pass. A skinned batch's members with bones this frame draw `Skinned`, apart from any
	/// without. A camera view's prepass and forward share one grouping (GroupingFor).
	private void GroupMeshScene(RenderRecordContext context, MeshScene scene, bool castersOnly,
		delegate void(SceneBatchDraw draw) each)
	{
		let retained = RetainedOf(scene);
		let grouping = GroupingFor(context, scene, castersOnly);
		for (uint32 r < (uint32)grouping.Runs.Count)
		{
			let run = grouping.Runs[(int)r];
			if (run.Count == 0)
				continue;
			let batch = scene.Batch(run.Batch);
			var skinned = false;
			if (batch.Skinned)
			{
				let uploaded = mMeshes.GetOrUpload(batch.Mesh);
				if (uploaded case .Err)
					continue;
				skinned = uploaded.Value.SkinBuffer.IsValid;
			}
			var draw = SceneBatchDraw();
			draw.Run = r;
			draw.Batch = run.Batch;
			// A mesh split by category draws once per opaque or masked category, each its own
			// slots' submeshes (CategorySlots), as extraction's items of it do; its blended slots
			// are the items'.
			draw.Split = MeshScene.BatchSplitsCategories(batch);
			draw.Faded = batch.Faded;
			let members = scene.BatchMembers(run.Batch);
			let keys = &grouping.Keys[(int)run.Base];
			// The keys are sorted by level first: each level's members are together.
			uint32 first = 0;
			while (first < run.Count)
			{
				draw.Level = DrawItemSorter.MemberKeyLevel(keys[first]);
				mSceneSlots.Clear();
				mSceneObjects.Clear();
				while ((first < run.Count) && (DrawItemSorter.MemberKeyLevel(keys[first]) == draw.Level))
				{
					let k = DrawItemSorter.MemberKeyIndex(keys[first]);
					mSceneSlots.Add(batch.FirstSlot + k);
					mSceneObjects.Add(members[(int)k]);
					first++;
				}
				uint16[2] drawn = .(RenderCategories.Opaque, RenderCategories.Masked);
				for (let category in drawn)
				{
					if (draw.Split ? !MeshScene.BatchDrawsIn(batch, category) : (category != batch.Category))
						continue;
					draw.Category = category;
					if (!skinned)
					{
						draw.Skinned = false;
						draw.Slots = mSceneSlots;
						draw.Objects = mSceneObjects;
						each(draw);
						continue;
					}
					// Skinned: the members with bones this frame draw skinned; any the bone pool
					// could not take draw in the bind pose, never with another skeleton's bones.
					mSceneSkinnedSlots.Clear();
					mSceneSkinnedObjects.Clear();
					mSceneBindSlots.Clear();
					mSceneBindObjects.Clear();
					for (int k < mSceneObjects.Count)
					{
						if (SceneBones(retained, mSceneObjects[k]) != null)
						{
							mSceneSkinnedSlots.Add(mSceneSlots[k]);
							mSceneSkinnedObjects.Add(mSceneObjects[k]);
						}
						else
						{
							mSceneBindSlots.Add(mSceneSlots[k]);
							mSceneBindObjects.Add(mSceneObjects[k]);
						}
					}
					if (!mSceneSkinnedSlots.IsEmpty)
					{
						draw.Skinned = true;
						draw.Slots = mSceneSkinnedSlots;
						draw.Objects = mSceneSkinnedObjects;
						each(draw);
					}
					if (!mSceneBindSlots.IsEmpty)
					{
						draw.Skinned = false;
						draw.Slots = mSceneBindSlots;
						draw.Objects = mSceneBindObjects;
						each(draw);
					}
				}
			}
		}
	}

	/// Whether `material`, its table slot as given, draws as `kind` does.
	private static bool IsKind(MaterialKind kind, Material material, MaterialInstance.TableSlot slot)
	{
		if ((kind.Textures != slot.Textures) || (kind.Depth != slot.Depth) || (kind.Effects != MaterialEffectFlags(material)))
			return false;
		var config = material.Pipeline;
		config.ShaderName = default;
		return (kind.Config == config) && (StringView(kind.ShaderName) == material.Pipeline.ShaderName)
			&& (kind.DepthShaderName == material.DepthShaderName);
	}

	/// How an instance draws, its values apart: an index into mMaterialKinds, cNoKind when it does
	/// not draw from the material table.
	private uint32 MaterialKindOf(MaterialInstance instance)
	{
		if (!DrawsFromTable(instance))
			return cNoKind;
		let material = instance.Material;
		let slot = instance.Table;
		if ((slot.Kind < (uint32)mMaterialKinds.Count) && IsKind(mMaterialKinds[(int)slot.Kind], material, slot))
			return slot.Kind;
		let effects = MaterialEffectFlags(material);
		uint64[4] identity = .(material.Pipeline.HashCode, slot.Textures.Key, (uint64)effects,
			HashBytes(material.DepthShaderName.Ptr, material.DepthShaderName.Length));
		let hash = HashBytes(&identity[0], sizeof(uint64[4]));
		var head = cNoKind;
		if (mMaterialKindByHash.TryGetValue(hash, let found))
			head = found;
		for (var k = head; k != cNoKind; k = mMaterialKinds[(int)k].NextOfHash)
		{
			if (IsKind(mMaterialKinds[(int)k], material, slot))
			{
				instance.Table.Kind = k;
				return k;
			}
		}
		let added = new MaterialKind();
		added.Config = material.Pipeline;
		added.Config.ShaderName = default;
		added.ShaderName.Set(material.Pipeline.ShaderName);
		added.DepthShaderName.Set(material.DepthShaderName);
		added.Effects = effects;
		added.Textures = slot.Textures;
		added.Depth = slot.Depth;
		added.NextOfHash = head;
		let id = (uint32)mMaterialKinds.Count;
		added.DepthKind = DepthKindOf(material, id, slot.Depth);
		mMaterialKinds.Add(added);
		mMaterialKindByHash[hash] = id;
		instance.Table.Kind = id;
		return id;
	}

	/// A material's kind in a depth or shadow pass, where a plain opaque material binds nothing.
	/// `depthProgramReads`: the program its depth draws run reads the material table.
	private static uint32 DepthKindOf(Material material, uint32 materialKind, bool depthProgramReads)
	{
		let plain = (material.Pipeline.BlendMode != .Masked) && material.DepthShaderName.IsEmpty
			&& (MaterialEffectFlags(material) == .None);
		if (plain)
		{
			// The built-in program over no material (DepthLikeFor): its faces are all it takes
			// from one. The blend mode is in the kind for a split mesh, whose blended slots do not
			// draw.
			return (uint32)material.Pipeline.CullMode | ((uint32)material.Pipeline.BlendMode << 4);
		}
		return ((materialKind != cNoKind) && depthProgramReads) ? cPlainDepthKinds + materialKind : cNoKind;
	}

	/// This frame's kind of a batch of `mesh` drawn by `flags`, its slots' kinds as given. `last`
	/// is the kind found before, compared first, and becomes this one.
	private uint32 BatchKindOf(StaticMesh mesh, uint32 flags, Span<uint64> slots, ref uint32 last)
	{
		bool Same(BatchKind kind)
		{
			return (kind.Mesh === mesh) && (kind.Flags == flags) && (kind.SlotCount == (uint32)slots.Length)
				&& (Internal.MemCmp(&mBatchKindSlots[(int)kind.FirstSlot], slots.Ptr, slots.Length * sizeof(uint64)) == 0);
		}
		if ((last != cNoKind) && Same(mBatchKinds[(int)last]))
			return last;
		uint64[3] identity = .((uint64)(int)Internal.UnsafeCastToPtr(mesh), flags,
			HashBytes(slots.Ptr, slots.Length * sizeof(uint64)));
		let hash = HashBytes(&identity[0], sizeof(uint64[3]));
		var head = cNoKind;
		if (mBatchKindByHash.TryGetValue(hash, let found))
			head = found;
		for (var k = head; k != cNoKind; k = mBatchKinds[(int)k].NextOfHash)
		{
			if (Same(mBatchKinds[(int)k]))
			{
				last = k;
				return k;
			}
		}
		var added = BatchKind();
		added.Mesh = mesh;
		added.Flags = flags;
		added.FirstSlot = (uint32)mBatchKindSlots.Count;
		added.SlotCount = (uint32)slots.Length;
		added.NextOfHash = head;
		mBatchKindSlots.AddRange(slots);
		let id = (uint32)mBatchKinds.Count;
		mBatchKinds.Add(added);
		mBatchKindByHash[hash] = id;
		last = id;
		return id;
	}

	/// Finds the kinds of run `run` of `batches`, whose materials PrepareMeshMaterials has just
	/// prepared (mSlotInstances).
	private void FindRunKinds(MeshSceneBatches batches, uint32 run, MeshBatchView batch)
	{
		var found = ref batches.Kinds[(int)run];
		found.FirstValue = (uint32)batches.SlotValues.Count;
		let count = mSlotInstances.Count;
		let flags = (uint32)batch.Category | (batch.Skinned ? (1U << 16) : 0) | (batch.Faded ? (1U << 17) : 0)
			| (MeshScene.BatchSplitsCategories(batch) ? (1U << 18) : 0);
		const uint32 cDepthFlag = 1U << 19;
		const uint32 cUnresolved = cNoKind - 1; // a slot that draws as the first
		// The forward's kind of each slot, then the depth passes'.
		mKindSlots.Clear();
		mKindSlots.Resize(count * 2);
		var forward = true;
		var depth = true;
		for (int i < count)
		{
			let instance = mSlotInstances[i];
			var value = SlotValue();
			var kind = cUnresolved;
			var depthKind = cUnresolved;
			var firstSame = (uint32)i;
			if (instance != null)
			{
				let material = instance.Material;
				kind = MaterialKindOf(instance);
				// A depth pass draws with the shared material, whatever this object overrides.
				depthKind = (kind != cNoKind) ? mMaterialKinds[(int)kind].DepthKind : DepthKindOf(material, cNoKind, false);
				if (batch.Alone && (depthKind >= cPlainDepthKinds))
					depthKind = cNoKind;
				value = .(instance.Table.ConstantsRow, instance.Table.Cutoff);
				for (uint32 k < firstSame)
				{
					if ((mSlotInstances[(int)k] != null) && (mSlotInstances[(int)k].Material === material))
						firstSame = k;
				}
			}
			forward = forward && (kind != cNoKind);
			depth = depth && (depthKind != cNoKind);
			let place = (uint64)firstSame << 32;
			mKindSlots[i] = place | kind;
			mKindSlots[count + i] = place | depthKind;
			batches.SlotValues.Add(value);
		}
		if (forward)
			found.Forward = BatchKindOf(batch.Mesh, flags, .(mKindSlots.Ptr, count), ref mLastBatchKind[0]);
		if (depth)
			found.Depth = BatchKindOf(batch.Mesh, flags | cDepthFlag, .(mKindSlots.Ptr + count, count), ref mLastBatchKind[1]);
	}

	/// Opens a mesh scene's pass: nothing of a kind is resolved yet.
	private void BeginKindDraws()
	{
		mKindDrawsOf.Clear();
		mKindDrawsOf.Resize(mBatchKinds.Count, cNoKind);
		mKindDrawsKept.Clear();
		mKindDraws.Clear();
		mKeepKindDraws = true;
	}

	/// What this pass resolved of `kind` for draws like `draw`, or null.
	private KindDraws* FindKindDraws(uint32 kind, SceneBatchDraw draw)
	{
		var k = (kind != cNoKind) ? mKindDrawsOf[(int)kind] : cNoKind;
		while (k != cNoKind)
		{
			let kept = &mKindDrawsKept[(int)k];
			if ((kept.Level == draw.Level) && (kept.Category == draw.Category) && (kept.Skinned == draw.Skinned))
				return kept;
			k = kept.Next;
		}
		return null;
	}

	/// Keeps what `draw` of `kind` resolved to, its KindDraw entries from `firstDraw`, for the
	/// pass's other batches of the kind.
	private void KeepKindDraws(uint32 kind, SceneBatchDraw draw, int firstDraw)
	{
		if (kind == cNoKind)
		{
			mKindDraws.Count = firstDraw;
			return;
		}
		var kept = KindDraws();
		kept.Level = draw.Level;
		kept.Category = draw.Category;
		kept.Skinned = draw.Skinned;
		kept.First = (uint32)firstDraw;
		kept.Count = (uint32)(mKindDraws.Count - firstDraw);
		kept.Next = mKindDrawsOf[(int)kind];
		mKindDrawsOf[(int)kind] = (uint32)mKindDrawsKept.Count;
		mKindDrawsKept.Add(kept);
	}

	public override void ResolveMeshScene(RenderRecordContext context, MeshScene scene,
		List<ResolvedDraw> outDraws)
	{
		let instances = MeshSceneInstances(scene);
		if (!mReady || !instances.IsValid)
			return;
		uint32 viewOffset;
		BindGroupHandle clusterBindGroup;
		if (!PrepareForwardView(context, out viewOffset, out clusterBindGroup))
			return;
		let retained = RetainedOf(scene);
		mDrawMerger.Clear();
		let drawnBefore = outDraws.Count;
		let batches = BatchesFor(scene);
		BeginKindDraws();
		GroupMeshScene(context, scene, false, scope [&] (draw) =>
			{
				let count = draw.Slots.Length;
				mRunRecords.Clear();
				// Each member's own fade and bones, as an item's.
				for (int k < count)
				{
					let bones = draw.Skinned ? SceneBones(retained, draw.Objects[k]) : null;
					mRunRecords.Add(.(draw.Slots[k], (bones != null) ? bones.Base : 0, (bones != null) ? bones.PrevBase : 0,
						draw.Faded ? scene.Description(draw.Objects[k]).Fade : 0.0f));
				}
				let kind = batches.Kinds[(int)draw.Run];
				let kept = FindKindDraws(kind.Forward, draw);
				if (kept != null)
				{
					// The kind's first batch resolved the draws: these members join them, each draw
					// with its own slot's material row.
					for (uint32 i = kept.First; i < kept.First + kept.Count; i++)
					{
						let joined = mKindDraws[(int)i];
						let row = batches.SlotValues[(int)(kind.FirstValue + joined.Slot)].Row;
						for (let record in mRunRecords)
						{
							mDrawMerger.Add(joined.Group, MeshTableDrawOffsets(record.InstanceIndex, record.BoneBase,
								record.PrevBoneBase, MeshTableDrawOffsets.Pack(row, record.Fade)));
						}
					}
					return;
				}
				let head = mSceneHead;
				FillBatchHead(scene, draw, head);
				// Looked up for each rather than kept: an upload may move what it points at.
				let uploaded = mMeshes.GetOrUpload(head.Mesh);
				if (uploaded case .Err)
					return;
				let material = (head.Material != null) ? head.Material : mDefaultMaterial;
				var config = ConfigFor(head, context);
				if (draw.Skinned)
				{
					config.VertexLayout = .SkinnedMesh;
					config.ShaderFlags |= .Skinned;
				}
				let firstDraw = mKindDraws.Count;
				EmitInstanced(context, viewOffset, clusterBindGroup, head, uploaded.Value, config, material,
					draw.Skinned, mRunRecords, null, instances, outDraws);
				KeepKindDraws(kind.Forward, draw, firstDraw);
			});
		mKeepKindDraws = false;
		EmitMerged("forward (mesh scene)", outDraws);
		mSceneDraws += (uint32)(outDraws.Count - drawnBefore);
	}

	public override void ResolveMeshSceneDepth(RenderRecordContext context, MeshScene scene,
		MeshSceneDepthPass pass, List<ResolvedDraw> outDraws)
	{
		let instances = MeshSceneInstances(scene);
		if (!mReady || !instances.IsValid)
			return;
		// The pass's view, as ResolveDepthLike writes it for items.
		let pick = pass == .Pick;
		let shadowView = mShadowViewRing.Allocate();
		if (!shadowView.Ok)
			return;
		if (pick)
		{
			var pickView = MeshPickViewData();
			pickView.ViewProj = context.ViewProj;
			pickView.SceneTime = context.TimeSeconds;
			pickView.Camera = context.CameraPos;
			*(MeshPickViewData*)shadowView.Ptr = pickView;
		}
		else
		{
			var shadowData = MeshShadowViewData(context.ViewProj);
			shadowData.SceneTime = context.TimeSeconds;
			shadowData.Camera = context.CameraPos;
			shadowData.FadeFromCamera = (context.View != null) ? 1 : 0;
			*(MeshShadowViewData*)shadowView.Ptr = shadowData;
		}
		let shadowViewOffset = shadowView.ByteOffset;
		StringView label = (pass == .Prepass) ? "depth (mesh scene)"
			: ((pass == .Shadow) ? "shadow (mesh scene)" : "pick (mesh scene)");
		let retained = RetainedOf(scene);
		// Batches whose draws are the same but for the instances they read (objects of different
		// materials that a depth like pass draws alike) are joined: one draw over all their
		// instances, which go into the offsets ring together.
		mDrawMerger.Clear();
		let batches = BatchesFor(scene);
		BeginKindDraws();
		GroupMeshScene(context, scene, pass == .Shadow, scope [&] (draw) =>
			{
				if ((pass == .Prepass) && (draw.Category != RenderCategories.Opaque))
					return; // the prepass draws opaque meshes only, as for items
				let count = draw.Slots.Length;
				mDepthRecords.Count = count;
				for (int k < count)
				{
					let bones = draw.Skinned ? SceneBones(retained, draw.Objects[k]) : null;
					if (pick)
					{
						// Each instance writes its own entity (index plus one, generation).
						let entity = scene.Description(draw.Objects[k]).EntityId;
						var record = MeshPickDrawOffsets(draw.Slots[k], (bones != null) ? bones.Base : 0,
							EntityTag.Generation(entity), EntityTag.Index(entity) + 1);
						Internal.MemCpy(&mDepthRecords[k], &record, sizeof(MergedInstance));
					}
					else
					{
						var record = MeshDrawOffsets(draw.Slots[k], (bones != null) ? bones.Base : 0,
							(bones != null) ? bones.PrevBase : 0, 0.0f);
						Internal.MemCpy(&mDepthRecords[k], &record, sizeof(MergedInstance));
					}
				}
				// The pick binds each material's own set, so it resolves each batch.
				let kinds = batches.Kinds[(int)draw.Run];
				let kind = pick ? cNoKind : kinds.Depth;
				let kept = FindKindDraws(kind, draw);
				if (kept != null)
				{
					for (uint32 i = kept.First; i < kept.First + kept.Count; i++)
					{
						let joined = mKindDraws[(int)i];
						let value = batches.SlotValues[(int)(kinds.FirstValue + joined.Slot)];
						for (let record in mDepthRecords)
						{
							if (joined.Table)
								mDrawMerger.Add(joined.Group, MeshDepthTableDrawOffsets(record.Words[0], record.Words[1], value.Cutoff, value.Row));
							else
								mDrawMerger.Add(joined.Group, record);
						}
					}
					return;
				}
				let head = mSceneHead;
				FillBatchHead(scene, draw, head);
				let uploaded = mMeshes.GetOrUpload(head.Mesh);
				if (uploaded case .Err)
					return;
				mDepthDraws.Clear();
				mDepthReads.Clear();
				EmitDepthInstanced(context, shadowViewOffset, head, uploaded.Value, draw.Skinned, 0, 0, instances, pick,
					mDepthDraws, pick ? null : mDepthReads);
				let firstDraw = mKindDraws.Count;
				MergeDepthRun();
				KeepKindDraws(kind, draw, firstDraw);
			});
		mKeepKindDraws = false;
		mSceneDraws += EmitMerged(label, outDraws);
	}

	/// Places mDrawMerger's groups in the offsets ring and appends the joined draws; answers how
	/// many groups were placed.
	private uint32 EmitMerged(StringView label, List<ResolvedDraw> outDraws)
	{
		uint32 placed = 0;
		for (int32 g < (int32)mDrawMerger.GroupCount)
		{
			let count = mDrawMerger.CountOf(g);
			let offsets = mOffsetsRing.AllocateRange(count, mOffsetsAlign);
			if (!offsets.Ok)
			{
				WarnInstanceRingFull(label, count);
				continue;
			}
			mDrawMerger.Place(g, offsets.Ptr, (uint32)offsets.ByteOffset);
			placed++;
		}
		mDrawMerger.Emit(outDraws);
		return placed;
	}

	/// Appends the forward draws merged until now and starts over: before a draw that joins none,
	/// where the order is seen (transparent).
	private void EmitMergedSoFar(List<ResolvedDraw> outDraws)
	{
		if (mDrawMerger.GroupCount > 0)
		{
			EmitMerged("forward", outDraws);
			mDrawMerger.Clear();
		}
	}

	/// Writes every distinct skinned palette of every scene the frame draws into the pool ONCE
	/// this frame and copies the populated range to the device, then records where each landed so
	/// a resolve can hand the draw its bone base. Before any pass: the alternative, uploading per
	/// pass, streams the same matrices once per cascade. Every scene at once (editor pages side by
	/// side): uploaded one scene at a time, each upload lost the one before it, and every page but
	/// the last drew its skinned meshes in their bind pose.
	/// Puts the constants of every material this frame's meshes draw with into
	/// the material table, and their textures in shared groups, where their shader reads them there.
	private void PrepareMaterials(Span<ExtractedScene> scenes)
	{
		var materialsScope = ProfileScope("mesh.materials");
		defer materialsScope.Dispose();
		// A submesh's draw has instance records of its own (each with its material's row), where a
		// run's submeshes shared one set: room for them past what PrepareFrame counted.
		uint64 more = 0;
		uint64 moreDepth = 0;
		for (let scene in scenes)
		{
			if (scene == null)
				continue;
			MeshRenderData last = null;
			for (let data in scene.Items)
			{
				if ((data == null) || (data.RendererId != RendererId))
					continue;
				let md = (MeshRenderData)data;
				if (md.MultiMesh)
				{
					let multiMesh = (MultiMeshRenderData)md;
					for (uint32 block <= multiMesh.SubmeshMaterialCount)
					{
						let material = SetBlockMaterial(multiMesh, block);
						if (material != null)
							PrepareTableMaterial(InstanceFor(material));
					}
					continue;
				}
				// Neighbours mostly draw with the same material, prepared already.
				if ((last == null) || (md.OverrideCount > 0) || (md.SubmeshMaterialCount > 0) || (last.OverrideCount > 0)
					|| (last.SubmeshMaterialCount > 0) || (md.Material != last.Material))
				{
					let extra = PrepareMeshMaterials(md);
					more += extra.forward;
					moreDepth += extra.depth;
				}
				last = md;
			}
		}
		// This frame's kinds, from nothing: what a mesh or a material draws with may have changed.
		mBatchKinds.Clear();
		mBatchKindSlots.Clear();
		mBatchKindByHash.Clear();
		mLastBatchKind = .(cNoKind, cNoKind);
		if (mMaterialKinds.Count > cMaxMaterialKinds)
		{
			ClearAndDeleteItems!(mMaterialKinds);
			mMaterialKindByHash.Clear();
		}
		for (let scene in mFrameMeshScenes)
		{
			let batches = BatchesFor(scene);
			for (uint32 r < (uint32)batches.Runs.Count)
			{
				let b = batches.Runs[(int)r].Batch;
				let members = (uint64)scene.BatchMembers(b).Length;
				if (members == 0)
					continue;
				FillBatchHead(scene, b, mPrepareHead);
				mPrepareHead.RendererId = RendererId;
				let extra = PrepareMeshMaterials(mPrepareHead);
				more += extra.forward * members;
				moreDepth += extra.depth * members;
				FindRunKinds(batches, r, scene.Batch(b));
			}
		}
		if (more > 0)
		{
			let cameras = (uint64)mViewCount * (1 + mCaptureFacePasses);
			let slots = (uint64)mDrawSlots + more * cameras + moreDepth * (cameras + (uint64)ShadowCascades.Count + mLocalShadowPassCount);
			mOffsetsRing.MakeRoom((uint32)slots * OffsetsAlignSlots);
		}
	}

	/// PrepareMaterials for what one mesh draws with; answers its submesh slots past the first,
	/// each with instance records of its own: in the forward, and in a depth or shadow pass (none
	/// unless one of its materials is read from the table there).
	private (uint32 forward, uint32 depth) PrepareMeshMaterials(MeshRenderData md)
	{
		// Whether a depth or shadow pass reads the material from the table: one it draws with no
		// material at all has nothing to read.
		bool InDepth(MaterialInstance instance)
		{
			let material = instance.Material;
			return instance.Table.Ready && instance.Table.Depth
				&& ((material.Pipeline.BlendMode == .Masked) || !material.DepthShaderName.IsEmpty
					|| (MaterialEffectFlags(material) != .None));
		}
		let first = (md.Material != null) ? md.Material : mDefaultMaterial;
		let own = InstanceFor(md, 0, first);
		PrepareTableMaterial(own);
		// A level of a detail chain draws its submeshes one by one too.
		uint32 submeshes = 1;
		if ((md.Mesh != null) && ((md.SubmeshMaterialCount > 0) || (md.Mesh.LodCount > 1)))
			submeshes = Math.Max((uint32)md.Mesh.SubMeshes.Count, 1);
		let extra = (uint32)(submeshes - 1);
		// Asked only of a mesh with submeshes to count.
		var depth = (extra > 0) && InDepth(own);
		mSlotInstances.Clear();
		mSlotInstances.Resize(Math.Max((int)md.SubmeshMaterialCount, 1));
		mSlotInstances[0] = own;
		for (uint32 slot < md.SubmeshMaterialCount)
		{
			let material = md.SubmeshMaterials[slot];
			if (material == null)
				continue;
			let instance = InstanceFor(md, slot, material);
			PrepareTableMaterial(instance);
			depth = depth || ((extra > 0) && InDepth(instance));
			mSlotInstances[(int)slot] = instance;
		}
		uint32 depthExtra = depth ? extra : 0;
		return (extra, depthExtra);
	}

	/// The instance's rows in the material table and its shared texture group, made again when the
	/// instance or the shaders changed; given back when its shader does not read the table.
	private void PrepareTableMaterial(MaterialInstance instance)
	{
		if ((instance.Table.Revision == instance.Revision) && (instance.Table.ShaderChanges == mShaders.Changes))
			return;
		instance.Table.Revision = instance.Revision;
		instance.Table.ShaderChanges = mShaders.Changes;
		instance.Table.Ready = false;
		let material = instance.Material;
		let shader = material.ShaderName;
		let constants = MaterialSystem.EncodeConstants(instance, mConstants);
		let rows = MaterialTable.RowsFor(mConstants.Count);
		if ((rows == 0) || !mShaders.DeclaredVariants(shader, .Vertex).HasFlag(.MaterialTable)
			|| !mShaders.DeclaredVariants(shader, .Fragment).HasFlag(.MaterialTable))
		{
			ReleaseTableRows(instance);
			return;
		}
		if (instance.Table.RowCount != rows)
		{
			ReleaseTableRows(instance);
			instance.Table.Row = mMaterialTable.Allocate(rows);
			instance.Table.RowCount = rows;
		}
		instance.Table.ConstantsRow = instance.Table.Row + constants;
		mMaterialTable.Write(instance.Table.Row, mConstants);
		instance.Table.Textures = mMaterials.PrepareTextureGroup(instance);
		// The row the draws carry must fit its bits.
		instance.Table.Ready = instance.Table.Textures.IsValid && ((instance.Table.Row + rows) < MeshTableDrawOffsets.cMaxRows);
		let depth = material.DepthShaderName.IsEmpty ? "shadow_depth" : StringView(material.DepthShaderName);
		instance.Table.Depth = mShaders.DeclaredVariants(depth, .Vertex).HasFlag(.MaterialTable)
			&& mShaders.DeclaredVariants(depth, .Fragment).HasFlag(.MaterialTable);
		instance.Table.Cutoff = CutoutThreshold(instance);
	}

	/// Whether the instance draws from the material table: its rows and texture group made from
	/// what it is now. Its effects' values are in its rows too.
	private bool DrawsFromTable(MaterialInstance instance)
	{
		return instance.Table.Ready && (instance.Table.Revision == instance.Revision)
			&& (instance.Table.ShaderChanges == mShaders.Changes);
	}

	/// Whether every submesh `md` draws reads its material from the table.
	private bool DrawsFromTable(MeshRenderData md)
	{
		let first = (md.Material != null) ? md.Material : mDefaultMaterial;
		if (!DrawsFromTable(InstanceFor(md, 0, first)))
			return false;
		for (uint32 slot < md.SubmeshMaterialCount)
		{
			let material = md.SubmeshMaterials[slot];
			if ((material != null) && !DrawsFromTable(InstanceFor(md, slot, material)))
				return false;
		}
		return true;
	}

	/// Gives back the instance's rows.
	private void ReleaseTableRows(MaterialInstance instance)
	{
		if (instance.Table.RowCount > 0)
			mMaterialTable.Free(instance.Table.Row, instance.Table.RowCount);
		instance.Table.Row = MaterialTable.cNoRow;
		instance.Table.RowCount = 0;
		instance.Table.Ready = false;
	}

	public override void UploadSkinning(Span<ExtractedScene> scenes, ICommandEncoder encoder)
	{
		var skinningScope = ProfileScope("mesh.skinning");
		defer skinningScope.Dispose();
		mBoneStart.Clear();
		mSkinnedScratch.Clear();
		if (!mReady)
			return;

		PrepareMaterials(scenes);
		mMaterialTable.Upload(encoder, mFrameIndex); // their changed rows, before any pass reads one
		// The table's buffer or the offsets ring may be a new one since the scenes' records went up.
		for (let scene in mFrameMeshScenes)
		{
			if (mMeshScenes.TryGetValue(scene, let retained))
				EnsureMeshSceneGroup(retained);
		}
		UploadInstances(scenes, encoder); // every plain mesh's record, before any pass reads one
		UploadMultiMeshes(scenes);

		// Once: bring the out of graph stand ins into the layout their descriptors expect, so
		// they are never sampled while undefined on a frame with no caster.
		if (!mDummyDepthInit)
		{
			if (mDummyShadowTexture.IsValid)
				encoder.TransitionTexture(mDummyShadowTexture, .Undefined, .DepthStencilRead);
			if (mDummyAtlasTexture.IsValid)
				encoder.TransitionTexture(mDummyAtlasTexture, .Undefined, .DepthStencilRead);
			if (mDummyCube.IsValid)
				encoder.TransitionTexture(mDummyCube, .Undefined, .ShaderRead);
			if (mDummyBrdf.IsValid)
				encoder.TransitionTexture(mDummyBrdf, .Undefined, .ShaderRead);
			if (mDummyProbeCube.IsValid)
				encoder.TransitionTexture(mDummyProbeCube, .Undefined, .ShaderRead);
			mDummyDepthInit = true;
		}

		// First the DISTINCT palettes across every scene of the frame, keyed by address so a
		// duplicate is skipped. Each per entity caster costs twice its bones: the current slab and
		// the previous one. All of them at once: the pool grows (if it must) before this frame's one
		// block is allocated, the only time it may.
		uint32 total = 0;
		for (let scene in scenes)
		for (let index in scene.SkinnedMeshItems)
		{
			let data = scene.Items[(int)index];
			if ((data == null) || (data.RendererId != RendererId))
				continue;

			let mesh = (MeshRenderData)data;
			if ((mesh.BoneMatrices == null) || (mesh.BoneCount == 0))
				continue;
			if ((mesh.Mesh == null) || !mesh.Mesh.IsSkinned)
				continue;

			let key = (int)(void*)mesh.BoneMatrices;
			if (mBoneStart.ContainsKey(key))
				continue;

			mBoneStart[key] = .();
			mSkinnedScratch.Add(.()
				{
					Current = mesh.BoneMatrices, Previous = mesh.PreviousBoneMatrices,
					Count = mesh.BoneCount, HasPrevious = true
				});
			total += mesh.BoneCount * 2;
		}

		// The mesh scenes' skinned objects, as the items: one palette pair each, shared by address.
		for (let meshScene in mFrameMeshScenes)
		{
			for (let objectIndex in meshScene.Posed)
			{
				let pose = meshScene.Pose(objectIndex);
				let mesh = meshScene.Description(objectIndex).Mesh;
				let key = (int)(void*)pose.Current;
				if ((mesh == null) || !mesh.IsSkinned || mBoneStart.ContainsKey(key))
					continue;
				mBoneStart[key] = .();
				mSkinnedScratch.Add(.()
					{
						Current = pose.Current, Previous = pose.Previous, Count = pose.BoneCount, HasPrevious = true
					});
				total += pose.BoneCount * 2;
			}
		}

		// Then the crowds' POSE POOLS: a set's palettes uploaded once, whatever its size.
		for (let scene in scenes)
		for (let index in scene.MultiMeshItems)
		{
			let data = scene.Items[(int)index];
			if ((data == null) || (data.RendererId != RendererId))
				continue;

			let mesh = (MeshRenderData)data;
			if (!mesh.MultiMesh)
				continue;

			let set = (MultiMeshRenderData)mesh;
			if ((set.PosePool == null) || (set.PoseCount == 0) || (set.PoseBoneCount == 0))
				continue;
			if ((set.Mesh == null) || !set.Mesh.IsSkinned)
				continue;

			let key = (int)(void*)set.PosePool;
			if (mBoneStart.ContainsKey(key))
				continue;

			mBoneStart[key] = .();
			let poolCount = set.PoseCount * set.PoseBoneCount;
			mSkinnedScratch.Add(.()
				{
					Current = set.PosePool, Previous = set.PreviousPosePool, Count = poolCount,
					HasPrevious = true
				});
			total += poolCount * 2;
		}

		if (total == 0)
		{
			mBoneStart.Clear();
			return;
		}

		if ((total > mBoneRing.SlotsPerFrame) && !GrowBonePool(total))
		{
			// Over the cap, or the allocation failed: this frame's casters render unskinned.
			mBoneStart.Clear();
			return;
		}

		let block = mBoneRing.AllocateRange(total);
		if (!block.Ok)
		{
			mBoneStart.Clear();
			return;
		}

		// Then write each into the block, current slab then previous, and record its bases.
		uint32 cursor = 0;
		for (let entry in mSkinnedScratch)
		{
			let count = entry.Count;
			let slotBase = block.SlotIndex + cursor;
			let destination = (Float4x4*)block.Ptr + cursor;

			Internal.MemCpy(destination, entry.Current, (int)count * sizeof(Float4x4));

			let key = (int)(void*)entry.Current;
			if (entry.HasPrevious)
			{
				Internal.MemCpy(destination + count,
					(entry.Previous != null) ? entry.Previous : entry.Current,
					(int)count * sizeof(Float4x4));
				mBoneStart[key] = .() { Base = slotBase, PrevBase = slotBase + count };
				cursor += count * 2;
			}
			else
			{
				mBoneStart[key] = .() { Base = slotBase, PrevBase = slotBase };
				cursor += count;
			}
		}

		// Mirror the populated range into device memory, then make it readable. The buffer goes
		// to the copy state first: last frame left it readable, and a backend that tracks states
		// (DX12) would otherwise barrier from a state the copy already left.
		encoder.TransitionBuffer(mBoneDevice, .ShaderRead, .CopyDst);
		encoder.CopyBufferToBuffer(mBoneRing.Buffer, block.ByteOffset, mBoneDevice,
			block.ByteOffset, (uint64)total * sizeof(Float4x4));
		encoder.TransitionBuffer(mBoneDevice, .CopyDst, .ShaderRead);
		// Each skinned item's slot, written into it once: the passes read it there, not from the
		// map per instance per pass.
		for (let scene in scenes)
		for (let index in scene.SkinnedMeshItems)
		{
			let md = (MeshRenderData)scene.Items[(int)index];
			if (mBoneStart.TryGetValue((int)(void*)md.BoneMatrices, let slot))
			{
				md.BoneBase = slot.Base;
				md.PrevBoneBase = slot.PrevBase;
				md.BoneSlotted = true;
			}
		}

		// Each posed mesh scene object's bases, read by its batch's draws this frame.
		for (let meshScene in mFrameMeshScenes)
		{
			if (!mMeshScenes.TryGetValue(meshScene, let retained))
				continue;
			for (let objectIndex in meshScene.Posed)
			{
				if (!mBoneStart.TryGetValue((int)(void*)meshScene.Pose(objectIndex).Current, let slot))
					continue;
				if (objectIndex >= (uint32)retained.Bones.Count)
				{
					retained.Bones.Resize((int)objectIndex + 1, .());
					retained.BonesFrame.Resize((int)objectIndex + 1, 0);
				}
				retained.Bones[(int)objectIndex] = slot;
				retained.BonesFrame[(int)objectIndex] = mFrameClock;
			}
		}

		for (let scene in scenes)
			FillSkinnedMultiMeshOffsets(scene);
	}

	/// Brings every instanced set's persistent buffer up to date and grows the shared ramp to
	/// the largest of them. A static set falls through instantly after its first upload, and
	/// that constant cost per frame is the whole point.
	/// PUBLIC for the lifecycle tests, which drive the pool directly; UploadSkinning is the
	/// frame's own caller.
	public void UploadMultiMeshes(Span<ExtractedScene> scenes)
	{
		// One frame, however many scenes it draws: a set ages by frames, not by scenes.
		var multiMeshScope = ProfileScope("mesh.multiMeshes");
		defer multiMeshScope.Dispose();
		mMultiMeshFrame++;
		EvictStaleMultiMeshSets(); // before any early return: a frame with no sets still ages them

		uint32 maxCount = 0;
		for (let scene in scenes)
		for (let index in scene.MultiMeshItems)
		{
			let data = scene.Items[(int)index];
			if ((data == null) || (data.RendererId != RendererId))
				continue;

			let mesh = (MeshRenderData)data;
			if (!mesh.MultiMesh)
				continue;

			let set = (MultiMeshRenderData)mesh;
			if (set.InstanceCount > maxCount)
				maxCount = set.InstanceCount;
		}

		if (maxCount == 0)
			return;
		if (!EnsureRamp(maxCount))
			return;

		for (let scene in scenes)
		for (let index in scene.MultiMeshItems)
		{
			let data = scene.Items[(int)index];
			if ((data == null) || (data.RendererId != RendererId))
				continue;

			let mesh = (MeshRenderData)data;
			if (mesh.MultiMesh)
				EnsureMultiMeshSet((MultiMeshRenderData)mesh);
		}
	}

	/// Grows the shared ramp to hold at least this many slots. Its values are static per
	/// index, so it is filled once per allocation and never rewritten.
	private bool EnsureRamp(uint32 count)
	{
		if ((mRampBuffer.IsValid) && (count <= mRampCapacity))
			return true;

		// A frame in flight may still be reading the old one: the device keeps it until it is
		// done.
		if (mRampBuffer.IsValid)
			mDevice.DestroyBuffer(ref mRampBuffer);

		// The forward's ramp, then the pick pass's, each a multiple of sixteen entries so the pick
		// part starts on the strictest storage offset alignment (a set's draw binds it there).
		Compiler.Assert(sizeof(MeshPickDrawOffsets) == sizeof(MeshDrawOffsets)); // one ramp holds both layouts
		let capacity = MultiMeshRegionCapacity(count);
		var desc = BufferDesc();
		desc.Size = 2 * (uint64)capacity * sizeof(MeshDrawOffsets);
		desc.Usage = .StorageRead | .CopyDst;
		desc.Memory = .CpuToGpu;
		desc.Label = "mesh.multimesh.ramp";

		if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
		{
			mRampCapacity = 0;
			return false;
		}
		mRampBuffer = buffer;

		let mapped = (uint8*)mDevice.Map(buffer);
		if (mapped != null)
		{
			let forward = (MeshDrawOffsets*)mapped;
			let pick = (MeshPickDrawOffsets*)(mapped + (int)capacity * sizeof(MeshDrawOffsets));
			for (uint32 i = 0; i < capacity; i++)
			{
				forward[i] = .(i, 0, 0, 0.0f);
				pick[i] = .(i, 0, 0, 0);
			}
			mDevice.Unmap(buffer);
		}

		mRampCapacity = capacity;
		return true;
	}

	/// Brings one set's persistent buffer and its per region groups up to date, reallocating
	/// on first sight or a grow and re-uploading only when the version has moved.
	/// Releases one set's GPU objects (the device keeps them while frames in flight use them).
	private void ReleaseMultiMeshSet(MultiMeshSet set)
	{
		ReleaseSetGroups(set);
		if (set.InstanceBuffer.IsValid)
			mDevice.DestroyBuffer(ref set.InstanceBuffer);
		if (set.OffsetsBuffer.IsValid)
			mDevice.DestroyBuffer(ref set.OffsetsBuffer);
		if (set.SetBuffer.IsValid)
			mDevice.DestroyBuffer(ref set.SetBuffer);
		set.Capacity = 0;
		set.OffsetsCapacity = 0;
		set.Blocks = 0;
	}

	/// Destroys a set's bind groups (the device keeps them while frames in flight use them);
	/// none bind them then, so they are made again before the set draws.
	private void ReleaseSetGroups(MultiMeshSet set)
	{
		for (var group in ref set.Groups)
		{
			if (group.IsValid)
				mDevice.DestroyBindGroup(ref group);
		}
		set.Groups.Clear();
		set.GroupsOffsets = .Invalid;
	}

	/// The material a set's InstanceSet block `block` is for: the set's own for block nought (the
	/// default one when it has none), its submesh slot's for the rest (null for an empty slot).
	private Material SetBlockMaterial(MultiMeshRenderData multiMesh, uint32 block)
	{
		if (block == 0)
			return (multiMesh.Material != null) ? multiMesh.Material : mDefaultMaterial;
		return (block <= multiMesh.SubmeshMaterialCount) ? multiMesh.SubmeshMaterials[block - 1] : null;
	}

	/// Drops the sets whose last extraction is further back than the eviction window.
	private void EvictStaleMultiMeshSets()
	{
		if (mMultiMeshSets.IsEmpty)
			return;

		let stale = scope List<uint64>();
		for (let pair in mMultiMeshSets)
		{
			if ((mMultiMeshFrame - pair.value.LastFrame) > cMultiMeshEvictFrames)
				stale.Add(pair.key);
		}
		for (let key in stale)
		{
			if (mMultiMeshSets.GetAndRemove(key) case .Ok(let pair))
			{
				ReleaseMultiMeshSet(pair.value);
				delete pair.value;
			}
		}
	}

	/// How many instanced sets the pool holds, for the lifecycle tests.
	public int MultiMeshSetCount => mMultiMeshSets.Count;

	/// A test readback of a set's first InstanceSet block for one REGION: its fade window, its
	/// count, its pick id and its own material's row.
	public bool ReadMultiMeshInstanceSet(uint64 key, uint32 region, out MeshInstanceSetData block)
	{
		block = .();
		if (!mMultiMeshSets.TryGetValue(key, let set))
			return false;
		if ((!set.SetBuffer.IsValid) || (region >= (uint32)MultiMeshSet.cMaxFramesInFlight))
			return false;
		let mapped = (uint8*)mDevice.Map(set.SetBuffer);
		if (mapped == null)
			return false;
		block = *(MeshInstanceSetData*)(mapped + (int)region * (int)set.Blocks * (int)cViewSlot);
		mDevice.Unmap(set.SetBuffer);
		return true;
	}

	/// A test readback of the TINT written for one instance.
	public bool ReadMultiMeshInstanceTint(uint64 key, uint32 region, uint32 index, out Color tint)
	{
		tint = .(1, 1, 1, 1);
		if (!mMultiMeshSets.TryGetValue(key, let set))
			return false;
		if ((!set.InstanceBuffer.IsValid) || (region >= (uint32)MultiMeshSet.cMaxFramesInFlight)
			|| (index >= set.Capacity))
			return false;

		let mapped = (MeshInstanceData*)mDevice.Map(set.InstanceBuffer);
		if (mapped == null)
			return false;
		tint = mapped[(int)region * (int)set.Capacity + (int)index].Tint;
		mDevice.Unmap(set.InstanceBuffer);
		return true;
	}

	/// A test readback: the world matrix uploaded for one instance of one REGION of the set
	/// keyed `key`, false when there is no such set, region or slot.
	///
	/// Maps the buffer, so it is for a host visible test device and nothing else.
	public bool ReadMultiMeshInstance(uint64 key, uint32 region, uint32 index, out Float4x4 world)
	{
		world = .Identity();
		if (!mMultiMeshSets.TryGetValue(key, let set))
			return false;
		if ((!set.InstanceBuffer.IsValid) || (region >= (uint32)MultiMeshSet.cMaxFramesInFlight)
			|| (index >= set.Capacity))
			return false;

		let mapped = (MeshInstanceData*)mDevice.Map(set.InstanceBuffer);
		if (mapped == null)
			return false;
		world = mapped[(int)region * (int)set.Capacity + (int)index].World;
		mDevice.Unmap(set.InstanceBuffer);
		return true;
	}

	private void EnsureMultiMeshSet(MultiMeshRenderData multiMesh)
	{
		MultiMeshSet set;
		if (!mMultiMeshSets.TryGetValue(multiMesh.Key, out set))
		{
			set = new MultiMeshSet();
			mMultiMeshSets[multiMesh.Key] = set;
		}
		set.LastFrame = mMultiMeshFrame;

		let regions = Min(mFramesInFlight, (uint32)MultiMeshSet.cMaxFramesInFlight);
		let region = mFrameIndex % regions;
		set.Region = region;
		// The whole list when the item carries one: a faded set draws a prefix of it.
		let uploadCount = Max(multiMesh.InstanceCount, multiMesh.UploadCount);

		if ((!set.InstanceBuffer.IsValid) || (uploadCount > set.Capacity))
		{
			// A frame in flight may still reference the old buffer and groups: the device keeps
			// them until it is done. The groups bind the old buffer.
			ReleaseSetGroups(set);
			if (set.InstanceBuffer.IsValid)
				mDevice.DestroyBuffer(ref set.InstanceBuffer);

			// The capacity is ROUNDED so region r's byte offset meets every backend's storage
			// buffer offset alignment.
			let capacity = MultiMeshRegionCapacity(uploadCount);
			let regionBytes = (uint64)capacity * sizeof(MeshInstanceData);
			var desc = BufferDesc();
			desc.Size = (uint64)regions * regionBytes;
			desc.Usage = .StorageRead | .CopyDst;
			desc.Memory = .CpuToGpu;
			desc.Label = "mesh.multimesh.instances";

			if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
			{
				set.Capacity = 0;
				return;
			}
			set.InstanceBuffer = buffer;
			set.Capacity = capacity;
			// Fresh bytes, so every region is behind.
			for (int r < MultiMeshSet.cMaxFramesInFlight)
			{
				set.RegionVersion[r] = 0;
				set.RegionCount[r] = 0;
			}
		}

		set.Count = multiMesh.InstanceCount;

		// The set's InstanceSet blocks, one per material slot in each region.
		let blocks = 1 + multiMesh.SubmeshMaterialCount;
		if ((!set.SetBuffer.IsValid) || (set.Blocks != blocks))
		{
			ReleaseSetGroups(set);
			if (set.SetBuffer.IsValid)
				mDevice.DestroyBuffer(ref set.SetBuffer);
			set.Blocks = blocks;
			var setDesc = BufferDesc();
			setDesc.Size = (uint64)MultiMeshSet.cMaxFramesInFlight * blocks * cViewSlot;
			setDesc.Usage = .Uniform | .CopyDst;
			setDesc.Memory = .CpuToGpu;
			setDesc.Label = "mesh.multimesh.instance-set";
			if (!(mDevice.CreateBuffer(setDesc) case .Ok(let setBuffer)))
				return;
			set.SetBuffer = setBuffer;
		}

		// This frame's, in its own region so the GPU's read of the last frame's is untouched: the
		// fade window, the count each instance's rank divides by (the whole list, of which a faded
		// set draws a prefix), the one entity the set picks as, and the row of the block's
		// material.
		set.Rows.Clear();
		set.Rows.Resize((int)blocks);
		let setMapped = (uint8*)mDevice.Map(set.SetBuffer);
		if (setMapped != null)
		{
			var block = MeshInstanceSetData();
			block.FadeStart = multiMesh.FadeStart;
			block.FadeEnd = multiMesh.FadeEnd;
			block.InstanceCount = Math.Max(uploadCount, 1);
			block.PickIndex = EntityTag.Index(multiMesh.EntityId) + 1;
			block.PickGeneration = EntityTag.Generation(multiMesh.EntityId);
			for (uint32 b < blocks)
			{
				let material = SetBlockMaterial(multiMesh, b);
				let instance = (material != null) ? InstanceFor(material) : null;
				block.MaterialRow = ((instance != null) && DrawsFromTable(instance)) ? instance.Table.ConstantsRow + 1 : 0;
				set.Rows[(int)b] = block.MaterialRow;
				*(MeshInstanceSetData*)(setMapped + ((int)region * (int)blocks + (int)b) * (int)cViewSlot) = block;
			}
			mDevice.Unmap(set.SetBuffer);
		}

		// A frame writes ONLY its own region while the GPU reads the previous one, which is
		// what makes this hazard free, and only when that region is behind the item: a new
		// version, so a static set writes once per region and a per frame dynamic one every
		// frame, or a draw count above what the region was last written with, whose tail
		// would otherwise be stale bytes, and stale differently per region.
		let behind = (set.RegionVersion[region] != multiMesh.Version)
			|| (set.RegionCount[region] < uploadCount);
		if (behind && (set.InstanceBuffer.IsValid) && (multiMesh.Transforms != null))
		{
			let mapped = (MeshInstanceData*)mDevice.Map(set.InstanceBuffer);
			if (mapped != null)
			{
				let destination = mapped + (int)region * (int)set.Capacity;
				for (uint32 i = 0; i < uploadCount; i++)
				{
					let tint = (multiMesh.Tints != null) ? multiMesh.Tints[i] : multiMesh.Color;
					// Static content has no motion, so the previous world is the current one.
					destination[i] = .(multiMesh.Transforms[i], multiMesh.Transforms[i], tint);
				}
				mDevice.Unmap(set.InstanceBuffer);
				set.RegionVersion[region] = multiMesh.Version;
				set.RegionCount[region] = uploadCount;
			}
		}

		// A skinned crowd needs its own offsets buffer, whose bone bases change every frame.
		// It is allocated here and FILLED once the pool's base is known.
		set.Skinned = (multiMesh.PosePool != null) && (multiMesh.PoseCount > 0)
			&& (multiMesh.PoseBoneCount > 0);

		if (set.Skinned
			&& ((!set.OffsetsBuffer.IsValid) || (multiMesh.InstanceCount > set.OffsetsCapacity)))
		{
			if (set.OffsetsBuffer.IsValid)
				mDevice.DestroyBuffer(ref set.OffsetsBuffer);

			// One region per frame in flight: these are rewritten EVERY frame, so each writes
			// its own while the GPU reads the previous, never the same bytes. Each region holds
			// the forward's part, then the pick pass's, each a multiple of sixteen entries so every
			// part starts on the strictest storage offset alignment (a draw binds it there).
			let offsetsCapacity = MultiMeshRegionCapacity(multiMesh.InstanceCount);
			var desc = BufferDesc();
			desc.Size = (uint64)mFramesInFlight * 2 * (uint64)offsetsCapacity * sizeof(MeshDrawOffsets);
			desc.Usage = .StorageRead | .CopyDst;
			desc.Memory = .CpuToGpu;
			desc.Label = "mesh.multimesh.offsets";

			if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
			{
				set.OffsetsCapacity = 0;
				return;
			}
			set.OffsetsBuffer = buffer;
			set.OffsetsCapacity = offsetsCapacity;
		}

		// Set one groups per region, each over its own slice of the instance buffer so the
		// shader's Instances[i] indexes within the bound region, one for each InstanceSet block,
		// with the set's draw offsets: its own when skinned, the shared ramp when not, a window of
		// one part bound at the draw's part by its dynamic offset. Made again when any of them
		// changes.
		let offsets = set.Skinned ? set.OffsetsBuffer : mRampBuffer;
		let window = (uint64)(set.Skinned ? set.OffsetsCapacity : mRampCapacity) * sizeof(MeshDrawOffsets);
		let materials = MaterialRows;
		if ((set.InstanceBuffer.IsValid) && (offsets.IsValid)
			&& ((set.GroupsOffsets != offsets) || (set.GroupsMaterials != materials) || (set.GroupsWindow != window)))
		{
			// A frame in flight may still reference the old groups: the device keeps them.
			ReleaseSetGroups(set);
			let regionBytes = (uint64)set.Capacity * sizeof(MeshInstanceData);
			for (uint32 at < regions * blocks)
			{
				BindGroupEntry[4] entries = .(
					BindGroupEntry.BufferEntry(set.InstanceBuffer, (uint64)(at / blocks) * regionBytes, regionBytes),
					BindGroupEntry.BufferEntry(set.SetBuffer, (uint64)at * cViewSlot,
						sizeof(MeshInstanceSetData)),
					BindGroupEntry.BufferEntry(offsets, 0, window),
					BindGroupEntry.BufferEntry(materials, 0, mDevice.Describe(materials).Size));
				var bindGroupDesc = BindGroupDesc();
				bindGroupDesc.Layout = mInstanceLayout;
				bindGroupDesc.Entries = .(&entries[0], 4);

				if (!(mDevice.CreateBindGroup(bindGroupDesc) case .Ok(let group)))
				{
					// Tried again next frame; the set draws nothing until then.
					ReleaseSetGroups(set);
					return;
				}
				set.Groups.Add(group);
			}
			set.GroupsOffsets = offsets;
			set.GroupsMaterials = materials;
			set.GroupsWindow = window;
		}
	}

	/// Fills each skinned set's per instance offsets: the instance's index into its own buffer,
	/// and its pose's base in the shared pool. Once per frame, shared by every pass.
	private void FillSkinnedMultiMeshOffsets(ExtractedScene scene)
	{
		let region = mFrameIndex % mFramesInFlight;

		for (let data in scene.Items)
		{
			if ((data == null) || (data.RendererId != RendererId))
				continue;

			let mesh = (MeshRenderData)data;
			if (!mesh.MultiMesh)
				continue;

			let multiMesh = (MultiMeshRenderData)mesh;
			if ((multiMesh.PosePool == null) || (multiMesh.PoseCount == 0)
				|| (multiMesh.PoseBoneCount == 0))
				continue;

			if (!mMultiMeshSets.TryGetValue(multiMesh.Key, let set))
				continue;
			if ((!set.OffsetsBuffer.IsValid) || (set.OffsetsCapacity == 0))
				continue;

			if (!mBoneStart.TryGetValue((int)(void*)multiMesh.PosePool, let pool))
				continue;

			// Write ONLY this frame's region, the GPU reading the previous one: its forward part,
			// then its pick part, OffsetsCapacity entries on.
			let regionBase = region * 2 * set.OffsetsCapacity;
			let mapped = (MeshDrawOffsets*)mDevice.Map(set.OffsetsBuffer);
			if (mapped == null)
				continue;
			let pickMapped = (MeshPickDrawOffsets*)(mapped + (int)(regionBase + set.OffsetsCapacity));

			for (uint32 i = 0; i < multiMesh.InstanceCount; i++)
			{
				// This instance's pose out of the shared palettes, by the caller's policy. The
				// slot is stable per instance across frames, so the previous pose lines up and
				// the motion vectors stay right.
				let pose = PoseSelection.SelectPose(multiMesh.PoseAssignment, i, multiMesh.PoseCount,
					multiMesh.PoseIndices, (multiMesh.InstanceClips != null) ? multiMesh.InstanceClips[i] : 0,
					multiMesh.PosesPerClip);
				let bucket = pose * multiMesh.PoseBoneCount;
				mapped[regionBase + i] = .(i, pool.Base + bucket, pool.PrevBase + bucket, 0.0f);
				pickMapped[i] = .(i, pool.Base + bucket, 0, 0); // ids nought: the set's own
			}

			mDevice.Unmap(set.OffsetsBuffer);
			set.OffsetsByteOffset = regionBase * (uint32)sizeof(MeshDrawOffsets);
		}
	}

	// ==================== Resolving ====================

	/// The forward's state for a camera view (its set nought group, its lights, its clustered
	/// light lists, its view block in the view ring): the view block's offset and the cluster
	/// bind group. False when it cannot be had.
	private bool PrepareForwardView(RenderRecordContext context, out uint32 viewOffset,
		out BindGroupHandle clusterBindGroup)
	{
		viewOffset = 0;
		clusterBindGroup = .Invalid;
		// This VIEW's set nought group, carrying its own scene's environment.
		if (!EnsureViewBindGroup(context))
			return false;

		// This view's lights into the ring, bound whole: the shader reads them from the
		// offset stamped into the view block. A scene's lights go up ONCE a frame: this runs per
		// renderer run in each pass of each view, and an upload per call ran the ring out, after
		// which a view read slot nought onward, the lights of whichever scene went first.
		var lightCount = Math.Min((uint32)context.Lights.Length, cMaxLights);
		uint32 lightOffset = 0;
		if (lightCount > 0)
		{
			let key = (int)(void*)context.Lights.Ptr;
			if (mLightUploads.TryGetValue(key, let upload))
			{
				lightOffset = upload.Offset;
				lightCount = upload.Count;
			}
			else
			{
				let range = mLightRing.AllocateRange(lightCount);
				if (range.Ok)
				{
					Internal.MemCpy(range.Ptr, context.Lights.Ptr, (int)lightCount * sizeof(GpuLight));
					lightOffset = range.SlotIndex;
				}
				else
				{
					// SetSceneLights sized the ring for every scene; a renderer driven without it
					// runs out here. The view draws unlit rather than with another scene's lights.
					if (!mLightOverflowLogged)
					{
						GlobalLog(.Warning, "MeshRenderer: the light ring is full ({} slots a frame); {} lights dropped, the view drawn unlit",
							mLightRing.SlotsPerFrame, lightCount);
						mLightOverflowLogged = true;
					}
					lightCount = 0;
				}
				mLightUploads[key] = .() { Offset = lightOffset, Count = lightCount };
			}
		}

		// This view's clustered light lists. Without them the grid width stays nought, which
		// is what makes the shader fall back to looping every light. No lights uploaded: the
		// binned indices name none, so the lists are not bound.
		clusterBindGroup = mDummyClusterBindGroup;
		if (context.Cluster.Valid && (lightCount > 0))
		{
			// A slot per view AND frame: two views in one frame have different buffers and must
			// not share a group, or it thrashes and frees a set still in flight.
			clusterBindGroup = EnsureClusterBindGroup(context.ViewIndex, context.FrameIndex, context.Cluster.Offsets,
				context.Cluster.LightIndices, context.Cluster.Version);
		}

		var viewData = MeshViewData();
		viewData.ViewProj = context.ViewProj;
		viewData.PrevViewProj = context.PrevViewProj;
		viewData.Jitter = context.Jitter;
		viewData.PrevJitter = context.PrevJitter;
		viewData.View = context.ViewMatrix;
		viewData.CameraPos = context.CameraPos;
		viewData.Ambient = context.Ambient;

		let iblActive = context.Ibl.Valid && (context.Ibl.ShBuffer.IsValid)
			&& (context.Ibl.PrefilterView.IsValid) && (context.Ibl.BrdfView.IsValid);
		// Below nought means the shading falls back to flat ambient.
		viewData.IblMaxLod = iblActive ? context.Ibl.MaxLod : -1.0f;

		// The probes are off DURING a probe capture, so a metallic surface reflects the sky
		// rather than the probe that is not built yet, which would bake it black.
		viewData.ProbeBase = context.ProbeBase;
		viewData.ProbeCount = context.ProbesEnabled ? context.ProbeCount : 0;

		viewData.LightCount = (float)lightCount;
		viewData.LightOffset = lightOffset;

		if (context.Cascades.Valid)
		{
			for (int c < ShadowCascades.Count)
				viewData.CascadeViewProj[c] = context.Cascades.ViewProjection[c];

			viewData.CascadeSplitFar = .(context.Cascades.SplitFar[0],
				context.Cascades.SplitFar[1], context.Cascades.SplitFar[2],
				context.Cascades.SplitFar[3]);
			viewData.CascadeTexelSize = .(context.Cascades.TexelWorldSize[0],
				context.Cascades.TexelWorldSize[1], context.Cascades.TexelWorldSize[2],
				context.Cascades.TexelWorldSize[3]);
			viewData.ShadowCascadeCount = (float)ShadowCascades.Count;
			viewData.CascadeLayerBase = (float)context.CascadeLayerBase;

			// The caster light's own biases (its LightComponent, through DirectionalShadow): the
			// normal offset in TEXELS, scaled by the cascade's world texel size in the shader, and
			// the receiver's compare bias. Defaults: ShadowBiasDefaults.
			viewData.ShadowNormalBias = context.Cascades.NormalBias;
			viewData.ShadowDepthBias = context.Cascades.DepthBias;
			viewData.ShadowFarFade = context.Cascades.FarFade; // the scene's fade width at the reach
		}

		// The vertical sign for a shadow lookup. The shadow map rasterises the same way the
		// colour target does, so a flipped target reads it one way and a negative viewport the
		// other. OUTSIDE the cascade block: a local shadow lookup uses this sign too, and local
		// shadows exist without any directional cascade, where the default would collapse every
		// lookup onto one row of the atlas.
		viewData.ShadowUvYSign = mDevice.NeedsClipSpaceYFlip ? 1.0f : -1.0f;
		viewData.DebugMode = (uint32)context.DebugSemantic;
		viewData.IblDiffuse = context.IblDiffuseIntensity;
		viewData.IblSpecular = context.IblSpecularIntensity;
		viewData.SceneTime = context.TimeSeconds;
		// The previous position sways at last frame's time.
		viewData.PrevSceneTime = context.PrevTimeSeconds;

		// The ring's base plus THIS view's scene's, the scenes' entries being concatenated and
		// each light's index being relative to its own scene.
		viewData.LocalShadowBase = mLocalShadowBase + context.LocalShadowEntryBase;

		if (context.Cluster.Valid)
		{
			viewData.ClusterGridX = context.Cluster.GridX;
			viewData.ClusterGridY = context.Cluster.GridY;
			viewData.ClusterSliceCount = context.Cluster.SliceCount;
			viewData.ClusterTileSize = context.Cluster.TileSize;
			viewData.ClusterViewportX = context.Cluster.ViewportX;
			viewData.ClusterViewportY = context.Cluster.ViewportY;
			viewData.ClusterNear = context.Cluster.NearZ;
			viewData.ClusterFar = context.Cluster.FarZ;
			viewData.ClusterLogScale = context.Cluster.LogScale;
			viewData.ClusterLogBias = context.Cluster.LogBias;
		}

		// Every run of a pass, and every pass of a view, writes the same block: one slot for all.
		return mViewRing.SlotFor(&viewData, (uint32)sizeof(MeshViewData), out viewOffset);
	}

	public override void Resolve(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		if (!mReady || items.IsEmpty)
			return;

		uint32 viewOffset;
		BindGroupHandle clusterBindGroup;
		if (!PrepareForwardView(context, out viewOffset, out clusterBindGroup))
			return;

		// A blended run is one item, its back to front order having to dominate: its draws join
		// only the ones sorted just before them (EmitForward).
		let allowInstancing = (items[0].Data.Category != RenderCategories.Transparent);
		mDrawMerger.Clear();

		var i = 0;
		while (i < items.Length)
		{
			let head = (MeshRenderData)items[i].Data;

			// An instanced SET is one item drawn many times from its own persistent buffer,
			// handled on its own and never merged into a neighbouring run.
			if (head.MultiMesh)
			{
				if (mMeshes.GetOrUpload(head.Mesh) case .Ok(let gpuMesh))
				{
					if (!allowInstancing)
						EmitMergedSoFar(outDraws);
					ResolveMultiMesh(context, viewOffset, clusterBindGroup,
						(MultiMeshRenderData)head, gpuMesh, outDraws);
				}
				i++;
				continue;
			}

			// Skinned and faded meshes batch like any other: identical instances collapse into
			// one instanced draw, and a lone one into an instanced draw of one, each instance with
			// its own bones and fade.
			let headFaded = head.Fade > 0.0f;
			// A run draws skinned or not by its head: an item that is the other breaks it.
			let headSkinned = (head.BoneMatrices != null) && (head.BoneCount > 0);

			// The run extends while the mesh and its materials (every slot's: the run draws with
			// its head's) match, and while it stays faded or solid as a whole: the two draw with
			// different pipelines (DITHER). A mesh with material overrides draws alone, with
			// instances of its own.
			var j = i + 1;
			if (allowInstancing && (head.OverrideCount == 0))
			{
				while (j < items.Length)
				{
					let next = (MeshRenderData)items[j].Data;
					if (next.MultiMesh || (next.Mesh != head.Mesh)
						|| (next.Material != head.Material) || !next.SameSubmeshMaterials(head)
						|| ((next.Fade > 0.0f) != headFaded)
						|| (((next.BoneMatrices != null) && (next.BoneCount > 0)) != headSkinned)
						|| (next.OverrideCount > 0)
						|| (next.CategorySlots != head.CategorySlots)) // a split mesh's item draws some slots only
						break;
					j++;
				}
			}
			let runLength = (uint32)(j - i);

			if (mMeshes.GetOrUpload(head.Mesh) case .Ok(let gpuMesh))
			{
				// A run of one draws as an instanced draw of one: one path for every mesh.
				ResolveInstanced(context, viewOffset, clusterBindGroup, items, i, runLength, head,
					gpuMesh, outDraws);
			}

			i = j;
		}
		EmitMerged("forward", outDraws);
	}

	/// Re-emits this view's draws as DEPTH ONLY casters, the context's matrix being the
	/// light's. It mirrors the batching above but produces depth only draws, reusing the draw
	/// offsets ring, which is what it was sized for, and the instance table.
	public override void ResolveDepthOnly(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		ResolveDepthLike(context, items, outDraws, false);
	}

	/// Re-emits this view's draws as PICK ID writers, the context's matrix being the cropped
	/// camera projection and its colour format the RG32Uint id target: the depth only path
	/// with the pick_ids shader, whose fragment writes each draw's entity index plus one and
	/// generation. Static, skinned, instanced and multi mesh draws all pick; a masked material
	/// keeps its cutout.
	public override void ResolvePickIds(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		ResolveDepthLike(context, items, outDraws, true);
	}

	/// The shared body of the depth only and the pick id paths.
	private void ResolveDepthLike(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws, bool pick)
	{
		if (!mReady || items.IsEmpty)
			return;

		let shadowView = mShadowViewRing.Allocate();
		if (!shadowView.Ok)
			return;

		if (pick)
		{
			// The pass level view: the cropped matrix and no group id, the draws carrying
			// their own.
			var pickView = MeshPickViewData();
			pickView.ViewProj = context.ViewProj;
			pickView.SceneTime = context.TimeSeconds;
			// The camera the instance fade measures from.
			pickView.Camera = context.CameraPos;
			*(MeshPickViewData*)shadowView.Ptr = pickView;
		}
		else
		{
			var shadowData = MeshShadowViewData(context.ViewProj);
			shadowData.SceneTime = context.TimeSeconds;
			shadowData.Camera = context.CameraPos;
			// A faded set's shadow fades from the camera the pass couples to; a pass with none
			// (no view) draws every instance.
			shadowData.FadeFromCamera = (context.View != null) ? 1 : 0;
			*(MeshShadowViewData*)shadowView.Ptr = shadowData;
		}
		let shadowViewOffset = shadowView.ByteOffset;

		// Runs whose draws are the same but for their instances (items of different materials that
		// a depth like pass draws alike) are joined into one draw, placed once every run is resolved.
		mDrawMerger.Clear();
		var i = 0;
		while (i < items.Length)
		{
			// OURS ONLY. The dispatcher groups runs by renderer, but a foreign item sharing a
			// category and cast to mesh data is silent nonsense, so the gate is hard.
			if (items[i].Data.RendererId != RendererId)
			{
				i++;
				continue;
			}

			let head = (MeshRenderData)items[i].Data;
			if (head.MultiMesh)
			{
				if (mMeshes.GetOrUpload(head.Mesh) case .Ok(let gpuMesh))
					ResolveMultiMeshDepth(context, shadowViewOffset, (MultiMeshRenderData)head,
						gpuMesh, outDraws, pick);
				i++;
				continue;
			}

			// Skinned casters batch like static ones, a lone one as a run of one. A run draws
			// skinned or not by its head, so an item that is the other breaks it.
			let headSkinned = (head.BoneMatrices != null) && (head.BoneCount > 0);
			var j = i + 1;
			while (j < items.Length)
			{
				let next = (MeshRenderData)items[j].Data;
				if (next.MultiMesh || (next.Mesh != head.Mesh) || (next.Material != head.Material)
					|| !next.SameSubmeshMaterials(head)
					|| (((next.BoneMatrices != null) && (next.BoneCount > 0)) != headSkinned)
					|| (next.CategorySlots != head.CategorySlots)) // a split mesh's item draws some slots only
					break;
				j++;
			}
			let runLength = (uint32)(j - i);

			if (mMeshes.GetOrUpload(head.Mesh) case .Ok(let gpuMesh))
			{
				ResolveDepthInstanced(context, shadowViewOffset, items, i, runLength, gpuMesh,
					outDraws, pick);
			}

			i = j;
		}
		EmitMerged("depth/shadow", outDraws);
	}

	/// The instanced path: one draw for a run sharing a mesh and material.
	private void ResolveInstanced(RenderRecordContext context, uint32 viewOffset,
		BindGroupHandle clusterBindGroup, Span<DrawItem> items, int first, uint32 count,
		MeshRenderData head, GpuMesh mesh, List<ResolvedDraw> outDraws)
	{
		let material = (head.Material != null) ? head.Material : mDefaultMaterial;
		var config = ConfigFor(head, context);

		// The skin stream is per MESH; each instance's bone base rides in its offsets, which is
		// what lets one draw skin many characters. A skeleton the bone pool could not take (it
		// overflowed) draws in its bind pose, not with another skeleton's bones.
		let skinned = (head.BoneMatrices != null) && (head.BoneCount > 0) && (head.Mesh != null)
			&& head.Mesh.IsSkinned && (mesh.SkinBuffer.IsValid) && head.BoneSlotted;
		if (skinned)
		{
			config.VertexLayout = .SkinnedMesh;
			config.ShaderFlags |= .Skinned;
		}

		if (!RunHasSlots(items, first, count))
			return;
		mRunRecords.Clear();
		for (uint32 k < count)
			mRunRecords.Add(ForwardRecordOf(items, first, k, skinned));

		// The camera prepass already wrote this run's records (the same objects in the same
		// order) and recorded the range, which a draw with no material row in its records
		// reuses. A faded run is never prepassed, and a solid group of the same mesh and material
		// must not lend it its range. Keyed by the run's first item: runs of one mesh and
		// material split by their slots, skinning or fade would share a key by those.
		uint64 sharedAt = 0;
		uint64* written = null;
		if ((head.Fade <= 0.0f) && mInstShareCache.TryGetValue(InstShareKey(head, context.View), let shared)
			&& (shared.Count == count))
		{
			sharedAt = shared.OffsetsByteOffset;
			written = &sharedAt;
		}

		EmitInstanced(context, viewOffset, clusterBindGroup, head, mesh, config, material, skinned,
			mRunRecords, written, mInstanceBindGroup, outDraws);
	}

	/// The forward's record of a run's `k`th item: its instance, its bone bases when skinned and
	/// its fade.
	private static MeshDrawOffsets ForwardRecordOf(Span<DrawItem> items, int first, uint32 k, bool skinned)
	{
		let md = (MeshRenderData)items[first + (int)k].Data;
		let boned = skinned && md.BoneSlotted;
		return .(md.InstanceSlot, boned ? md.BoneBase : 0, boned ? md.PrevBoneBase : 0, md.Fade);
	}

	/// The draws of an instanced run or batch of `records` (an instance each): its submeshes with
	/// their materials, at the level of detail the head selects, reading the instances from
	/// `instances` (the instance table's group, or another holder's). A submesh whose material is
	/// in the material table joins mDrawMerger, its instances after its group's; any other draws
	/// the records from the offsets ring, at `written` when they are there already.
	private void EmitInstanced(RenderRecordContext context, uint32 viewOffset,
		BindGroupHandle clusterBindGroup, MeshRenderData head, GpuMesh mesh, PipelineConfig config,
		Material material, bool skinned, Span<MeshDrawOffsets> records, uint64* written,
		BindGroupHandle instances, List<ResolvedDraw> outDraws)
	{
		var template = ResolvedDraw();
		template.ViewSet = mViewBindGroup;
		template.ViewOffset = viewOffset;
		template.ViewDynamic = true;
		template.DrawSet = instances;
		// Set one: the instances (whole), and each draw's own offsets.
		template.DrawDynamic = true;
		template.ClusterSet = clusterBindGroup;
		template.VertexBuffer0 = mesh.VertexBuffer;
		template.VertexOffset0 = mesh.VertexOffset;
		if (skinned)
		{
			template.VertexBuffer1 = mesh.SkinBuffer;
			template.VertexOffset1 = mesh.SkinOffset;
		}
		template.IndexBuffer = mesh.IndexBuffer;
		template.IndexFormat = mesh.IndexFormat;
		template.InstanceCount = (uint32)records.Length;

		EmitForward(context, config, template, material, head, mesh, outDraws, records, written);
	}

	/// Emits the forward draws for one item: one per submesh where the mesh has its own
	/// materials or a detail chain, otherwise a single draw for the whole index range.
	///
	/// A CHAIN ROUTES BOTH BRANCHES through the selected level's submesh table: the whole
	/// buffer path would draw every level's concatenated indices at once.
	///
	/// `records` are an instanced run's, which a draw reads from the material table joins with
	/// others (mDrawMerger) and any other draw places in the offsets ring, once, unless `written`
	/// says where they are already. Without records the template's offsets are the draws'.
	///
	/// An instanced `set` binds the group of each draw's material slot's InstanceSet block, which
	/// holds its material's row in the material table when its shader reads the constants there.
	private void EmitForward(RenderRecordContext context, PipelineConfig config,
		ResolvedDraw template, Material fallback, MeshRenderData md, GpuMesh mesh,
		List<ResolvedDraw> outDraws, Span<MeshDrawOffsets> records = default, uint64* written = null,
		MultiMeshSet set = null)
	{
		// The records as they are, for the draws that bind their material's own constants: the
		// prepass's range, else written once, by the first of them.
		var placed = records.IsEmpty || (written != null);
		var placedAt = (written != null) ? *written : (uint64)template.DrawOffset;
		let joins = !records.IsEmpty;
		// A transparent draw keeps its place in the sorted order: it joins only the one before it.
		let anyOrder = md.Category != RenderCategories.Transparent;

		// `slot`: the material slot drawn, whose own instance the mesh uses when it overrides
		// properties there. `block`: a set's InstanceSet block for it (SetBlockMaterial).
		void Emit(Material candidate, uint32 slot, uint32 block, uint64 indexOffset, uint32 indexCount)
		{
			let use = (candidate != null) ? candidate : fallback;
			let set2 = mMaterials.GetOrCreateLayout(use);
			let layout = GetOrCreatePipelineLayout(set2);
			if (!layout.IsValid)
				return;

			var own = SlotConfigFor(md, config, candidate, context);
			let instance = InstanceFor(md, slot, use);
			let fromTable = joins && DrawsFromTable(instance);
			// A set's block went up with the row, or without it.
			let setFromTable = (set != null) && DrawsFromTable(instance) && ((int)block < set.Rows.Count)
				&& (set.Rows[(int)block] == instance.Table.ConstantsRow + 1);
			if (fromTable || setFromTable)
				own.ShaderFlags |= .MaterialTable;
			let pipeline = mPsoCache.GetPipeline(own, layout, context.ColorFormat);
			if (!pipeline.IsValid)
				return;

			var draw = template;
			draw.Pso = pipeline;
			draw.IndexOffset = indexOffset;
			draw.IndexCount = indexCount;
			if (set != null)
			{
				draw.DrawSet = set.Group(block);
				draw.MaterialSet = setFromTable ? instance.Table.Textures : mMaterials.PrepareInstance(instance, set2);
				outDraws.Add(draw);
				return;
			}
			if (fromTable)
			{
				draw.MaterialSet = instance.Table.Textures;
				mDrawMerger.Open().Add(draw);
				let group = anyOrder ? mDrawMerger.Join() : mDrawMerger.JoinLast();
				if (mKeepKindDraws)
					mKindDraws.Add(.(group, slot, true));
				for (let record in records)
				{
					mDrawMerger.Add(group, MeshTableDrawOffsets(record.InstanceIndex, record.BoneBase, record.PrevBoneBase,
						MeshTableDrawOffsets.Pack(instance.Table.ConstantsRow, record.Fade)));
				}
				return;
			}
			if (!placed)
			{
				let count = (uint32)records.Length;
				let offsets = mOffsetsRing.AllocateRange(count, mOffsetsAlign);
				if (!offsets.Ok)
				{
					WarnInstanceRingFull("forward", count);
					return;
				}
				Internal.MemCpy(offsets.Ptr, records.Ptr, records.Length * sizeof(MeshDrawOffsets));
				placedAt = offsets.ByteOffset;
				placed = true;
			}
			draw.DrawOffset = (uint32)placedAt;
			draw.MaterialSet = mMaterials.PrepareInstance(instance, set2);
			if (!anyOrder)
				EmitMergedSoFar(outDraws);
			outDraws.Add(draw);
		}

		let hasChain = (md.Mesh != null) && (md.Mesh.LodCount > 1);
		if ((md.Mesh != null) && !md.Mesh.SubMeshes.IsEmpty
			&& ((md.SubmeshMaterialCount > 0) || hasChain))
		{
			let subMeshes = hasChain
				? md.Mesh.SubMeshesForLod(SelectLod(context, md))
				: Span<SubMesh>(md.Mesh.SubMeshes.Ptr, md.Mesh.SubMeshes.Count);
			let stride = (mesh.IndexFormat == .UInt16) ? 2UL : 4UL;

			for (let sub in subMeshes)
			{
				let inRange = (sub.MaterialIndex >= 0)
					&& ((uint32)sub.MaterialIndex < md.SubmeshMaterialCount);
				var candidate = inRange ? md.SubmeshMaterials[sub.MaterialIndex] : null;
				var slot = inRange ? (uint32)sub.MaterialIndex : 0;
				let block = (candidate != null) ? slot + 1 : 0;
				// An unresolved or out of range slot falls back to the item's own material,
				// which is slot zero.
				if (candidate == null)
				{
					candidate = md.Material;
					slot = 0;
				}
				if (md.CategorySlots && (RenderCategories.MeshSlotCategory(candidate, md.Fade) != md.Category))
					continue; // another of this mesh's items draws it, in its own pass

				Emit(candidate, slot, block, mesh.IndexOffset + (uint64)sub.StartIndex * stride,
					(uint32)sub.IndexCount);
			}
			return;
		}

		Emit(fallback, 0, 0, mesh.IndexOffset, mesh.IndexCount);
	}

	private void ResolveDepthInstanced(RenderRecordContext context, uint32 shadowViewOffset,
		Span<DrawItem> items, int first, uint32 count, GpuMesh mesh, List<ResolvedDraw> outDraws,
		bool pick)
	{
		let head = (MeshRenderData)items[first].Data;
		// A skeleton the bone pool could not take (it overflowed) draws in its bind pose.
		let skinned = (head.BoneMatrices != null) && (head.BoneCount > 0) && (head.Mesh != null)
			&& head.Mesh.IsSkinned && (mesh.SkinBuffer.IsValid) && head.BoneSlotted;
		if (!RunHasSlots(items, first, count))
			return;

		// The camera's prepass feeds the forward (FillInstanceCache), which reuses each run's draw
		// offsets for its own draws, run by run: a run binds them at a dynamic offset, which has to
		// keep the ring's alignment, so it keeps a range of its own and is not joined. The pick's
		// are its own, never shared with the forward, which reads the previous bone base. A run
		// whose materials are in the material table has records of its own in the forward, with
		// their rows, so its prepass is joined as a shadow's is.
		if (context.FillInstanceCache && !DrawsFromTable(head))
		{
			let offsets = mOffsetsRing.AllocateRange(count, mOffsetsAlign);
			if (!offsets.Ok)
			{
				WarnInstanceRingFull("depth/shadow", count);
				return;
			}
			let offsetData = (MeshDrawOffsets*)offsets.Ptr;
			let pickOffsetData = (MeshPickDrawOffsets*)offsets.Ptr;
			for (uint32 k < count)
			{
				if (pick)
					pickOffsetData[k] = PickRecordOf(items, first, k, skinned);
				else
					offsetData[k] = DepthRecordOf(items, first, k, skinned);
			}
			mInstShareCache[InstShareKey(head, context.View)] =
				.() { OffsetsByteOffset = offsets.ByteOffset, Count = count };
			EmitDepthInstanced(context, shadowViewOffset, head, mesh, skinned, offsets.ByteOffset, count,
				mInstanceBindGroup, pick, outDraws);
			return;
		}

		mDepthDraws.Clear();
		mDepthReads.Clear();
		EmitDepthInstanced(context, shadowViewOffset, head, mesh, skinned, 0, 0, mInstanceBindGroup, pick, mDepthDraws,
			pick ? null : mDepthReads);
		if (mDepthDraws.IsEmpty)
			return;
		mDepthRecords.Count = (int)count;
		for (uint32 k < count)
		{
			if (pick)
			{
				var record = PickRecordOf(items, first, k, skinned);
				Internal.MemCpy(&mDepthRecords[(int)k], &record, sizeof(MergedInstance));
			}
			else
			{
				var record = DepthRecordOf(items, first, k, skinned);
				Internal.MemCpy(&mDepthRecords[(int)k], &record, sizeof(MergedInstance));
			}
		}
		MergeDepthRun();
	}

	/// What a depth or shadow draw reads of its material from the material table (`Table` false:
	/// it binds the material's own set, or none): the lanes its instances' records carry.
	private struct DepthTableRead
	{
		public bool Table = false;
		public float Cutoff = 0.0f;
		public uint32 Row = 0;
		/// The material's slot, in its mesh.
		public uint32 Slot = 0;

		public this() {}

		public this(bool table, float cutoff, uint32 row)
		{
			Table = table;
			Cutoff = cutoff;
			Row = row;
		}
	}

	/// Puts a run's draws (mDepthDraws, mDepthReads) and its instances' records (mDepthRecords)
	/// into mDrawMerger, noting their groups in a mesh scene's pass (KindDraw): the draws that
	/// read the material table each with records of their own, which carry its material, the rest
	/// over one set.
	private void MergeDepthRun()
	{
		bool ReadsTable(int draw) => (draw < mDepthReads.Count) && mDepthReads[draw].Table;
		let shared = mDrawMerger.Open();
		for (int i < mDepthDraws.Count)
		{
			if (!ReadsTable(i))
				shared.Add(mDepthDraws[i]);
		}
		let group = mDrawMerger.Join();
		if (group >= 0)
		{
			if (mKeepKindDraws)
				mKindDraws.Add(.(group, 0, false));
			for (let record in mDepthRecords)
				mDrawMerger.Add(group, record);
		}
		for (int i < mDepthDraws.Count)
		{
			if (!ReadsTable(i))
				continue;
			mDrawMerger.Open().Add(mDepthDraws[i]);
			let own = mDrawMerger.Join();
			if (own < 0)
				continue;
			let read = mDepthReads[i];
			if (mKeepKindDraws)
				mKindDraws.Add(.(own, read.Slot, true));
			for (let record in mDepthRecords)
				mDrawMerger.Add(own, MeshDepthTableDrawOffsets(record.Words[0], record.Words[1], read.Cutoff, read.Row));
		}
	}

	/// The depth like record of a run's `k`th item: its instance and, when skinned, its bone bases.
	private static MeshDrawOffsets DepthRecordOf(Span<DrawItem> items, int first, uint32 k, bool skinned)
	{
		let md = (MeshRenderData)items[first + (int)k].Data;
		let boned = skinned && md.BoneSlotted;
		return .(md.InstanceSlot, boned ? md.BoneBase : 0, boned ? md.PrevBoneBase : 0, 0.0f);
	}

	/// The pick's record of a run's `k`th item: its instance, its bone base and its entity.
	private static MeshPickDrawOffsets PickRecordOf(Span<DrawItem> items, int first, uint32 k, bool skinned)
	{
		let md = (MeshRenderData)items[first + (int)k].Data;
		let boned = skinned && md.BoneSlotted;
		return .(md.InstanceSlot, boned ? md.BoneBase : 0, EntityTag.Generation(md.EntityId), EntityTag.Index(md.EntityId) + 1);
	}

	/// The depth like pass's draws of an instanced run or batch (depth prepass, shadows, pick),
	/// once its draw offsets are written at `offsetsByteOffset`.
	private void EmitDepthInstanced(RenderRecordContext context, uint32 shadowViewOffset,
		MeshRenderData head, GpuMesh mesh, bool skinned, uint64 offsetsByteOffset, uint32 count,
		BindGroupHandle instances, bool pick, List<ResolvedDraw> outDraws, List<DepthTableRead> reads = null)
	{
		var draw = ResolvedDraw();
		draw.ViewSet = mShadowViewBindGroup;
		draw.ViewOffset = shadowViewOffset;
		draw.ViewDynamic = true;
		draw.DrawSet = instances;
		// Set one: the instances (whole), and this run's draw (or pick) offsets (DrawOffsets).
		draw.DrawDynamic = true;
		draw.DrawOffset = (uint32)offsetsByteOffset;
		draw.VertexBuffer0 = mesh.VertexBuffer;
		draw.VertexOffset0 = mesh.VertexOffset;
		if (skinned)
		{
			draw.VertexBuffer1 = mesh.SkinBuffer;
			draw.VertexOffset1 = mesh.SkinOffset;
		}
		draw.IndexBuffer = mesh.IndexBuffer;
		draw.IndexOffset = mesh.IndexOffset;
		draw.IndexFormat = mesh.IndexFormat;
		draw.IndexCount = mesh.IndexCount;
		draw.InstanceCount = count;

		EmitDepthRanges(context, draw, head, mesh, pick, skinned, outDraws, reads);
	}

	/// The submeshes a depth like draw of `md` resolves per slot: the view's level of a detail
	/// chain, every submesh when it has per submesh materials, else none (its one material covers
	/// it).
	private Span<SubMesh> DepthLikeSubMeshes(RenderRecordContext context, MeshRenderData md, bool chain)
	{
		if (md.Mesh == null)
			return default;
		if (chain)
			return md.Mesh.SubMeshesForLod(SelectLod(context, md));
		if (md.SubmeshMaterialCount == 0)
			return default; // one material covers the mesh
		return .(md.Mesh.SubMeshes.Ptr, md.Mesh.SubMeshes.Count);
	}

	/// One range of a mesh's depth like draw: its material and its indices (`Whole`: the mesh's
	/// whole index range).
	public struct DepthLikeRange
	{
		public Material Material;
		public uint32 StartIndex;
		public uint32 IndexCount;
		public bool Whole;
		/// The material's slot, nought where its own is unresolved.
		public uint32 Slot;

		public this(Material material, uint32 startIndex, uint32 indexCount, bool whole, uint32 slot = 0)
		{
			Material = material;
			StartIndex = startIndex;
			IndexCount = indexCount;
			Whole = whole;
			Slot = slot;
		}
	}

	/// The ranges of a mesh's depth like draw (the depth prepass, shadows, or the pick), into
	/// `outRanges`: each of `subMeshes` with its slot's material (`slots[MaterialIndex]`, else
	/// `slot0`), as the forward pass draws them, so a masked material, an active effect or a
	/// material's own depth program in any slot casts and prepasses as itself. One whole range
	/// when there are no submeshes, or, outside a detail chain (`chain`: a level is its own
	/// ranges), when every range draws alike (one material, or the plain program with no material
	/// set for all). For `only`, an item of a mesh split by category (CategorySlots), its
	/// category's ranges alone.
	public static void DepthLikeRanges(RenderRecordContext context, Material slot0, Material* slots, uint32 slotCount,
		Span<SubMesh> subMeshes, bool chain, bool pick, List<DepthLikeRange> outRanges,
		MeshRenderData only = null)
	{
		let filter = (only != null) && only.CategorySlots;
		outRanges.Clear();
		if (subMeshes.IsEmpty)
		{
			outRanges.Add(.(slot0, 0, 0, true));
			return;
		}
		for (let sub in subMeshes)
		{
			var material = ((slots != null) && (sub.MaterialIndex >= 0) && ((uint32)sub.MaterialIndex < slotCount))
				? slots[sub.MaterialIndex]
				: null;
			let slot = (material != null) ? (uint32)sub.MaterialIndex : 0;
			if (material == null)
				material = slot0; // an unresolved slot draws as slot zero, as the forward does
			if (filter && (RenderCategories.MeshSlotCategory(material, only.Fade) != only.Category))
				continue; // another of the mesh's items draws it (in its own pass, or none)
			outRanges.Add(.(material, (uint32)sub.StartIndex, (uint32)sub.IndexCount, false, slot));
		}
		if (chain || filter || outRanges.IsEmpty)
			return; // a level is its ranges (the buffer holds every level), as is a filtered mesh's
		// One draw of the whole mesh when every range draws alike: one material, or the plain
		// program with no material set for all (opaque slots), as most meshes' shadows are.
		let first = DepthLikeFor(context, outRanges[0].Material, pick);
		var alike = true;
		for (int i = 1; (i < outRanges.Count) && alike; i++)
		{
			if (outRanges[i].Material === outRanges[0].Material)
				continue;
			let other = DepthLikeFor(context, outRanges[i].Material, pick);
			alike = !first.MaterialSet && !other.MaterialSet && (other.Config == first.Config);
		}
		if (alike)
		{
			// The first range's slot: every range that reads a material reads this one.
			let material = outRanges[0].Material;
			let slot = outRanges[0].Slot;
			outRanges.Clear();
			outRanges.Add(.(material, 0, 0, true, slot));
		}
	}

	/// The vertex stream a depth like draw's pipeline reads, set on `config` (from
	/// DepthLikeFor): a skinned mesh's full stream and its skinning; else, when the mesh has a
	/// depth stream (`depthStream`), a shadow or depth prepass draw of the built in program reads
	/// that slim stream (VertexLayoutType.DepthStream, the DEPTH_STREAM variant), since it uses
	/// only position and uv. A material's own program and the pick take the full vertex. True
	/// when the draw reads the depth stream, which the caller then binds.
	public static bool ChooseDepthLikeStream(ref PipelineConfig config, bool skinned, bool depthStream, bool pick)
	{
		if (skinned)
		{
			config.VertexLayout = .SkinnedMesh;
			config.ShaderFlags |= .Skinned;
			return false;
		}
		// The built in shadow and prepass program reads only position (and uv for a cut-out):
		// given the mesh's slim stream, its vertex fetch is 20 bytes, not the full 52. A shadow
		// pass of a forest is bound by the triangles it pushes, so what each vertex fetches counts.
		if (!depthStream || pick || (config.ShaderName != "shadow_depth"))
			return false;
		config.VertexLayout = .DepthStream;
		config.ShaderFlags |= .DepthStream;
		return true;
	}

	/// The depth like pipeline and material set (set two) of a draw of `material` onto `draw`;
	/// false when no pipeline is had. With `depthStream` (the mesh has one), a shadow or depth
	/// prepass draw of the built in program reads it, and `usesDepthStream` says so: the caller
	/// binds the stream. With `read`, a material in the material table is read there where its
	/// program does, and `read` says what the records carry.
	private bool DepthLikeDraw(RenderRecordContext context, Material material, bool pick,
		bool skinned, bool depthStream, ref ResolvedDraw draw, out bool usesDepthStream, DepthTableRead* read = null)
	{
		let choice = DepthLikeFor(context, material, pick);
		var config = choice.Config;
		usesDepthStream = ChooseDepthLikeStream(ref config, skinned, depthStream, pick);
		let plain = mShadowPipelineLayoutInstanced;
		var layout = plain;
		BindGroupHandle materialSet = .Invalid;
		var cutoff = -1.0f;
		if (choice.MaterialSet && (material != null))
		{
			let builtIn = (config.ShaderName == "shadow_depth") || (config.ShaderName == "pick_ids");
			let cutOut = config.ShaderFlags.HasFlag(.AlphaTest);
			let instance = InstanceFor(material);
			if ((read != null) && DrawsFromTable(instance) && instance.Table.Depth)
			{
				// Its effects and constants are the table's, and a cut-out's threshold is in the
				// records: the set is its textures, which the built-in program samples for a
				// cut-out alone.
				*read = .(true, instance.Table.Cutoff, instance.Table.ConstantsRow);
				config.ShaderFlags |= .MaterialTable;
				if (!builtIn || cutOut)
				{
					layout = GetOrCreateShadowMaskedLayout(mMaterials.GetOrCreateLayout(material));
					materialSet = instance.Table.Textures;
				}
			}
			else
			{
				let set2 = mMaterials.GetOrCreateLayout(material);
				layout = GetOrCreateShadowMaskedLayout(set2);
				materialSet = mMaterials.PrepareInstance(instance, set2);
				// A built-in program cuts out at the material's own threshold, as its forward draw
				// does; a material's own program reads its cutoff itself.
				if (cutOut && builtIn)
					cutoff = CutoutThreshold(instance);
			}
			if (!layout.IsValid)
			{
				if (read != null)
					*read = .();
				cutoff = -1.0f;
				// No layout over the material's set: the built-in program, without it.
				layout = plain;
				materialSet = .Invalid;
				config = pick ? PickConfigFor(context, false) : ShadowConfigFor(context, false);
				config.CullMode = material.Pipeline.CullMode; // still the material's faces
				usesDepthStream = ChooseDepthLikeStream(ref config, skinned, depthStream, pick);
			}
		}
		let pipeline = mPsoCache.GetPipeline(config, layout, pick ? context.ColorFormat : .Undefined);
		if (!pipeline.IsValid)
			return false;
		draw.Pso = pipeline;
		draw.MaterialSet = materialSet; // set two: the material (a cut-out, wind, or its own program)
		draw.AlphaThreshold = cutoff;
		return true;
	}

	/// A float of an instance's uniform block, by property name, or `fallback` where the
	/// material has no such property (a custom shader that declares none).
	private static float UniformFloat(MaterialInstance instance, StringView name, int component, float fallback)
	{
		let material = instance.Material;
		if (material == null)
			return fallback;
		MaterialPropertyDef property;
		if (!material.FindProperty(name, out property) || !property.IsUniform)
			return fallback;
		let values = instance.UniformData;
		let at = (int)property.Offset + component * sizeof(float);
		if ((((component + 1) * sizeof(float)) > (int)property.Size) || ((at + sizeof(float)) > values.Length))
			return fallback;
		float value = fallback;
		Internal.MemCpy(&value, values.Ptr + at, sizeof(float));
		return value;
	}

	/// The threshold the built in shadow and pick programs test a cut-out's albedo alpha against
	/// (GpuCutoutPush). The forward cuts out where albedo alpha times base colour alpha falls
	/// below AlphaCutoff, so the albedo alone is tested against AlphaCutoff over the base alpha;
	/// a clear base colour cuts out everything.
	public static float CutoutThreshold(MaterialInstance instance)
	{
		let cutoff = Math.Clamp(UniformFloat(instance, "AlphaCutoff", 0, 0.5f), 0.0f, 1.0f);
		let baseAlpha = Math.Clamp(UniformFloat(instance, "BaseColor", 3, 1.0f), 0.0f, 1.0f);
		return (baseAlpha > 0.0f) ? Math.Min(cutoff / baseAlpha, 2.0f) : 2.0f;
	}

	/// Appends `template` once per range, each with its range's pipeline, material set and
	/// indices.
	private void EmitDepthLike(RenderRecordContext context, ResolvedDraw template, GpuMesh mesh,
		List<DepthLikeRange> ranges, bool pick, bool skinned, List<ResolvedDraw> outDraws, List<DepthTableRead> reads = null)
	{
		let stride = (mesh.IndexFormat == .UInt16) ? 2UL : 4UL;
		let depthStream = mesh.DepthBuffer.IsValid;
		for (let range in ranges)
		{
			var draw = template;
			var read = DepthTableRead();
			if (!DepthLikeDraw(context, range.Material, pick, skinned, depthStream, ref draw, let usesDepthStream,
				(reads != null) ? &read : null))
				continue;
			if (usesDepthStream)
			{
				draw.VertexBuffer0 = mesh.DepthBuffer;
				draw.VertexOffset0 = mesh.DepthOffset;
			}
			if (!range.Whole)
			{
				draw.IndexOffset = mesh.IndexOffset + (uint64)range.StartIndex * stride;
				draw.IndexCount = range.IndexCount;
			}
			outDraws.Add(draw);
			if (reads != null)
			{
				read.Slot = range.Slot;
				reads.Add(read);
			}
		}
	}

	/// Each submesh of `md` with its own slot's material, as the forward draws it (a masked slot
	/// cuts its holes in the prepass and the shadows), in the view's level for a detail chain.
	/// With `reads`, which takes an entry a draw, a draw reads its material from the table where it
	/// can.
	private void EmitDepthRanges(RenderRecordContext context, ResolvedDraw template, MeshRenderData md, GpuMesh mesh,
		bool pick, bool skinned, List<ResolvedDraw> outDraws, List<DepthTableRead> reads = null)
	{
		let chain = (md.Mesh != null) && (md.Mesh.LodCount > 1);
		DepthLikeRanges(context, md.Material, md.SubmeshMaterials, md.SubmeshMaterialCount,
			DepthLikeSubMeshes(context, md, chain), chain, pick, mDepthRanges, md);
		EmitDepthLike(context, template, mesh, mDepthRanges, pick, skinned, outDraws, reads);
	}

	/// The forward draw for an instanced set: this set's own persistent instances and the
	/// shared ramp, one instanced draw per submesh material. NO fill loop, the buffer already
	/// holding what it needs, and the shader path identical to the ordinary instanced one.
	private void ResolveMultiMesh(RenderRecordContext context, uint32 viewOffset,
		BindGroupHandle clusterBindGroup, MultiMeshRenderData multiMesh, GpuMesh mesh,
		List<ResolvedDraw> outDraws)
	{
		if (!mMultiMeshSets.TryGetValue(multiMesh.Key, let set))
			return;
		if ((!set.Group(0).IsValid) || (set.Count == 0))
			return;

		// A skinned crowd takes its per instance bone bases from the set's own offsets buffer;
		// a static one takes the shared ramp. A skinned set whose skin data is missing falls
		// back to the static form rather than drawing nothing.
		let skinned = set.Skinned && (set.OffsetsBuffer.IsValid) && (mesh.SkinBuffer.IsValid);
		if (!skinned && (!mRampBuffer.IsValid))
			return;

		let material = (multiMesh.Material != null) ? multiMesh.Material : mDefaultMaterial;
		var config = ConfigFor(multiMesh, context);
		if (skinned)
		{
			config.VertexLayout = .SkinnedMesh;
			config.ShaderFlags |= .Skinned;
		}

		var template = ResolvedDraw();
		template.ViewSet = mViewBindGroup;
		template.ViewOffset = viewOffset;
		template.ViewDynamic = true;
		// Set one (its group is the material slot's: EmitForward): this set's persistent
		// instances, and its draw offsets: its own this frame when skinned, the shared ramp's forward part when not. By what the groups bind, not by
		// `skinned`: a skinned set whose mesh lost its skin stream still binds its own offsets.
		let ownOffsets = (set.OffsetsBuffer.IsValid) && (set.GroupsOffsets == set.OffsetsBuffer);
		template.DrawDynamic = true;
		template.DrawOffset = ownOffsets ? set.OffsetsByteOffset : 0;
		template.ClusterSet = clusterBindGroup;
		template.VertexBuffer0 = mesh.VertexBuffer;
		template.VertexOffset0 = mesh.VertexOffset;
		if (skinned)
		{
			template.VertexBuffer1 = mesh.SkinBuffer;
			template.VertexOffset1 = mesh.SkinOffset;
		}
		template.IndexBuffer = mesh.IndexBuffer;
		template.IndexFormat = mesh.IndexFormat;
		template.InstanceCount = set.Count;

		EmitForward(context, config, template, material, multiMesh, mesh, outDraws, default, null, set);
	}

	/// The depth only draw for an instanced caster, in the camera prepass and in every cascade:
	/// the same persistent buffer and ramp, under the shadow layout.
	private void ResolveMultiMeshDepth(RenderRecordContext context, uint32 shadowViewOffset,
		MultiMeshRenderData multiMesh, GpuMesh mesh, List<ResolvedDraw> outDraws, bool pick)
	{
		if (!mMultiMeshSets.TryGetValue(multiMesh.Key, let set))
			return;
		if ((!set.Group(0).IsValid) || (set.Count == 0))
			return;

		let skinned = set.Skinned && (set.OffsetsBuffer.IsValid) && (mesh.SkinBuffer.IsValid);
		if (!skinned && (!mRampBuffer.IsValid))
			return;

		// The set's fade and its one pick id ride its InstanceSet (EnsureMultiMeshSet).
		let viewOffset = shadowViewOffset;

		var draw = ResolvedDraw();
		draw.ViewSet = mShadowViewBindGroup;
		draw.ViewOffset = viewOffset;
		draw.ViewDynamic = true;
		draw.DrawSet = set.Group(0);
		// Set one: this set's instances, and its draw offsets in the pass's layout: the pick part
		// follows the forward part, a part's entries on (its own this frame when skinned, the
		// shared ramp when not, by what the groups bind, as in the forward).
		let ownOffsets = (set.OffsetsBuffer.IsValid) && (set.GroupsOffsets == set.OffsetsBuffer);
		let part = (ownOffsets ? set.OffsetsCapacity : mRampCapacity) * (uint32)sizeof(MeshDrawOffsets);
		draw.DrawDynamic = true;
		draw.DrawOffset = (ownOffsets ? set.OffsetsByteOffset : 0) + (pick ? part : 0);
		draw.VertexBuffer0 = mesh.VertexBuffer;
		draw.VertexOffset0 = mesh.VertexOffset;
		if (skinned)
		{
			draw.VertexBuffer1 = mesh.SkinBuffer;
			draw.VertexOffset1 = mesh.SkinOffset;
		}
		draw.IndexBuffer = mesh.IndexBuffer;
		draw.IndexOffset = mesh.IndexOffset;
		draw.IndexFormat = mesh.IndexFormat;
		draw.IndexCount = mesh.IndexCount;
		draw.InstanceCount = set.Count;

		EmitDepthRanges(context, draw, multiMesh, mesh, pick, skinned, outDraws);
	}

	// ==================== Pipeline configuration ====================

	/// The depth like pipeline (the depth prepass and shadows, or the pick) for a draw of
	/// `material`, and whether the draw binds the material's set two.
	public struct DepthLikeChoice
	{
		public PipelineConfig Config;
		/// A masked cut-out, an active effect (its block is in the material's set), or the material's
		/// own program.
		public bool MaterialSet;
	}

	/// The built-in program, or the material's own when its shader has one for this pass (it
	/// moves its vertices, or cuts out with its own alpha): drawn with it, over the material's
	/// set two it was generated for. One choice for the instanced and MultiMesh casters.
	/// The config names the material's program by view: the material outlives the draw.
	public static DepthLikeChoice DepthLikeFor(RenderRecordContext context, Material material, bool pick)
	{
		// A masked caster casts a HOLEY shadow through the alpha test, which needs its material.
		let masked = (material != null) && (material.Pipeline.BlendMode == .Masked);
		// An active effect's caster needs set two as well: the effect's block is in the material's
		// set (b1).
		let effects = MaterialEffectFlags(material);
		var choice = DepthLikeChoice();
		choice.Config = pick ? PickConfigFor(context, masked, effects) : ShadowConfigFor(context, masked, effects);
		let own = (material == null) ? StringView() : (pick ? StringView(material.PickShaderName) : StringView(material.DepthShaderName));
		if (!own.IsEmpty)
			choice.Config.ShaderName = own;
		// The material's faces, in every depth like pass: a two sided card casts its shadow and
		// fills the prepass from both sides, and picks from both, as the forward draws it.
		if (material != null)
			choice.Config.CullMode = material.Pipeline.CullMode;
		choice.MaterialSet = masked || (effects != .None) || !own.IsEmpty;
		return choice;
	}

	/// The depth only configuration for a shadow pass.
	private static PipelineConfig ShadowConfigFor(RenderRecordContext context, bool masked = false,
		ShaderFlags effects = .None)
	{
		var config = PipelineConfig();
		config.ShaderName = "shadow_depth";
		// The caster sways with the card it casts from.
		config.ShaderFlags |= effects; // it moves as the mesh does (a swaying card's shadow and pick)
		config.VertexLayout = .Mesh;
		config.Instanced = true;
		config.ShaderFlags |= .Instanced;

		// A masked caster runs the alpha test fragment so its shadow has holes; an opaque one
		// stays vertex only, with no fragment stage at all.
		config.DepthOnly = !masked;
		config.ColorTargetCount = 0;
		if (masked)
			config.ShaderFlags |= .AlphaTest;

		config.DepthFormat = context.DepthFormat;
		// ONLY the camera depth prepass is multisampled, its depth having to match the forward's
		// for the early rejection to work. A shadow map pass stays single sampled.
		config.SampleCount = context.DepthPrepass ? context.SampleCount : 1;
		config.DepthMode = .ReadWrite;
		config.DepthCompare = Depth.Nearer;

		// FRONT faces into the shadow map. That is the conventional default and gives flat and
		// architectural casters tight contacts. A curved caster keeps a small grazing gap
		// inherent to shadow maps; the general fix is a contact shadow pass, not a cull mode
		// change, which only moves the gap onto the flat casters that are far more common. A
		// material's own cull mode replaces it (DepthLikeFor): a two sided one casts from both.
		config.CullMode = .Back;

		// A constant offset and a slope scaled term, applied in the map's own depth space, so
		// it adds little visible gap where a positional offset would. It pairs with the
		// receiver side normal offset in the shading.
		//
		// The camera prepass must NOT bias: its depth has to equal the forward's exactly, or
		// the equal depth test rejects the very fragments it was meant to accept.
		if (!context.DepthPrepass)
		{
			// The bias pushes casters AWAY from the light; its sign follows the depth convention.
			config.DepthBias = (int16)Depth.BiasAwayFromViewer(50);
			config.DepthBiasSlopeScale = Depth.SlopeBiasAwayFromViewer(1.5f);
			// The cascade fit bounds the receivers the camera sees; a tall caster toward the light
			// reaches past its near plane and was clipped away, its shadow with it. Clamped, it
			// lands on the near plane and still occludes everything behind it. Only a directional
			// cascade's pass clamps: a spot's or point's would clamp its own lamp's housing.
			config.DepthClamp = context.ClampShadowCasters;
		}

		return config;
	}

	/// The pick id configuration: the depth only layouts with the pick_ids fragment writing the
	/// RG32Uint id target, single sampled, no bias, a masked material alpha tested. Callers
	/// override the cull mode from the material.
	private static PipelineConfig PickConfigFor(RenderRecordContext context, bool masked,
		ShaderFlags effects = .None)
	{
		var config = PipelineConfig();
		config.ShaderName = "pick_ids";
		// The pick follows the swayed card.
		config.ShaderFlags |= effects; // it moves as the mesh does (a swaying card's shadow and pick)
		config.VertexLayout = .Mesh;
		config.Instanced = true;
		config.ShaderFlags |= .Instanced;
		// A cutout is not a pickable hole.
		if (masked)
			config.ShaderFlags |= .AlphaTest;
		// The id writing fragment, into one integer target: no blend.
		config.DepthOnly = false;
		config.ColorTargetCount = 1;
		config.ColorFormats[0] = context.ColorFormat;
		config.BlendMode = .Opaque;
		config.ColorWriteMask = .All;
		config.DepthFormat = context.DepthFormat;
		config.SampleCount = 1;
		config.DepthMode = .ReadWrite;
		// The nearest surface owns the texel.
		config.DepthCompare = Depth.Nearer;
		config.CullMode = .Back;
		return config;
	}

	/// The forward configuration for one item, taken from its material and specialised for the
	/// pass it is drawing into.
	private static PipelineConfig ConfigFor(MeshRenderData md, RenderRecordContext context) =>
		ConfigFor(md, md.Material, context);

	/// A submesh's pipeline: its slot material's when that differs from the mesh's and draws in
	/// the same pass (the same colour targets), or always for an item of a mesh split by
	/// category (CategorySlots: every slot it draws is of its pass), with the mesh's skinning;
	/// else the mesh's own. A slot drawing with the mesh's program bound the slot's material
	/// group to a layout it was not made for: a custom shader on any slot but the first drew
	/// wrongly or, on WebGPU, not at all.
	public static PipelineConfig SlotConfigFor(MeshRenderData md, PipelineConfig meshConfig, Material slot,
		RenderRecordContext context)
	{
		if ((slot == null) || (slot === md.Material))
			return meshConfig;
		var config = ConfigFor(md, slot, context);
		// A slot of another blend class (a transparent slot on an opaque mesh) belongs to another
		// pass, whose targets this one does not have: it keeps the mesh's pipeline. An item of a
		// mesh split by category draws its own pass's slots alone, each with its own pipeline.
		if (!md.CategorySlots && (config.ColorTargetCount != meshConfig.ColorTargetCount))
			return meshConfig;
		if (meshConfig.VertexLayout == .SkinnedMesh)
		{
			config.VertexLayout = .SkinnedMesh;
			config.ShaderFlags |= .Skinned;
		}
		return config;
	}

	/// The forward configuration of `material` (null: the default opaque one) for one item: a
	/// slot draws with its own program over the item's per draw state (its fade).
	public static PipelineConfig ConfigFor(MeshRenderData md, Material material, RenderRecordContext context)
	{
		var config = (material != null)
			? material.Pipeline
			: PipelineConfig.ForOpaqueMesh("forward");

		config.DepthFormat = context.DepthFormat;
		// The opaque pass records at the view's sample count and the blended one at a single
		// sample, so the pipeline matches the attachments of the pass it is recorded into.
		config.SampleCount = context.SampleCount;
		config.Instanced = true;
		config.ShaderFlags |= .Instanced;
		// Its active effects (the Wind group sways it).
		config.ShaderFlags |= MaterialEffectFlags(material);
		// The screen door fade (a cutaway).
		if (md.Fade > 0.0f)
			config.ShaderFlags |= .Dither;

		// Opaque and masked draws write the whole set of targets: the shaded colour, then the
		// view space normal, the motion vector, the roughness and metallic the reflections read,
		// and the diffuse albedo screen space GI tints its bounce by. A blended draw writes colour
		// alone, its pass having only that.
		let gbuffer = (config.BlendMode == .Opaque) || (config.BlendMode == .Masked);
		if (gbuffer)
		{
			config.ColorTargetCount = 5;
			config.ColorFormats[1] = RenderFormats.GNormal;
			config.ColorFormats[2] = RenderFormats.GVelocity;
			config.ColorFormats[3] = RenderFormats.GMaterial;
			config.ColorFormats[4] = RenderFormats.GAlbedo;
			config.ShaderFlags |= .GBuffer;
			// An equal depth fragment from the prepass must PASS, so each opaque pixel is
			// shaded exactly once.
			config.DepthCompare = Depth.NearerOrEqual;
			if (config.BlendMode == .Masked)
				config.ShaderFlags |= .AlphaTest;
		}
		else
		{
			config.ColorTargetCount = 1;
			config.DepthMode = TransparentPassDepth(config.DepthMode);
		}
		// Motion vectors: written by the G-buffer pass alone, and read only by the view's
		// temporal effects (TAA, temporal SSR, SSGI). Without a reader the vertex stage passes
		// on no clip positions for them, which every triangle's setup would pay for. A shader
		// whose stages do not declare NO_MOTION keeps its motion.
		if (!gbuffer || !context.NeedsMotion)
			config.ShaderFlags |= .NoMotion;

		return config;
	}

	/// The depth a blended material's pipeline uses in the transparent pass, which reads the
	/// depth buffer but never writes it (its bundle is depth read only): a writing mode becomes
	/// ReadOnly. A material authored as data (a blend mode set, the depth left at its ReadWrite
	/// default) carried a pipeline WebGPU refused inside the pass; Vulkan did not check.
	public static DepthMode TransparentPassDepth(DepthMode mode)
		=> ((mode == .ReadWrite) || (mode == .WriteOnly)) ? .ReadOnly : mode;

	// ==================== Layouts, groups and resources ====================

	private BindGroupLayoutHandle MakeLayout(BindGroupLayoutEntry entry)
	{
		var e = entry;
		var desc = BindGroupLayoutDesc();
		desc.Entries = .(&e, 1);

		if (!(mDevice.CreateBindGroupLayout(desc) case .Ok(let layout)))
			return .Invalid;
		return layout;
	}

	private PipelineLayoutHandle MakePipelineLayout2(BindGroupLayoutHandle set0, BindGroupLayoutHandle set1)
	{
		var layouts = BindGroupLayoutHandle[2](set0, set1);
		var desc = PipelineLayoutDesc();
		desc.BindGroupLayouts = .(&layouts[0], 2);

		if (!(mDevice.CreatePipelineLayout(desc) case .Ok(let layout)))
			return .Invalid;
		return layout;
	}

	private PipelineLayoutHandle MakePipelineLayout4(BindGroupLayoutHandle set0, BindGroupLayoutHandle set1,
		BindGroupLayoutHandle set2, BindGroupLayoutHandle set3)
	{
		var layouts = BindGroupLayoutHandle[4](set0, set1, set2, set3);
		var desc = PipelineLayoutDesc();
		desc.BindGroupLayouts = .(&layouts[0], 4);

		if (!(mDevice.CreatePipelineLayout(desc) case .Ok(let layout)))
			return .Invalid;
		return layout;
	}

	/// The forward layout for a material's set layout: the view, the instances, the material,
	/// then the clusters.
	private PipelineLayoutHandle GetOrCreatePipelineLayout(BindGroupLayoutHandle set2)
	{
		let key = set2.Key;
		if (mPipelineLayouts.TryGetValue(key, let cached))
			return cached;

		let layout = MakePipelineLayout4(mViewLayout, mInstanceLayout, set2, mClusterLayout);
		if (!layout.IsValid)
			return .Invalid;

		mPipelineLayouts[key] = layout;
		return layout;
	}

	/// The masked caster's layout: the light's view, the instances, and the material the alpha
	/// test samples.
	private PipelineLayoutHandle GetOrCreateShadowMaskedLayout(BindGroupLayoutHandle set2)
	{
		let key = set2.Key;
		if (mShadowMaskedLayouts.TryGetValue(key, let cached))
			return cached;

		// The built in programs' cut-out threshold (GpuCutoutPush) is the fragment's push block;
		// a material's own program ignores it.
		var layouts = BindGroupLayoutHandle[3](mShadowViewLayout, mInstanceLayout, set2);
		var cutout = PushConstantRange();
		cutout.Stages = .Fragment;
		cutout.Offset = 0;
		cutout.Size = sizeof(GpuCutoutPush);
		var desc = PipelineLayoutDesc();
		desc.BindGroupLayouts = .(&layouts[0], 3);
		desc.PushConstantRanges = .(&cutout, 1);
		if (!(mDevice.CreatePipelineLayout(desc) case .Ok(let layout)))
			return .Invalid;

		mShadowMaskedLayouts[key] = layout;
		return layout;
	}

	/// The instance this renderer keeps for a material, created on first sight. It carries the
	/// per use overrides and its group is cached by the material system.
	private MaterialInstance InstanceFor(Material material)
	{
		if (mInstances.TryGetValue(material.Uid, var existing))
		{
			existing.LastFrame = mFrameClock;
			mInstances[material.Uid] = existing;
			return existing.Instance;
		}

		let instance = new MaterialInstance(material);
		mInstances[material.Uid] = .() { Instance = instance, LastFrame = mFrameClock };
		return instance;
	}

	/// The instance a mesh with material overrides draws `slot` with: one of its own per
	/// (entity, slot), its overrides applied again over the material's values whenever their
	/// version changes; the shared instance when none of its overrides is for `slot`.
	private MaterialInstance InstanceFor(MeshRenderData md, uint32 slot, Material material)
	{
		var overridden = false;
		for (uint32 i = 0; (i < md.OverrideCount) && !overridden; i++)
			overridden = md.Overrides[i].Slot == slot;
		if (!overridden)
			return InstanceFor(material);

		uint64[3] identity = .(md.Scene, md.EntityId, slot);
		let key = HashBytes(&identity[0], sizeof(uint64[3]));
		OverrideInstance* entry = null;
		if (mOverrideInstances.TryGetRef(key, ?, out entry)
			&& ((entry.Scene != md.Scene) || (entry.EntityId != md.EntityId) || (entry.Slot != slot)
				|| (entry.MaterialUid != material.Uid)))
		{
			// Another mesh mixed to this key, or the slot's material changed: start over with
			// the new one.
			ReleaseInstance(entry.Instance);
			mOverrideInstances.Remove(key);
			entry = null;
		}
		if (entry == null)
		{
			var created = OverrideInstance();
			created.Scene = md.Scene;
			created.EntityId = md.EntityId;
			created.Slot = slot;
			created.MaterialUid = material.Uid;
			created.Instance = new MaterialInstance(material);
			mOverrideInstances[key] = created;
			mOverrideInstances.TryGetRef(key, ?, out entry);
		}

		entry.LastFrame = mFrameClock;
		if (!entry.Applied || (entry.Version != md.OverrideVersion))
		{
			// Back to the material's own values, then this slot's overrides over them. A name
			// `Effect.Property` (`Wind.Strength`) reaches the material's effect group: the
			// instance's setters route it there. This instance is the forward pass's alone: the
			// shadow and pick passes draw with the shared material's (MeshRenderData.Overrides), and
			// the variant follows the shared material's gate (MaterialEffectFlags), so an override
			// changes how an active effect moves the visible mesh, not whether it is on.
			let instance = entry.Instance;
			for (let def in material.Properties)
			{
				if (def.IsUniform)
					instance.ResetProperty(def.Name);
			}
			instance.ResetEffects();
			for (uint32 i < md.OverrideCount)
			{
				let o = md.Overrides[i];
				if (o.Slot != slot)
					continue;
				o.ApplyTo(instance);
			}
			entry.Version = md.OverrideVersion;
			entry.Applied = true;
		}
		return entry.Instance;
	}

	/// Releases an instance's group and uniform buffer (the device keeps them while frames in
	/// flight bind them), and frees the instance.
	private void ReleaseInstance(MaterialInstance instance)
	{
		ReleaseBindGroup(mMaterials.DetachBindGroup(instance));
		ReleaseBuffer(mMaterials.DetachUniformBuffer(instance));
		ReleaseEffectBuffers(instance);
		ReleaseTableRows(instance);
		delete instance;
	}

	/// Drops the override instances no draw has used for longer than the frames in flight:
	/// the overrides were cleared, or the entity has gone.
	private void PruneOverrideInstances()
	{
		if (mOverrideInstances.IsEmpty)
			return;

		let stale = scope List<uint64>();
		for (let pair in mOverrideInstances)
		{
			if ((mFrameClock - pair.value.LastFrame) > mFramesInFlight + 1)
				stale.Add(pair.key);
		}
		for (let key in stale)
		{
			ReleaseInstance(mOverrideInstances[key].Instance);
			mOverrideInstances.Remove(key);
		}
	}

	/// Drops the instances of materials nothing has drawn for a long while.
	///
	/// A material here is BORROWED and not reference counted, so there is no moment at which
	/// the renderer is told one has gone. Ageing them out is what keeps a group from holding
	/// destroyed texture views alive forever after a hot reload; the cost of a wrong guess is
	/// rebuilding a group, not a fault.
	private void PruneStaleMaterialInstances()
	{
		if (mInstances.IsEmpty)
			return;

		let stale = scope List<uint64>();
		for (let pair in mInstances)
		{
			if ((mFrameClock - pair.value.LastFrame) > cInstanceEvictFrames)
				stale.Add(pair.key);
		}

		for (let key in stale)
		{
			let entry = mInstances[key];
			// The group may still be bound by a frame in flight: the device keeps it, and the
			// buffer with it, until it is done.
			ReleaseBindGroup(mMaterials.DetachBindGroup(entry.Instance));
			ReleaseBuffer(mMaterials.DetachUniformBuffer(entry.Instance));
			ReleaseEffectBuffers(entry.Instance);
			ReleaseTableRows(entry.Instance);
			mInstances.Remove(key);
			delete entry.Instance;
		}
	}

	/// Destroys a replaced group, which the device keeps while a frame in flight uses it.
	private void ReleaseBindGroup(BindGroupHandle group)
	{
		var group;
		if (group.IsValid)
			mDevice.DestroyBindGroup(ref group);
	}

	/// Releases an instance's effect group buffers (MaterialSystem.DetachEffectBuffers).
	private void ReleaseEffectBuffers(MaterialInstance instance)
	{
		let buffers = scope List<BufferHandle>();
		mMaterials.DetachEffectBuffers(instance, buffers);
		for (let buffer in buffers)
			ReleaseBuffer(buffer);
	}

	/// Destroys a released buffer, which the device keeps while a frame in flight uses it.
	private void ReleaseBuffer(BufferHandle buffer)
	{
		var buffer;
		if (buffer.IsValid)
			mDevice.DestroyBuffer(ref buffer);
	}

	/// Rebuilds a group over a ring's buffer when the ring has reallocated. Whole binds the
	/// entire buffer, for an indexed read; otherwise a window of one slot, for a dynamic offset.
	/// `secondUniform`, when given, is bound whole as binding one (the instanced set's
	/// InstanceSet).
	private bool EnsureRingBindGroup(DynamicUniformRing ring, BindGroupLayoutHandle layout,
		uint64 bindSize, ref BindGroupHandle group, ref uint32 generation, bool whole,
		BufferHandle secondUniform = .Invalid)
	{
		if ((group.IsValid) && (generation == ring.Generation))
			return true;

		// The old one may still be referenced by a frame in flight: the device keeps it.
		if (group.IsValid)
			mDevice.DestroyBindGroup(ref group);

		let buffer = ring.Buffer;
		if (!buffer.IsValid)
			return false;

		BindGroupEntry[2] entries = .(
			BindGroupEntry.BufferEntry(buffer, 0, whole ? ring.ByteCapacity : bindSize),
			BindGroupEntry.BufferEntry(secondUniform, 0, (secondUniform.IsValid) ? mDevice.Describe(secondUniform).Size : 0));
		var desc = BindGroupDesc();
		desc.Layout = layout;
		desc.Entries = .(&entries[0], (secondUniform.IsValid) ? 2 : 1);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let created)))
			return false;

		group = created;
		generation = ring.Generation;
		return true;
	}

	/// The set nought group for one view.
	///
	/// It spans two rings, the view block at a dynamic offset and the whole light list, plus
	/// the shadow maps, the skinning pool, the environment and the probes. PER VIEW SLOTS,
	/// because views of different scenes bind different environments within one frame, and the
	/// slot is keyed by every generation it was built against rather than by any address.
	private bool EnsureViewBindGroup(RenderRecordContext context)
	{
		if (!mActiveShadowView.IsValid)
			mActiveShadowView = mDummyShadowView;
		if (!mActiveAtlasView.IsValid)
			mActiveAtlasView = mDummyAtlasView;
		if (!mActiveProbeCube.IsValid)
			mActiveProbeCube = mDummyProbeCubeView;
		if (!mActiveProbeBuffer.IsValid)
			mActiveProbeBuffer = mDummyProbeBuffer;

		let iblActive = context.Ibl.Valid && (context.Ibl.ShBuffer.IsValid)
			&& (context.Ibl.PrefilterView.IsValid) && (context.Ibl.BrdfView.IsValid);
		let sh = iblActive ? context.Ibl.ShBuffer : mDummyShBuffer;
		let prefilter = iblActive ? context.Ibl.PrefilterView : mDummyCubeView;
		let brdf = iblActive ? context.Ibl.BrdfView : mDummyBrdfView;
		let iblGeneration = iblActive ? context.Ibl.Generation : 0;

		let index = (int)context.ViewIndex;
		while (mViewBindGroups.Count <= index)
			mViewBindGroups.Add(.());

		if ((mViewBindGroups[index].Group.IsValid)
			&& (mViewBindGroups[index].ViewGeneration == mViewRing.Generation)
			&& (mViewBindGroups[index].LightGeneration == mLightRing.Generation)
			&& (mViewBindGroups[index].Shadow == mActiveShadowView)
			&& (mViewBindGroups[index].ShadowGeneration == mActiveShadowGeneration)
			&& (mViewBindGroups[index].Atlas == mActiveAtlasView)
			&& (mViewBindGroups[index].AtlasGeneration == mActiveAtlasGeneration)
			&& (mViewBindGroups[index].LocalGeneration == mLocalShadowRing.Generation)
			&& (mViewBindGroups[index].BoneGeneration == mBoneDeviceGeneration)
			&& (mViewBindGroups[index].IblGeneration == iblGeneration)
			&& (mViewBindGroups[index].Prefilter == prefilter)
			&& (mViewBindGroups[index].ProbeCube == mActiveProbeCube)
			&& (mViewBindGroups[index].ProbeBuffer == mActiveProbeBuffer))
		{
			mViewBindGroup = mViewBindGroups[index].Group;
			return true;
		}

		ReleaseBindGroup(mViewBindGroups[index].Group);
		mViewBindGroups[index].Group = .Invalid;
		mViewBindGroup = .Invalid;

		let viewBuffer = mViewRing.Buffer;
		let lightBuffer = mLightRing.Buffer;
		let localBuffer = mLocalShadowRing.Buffer;
		// The shading reads the DEVICE mirror, not the staging ring.
		let boneBuffer = mBoneDevice;

		if ((!viewBuffer.IsValid) || (!lightBuffer.IsValid) || (!localBuffer.IsValid)
			|| (!boneBuffer.IsValid) || (!mActiveShadowView.IsValid) || (!mActiveAtlasView.IsValid)
			|| (!mShadowSampler.IsValid) || (!sh.IsValid) || (!prefilter.IsValid) || (!brdf.IsValid)
			|| (!mEnvSampler.IsValid))
			return false;

		// The ORDER must match the layout: the view block, the lights, the cascade map, the
		// local atlas, the local entries, the comparison sampler, the skinning pool, the
		// spherical harmonics, the prefiltered cube, the lookup table, the environment sampler,
		// the probe cubes and their records. The buffers bind whole.
		var entries = BindGroupEntry[13](
			BindGroupEntry.BufferEntry(viewBuffer, 0, sizeof(MeshViewData)),
			BindGroupEntry.BufferEntry(lightBuffer, 0, mLightRing.ByteCapacity),
			BindGroupEntry.TextureEntry(mActiveShadowView),
			BindGroupEntry.TextureEntry(mActiveAtlasView),
			BindGroupEntry.BufferEntry(localBuffer, 0, mLocalShadowRing.ByteCapacity),
			BindGroupEntry.SamplerEntry(mShadowSampler),
			BindGroupEntry.BufferEntry(boneBuffer, 0, mBoneDeviceBytes),
			BindGroupEntry.BufferEntry(sh, 0, cShBytes),
			BindGroupEntry.TextureEntry(prefilter),
			BindGroupEntry.TextureEntry(brdf),
			BindGroupEntry.SamplerEntry(mEnvSampler),
			BindGroupEntry.TextureEntry(mActiveProbeCube),
			BindGroupEntry.BufferEntry(mActiveProbeBuffer, 0, cProbeBufferBytes));

		var desc = BindGroupDesc();
		desc.Layout = mViewLayout;
		desc.Entries = .(&entries[0], 13);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let group)))
			return false;

		mViewBindGroups[index].Group = group;
		mViewBindGroups[index].ViewGeneration = mViewRing.Generation;
		mViewBindGroups[index].LightGeneration = mLightRing.Generation;
		mViewBindGroups[index].Shadow = mActiveShadowView;
		mViewBindGroups[index].ShadowGeneration = mActiveShadowGeneration;
		mViewBindGroups[index].Atlas = mActiveAtlasView;
		mViewBindGroups[index].AtlasGeneration = mActiveAtlasGeneration;
		mViewBindGroups[index].LocalGeneration = mLocalShadowRing.Generation;
		mViewBindGroups[index].BoneGeneration = mBoneDeviceGeneration;
		mViewBindGroups[index].IblGeneration = iblGeneration;
		mViewBindGroups[index].Prefilter = prefilter;
		mViewBindGroups[index].ProbeCube = mActiveProbeCube;
		mViewBindGroups[index].ProbeBuffer = mActiveProbeBuffer;
		mViewBindGroup = group;
		return true;
	}

	private bool EnsureShadowViewBindGroup()
	{
		if ((mShadowViewBindGroup.IsValid)
			&& (mShadowViewBindGroupGeneration == mShadowViewRing.Generation)
			&& (mShadowViewBindGroupBoneGeneration == mBoneDeviceGeneration))
			return true;

		ReleaseBindGroup(mShadowViewBindGroup);
		mShadowViewBindGroup = .Invalid;

		let buffer = mShadowViewRing.Buffer;
		let boneBuffer = mBoneDevice;
		if ((!buffer.IsValid) || (!boneBuffer.IsValid))
			return false;

		// The range is the larger of the two layouts that read this slot: the shadow view (80)
		// and the pick pass's view (80). WebGPU validates the bound size against the shader's
		// declared block, so the range must cover both; the slot has room.
		var entries = BindGroupEntry[2](
			BindGroupEntry.BufferEntry(buffer, 0,
				(uint64)Max(sizeof(MeshPickViewData), sizeof(MeshShadowViewData))),
			BindGroupEntry.BufferEntry(boneBuffer, 0, mBoneDeviceBytes));

		var desc = BindGroupDesc();
		desc.Layout = mShadowViewLayout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let group)))
			return false;

		mShadowViewBindGroup = group;
		mShadowViewBindGroupGeneration = mShadowViewRing.Generation;
		mShadowViewBindGroupBoneGeneration = mBoneDeviceGeneration;
		return true;
	}

	/// The comparison sampler and the single pixel stand ins bound when no caster exists, so
	/// the descriptor set is always complete.
	private Result<void> CreateShadowResources()
	{
		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Linear;
		samplerDesc.MagFilter = .Linear;
		samplerDesc.MipmapFilter = .Nearest;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		// Lit where the fragment is no further than what the map recorded.
		samplerDesc.Compare = Depth.NearerOrEqual; // lit when the receiver is at or nearer than the occluder
		samplerDesc.Label = "mesh.shadowSampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let shadowSampler)))
			return .Err;
		mShadowSampler = shadowSampler;

		var shadowDesc = TextureDesc();
		shadowDesc.Format = .Depth32Float;
		shadowDesc.Width = 1;
		shadowDesc.Height = 1;
		shadowDesc.ArrayLayerCount = 1;
		shadowDesc.Usage = .DepthStencil | .Sampled;
		shadowDesc.Label = "mesh.dummyShadow";
		if (!(mDevice.CreateTexture(shadowDesc) case .Ok(let shadowTexture)))
			return .Err;
		mDummyShadowTexture = shadowTexture;

		// An ARRAY view of one layer, matching the shader's array shadow binding.
		var shadowViewDesc = TextureViewDesc();
		shadowViewDesc.Format = .Depth32Float;
		shadowViewDesc.Aspect = .DepthOnly;
		shadowViewDesc.Dimension = .Texture2DArray;
		shadowViewDesc.ArrayLayerCount = 1;
		if (!(mDevice.CreateTextureView(shadowTexture, shadowViewDesc) case .Ok(let shadowView)))
			return .Err;
		mDummyShadowView = shadowView;
		mActiveShadowView = shadowView;

		var atlasDesc = TextureDesc();
		atlasDesc.Format = .Depth32Float;
		atlasDesc.Width = 1;
		atlasDesc.Height = 1;
		atlasDesc.ArrayLayerCount = 2;
		atlasDesc.Usage = .DepthStencil | .Sampled;
		atlasDesc.Label = "mesh.dummyAtlas";
		if (!(mDevice.CreateTexture(atlasDesc) case .Ok(let atlasTexture)))
			return .Err;
		mDummyAtlasTexture = atlasTexture;

		var atlasViewDesc = TextureViewDesc();
		atlasViewDesc.Format = .Depth32Float;
		atlasViewDesc.Aspect = .DepthOnly;
		atlasViewDesc.Dimension = .Texture2DArray;
		atlasViewDesc.ArrayLayerCount = 2;
		if (!(mDevice.CreateTextureView(atlasTexture, atlasViewDesc) case .Ok(let atlasView)))
			return .Err;
		mDummyAtlasView = atlasView;
		mActiveAtlasView = atlasView;

		// The environment's stand ins: zeroed coefficients, so no ambient at all, a single
		// pixel black cube, and a single pixel lookup table. The colour ones are transitioned
		// with the depth ones the first time the encoder is held.
		var envSamplerDesc = SamplerDesc();
		envSamplerDesc.MinFilter = .Linear;
		envSamplerDesc.MagFilter = .Linear;
		envSamplerDesc.MipmapFilter = .Linear;
		envSamplerDesc.AddressU = .ClampToEdge;
		envSamplerDesc.AddressV = .ClampToEdge;
		envSamplerDesc.AddressW = .ClampToEdge;
		envSamplerDesc.Label = "mesh.envSampler";
		if (!(mDevice.CreateSampler(envSamplerDesc) case .Ok(let envSampler)))
			return .Err;
		mEnvSampler = envSampler;

		var shDesc = BufferDesc();
		shDesc.Size = cShBytes;
		shDesc.Usage = .Storage;
		shDesc.Memory = .GpuOnly;
		shDesc.Label = "mesh.dummySH";
		if (!(mDevice.CreateBuffer(shDesc) case .Ok(let shBuffer)))
			return .Err;
		mDummyShBuffer = shBuffer;

		var cubeDesc = TextureDesc();
		cubeDesc.Format = .RGBA16Float;
		cubeDesc.Width = 1;
		cubeDesc.Height = 1;
		cubeDesc.ArrayLayerCount = 6;
		cubeDesc.Usage = .Sampled | .CopyDst;
		cubeDesc.Label = "mesh.dummyCube";
		if (!(mDevice.CreateTexture(cubeDesc) case .Ok(let cube)))
			return .Err;
		mDummyCube = cube;

		var cubeViewDesc = TextureViewDesc();
		cubeViewDesc.Format = .RGBA16Float;
		cubeViewDesc.Dimension = .TextureCube;
		cubeViewDesc.ArrayLayerCount = 6;
		if (!(mDevice.CreateTextureView(cube, cubeViewDesc) case .Ok(let cubeView)))
			return .Err;
		mDummyCubeView = cubeView;

		var brdfDesc = TextureDesc();
		brdfDesc.Format = .RG16Float;
		brdfDesc.Width = 1;
		brdfDesc.Height = 1;
		brdfDesc.Usage = .Sampled | .CopyDst;
		brdfDesc.Label = "mesh.dummyBRDF";
		if (!(mDevice.CreateTexture(brdfDesc) case .Ok(let brdf)))
			return .Err;
		mDummyBrdf = brdf;

		var brdfViewDesc = TextureViewDesc();
		brdfViewDesc.Format = .RG16Float;
		brdfViewDesc.Dimension = .Texture2D;
		if (!(mDevice.CreateTextureView(brdf, brdfViewDesc) case .Ok(let brdfView)))
			return .Err;
		mDummyBrdfView = brdfView;

		// One cube's worth of layers, bound when no probe is active. The count being nought,
		// the shading stays on the global environment and the content never matters.
		var probeCubeDesc = TextureDesc();
		probeCubeDesc.Format = .RGBA16Float;
		probeCubeDesc.Width = 1;
		probeCubeDesc.Height = 1;
		probeCubeDesc.ArrayLayerCount = 6;
		probeCubeDesc.Usage = .Sampled | .CopyDst;
		probeCubeDesc.Label = "mesh.dummyProbeCube";
		if (!(mDevice.CreateTexture(probeCubeDesc) case .Ok(let probeCube)))
			return .Err;
		mDummyProbeCube = probeCube;

		var probeCubeViewDesc = TextureViewDesc();
		probeCubeViewDesc.Format = .RGBA16Float;
		probeCubeViewDesc.Dimension = .TextureCubeArray;
		probeCubeViewDesc.ArrayLayerCount = 6;
		if (!(mDevice.CreateTextureView(probeCube, probeCubeViewDesc) case .Ok(let probeCubeView)))
			return .Err;
		mDummyProbeCubeView = probeCubeView;

		var probeBufferDesc = BufferDesc();
		probeBufferDesc.Size = cProbeBufferBytes;
		probeBufferDesc.Usage = .Storage;
		probeBufferDesc.Memory = .GpuOnly;
		probeBufferDesc.Label = "mesh.dummyProbeBuf";
		if (!(mDevice.CreateBuffer(probeBufferDesc) case .Ok(let probeBuffer)))
			return .Err;
		mDummyProbeBuffer = probeBuffer;

		mActiveProbeCube = mDummyProbeCubeView;
		mActiveProbeBuffer = mDummyProbeBuffer;
		return .Ok;
	}

	/// Tiny placeholder cluster buffers and a group over them, bound when the clustering is
	/// unavailable. The shader's own zero grid path never reads them, but the set must be bound.
	private Result<void> CreateDummyClusters()
	{
		var offsetsDesc = BufferDesc();
		offsetsDesc.Size = sizeof(uint32) * 2;
		offsetsDesc.Usage = .Storage | .CopyDst;
		offsetsDesc.Memory = .GpuOnly;
		offsetsDesc.Label = "cluster.dummyOffsets";
		if (!(mDevice.CreateBuffer(offsetsDesc) case .Ok(let offsets)))
			return .Err;
		mDummyClusterOffsets = offsets;

		var indicesDesc = BufferDesc();
		indicesDesc.Size = sizeof(uint32);
		indicesDesc.Usage = .Storage | .CopyDst;
		indicesDesc.Memory = .GpuOnly;
		indicesDesc.Label = "cluster.dummyIndices";
		if (!(mDevice.CreateBuffer(indicesDesc) case .Ok(let indices)))
			return .Err;
		mDummyClusterIndices = indices;

		// ZERO THEM. A device local buffer's contents are undefined on some backends, and the
		// shading reads the second component of an offset as a LOOP COUNT: garbage there is an
		// endless loop on the GPU and a reset device.
		let queue = mDevice.GetQueue(.Graphics, 0);
		if (queue != null)
		{
			if (queue.CreateTransferBatch() case .Ok(var batch))
			{
				var zeros = uint32[2](0, 0);
				batch.WriteBuffer(mDummyClusterOffsets, 0,
					.((uint8*)&zeros[0], sizeof(uint32) * 2));

				uint32 zero = 0;
				batch.WriteBuffer(mDummyClusterIndices, 0, .((uint8*)&zero, sizeof(uint32)));

				batch.Submit().IgnoreError();
				queue.DestroyTransferBatch(ref batch);
			}
		}

		var entries = BindGroupEntry[2](
			BindGroupEntry.BufferEntry(mDummyClusterOffsets, 0, sizeof(uint32) * 2),
			BindGroupEntry.BufferEntry(mDummyClusterIndices, 0, sizeof(uint32)));

		var desc = BindGroupDesc();
		desc.Layout = mClusterLayout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let group)))
			return .Err;
		mDummyClusterBindGroup = group;
		return .Ok;
	}

	/// The set three group for one view and frame slot.
	///
	/// It is rebuilt when the buffers' VERSION changes rather than when their addresses do: a
	/// freed buffer's address is reused by the new allocation, so a cache keyed on the address
	/// would keep pointing at a destroyed one.
	private BindGroupHandle EnsureClusterBindGroup(uint32 viewIndex, uint32 frameIndex, BufferHandle offsets, BufferHandle indices,
		uint32 version)
	{
		if ((!offsets.IsValid) || (!indices.IsValid))
			return mDummyClusterBindGroup;
		ref ClusterSlot slot = ref mClusterSlots.At(viewIndex, frameIndex);

		if ((slot.Group.IsValid) && (slot.Offsets == offsets)
			&& (slot.Version == version))
			return slot.Group;

		if (slot.Group.IsValid)
			mDevice.DestroyBindGroup(ref slot.Group);

		var entries = BindGroupEntry[2](
			BindGroupEntry.BufferEntry(offsets, 0, mDevice.Describe(offsets).Size),
			BindGroupEntry.BufferEntry(indices, 0, mDevice.Describe(indices).Size));

		var desc = BindGroupDesc();
		desc.Layout = mClusterLayout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let group)))
			return mDummyClusterBindGroup;

		slot.Group = group;
		slot.Offsets = offsets;
		slot.Version = version;
		return group;
	}

	// ==================== Motion, sharing and detail ====================

	/// Keyed by the VIEW rather than its index: the main view's prepass and forward share one
	/// view, but a probe capture reuses index nought with a different list entirely.
	private static uint64 InstShareKey(Object runHead, Object view)
	{
		var key = FnvOffsetBasis;
		key = (key ^ (uint64)(int)(void*)Internal.UnsafeCastToPtr(view)) &* FnvPrime;
		key = (key ^ (uint64)(int)(void*)Internal.UnsafeCastToPtr(runHead)) &* FnvPrime;
		return key;
	}

	/// This view's level for an item: the projected coverage of its bounds against this
	/// camera, pinned by a forced level, and steadied by the hysteresis remembered per view and
	/// item, so a view's prepass and forward always agree within a frame.
	private uint32 SelectLod(RenderRecordContext context, MeshRenderData md)
	{
		let choice = ChooseLod(context, LodSubject(md.Mesh, md.WorldCenter, md.WorldRadius, md.LodBias, md.ForceLod,
			md.EntityId));
		if (choice.Remember)
			RememberLod(choice.Key, choice.Level);
		return choice.Level;
	}

	/// SelectLod's choice: the level and, when hysteresis applies, the key to remember it under.
	private struct LodChoice
	{
		public uint32 Level;
		public uint64 Key;
		public bool Remember;

		public this(uint32 level, uint64 key = 0, bool remember = false)
		{
			Level = level;
			Key = key;
			Remember = remember;
		}
	}

	/// What choosing a level reads of an item, so a mesh scene's member asks without filling a
	/// whole MeshRenderData.
	private struct LodSubject
	{
		public StaticMesh Mesh;
		public Float3 WorldCenter;
		public float WorldRadius;
		public float LodBias;
		public int32 ForceLod;
		public uint64 EntityId;

		public this(StaticMesh mesh, Float3 worldCenter, float worldRadius, float lodBias, int32 forceLod, uint64 entityId)
		{
			Mesh = mesh;
			WorldCenter = worldCenter;
			WorldRadius = worldRadius;
			LodBias = lodBias;
			ForceLod = forceLod;
			EntityId = entityId;
		}
	}

	/// SelectLod's first half, so many threads can choose while one remembers (RememberLod): it
	/// only READS the hysteresis memory, and touches nothing else of the renderer's.
	private LodChoice ChooseLod(RenderRecordContext context, LodSubject subject)
	{
		let mesh = subject.Mesh;
		if ((mesh == null) || (mesh.LodCount <= 1))
			return .(0);

		let maxLod = (uint32)(mesh.LodCount - 1);
		if (subject.ForceLod >= 0)
			return .(((uint32)subject.ForceLod < maxLod) ? (uint32)subject.ForceLod : maxLod);

		if (context.View == null)
		{
			// A camera independent pass, which is what a local shadow tile is: the COARSEST
			// level, since a shadow is never finer than anything a view shows. A cascade passes
			// its owning view instead and shares that view's memory.
			return .(maxLod);
		}

		let coverage = MeshLod.LodCoverageFor(context.View.Camera, subject.WorldCenter, subject.WorldRadius,
			subject.LodBias);
		var selection = MeshLod.PickLodLevel(mesh, coverage);

		// Keyed per view and item: the entity where there is one, else the mesh's own identity,
		// which covers a preview with no entity behind it.
		let itemId = (subject.EntityId != 0) ? subject.EntityId : mesh.Uid;
		var key = FnvOffsetBasis;
		key = (key ^ (uint64)(int)(void*)Internal.UnsafeCastToPtr(context.View)) &* FnvPrime;
		key = (key ^ itemId) &* FnvPrime;

		if (mLodLast.TryGetValue(key, let last))
			selection = MeshLod.ApplyLodHysteresis(mesh, coverage, selection, last);
		return .(selection, key, true);
	}

	/// SelectLod's second half: remembers a level ChooseLod chose under its key. One thread at a
	/// time, and none choosing meanwhile.
	private void RememberLod(uint64 key, uint32 level)
	{
		// Bounded memory: at worst one frame of unsmoothed selection.
		if (mLodLast.Count > 65536)
			mLodLast.Clear();

		mLodLast[key] = level;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		// The instances first: their destructors tell the still live material system, which
		// owns and destroys their data driven groups.
		for (let pair in mInstances)
			delete pair.value.Instance;
		mInstances.Clear();
		for (let pair in mOverrideInstances)
			delete pair.value.Instance;
		mOverrideInstances.Clear();

		mMeshes.Clear();

		for (var slot in ref mViewBindGroups)
		{
			if (slot.Group.IsValid)
				mDevice.DestroyBindGroup(ref slot.Group);
		}
		mViewBindGroups.Clear();
		// Borrowed from a slot, and already destroyed above.
		mViewBindGroup = .Invalid;

		if (mShadowViewBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mShadowViewBindGroup);
		if (mInstanceBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mInstanceBindGroup);
		for (let pair in mMeshScenes)
		{
			ReleaseBindGroup(pair.value.Group);
			delete pair.value; // its buffer goes with it
		}
		mMeshScenes.Clear();
		for (let pair in mSceneBatches)
			delete pair.value;
		mSceneBatches.Clear();
		if (mNoFadeSetBuffer.IsValid)
			mDevice.DestroyBuffer(ref mNoFadeSetBuffer);
		if (mNoMaterialsBuffer.IsValid)
			mDevice.DestroyBuffer(ref mNoMaterialsBuffer);

		if (mBoneDevice.IsValid)
		{
			mDevice.DestroyBuffer(ref mBoneDevice);
			mBoneDeviceBytes = 0;
		}

		if (mDummyShadowView.IsValid)
			mDevice.DestroyTextureView(ref mDummyShadowView);
		if (mDummyShadowTexture.IsValid)
			mDevice.DestroyTexture(ref mDummyShadowTexture);
		if (mDummyAtlasView.IsValid)
			mDevice.DestroyTextureView(ref mDummyAtlasView);
		if (mDummyAtlasTexture.IsValid)
			mDevice.DestroyTexture(ref mDummyAtlasTexture);
		if (mShadowSampler.IsValid)
			mDevice.DestroySampler(ref mShadowSampler);

		if (mDummyCubeView.IsValid)
			mDevice.DestroyTextureView(ref mDummyCubeView);
		if (mDummyCube.IsValid)
			mDevice.DestroyTexture(ref mDummyCube);
		if (mDummyBrdfView.IsValid)
			mDevice.DestroyTextureView(ref mDummyBrdfView);
		if (mDummyBrdf.IsValid)
			mDevice.DestroyTexture(ref mDummyBrdf);
		if (mDummyProbeCubeView.IsValid)
			mDevice.DestroyTextureView(ref mDummyProbeCubeView);
		if (mDummyProbeCube.IsValid)
			mDevice.DestroyTexture(ref mDummyProbeCube);
		if (mDummyProbeBuffer.IsValid)
			mDevice.DestroyBuffer(ref mDummyProbeBuffer);
		if (mDummyShBuffer.IsValid)
			mDevice.DestroyBuffer(ref mDummyShBuffer);
		if (mEnvSampler.IsValid)
			mDevice.DestroySampler(ref mEnvSampler);

		for (let pair in mMultiMeshSets)
		{
			let set = pair.value;
			ReleaseSetGroups(set);
			if (set.InstanceBuffer.IsValid)
				mDevice.DestroyBuffer(ref set.InstanceBuffer);
			if (set.OffsetsBuffer.IsValid)
				mDevice.DestroyBuffer(ref set.OffsetsBuffer);
			if (set.SetBuffer.IsValid)
				mDevice.DestroyBuffer(ref set.SetBuffer);
			delete set;
		}
		mMultiMeshSets.Clear();

		if (mRampBuffer.IsValid)
		{
			mDevice.DestroyBuffer(ref mRampBuffer);
			mRampCapacity = 0;
		}

		for (var slot in ref mClusterSlots.All)
		{
			if (slot.Group.IsValid)
				mDevice.DestroyBindGroup(ref slot.Group);
		}
		if (mDummyClusterBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mDummyClusterBindGroup);
		if (mDummyClusterOffsets.IsValid)
			mDevice.DestroyBuffer(ref mDummyClusterOffsets);
		if (mDummyClusterIndices.IsValid)
			mDevice.DestroyBuffer(ref mDummyClusterIndices);

		for (let pair in mPipelineLayouts)
		{
			var layout = pair.value;
			if (layout.IsValid)
				mDevice.DestroyPipelineLayout(ref layout);
		}
		mPipelineLayouts.Clear();

		for (let pair in mShadowMaskedLayouts)
		{
			var layout = pair.value;
			if (layout.IsValid)
				mDevice.DestroyPipelineLayout(ref layout);
		}
		mShadowMaskedLayouts.Clear();

		if (mShadowPipelineLayoutInstanced.IsValid)
			mDevice.DestroyPipelineLayout(ref mShadowPipelineLayoutInstanced);

		if (mViewLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mViewLayout);
		if (mInstanceLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mInstanceLayout);
		if (mClusterLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mClusterLayout);
		if (mShadowViewLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mShadowViewLayout);

		// The rings free their own buffers, the device still being valid past this point.
	}
}
