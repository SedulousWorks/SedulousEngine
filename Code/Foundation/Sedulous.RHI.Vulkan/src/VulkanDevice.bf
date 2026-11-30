using System;
using System.Collections;
using Bulkan;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// The logical device: queues, enabled features, and everything created from it.
class VulkanDevice : IDevice
{
	private VulkanAdapter mAdapter;
	private VkDevice mDevice;
	private DeviceFeatures mFeatures = .();

	private List<VulkanQueue> mGraphicsQueues = new .() ~ DeleteContainerAndItems!(_);
	private List<VulkanQueue> mComputeQueues = new .() ~ DeleteContainerAndItems!(_);
	private List<VulkanQueue> mTransferQueues = new .() ~ DeleteContainerAndItems!(_);

	private BindingShifts mBindingShifts = BindingShifts.Standard;
	private VulkanDescriptorPoolManager mPoolManager ~ delete _;

	private bool mBindlessEnabled = false;
	private bool mMeshEnabled = false;
	private bool mRayTracingEnabled = false;
	/// VK_KHR_swapchain_mutable_format is enabled: a swap chain may honour an alternate view format.
	private bool mSwapchainMutableFormat = false;
	private bool mDestroyed = false;
	private bool mLost = false;

	/// Reads the device's timestamp and the host clock together; null without the extension.
	private VulkanNative.vkGetCalibratedTimestampsKHRFunction mGetCalibratedTimestamps = null;
	/// What its encoders recorded and its resources hold (IDevice.Counters).
	private DeviceCounterBlock mCounters = new .() ~ delete _;

	/// The counts its encoders, queues and resources bump.
	public DeviceCounterBlock CounterBlock => mCounters;

	/// When a destroyed resource may go: its queues report their submissions and their pools
	/// their recordings.
	private SubmissionTracker mTracker = new .() ~ delete _;
	/// Its buffers, textures, views and samplers by handle. Encoders, bind groups and transfer
	/// batches look a handle up here as they record; a stale handle answers null.
	private VulkanTables mTables ~ delete _;

	public SubmissionTracker Tracker => mTracker;
	public VulkanTables Tables => mTables;

	public this()
	{
		mTables = new .(mTracker, Internal.UnsafeCastToPtr(this), => FreeBuffer, => FreeTexture, => FreeTextureView, => FreeSampler, => FreeOther);
	}

	private static void FreeTexture(void* context, Object held)
	{
		let device = (VulkanDevice)Internal.UnsafeCastToObject(context);
		let texture = (VulkanTexture)held;
		device.mCounters.TextureFreed(texture.AllocationSize, DeviceCounterBlock.CountsAsRenderTarget(texture.Desc));
		texture.Cleanup(device.mDevice);
		delete texture;
	}

	private static void FreeTextureView(void* context, Object held)
	{
		let device = (VulkanDevice)Internal.UnsafeCastToObject(context);
		let view = (VulkanTextureView)held;
		view.Cleanup(device.mDevice);
		delete view;
	}

