using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Clustered light assignment: the screen is divided into tiles and the depth range into
/// slices, and a compute pass works out which lights touch each cluster.
///
/// Without it the forward shading loops over every light in the scene for every pixel. With
/// it each pixel reads only the handful its own cluster holds.
class ClusterSystem
{
	private const uint32 cTileSize = 16;
	private const uint32 cSliceCount = 24;
	/// The per cluster cap, which matches the kernel's own.
	private const uint32 cMaxPerCluster = 64;
	/// The shared index list holds this many lights a cluster on average, plus the view's directional
	/// lights (each reaches every cluster). A view of no more lights than that sizes it by its light
	/// count, which no cluster can pass; past it, a cluster's average is far below its cap (64), which
	/// each cluster had in full: 50 MB a view at 1080p.
	private const uint32 cAveragePerCluster = 16;
	/// The kernel's group: one region of the list each.
	private const uint32 cGroupClusters = 64;
	/// The per view light budget, which matches the forward pass's.
	private const uint32 cMaxLights = RenderLimits.MaxLightsPerView;
	/// The dynamic offset alignment, which is at least the size of the parameters.
	private const uint64 cParamsSlot = 256;

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private uint32 mFramesInFlight = 2;
	/// BORROWED. Null means growing drains the device instead.
	private GpuRetireQueue mRetire = null;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private ComputePipelineHandle mPipeline = .Invalid;
	/// What the shader's version was when the pipeline was built, so a hot reload rebuilds it.
	private uint64 mPipelineShaderVersion = 0;

	private DynamicUniformRing mParamsRing ~ delete _;
	/// The system's OWN copy of the lights: the build runs before the forward pass uploads
	/// its own, and the indices it stores have to be valid for both, which they are because
	/// the order is the same.
	private DynamicUniformRing mLightRing ~ delete _;

	/// One (view, frame in flight) slot's cluster buffers and the group over them: two views in
	/// one frame must not share buffers, or the second stomps what the first is still reading.
	private struct Slot
	{
		public BufferHandle Offsets;
		public BufferHandle Indices;
		/// The size of the slot's buffers (views can differ).
		public uint64 OffsetsBytes;
		public uint64 IndicesBytes;
		/// Bumped on reallocation, so a consumer rebuilds its cached group rather than holding
		/// one over an address that has come back around.
		public uint32 BufferVersion;
		/// The group over the slot's own buffers, so a group is never freed while a frame still
		/// in flight refers to it, and what it was built over.
		public BindGroupHandle BindGroup;
		public uint32 BindGroupParamsGen;
		public uint32 BindGroupLightGen;
		public BufferHandle BindGroupOffsets;
		public BufferHandle BindGroupIndices;
	}

	/// Per (view, frame in flight), grown to the most views one frame draws.
	private ViewSlots<Slot> mSlots = new .() ~ delete _;

	private bool mReady = false;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;
		mFramesInFlight = Max(framesInFlight, (uint32)1);
		mSlots.SetFramesInFlight(mFramesInFlight);