	/// Every kind past the first four, known by its type.
	private static void FreeOther(void* context, Object held)
	{
		let device = (VulkanDevice)Internal.UnsafeCastToObject(context);
		let vkDevice = device.mDevice;
		if (let x = held as VulkanShaderModule)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanBindGroupLayout)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanBindGroup)
			x.Cleanup(device.mPoolManager);
		else if (let x = held as VulkanPipelineLayout)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanPipelineCache)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanRenderPipeline)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanComputePipeline)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanMeshPipeline)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanQuerySet)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanAccelStruct)
			x.Cleanup(vkDevice);
		else if (let x = held as VulkanRayTracingPipeline)
			x.Cleanup(vkDevice);
		delete held;
	}

	private static void FreeSampler(void* context, Object held)
	{
		let device = (VulkanDevice)Internal.UnsafeCastToObject(context);
		let sampler = (VulkanSampler)held;
		sampler.Cleanup(device.mDevice);
		delete sampler;
	}

	private static void FreeBuffer(void* context, Object held)
	{
		let device = (VulkanDevice)Internal.UnsafeCastToObject(context);
		let buffer = (VulkanBuffer)held;
		device.mCounters.BufferFreed(buffer.AllocationSize);
		buffer.Cleanup(device.mDevice);
		delete buffer;
	}

	/// Frees the retired resources no recording and no queue can still use. After each submit,
	/// each destroy and each idle.
	public void CollectRetired()
	{
		uint64[SubmissionTracker.cMaxQueues] completed = .();
		for (int queue < SubmissionTracker.cMaxQueues)
			completed[queue] = uint64.MaxValue; // a slot no queue took holds nothing back
		void Read(List<VulkanQueue> queues)
		{
			for (let queue in queues)
			{
				if (queue.Timeline.IsValid)
					completed[queue.Timeline.Slot] = queue.Completed;
			}
		}
		Read(mGraphicsQueues);
		Read(mComputeQueues);
		Read(mTransferQueues);
		mTracker.Collect(completed);
	}

	private uint32 mShaderGroupHandleSize = 0;
	private uint32 mShaderGroupHandleAlignment = 0;
	private uint32 mShaderGroupBaseAlignment = 0;

	public VkDevice Handle => mDevice;
	public VulkanAdapter Adapter => mAdapter;
	public BindingShifts Shifts => mBindingShifts;
	public bool BindlessEnabled => mBindlessEnabled;
	public bool MeshShadersEnabled => mMeshEnabled;
	public bool RayTracingEnabled => mRayTracingEnabled;

	public Result<void> Initialize(VulkanAdapter adapter, DeviceDesc desc)
	{
		mAdapter = adapter;
		mFeatures = adapter.BuildFeatures();

		// A feature is enabled only where it was BOTH asked for and is available, so a
		// descriptor asking for everything on a device that has little still creates.
		mBindlessEnabled = desc.RequiredFeatures.BindlessDescriptors && adapter.SupportsDescriptorIndexing;
		mMeshEnabled = desc.RequiredFeatures.MeshShaders && adapter.SupportsMeshShader;
		mRayTracingEnabled = desc.RequiredFeatures.RayTracing && adapter.SupportsRayTracing;

		let graphicsFamily = adapter.FindQueueFamily(.Graphics);
		let computeFamily = adapter.FindQueueFamily(.Compute);
		let transferFamily = adapter.FindQueueFamily(.Transfer);
		if (graphicsFamily < 0)
			return .Err;

		// One create info per FAMILY, not per requested queue: two kinds that resolve to
		// the same family must be asked for together, and Vulkan rejects a duplicate family.
		let families = scope List<(uint32 family, uint32 count)>();
		AddFamily(adapter, families, graphicsFamily, desc.GraphicsQueueCount);
		AddFamily(adapter, families, computeFamily, desc.ComputeQueueCount);
		AddFamily(adapter, families, transferFamily, desc.TransferQueueCount);

		let queueInfos = scope List<VkDeviceQueueCreateInfo>();
		let priorities = scope List<float[]>();
		defer { for (let p in priorities) delete p; }

		for (let request in families)
		{
			let entry = new float[request.count];
			for (int i < entry.Count)
				entry[i] = 1.0f;
			priorities.Add(entry);

			VkDeviceQueueCreateInfo info = .();
			info.queueFamilyIndex = request.family;
			info.queueCount = request.count;
			info.pQueuePriorities = &entry[0];
			queueInfos.Add(info);
		}

		let extensions = scope List<char8*>();
		extensions.Add(VulkanNative.VK_KHR_SWAPCHAIN_EXTENSION_NAME);
		if (mMeshEnabled)
			extensions.Add("VK_EXT_mesh_shader");
		if (mRayTracingEnabled)
		{
			extensions.Add("VK_KHR_ray_tracing_pipeline");
			extensions.Add("VK_KHR_acceleration_structure");
			extensions.Add("VK_KHR_deferred_host_operations");
			extensions.Add("VK_KHR_ray_query");
		}
		if (let calibration = adapter.CalibratedTimestampsExtension)
			extensions.Add(calibration);
		if (adapter.SupportsMemoryBudget)
			extensions.Add("VK_EXT_memory_budget");
		// Swapchain images viewable in their sRGB or UNORM twin (VG's encoded blend space), when
		// the device has it; a swap chain falls back to its own format otherwise.
		mSwapchainMutableFormat = adapter.SupportsSwapchainMutableFormat;
		if (mSwapchainMutableFormat)
			extensions.Add("VK_KHR_swapchain_mutable_format");

		// The feature chain, built from the tail backwards. Dynamic rendering and
		// synchronization2 are what the encoders are written against, so they are required
		// rather than optional.
		VkPhysicalDeviceVulkan13Features features13 = .();
		features13.dynamicRendering = true;
		features13.synchronization2 = true;
		features13.shaderDemoteToHelperInvocation = true;

		VkPhysicalDeviceVulkan12Features features12 = .();
		features12.pNext = &features13;
		features12.timelineSemaphore = true;

		if (mBindlessEnabled)
		{
			features12.descriptorIndexing = true;
			features12.descriptorBindingPartiallyBound = true;
			features12.descriptorBindingVariableDescriptorCount = true;
			features12.descriptorBindingSampledImageUpdateAfterBind = true;
			features12.descriptorBindingStorageBufferUpdateAfterBind = true;
			features12.runtimeDescriptorArray = true;
			features12.shaderSampledImageArrayNonUniformIndexing = true;
			features12.shaderStorageBufferArrayNonUniformIndexing = true;
		}
		if (mRayTracingEnabled)
			features12.bufferDeviceAddress = true;

		void* chainTail = &features12;

		VkPhysicalDeviceMeshShaderFeaturesEXT meshFeatures = .();
		if (mMeshEnabled)
		{
			meshFeatures.taskShader = true;
			meshFeatures.meshShader = true;
			meshFeatures.pNext = chainTail;
			chainTail = &meshFeatures;
		}

		VkPhysicalDeviceRayTracingPipelineFeaturesKHR rayTracingFeatures = .();
		VkPhysicalDeviceAccelerationStructureFeaturesKHR accelStructFeatures = .();
		VkPhysicalDeviceRayQueryFeaturesKHR rayQueryFeatures = .();
		if (mRayTracingEnabled)
		{
			rayTracingFeatures.rayTracingPipeline = true;
			accelStructFeatures.accelerationStructure = true;
			rayQueryFeatures.rayQuery = true;

			rayTracingFeatures.pNext = chainTail;
			chainTail = &rayTracingFeatures;
			accelStructFeatures.pNext = chainTail;
			chainTail = &accelStructFeatures;
			rayQueryFeatures.pNext = chainTail;
			chainTail = &rayQueryFeatures;
		}

		VkPhysicalDeviceFeatures2 features2 = .();
		features2.pNext = chainTail;
		features2.features = adapter.Features10;

		VkDeviceCreateInfo createInfo = .();
		createInfo.pNext = &features2;
		createInfo.queueCreateInfoCount = (uint32)queueInfos.Count;
		createInfo.pQueueCreateInfos = queueInfos.Ptr;
		createInfo.enabledExtensionCount = (uint32)extensions.Count;
		createInfo.ppEnabledExtensionNames = extensions.Ptr;

		if (VulkanNative.vkCreateDevice(adapter.PhysicalDevice, &createInfo, null, &mDevice)
			!= .VK_SUCCESS)
			return .Err;

		// The KHR and EXT calibration entry points share a signature.
		if (mFeatures.TimestampCalibration)
		{
			mGetCalibratedTimestamps = (VulkanNative.vkGetCalibratedTimestampsKHRFunction)VulkanNative.vkGetDeviceProcAddr(mDevice, "vkGetCalibratedTimestampsKHR");
			if (mGetCalibratedTimestamps == null)
				mGetCalibratedTimestamps = (VulkanNative.vkGetCalibratedTimestampsKHRFunction)VulkanNative.vkGetDeviceProcAddr(mDevice, "vkGetCalibratedTimestampsEXT");
			mFeatures.TimestampCalibration = mGetCalibratedTimestamps != null;
		}

		RetrieveQueues(adapter, desc, graphicsFamily, computeFamily, transferFamily);

		// Acceleration structure descriptors are only namable in a pool when the extension
		// is on, so the manager is told whether ray tracing was enabled.
		mPoolManager = new VulkanDescriptorPoolManager(mDevice, 256, mRayTracingEnabled);

		ProbeDepthFormats(adapter);

		if (mRayTracingEnabled)
		{
			VkPhysicalDeviceRayTracingPipelinePropertiesKHR properties = .();
			VkPhysicalDeviceProperties2 properties2 = .();
			properties2.pNext = &properties;
			VulkanNative.vkGetPhysicalDeviceProperties2(adapter.PhysicalDevice, &properties2);

			mShaderGroupHandleSize = properties.shaderGroupHandleSize;
			mShaderGroupHandleAlignment = properties.shaderGroupHandleAlignment;
			mShaderGroupBaseAlignment = properties.shaderGroupBaseAlignment;
		}

		return .Ok;
	}

	/// Merges a request into the family list, clamped to what the family actually offers.
	private static void AddFamily(VulkanAdapter adapter,
		List<(uint32 family, uint32 count)> families, int32 family, uint32 requested)
	{
		if ((family < 0) || (requested == 0))
			return;

		let available = adapter.QueueFamilies[family].queueCount;
		for (int i < families.Count)
		{
			if (families[i].family == (uint32)family)
			{
				families[i].count = Math.Min(families[i].count + requested, available);
				return;
			}
		}
		families.Add(((uint32)family, Math.Min(requested, available)));
	}

	/// Takes the queues back out of the device.
	///
	/// The OFFSETS matter: where two kinds share a family, the second kind's queues start
	/// after the first kind's, or both would hand out the same queue.
	private void RetrieveQueues(VulkanAdapter adapter, DeviceDesc desc, int32 graphicsFamily,
		int32 computeFamily, int32 transferFamily)
	{
		let timestampPeriod = adapter.Properties.limits.timestampPeriod;

		void Retrieve(int32 family, uint32 count, QueueType type, uint32 offset,
			List<VulkanQueue> into)
		{
			if ((family < 0) || (count == 0))
				return;
			for (uint32 i = 0; i < count; i++)
			{
				VkQueue queue = .Null;
				VulkanNative.vkGetDeviceQueue(mDevice, (uint32)family, offset + i, &queue);
				into.Add(new VulkanQueue(queue, type, (uint32)family, timestampPeriod, this));
			}
		}

		let graphicsCount = (uint32)Math.Min(desc.GraphicsQueueCount,
			adapter.QueueFamilies[graphicsFamily].queueCount);
		Retrieve(graphicsFamily, graphicsCount, .Graphics, 0, mGraphicsQueues);

		if (computeFamily >= 0)
		{
			uint32 offset = (computeFamily == graphicsFamily) ? graphicsCount : 0;
			let available = adapter.QueueFamilies[computeFamily].queueCount - offset;
			Retrieve(computeFamily, (uint32)Math.Min(desc.ComputeQueueCount, available), .Compute,
				offset, mComputeQueues);
		}

		if (transferFamily >= 0)
		{
			uint32 offset = 0;
			if (transferFamily == graphicsFamily)
				offset = graphicsCount + (uint32)mComputeQueues.Count;
			else if (transferFamily == computeFamily)
				offset = (uint32)mComputeQueues.Count;

			let available = adapter.QueueFamilies[transferFamily].queueCount - offset;
			Retrieve(transferFamily, (uint32)Math.Min(desc.TransferQueueCount, available), .Transfer,
				offset, mTransferQueues);
		}
	}

	/// Asks whether the packed 24 bit depth formats are actually usable as attachments.
	///
	/// D24_S8 is optional and absent on AMD's driver, and X8_D24 is absent on more. The
	/// conversion table falls back to the 32 bit float forms where they are missing, so a
	/// depth buffer is created rather than refused.
	private void ProbeDepthFormats(VulkanAdapter adapter)
	{
		VkFormatProperties properties = default;

		VulkanNative.vkGetPhysicalDeviceFormatProperties(adapter.PhysicalDevice,
			.VK_FORMAT_D24_UNORM_S8_UINT, &properties);
		let depth24Stencil8 = properties.optimalTilingFeatures
			.HasFlag(.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT);

		VulkanNative.vkGetPhysicalDeviceFormatProperties(adapter.PhysicalDevice,
			.VK_FORMAT_X8_D24_UNORM_PACK32, &properties);
		let depth24 = properties.optimalTilingFeatures
			.HasFlag(.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT);

		VulkanConversions.SetDepthFormatSupport(depth24Stencil8, depth24);
	}

	// ---- IDevice ----

	public DeviceType Type => .Vulkan;
	public DeviceFeatures Features => mFeatures;
	public ShaderFormat PreferredShaderFormat => .SpirV;

	/// False: Vulkan flips clip space Y with a negative height viewport, so a screen space
	/// pass needs no further negation.
	public bool NeedsClipSpaceYFlip => false;

	public DeviceCounters Counters() => mCounters.Snapshot();

	/// The device local heaps' budget and this process's use of them (VK_EXT_memory_budget).
	public bool MemoryBudget(out uint64 budgetBytes, out uint64 usedBytes)
	{
		budgetBytes = 0;
		usedBytes = 0;
		if (!mFeatures.MemoryBudget)
			return false;
		VkPhysicalDeviceMemoryBudgetPropertiesEXT budget = .();
		VkPhysicalDeviceMemoryProperties2 properties = .();
		properties.pNext = &budget;
		VulkanNative.vkGetPhysicalDeviceMemoryProperties2(mAdapter.PhysicalDevice, &properties);
		for (uint32 i < properties.memoryProperties.memoryHeapCount)
		{
			if ((properties.memoryProperties.memoryHeaps[i].flags & .VK_MEMORY_HEAP_DEVICE_LOCAL_BIT) != 0)
			{
				budgetBytes += budget.heapBudget[i];
				usedBytes += budget.heapUsage[i];
			}
		}
		return true;
	}

	/// A statistics query carries the RHI's six counters (VulkanQuerySet), in bit order: input
	/// vertices, input primitives, vertex invocations, clipping primitives, fragment
	/// invocations, compute invocations.
	public uint32 QueryResultSize(QueryType type)
	{
		if (type == .PipelineStatistics)
			return mFeatures.PipelineStatisticsQueries ? VulkanQuerySet.PipelineStatisticsCounters * sizeof(uint64) : 0;
		return sizeof(uint64);
	}

	public PipelineStatistics DecodePipelineStatistics(void* result)
	{
		var statistics = PipelineStatistics();
		if ((result == null) || !mFeatures.PipelineStatisticsQueries)
			return statistics;
		let counters = (uint64*)result;
		statistics.InputVertices = counters[0];
		statistics.InputPrimitives = counters[1];
		statistics.VertexInvocations = counters[2];
		statistics.ClippingPrimitives = counters[3];
		statistics.FragmentInvocations = counters[4];
		statistics.ComputeInvocations = counters[5];
		return statistics;
	}

	/// Reads the device's timestamp and the host clock together (IQueue.CalibrateTimestamps):
	/// CLOCK_MONOTONIC nanoseconds or QueryPerformanceCounter counts, turned into the
	/// profiler's microseconds.
	public bool CalibrateTimestamps(out uint64 gpuTimestamp, out int64 cpuMicroseconds)
	{
		gpuTimestamp = 0;
		cpuMicroseconds = 0;
		if (mGetCalibratedTimestamps == null)
			return false;
		VkCalibratedTimestampInfoKHR[2] infos = .(.(), .());
		infos[0].timeDomain = .VK_TIME_DOMAIN_DEVICE_KHR;
		infos[1].timeDomain = mAdapter.HostTimeDomain;
		uint64[2] values = .(0, 0);
		uint64 deviation = 0;
		if (mGetCalibratedTimestamps(mDevice, 2, &infos[0], &values[0], &deviation) != .VK_SUCCESS)
			return false;
		gpuTimestamp = values[0];
#if BF_PLATFORM_WINDOWS
		int64 frequency = 0;
		if ((QueryPerformanceFrequency(&frequency) == 0) || (frequency <= 0))
			return false;
		let perSecond = (uint64)frequency;
		cpuMicroseconds = (int64)((values[1] / perSecond) * 1000000 + (values[1] % perSecond) * 1000000 / perSecond);
#else
		cpuMicroseconds = (int64)(values[1] / 1000);
#endif
		return true;
	}