		mParamsRing = new DynamicUniformRing(device, mFramesInFlight, cParamsSlot,
			.Uniform | .CopyDst, "cluster.params");
		mLightRing = new DynamicUniformRing(device, mFramesInFlight, sizeof(GpuLight),
			.StorageRead | .CopyDst, "cluster.lights");
	}

	public ~this()
	{
		Shutdown();
	}

	/// Wires the retire queue, which makes a buffer growth web safe. Null drains instead.
	public void SetRetireQueue(GpuRetireQueue retire)
	{
		mRetire = retire;
		mParamsRing.SetRetireQueue(retire);
		mLightRing.SetRetireQueue(retire);
	}

	public uint32 TileSize => cTileSize;
	public uint32 SliceCount => cSliceCount;
	public uint32 MaxLights => cMaxLights;

	/// Builds the compute pipeline and its layout.
	public Result<void> Initialize()
	{
		let compute = mShaders.GetVariant("cluster_build", .Compute, .None);
		if (!compute.IsValid)
			return .Err;

		// The parameters, the lights to assign, and the two buffers the kernel fills: where
		// each cluster's list starts, and the flat list itself.
		var paramsEntry = BindGroupLayoutEntry.UniformBuffer(0, .Compute);
		paramsEntry.HasDynamicOffset = true;
		let lightsEntry = BindGroupLayoutEntry.StorageBuffer(0, .Compute, true, sizeof(GpuLight));
		let offsetsEntry = BindGroupLayoutEntry.StorageBuffer(0, .Compute, false, 8);
		let indicesEntry = BindGroupLayoutEntry.StorageBuffer(1, .Compute, false, 4);

		var entries = BindGroupLayoutEntry[4](paramsEntry, lightsEntry, offsetsEntry, indicesEntry);
		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 4);

		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);

		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		if (!(CreatePipeline(compute) case .Ok))
			return .Err;

		mPipelineShaderVersion = mShaders.Version("cluster_build");
		return .Ok;
	}

	/// Sizes the rings for `viewCount` views this frame and selects this frame's regions. Once
	/// per frame, before any view.
	public void PrepareFrame(uint32 frameIndex, uint32 viewCount)
	{
		// A hot reload rebuilds the pipeline. The device was idled by the reload itself.
		let shaderVersion = mShaders.Version("cluster_build");
		if (shaderVersion != mPipelineShaderVersion)
		{
			let compute = mShaders.GetVariant("cluster_build", .Compute, .None);
			if (compute.IsValid)
			{
				if (mPipeline.IsValid)
					mDevice.DestroyComputePipeline(ref mPipeline);
				CreatePipeline(compute).IgnoreError();
			}
			mPipelineShaderVersion = shaderVersion;
		}

		let views = Math.Max(viewCount, (uint32)1);
		mReady = mParamsRing.Reserve(views) && mLightRing.Reserve(cMaxLights * views);

		if (mReady)
		{
			mParamsRing.BeginFrame(frameIndex);
			mLightRing.BeginFrame(frameIndex);
		}
	}

	/// Declares this view's build pass into the graph and answers what the forward pass binds.
	///
	/// An empty binding means the shading falls back to walking every light, which is slower
	/// but correct: a build that could not be set up must not leave the lighting wrong.
	public ClusterBinding DeclareBuild(RenderGraph graph, RenderView view, uint32 frameIndex,
		uint32 viewIndex)
	{
		var binding = ClusterBinding();

		if (!mReady || (!mPipeline.IsValid) || (view.Width == 0) || (view.Height == 0))
			return binding;

		// The grid covers the VIEWPORT rather than the whole target, in viewport local
		// coordinates; the forward pass subtracts the offset before it tiles.
		let gridX = (uint32)((view.ViewportWidth + cTileSize - 1) / cTileSize);
		let gridY = (uint32)((view.ViewportHeight + cTileSize - 1) / cTileSize);
		let totalClusters = (uint32)(gridX * gridY * cSliceCount);
		if (totalClusters == 0)
			return binding;

		// The shared list: per cluster as many as the view's lights, to the average (plus the
		// directional lights, which reach every cluster) past that; a region of it per group.
		let sceneLights = (view.Scene != null) ? view.Scene.Lights : Span<GpuLight>();
		let viewLights = Min((uint32)sceneLights.Length, cMaxLights);
		uint32 directional = 0;
		for (int i < (int)viewLights)
			directional += (sceneLights[i].Type < 0.5f) ? 1 : 0;
		let perCluster = Max((uint32)1, Min(Min(viewLights, cAveragePerCluster + directional), cMaxPerCluster));
		let groupCount = (uint32)((totalClusters + cGroupClusters - 1) / cGroupClusters);
		let indexCapacity = (uint32)(groupCount * cGroupClusters * perCluster);

		ref Slot slot = ref mSlots.At(viewIndex, frameIndex);
		if (!EnsureBuffers(ref slot, totalClusters, indexCapacity))
			return binding;

		// The camera's own planes. The slices are logarithmic in view depth, so the near one stays
		// in front of the eye (an orthographic projection's near plane may sit at or behind it).
		let nearZ = Max(view.Camera.NearPlane, 0.01f);
		let farZ = Max(view.Camera.FarPlane, nearZ + 1.0f);
		// The inverse of the kernel's slice function. The slice count factor is essential:
		// without it every depth collapses into the first slice.
		let logScale = (float)cSliceCount / Log(farZ / nearZ);
		let logBias = -Log(nearZ) * logScale;

		let lights = (view.Scene != null) ? view.Scene.Lights : Span<GpuLight>();
		let lightCount = Min((uint32)lights.Length, cMaxLights);

		var lightOffset = (uint32)0;
		if (lightCount > 0)
		{
			let range = mLightRing.AllocateRange(lightCount);
			if (!range.Ok)
				return binding;

			Internal.MemCpy(range.Ptr, lights.Ptr, (int)lightCount * sizeof(GpuLight));
			lightOffset = range.SlotIndex;
		}

		let paramsRange = mParamsRing.Allocate();
		if (!paramsRange.Ok)
			return binding;

		var parameters = ClusterBuildParams();
		parameters.GridX = gridX;
		parameters.GridY = gridY;
		parameters.SliceCount = cSliceCount;
		parameters.TileSize = cTileSize;
		parameters.NearZ = nearZ;
		parameters.FarZ = farZ;
		parameters.LogScale = logScale;
		parameters.LogBias = logBias;
		parameters.LightCount = lightCount;
		parameters.LightOffset = lightOffset;
		parameters.Orthographic = view.Camera.Projection.IsOrthographic ? 1 : 0;
		parameters.SlotsPerCluster = perCluster;
		parameters.ViewMatrix = view.Camera.View;
		parameters.InverseProjection = Inverse(view.Camera.Projection);
		*(ClusterBuildParams*)paramsRange.Ptr = parameters;

		let offsets = slot.Offsets;
		let indices = slot.Indices;
		if (!EnsureBindGroup(ref slot, offsets, indices))
			return binding;

		let paramsOffset = paramsRange.ByteOffset;
		let groups = (uint32)((totalClusters + 63) / 64);
		let bindGroup = slot.BindGroup;
		let pipeline = mPipeline;

		let offsetsHandle = graph.ImportBuffer("cluster.offsets", offsets);
		let indicesHandle = graph.ImportBuffer("cluster.indices", indices);

		graph.AddComputePass("cluster.build", scope (builder) =>
			{
				builder.WriteStorage(offsetsHandle);
				builder.WriteStorage(indicesHandle);
				// The forward pass declares the reads that would keep this alive, but it is
				// declared later, so the pass says so itself.
				builder.HasSideEffects();

				builder.SetComputeExecute(new (encoder) =>
					{
						encoder.SetPipeline(pipeline);
						var offset = paramsOffset;
						encoder.SetBindGroup(0, bindGroup, .(&offset, 1));
						encoder.Dispatch(groups, 1, 1);
					});
			});

		binding.Offsets = offsets;
		binding.LightIndices = indices;
		binding.Version = slot.BufferVersion;
		binding.OffsetsHandle = offsetsHandle;
		binding.IndicesHandle = indicesHandle;
		binding.GridX = gridX;
		binding.GridY = gridY;
		binding.SliceCount = cSliceCount;
		binding.TileSize = cTileSize;
		binding.ViewportX = view.ViewportX;
		binding.ViewportY = view.ViewportY;
		binding.NearZ = nearZ;
		binding.FarZ = farZ;
		binding.LogScale = logScale;
		binding.LogBias = logBias;
		return binding;
	}

	private Result<void> CreatePipeline(ShaderModuleHandle compute)
	{
		var desc = ComputePipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Compute = .(compute, .Compute);
		desc.Label = "cluster.build";

		if (!(mDevice.CreateComputePipeline(desc) case .Ok(let pipeline)))
		{
			mPipeline = .Invalid;
			return .Err;
		}

		mPipeline = pipeline;
		return .Ok;
	}

	/// Grows a slot's buffers when its cluster count or its lights outgrow them.
	private bool EnsureBuffers(ref Slot slot, uint32 totalClusters, uint32 indexCapacity)
	{
		let offsetsBytes = (uint64)totalClusters * sizeof(uint32) * 2;
		let indicesBytes = (uint64)indexCapacity * sizeof(uint32); // the shared list

		if ((slot.Offsets.IsValid) && (offsetsBytes <= slot.OffsetsBytes) && (indicesBytes <= slot.IndicesBytes))
			return true;

		// A frame in flight may still be reading the OLD buffers, and the group over them.
		let replacing = (slot.Offsets.IsValid) || (slot.Indices.IsValid);
		if (replacing && (mRetire == null))
			mDevice.WaitIdle();

		ReleaseBuffer(ref slot.Offsets);
		ReleaseBuffer(ref slot.Indices);

		var offsetsDesc = BufferDesc();
		offsetsDesc.Size = offsetsBytes;
		offsetsDesc.Usage = .Storage;
		offsetsDesc.Memory = .GpuOnly;
		offsetsDesc.Label = "cluster.offsets";
		if (!(mDevice.CreateBuffer(offsetsDesc) case .Ok(let offsets)))
			return false;
		slot.Offsets = offsets;

		var indicesDesc = BufferDesc();
		indicesDesc.Size = indicesBytes;
		indicesDesc.Usage = .Storage;
		indicesDesc.Memory = .GpuOnly;
		indicesDesc.Label = "cluster.indices";
		if (!(mDevice.CreateBuffer(indicesDesc) case .Ok(let indices)))
			return false;
		slot.Indices = indices;

		slot.OffsetsBytes = offsetsBytes;
		slot.IndicesBytes = indicesBytes;
		slot.BufferVersion++;

		// The slot's group referred to the old buffers, so it goes with them.
		ReleaseBindGroup(ref slot);
		slot.BindGroupOffsets = .Invalid;
		slot.BindGroupIndices = .Invalid;
		return true;
	}

	/// Rebuilds a slot's group when anything it was built over has moved.
	private bool EnsureBindGroup(ref Slot slot, BufferHandle offsets, BufferHandle indices)
	{
		let lights = mLightRing.Buffer;
		let stable = (slot.BindGroup.IsValid)
			&& (slot.BindGroupParamsGen == mParamsRing.Generation)
			&& (slot.BindGroupLightGen == mLightRing.Generation)
			&& (slot.BindGroupOffsets == offsets) && (slot.BindGroupIndices == indices);
		if (stable)
			return true;

		if (slot.BindGroup.IsValid)
			mDevice.DestroyBindGroup(ref slot.BindGroup);

		let paramsBuffer = mParamsRing.Buffer;
		if ((!paramsBuffer.IsValid) || (!lights.IsValid) || (!offsets.IsValid) || (!indices.IsValid))
			return false;

		var entries = BindGroupEntry[4](
			BindGroupEntry.BufferEntry(paramsBuffer, 0, sizeof(ClusterBuildParams)),
			BindGroupEntry.BufferEntry(lights, 0, mLightRing.ByteCapacity),
			BindGroupEntry.BufferEntry(offsets, 0, slot.OffsetsBytes),
			BindGroupEntry.BufferEntry(indices, 0, slot.IndicesBytes));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 4);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return false;

		slot.BindGroup = bindGroup;
		slot.BindGroupParamsGen = mParamsRing.Generation;
		slot.BindGroupLightGen = mLightRing.Generation;
		slot.BindGroupOffsets = offsets;
		slot.BindGroupIndices = indices;
		return true;
	}

	private void ReleaseBuffer(ref BufferHandle buffer)
	{
		if (!buffer.IsValid)
			return;

		if (mRetire != null)
			mRetire.Retire(buffer);
		else
			mDevice.DestroyBuffer(ref buffer);

		buffer = .Invalid;
	}

	private void ReleaseBindGroup(ref Slot slot)
	{
		if (!slot.BindGroup.IsValid)
			return;

		if (mRetire != null)
			mRetire.Retire(slot.BindGroup);
		else
			mDevice.DestroyBindGroup(ref slot.BindGroup);

		slot.BindGroup = .Invalid;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		for (var slot in ref mSlots.All)
		{
			if (slot.BindGroup.IsValid)
				mDevice.DestroyBindGroup(ref slot.BindGroup);
			if (slot.Offsets.IsValid)
				mDevice.DestroyBuffer(ref slot.Offsets);
			if (slot.Indices.IsValid)
				mDevice.DestroyBuffer(ref slot.Indices);
		}

		if (mPipeline.IsValid)
			mDevice.DestroyComputePipeline(ref mPipeline);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