#if BF_PLATFORM_WINDOWS
	[Import("kernel32.lib"), CLink, CallingConvention(.Stdcall)]
	private static extern int32 QueryPerformanceFrequency(int64* frequency);
#endif

	public uint32 ShaderGroupHandleSize => mShaderGroupHandleSize;
	public uint32 ShaderGroupHandleAlignment => mShaderGroupHandleAlignment;
	public uint32 ShaderGroupBaseAlignment => mShaderGroupBaseAlignment;

	public IQueue GetQueue(QueueType type, uint32 index)
	{
		let list = (type == .Graphics) ? mGraphicsQueues
			: (type == .Compute) ? mComputeQueues : mTransferQueues;

		if (index < (uint32)list.Count)
			return list[(int)index];

		// A device asked for no dedicated compute or transfer queue still has to answer:
		// the work runs on graphics.
		return mGraphicsQueues.IsEmpty ? null : mGraphicsQueues[0];
	}

	public uint32 GetQueueCount(QueueType type)
	{
		switch (type)
		{
		case .Graphics: return (uint32)mGraphicsQueues.Count;
		case .Compute: return (uint32)mComputeQueues.Count;
		case .Transfer: return (uint32)mTransferQueues.Count;
		}
	}

	public FormatSupport GetFormatSupport(TextureFormat format)
	{
		VkFormatProperties properties = default;
		VulkanNative.vkGetPhysicalDeviceFormatProperties(mAdapter.PhysicalDevice,
			VulkanConversions.ToVkFormat(format), &properties);

		var support = FormatSupport.Unsupported;
		let optimal = properties.optimalTilingFeatures;
		let buffer = properties.bufferFeatures;

		if (optimal.HasFlag(.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT))
			support |= .Texture;
		if (optimal.HasFlag(.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT))
			support |= .StorageTexture;
		if (optimal.HasFlag(.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT))
			support |= .ColorAttachment;
		if (optimal.HasFlag(.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT))
			support |= .BlendableColor;
		if (optimal.HasFlag(.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT))
			support |= .DepthStencil;
		if (optimal.HasFlag(.VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT))
			support |= .LinearFilter;
		if (buffer.HasFlag(.VK_FORMAT_FEATURE_UNIFORM_TEXEL_BUFFER_BIT))
			support |= .Buffer;
		if (buffer.HasFlag(.VK_FORMAT_FEATURE_STORAGE_TEXEL_BUFFER_BIT))
			support |= .StorageBuffer;
		if (buffer.HasFlag(.VK_FORMAT_FEATURE_VERTEX_BUFFER_BIT))
			support |= .VertexBuffer;

		return support;
	}

	/// STICKY once set: a lost device cannot recover, so the caller must stop submitting
	/// and rebuild it. Latched from a submit, present or wait that reported the loss.
	public bool IsLost() => mLost;

	public void MarkLost()
	{
		// Said once: everything after the loss fails quietly, so this line is the whole report.
		if (!mLost)
			Console.Error.WriteLine("[RHI] the Vulkan device was lost: rendering stops until a new device is made");
		mLost = true;
	}

	public void WaitIdle()
	{
		if (mDevice != .Null)
			VulkanNative.vkDeviceWaitIdle(mDevice);
		CollectRetired();
	}

	public void Destroy()
	{
		if (mDestroyed)
			return;
		mDestroyed = true;

		// Freed while the VkDevice and the descriptor pools still live: the device is idle and
		// going.
		if (mDevice != .Null)
			VulkanNative.vkDeviceWaitIdle(mDevice);
		mTables.FreeAll();
		mTracker.FreeAll();

		if (mPoolManager != null)
			mPoolManager.Destroy();

		ClearAndDeleteItems!(mGraphicsQueues);
		ClearAndDeleteItems!(mComputeQueues);
		ClearAndDeleteItems!(mTransferQueues);

		if (mDevice != .Null)
		{
			VulkanNative.vkDestroyDevice(mDevice, null);
			mDevice = .Null;
		}
	}

	/// The highest MSAA count usable for BOTH colour and depth.
	///
	/// The intersection, not the colour limit: a scene pass needs the same count on both
	/// attachments, and a device that offers 8x colour with 4x depth cannot run an 8x pass.
	///
	/// Capped at 4x, which is the engine's ceiling and what the web guarantees.
	public uint32 MaxColorDepthSampleCount
	{
		get
		{
			let both = ColorDepthSampleCounts();
			if (both.HasFlag(.VK_SAMPLE_COUNT_4_BIT))
				return 4;
			if (both.HasFlag(.VK_SAMPLE_COUNT_2_BIT))
				return 2;
			return 1;
		}
	}

	/// Whether this EXACT count works for both attachments.
	///
	/// Asked per count rather than derived from the maximum because the valid set is not
	/// simply everything below the ceiling.
	public bool SupportsSampleCount(uint32 count)
	{
		if (count <= 1)
			return true;
		// The engine ceiling is 4x, and only powers of two are sample counts at all.
		if ((count != 2) && (count != 4))
			return false;
		// A count of 2 or 4 equals its VK_SAMPLE_COUNT bit, so the mask is tested directly.
		return ((uint32)ColorDepthSampleCounts() & count) != 0;
	}

	private VkSampleCountFlags ColorDepthSampleCounts()
	{
		let limits = mAdapter.Properties.limits;
		return limits.framebufferColorSampleCounts & limits.framebufferDepthSampleCounts;
	}

	// ---- IDevice: resource creation ----

	public Result<BufferHandle> CreateBuffer(BufferDesc desc)
	{
		let buffer = new VulkanBuffer();
		if (buffer.Initialize(mDevice, mAdapter, desc) case .Err)
		{
			delete buffer;
			return .Err;
		}
		let handle = mTables.Buffers.Add(buffer, desc.Label);
		if (!handle.IsValid)
		{
			buffer.Cleanup(mDevice);
			delete buffer;
			return .Err;
		}
		mCounters.BufferMade(buffer.AllocationSize);
		return .Ok(handle);
	}

	// ---- IDevice: buffers ----

	public BufferDesc* Describe(BufferHandle buffer)
	{
		let held = mTables.Buffers.Get(buffer);
		return (held != null) ? held.DescPtr : null;
	}

	public void* Map(BufferHandle buffer) => mTables.Buffers.Get(buffer)?.Map();

	public void Unmap(BufferHandle buffer) => mTables.Buffers.Get(buffer)?.Unmap();

	/// Nothing more to do here: Unmap flushes the whole mapping where memory is not coherent.
	public void FlushRange(BufferHandle buffer, uint64 offset, uint64 size) {}

	public Result<TextureHandle> CreateTexture(TextureDesc desc)
	{
		let texture = new VulkanTexture();
		if (texture.Initialize(mDevice, mAdapter, desc) case .Err)
		{
			delete texture;
			return .Err;
		}
		let handle = mTables.Textures.Add(texture, desc.Label);
		if (!handle.IsValid)
		{
			texture.Cleanup(mDevice);
			delete texture;
			return .Err;
		}
		mCounters.TextureMade(texture.AllocationSize, DeviceCounterBlock.CountsAsRenderTarget(desc));
		return .Ok(handle);
	}

	/// Refused for a texture that is not live.
	public Result<TextureViewHandle> CreateTextureView(TextureHandle texture, TextureViewDesc desc)
	{
		let source = mTables.Textures.Get(texture);
		if (source == null)
			return .Err;

		let view = new VulkanTextureView();
		if (view.Initialize(mDevice, source, texture, desc) case .Err)
		{
			delete view;
			return .Err;
		}
		let handle = mTables.Views.Add(view, desc.Label);
		if (!handle.IsValid)
		{
			view.Cleanup(mDevice);
			delete view;
			return .Err;
		}
		return .Ok(handle);
	}

	public Result<SamplerHandle> CreateSampler(SamplerDesc desc)
	{
		let sampler = new VulkanSampler();
		if (sampler.Initialize(mDevice, desc) case .Err)
		{
			delete sampler;
			return .Err;
		}
		let handle = mTables.Samplers.Add(sampler, desc.Label);
		if (!handle.IsValid)
		{
			sampler.Cleanup(mDevice);
			delete sampler;
			return .Err;
		}
		return .Ok(handle);
	}

	// ---- IDevice: shaders, bindings, pipelines and queries ----

	public StringView EntryPointOf(ShaderModuleHandle module)
	{
		let held = mTables.ShaderModules.Get(module);
		return (held != null) ? held.EntryPoint : default;
	}

	public Span<BindGroupLayoutEntry> LayoutEntries(BindGroupLayoutHandle layout)
	{
		let held = mTables.BindGroupLayouts.Get(layout);
		return (held != null) ? held.Entries : default;
	}

	public BindGroupLayoutHandle LayoutOf(BindGroupHandle group)
	{
		let held = mTables.BindGroups.Get(group);
		return (held != null) ? held.LayoutHandle : .Invalid;
	}

	public void UpdateBindless(BindGroupHandle group, Span<BindlessUpdateEntry> entries) => mTables.BindGroups.Get(group)?.UpdateBindless(entries);

	public uint32 PipelineCacheDataSize(PipelineCacheHandle cache)
	{
		let held = mTables.PipelineCaches.Get(cache);
		return (held != null) ? held.GetDataSize() : 0;
	}

	public Result<void> PipelineCacheData(PipelineCacheHandle cache, Span<uint8> outData)
	{
		let held = mTables.PipelineCaches.Get(cache);
		return (held != null) ? held.GetData(outData) : .Err;
	}

	public QuerySetDesc* Describe(QuerySetHandle querySet)
	{
		let held = mTables.QuerySets.Get(querySet);
		return (held != null) ? held.DescPtr : null;
	}

	public uint64 DeviceAddress(AccelStructHandle accelStruct)
	{
		let held = mTables.AccelStructs.Get(accelStruct);
		return (held != null) ? held.DeviceAddress : 0;
	}

	// ---- IDevice: textures, views and samplers ----

	public TextureDesc* Describe(TextureHandle texture)
	{
		let held = mTables.Textures.Get(texture);
		return (held != null) ? held.DescPtr : null;
	}

	public TextureViewDesc* Describe(TextureViewHandle view)
	{
		let held = mTables.Views.Get(view);
		return (held != null) ? held.DescPtr : null;
	}

	public bool IsLive(TextureViewHandle view) => mTables.Views.Find(view) != null;

	public void GetLabel(BufferHandle buffer, String outLabel) => mTables.Buffers.GetLabel(buffer, outLabel);
	public void GetLabel(TextureHandle texture, String outLabel) => mTables.Textures.GetLabel(texture, outLabel);
	public void GetLabel(TextureViewHandle view, String outLabel) => mTables.Views.GetLabel(view, outLabel);
	public void GetLabel(SamplerHandle sampler, String outLabel) => mTables.Samplers.GetLabel(sampler, outLabel);
	public void GetLabel(ShaderModuleHandle module, String outLabel) => mTables.ShaderModules.GetLabel(module, outLabel);
	public void GetLabel(BindGroupLayoutHandle layout, String outLabel) => mTables.BindGroupLayouts.GetLabel(layout, outLabel);
	public void GetLabel(BindGroupHandle group, String outLabel) => mTables.BindGroups.GetLabel(group, outLabel);
	public void GetLabel(PipelineLayoutHandle layout, String outLabel) => mTables.PipelineLayouts.GetLabel(layout, outLabel);
	public void GetLabel(PipelineCacheHandle cache, String outLabel) => mTables.PipelineCaches.GetLabel(cache, outLabel);
	public void GetLabel(RenderPipelineHandle pipeline, String outLabel) => mTables.RenderPipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(ComputePipelineHandle pipeline, String outLabel) => mTables.ComputePipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(MeshPipelineHandle pipeline, String outLabel) => mTables.MeshPipelines.GetLabel(pipeline, outLabel);
	public void GetLabel(QuerySetHandle querySet, String outLabel) => mTables.QuerySets.GetLabel(querySet, outLabel);
	public void GetLabel(AccelStructHandle accelStruct, String outLabel) => mTables.AccelStructs.GetLabel(accelStruct, outLabel);
	public void GetLabel(RayTracingPipelineHandle pipeline, String outLabel) => mTables.RayTracingPipelines.GetLabel(pipeline, outLabel);

	public TextureHandle TextureOf(TextureViewHandle view)
	{
		let held = mTables.Views.Get(view);
		return (held != null) ? held.Texture : .Invalid;
	}

	public SamplerDesc* Describe(SamplerHandle sampler)
	{
		let held = mTables.Samplers.Get(sampler);
		return (held != null) ? held.DescPtr : null;
	}

	public Result<ShaderModuleHandle> CreateShaderModule(ShaderModuleDesc desc)
	{
		let module = new VulkanShaderModule();
		if (module.Initialize(mDevice, desc) case .Err)
		{
			delete module;
			return .Err;
		}
		return mTables.ShaderModules.AddOrFree(module, desc.Label);
	}
	public Result<BindGroupLayoutHandle> CreateBindGroupLayout(BindGroupLayoutDesc desc)
	{
		let layout = new VulkanBindGroupLayout();
		if (layout.Initialize(mDevice, desc, mBindingShifts) case .Err)
		{
			delete layout;
			return .Err;
		}
		return mTables.BindGroupLayouts.AddOrFree(layout, desc.Label);
	}

	public Result<BindGroupHandle> CreateBindGroup(BindGroupDesc desc)
	{
		let group = new VulkanBindGroup();
		group.Tables = mTables;
		if (group.Initialize(mDevice, mPoolManager, desc, mBindingShifts) case .Err)
		{
			delete group;
			return .Err;
		}
		return mTables.BindGroups.AddOrFree(group, desc.Label);
	}

	public Result<PipelineLayoutHandle> CreatePipelineLayout(PipelineLayoutDesc desc)
	{
		let layout = new VulkanPipelineLayout();
		layout.Tables = mTables;
		if (layout.Initialize(mDevice, desc) case .Err)
		{
			delete layout;
			return .Err;
		}
		return mTables.PipelineLayouts.AddOrFree(layout, desc.Label);
	}
	public Result<PipelineCacheHandle> CreatePipelineCache(PipelineCacheDesc desc)
	{
		let cache = new VulkanPipelineCache();
		if (cache.Initialize(mDevice, desc) case .Err)
		{
			delete cache;
			return .Err;
		}
		return mTables.PipelineCaches.AddOrFree(cache, desc.Label);
	}

	public Result<RenderPipelineHandle> CreateRenderPipeline(RenderPipelineDesc desc)
	{
		let pipeline = new VulkanRenderPipeline();
		pipeline.Tables = mTables;
		if (pipeline.Initialize(mDevice, desc) case .Err)
		{
			delete pipeline;
			return .Err;
		}
		return mTables.RenderPipelines.AddOrFree(pipeline, desc.Label);
	}

	public Result<ComputePipelineHandle> CreateComputePipeline(ComputePipelineDesc desc)
	{
		let pipeline = new VulkanComputePipeline();
		pipeline.Tables = mTables;
		if (pipeline.Initialize(mDevice, desc) case .Err)
		{
			delete pipeline;
			return .Err;
		}
		return mTables.ComputePipelines.AddOrFree(pipeline, desc.Label);
	}
	public Result<ICommandPool> CreateCommandPool(QueueType queueType)
	{
		let pool = new VulkanCommandPool();
		if (pool.Initialize(mDevice, mAdapter, queueType, this) case .Err)
		{
			delete pool;
			return .Err;
		}
		return .Ok(pool);
	}
	public Result<IFence> CreateFence(uint64 initialValue)
	{
		let fence = new VulkanFence();
		if (fence.Initialize(mDevice, initialValue) case .Err)
		{
			delete fence;
			return .Err;
		}
		return .Ok(fence);
	}

	public Result<QuerySetHandle> CreateQuerySet(QuerySetDesc desc)
	{
		let querySet = new VulkanQuerySet();
		if (querySet.Initialize(mDevice, desc) case .Err)
		{
			delete querySet;
			return .Err;
		}
		return mTables.QuerySets.AddOrFree(querySet, desc.Label);
	}
	public Result<ISwapChain> CreateSwapChain(ISurface surface, SwapChainDesc desc)
	{
		let vulkanSurface = surface as VulkanSurface;
		if (vulkanSurface == null)
			return .Err;

		let swapChain = new VulkanSwapChain();
		swapChain.Tables = mTables;
		if (swapChain.Initialize(mDevice, mAdapter.PhysicalDevice, vulkanSurface.Handle, desc,
			this, mSwapchainMutableFormat) case .Err)
		{
			delete swapChain;
			return .Err;
		}
		return .Ok(swapChain);
	}

	/// Stale at once; freed when no recording begun before it is open and the submissions that
	/// could use it have completed.
	public void DestroyBuffer(ref BufferHandle x)
	{
		if (mTables.Buffers.Retire(ref x))
			CollectRetired();
	}
	/// As DestroyBuffer: stale at once, freed when the GPU is done with it.
	public void DestroyTexture(ref TextureHandle x)
	{
		if (mTables.Textures.Retire(ref x))
			CollectRetired();
	}
	public void DestroyTextureView(ref TextureViewHandle x)
	{
		if (mTables.Views.Retire(ref x))
			CollectRetired();
	}
	public void DestroySampler(ref SamplerHandle x)
	{
		if (mTables.Samplers.Retire(ref x))
			CollectRetired();
	}
	public void DestroyShaderModule(ref ShaderModuleHandle x)
	{
		if (mTables.ShaderModules.Retire(ref x))
			CollectRetired();
	}
	public void DestroyBindGroupLayout(ref BindGroupLayoutHandle x)
	{
		if (mTables.BindGroupLayouts.Retire(ref x))
			CollectRetired();
	}
	public void DestroyBindGroup(ref BindGroupHandle x)
	{
		if (mTables.BindGroups.Retire(ref x))
			CollectRetired();
	}
	public void DestroyPipelineLayout(ref PipelineLayoutHandle x)
	{
		if (mTables.PipelineLayouts.Retire(ref x))
			CollectRetired();
	}
	public void DestroyPipelineCache(ref PipelineCacheHandle x)
	{
		if (mTables.PipelineCaches.Retire(ref x))
			CollectRetired();
	}
	public void DestroyRenderPipeline(ref RenderPipelineHandle x)
	{
		if (mTables.RenderPipelines.Retire(ref x))
			CollectRetired();
	}
	public void DestroyComputePipeline(ref ComputePipelineHandle x)
	{
		if (mTables.ComputePipelines.Retire(ref x))
			CollectRetired();
	}
	public void DestroyCommandPool(ref ICommandPool x)
	{
		if (let pool = x as VulkanCommandPool)
		{
			pool.Cleanup();
			delete pool;
		}
		x = null;
	}
	public void DestroyFence(ref IFence x)
	{
		if (let resource = x as VulkanFence)
		{
			resource.Cleanup(mDevice);
			delete resource;
		}
		x = null;
	}
	public void DestroyQuerySet(ref QuerySetHandle x)
	{
		if (mTables.QuerySets.Retire(ref x))
			CollectRetired();
	}
	public void DestroySwapChain(ref ISwapChain x)
	{
		if (let swapChain = x as VulkanSwapChain)
		{
			swapChain.Cleanup();
			delete swapChain;
		}
		x = null;
	}
	public void DestroySurface(ref ISurface x) {}

	// ---- extensions ----
	//
	// These OVERRIDE the interface defaults, which refuse. Leaving the defaults in place
	// would make an unported path and an unsupported device look identical, and the whole
	// point of the loud refusal is that they do not.

	/// Sized from a build estimate rather than by the caller: how much room a structure
	/// needs depends on the geometry AND the driver, so Vulkan is asked.
	public Result<AccelStructHandle> CreateAccelStruct(AccelStructDesc desc)
	{
		if (!mRayTracingEnabled)
		{
			Console.Error.WriteLine("Sedulous.RHI.Vulkan: CreateAccelStruct needs a device created with ray tracing enabled");
			return .Err;
		}

		// A FLAT allocation, with no build sizes query.
		//
		// The query cannot be asked here: AccelStructDesc carries no geometry, and asking
		// with a geometry count of zero is invalid for a top level structure and useless for
		// a bottom level one. So the size is a fixed ceiling instead, large enough for the
		// structures the engine builds.
		//
		// KNOWN LIMIT: a structure whose build needs more than this FAILS, and the build call
		// is where that surfaces. Closing it needs a sizing query on the RHI surface and a
		// size on the descriptor, which touches every backend.
		const uint64 cAccelStructSize = 256 * 1024;
		let size = cAccelStructSize;

		let accelStruct = new VulkanAccelStruct();
		if (accelStruct.Initialize(mDevice, mAdapter, desc, size) case .Err)
		{
			delete accelStruct;
			return .Err;
		}
		return mTables.AccelStructs.AddOrFree(accelStruct, desc.Label);
	}

	public void DestroyAccelStruct(ref AccelStructHandle accelStruct)
	{
		if (mTables.AccelStructs.Retire(ref accelStruct))
			CollectRetired();
	}

	public Result<MeshPipelineHandle> CreateMeshPipeline(MeshPipelineDesc desc)
	{
		if (!mMeshEnabled)
		{
			Console.Error.WriteLine("Sedulous.RHI.Vulkan: CreateMeshPipeline needs a device created with mesh shaders enabled");
			return .Err;
		}
		let pipeline = new VulkanMeshPipeline();
		pipeline.Tables = mTables;
		if (pipeline.Initialize(mDevice, desc) case .Err)
		{
			delete pipeline;
			return .Err;
		}
		return mTables.MeshPipelines.AddOrFree(pipeline, desc.Label);
	}

	public void DestroyMeshPipeline(ref MeshPipelineHandle pipeline)
	{
		if (mTables.MeshPipelines.Retire(ref pipeline))
			CollectRetired();
	}

	public Result<RayTracingPipelineHandle> CreateRayTracingPipeline(RayTracingPipelineDesc desc)
	{
		if (!mRayTracingEnabled)
		{
			Console.Error.WriteLine("Sedulous.RHI.Vulkan: CreateRayTracingPipeline needs a device created with ray tracing enabled");
			return .Err;
		}
		let pipeline = new VulkanRayTracingPipeline();
		pipeline.Tables = mTables;
		if (pipeline.Initialize(mDevice, desc) case .Err)
		{
			delete pipeline;
			return .Err;
		}
		return mTables.RayTracingPipelines.AddOrFree(pipeline, desc.Label);
	}

	public void DestroyRayTracingPipeline(ref RayTracingPipelineHandle pipeline)
	{
		if (mTables.RayTracingPipelines.Retire(ref pipeline))
			CollectRetired();
	}

	/// Copies out the group handles a shader binding table is built from.
	///
	/// The caller sizes its buffer from ShaderGroupHandleSize times the group count, and
	/// aligns the table entries by ShaderGroupHandleAlignment.
	public Result<void> GetShaderGroupHandles(RayTracingPipelineHandle pipeline, uint32 firstGroup,
		uint32 groupCount, Span<uint8> outData)
	{
		let impl = mTables.RayTracingPipelines.Get(pipeline);
		if ((impl == null) || outData.IsEmpty)
			return .Err;

		if (VulkanNative.vkGetRayTracingShaderGroupHandlesKHR(mDevice, impl.Handle, firstGroup,
			groupCount, (uint)outData.Length, outData.Ptr) != .VK_SUCCESS)
			return .Err;
		return .Ok;
	}
}
