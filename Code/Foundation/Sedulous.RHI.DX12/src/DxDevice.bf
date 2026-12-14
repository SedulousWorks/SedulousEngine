#if BF_PLATFORM_WINDOWS
using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.RHI;
using Win32;
using Win32.Graphics.Direct3D;
using Win32.Graphics.Direct3D.Fxc;
using Win32.Graphics.Direct3D12;
using Win32.Graphics.Dxgi;
using Win32.Graphics.Dxgi.Common;
using Win32.System.Com;

namespace Sedulous.RHI.DX12;

/// The D3D12 device: its queues, its descriptor heaps, and everything created on it.
///
/// OWNERSHIP, which is the bulk of what this type does. It owns the D3D12 device, every
/// queue, and eight descriptor heaps. Everything it creates is handed to the caller, who
/// gives it back through the matching Destroy, exactly as the Vulkan device does.
///
/// The heaps are sized for their Tier 1 guarantees rather than guessed. The shader visible
/// SRV heap is a million descriptors because per pool staging blocks, frames in flight times
/// job slots times a thousand each, exhausted a 64K heap under multi view loads: allocation
/// then fails, SetBindGroup goes stale, and draws sample garbage. The sampler heap is capped
/// at 2048 BY D3D12, which is why sampler tables are baked rather than staged.
class DxDevice : IDevice
{
	private ID3D12Device* mDevice = null; // owned, released in Destroy
	private ID3D12InfoQueue* mInfoQueue = null; // owned, released in Destroy
	private DxAdapter mAdapter = null; // NOT owned, the adapter outlives its devices
	/// What its encoders recorded and its resources hold (IDevice.Counters).
	private DeviceCounterBlock mCounters = new .() ~ delete _;
	/// When a destroyed resource may go: its queues report their submissions and their pools
	/// their recordings.
	private SubmissionTracker mTracker = new .() ~ delete _;
	/// Its buffers by handle. Encoders, bind groups and transfer batches look a handle up here as
	/// they record; a stale handle answers null.
	private DxTables mTables = new .(mTracker, Internal.UnsafeCastToPtr(this), => FreeBuffer, => FreeTexture, => FreeTextureView, => FreeSampler, => FreeOther) ~ delete _;

	public SubmissionTracker Tracker => mTracker;
	public DxTables Tables => mTables;

	private static void FreeTexture(void* context, Object held)
	{
		let device = (DxDevice)Internal.UnsafeCastToObject(context);
		let texture = (DxTexture)held;
		device.mCounters.TextureFreed(DeviceCounterBlock.EstimateTextureBytes(texture.Desc), DeviceCounterBlock.CountsAsRenderTarget(texture.Desc));
		texture.Cleanup();
		delete texture;
	}

	private static void FreeTextureView(void* context, Object held)
	{
		let view = (DxTextureView)held;
		view.Cleanup();
		delete view;
	}

	/// Every kind past the first four, known by its type. A bind group layout holds nothing of
	/// D3D12's to release.
	private static void FreeOther(void* context, Object held)
	{
		if (let x = held as DxShaderModule)
			x.Cleanup();
		else if (let x = held as DxBindGroup)
			x.Cleanup();
		else if (let x = held as DxPipelineLayout)
			x.Cleanup();
		else if (let x = held as DxPipelineCache)
			x.Cleanup();
		else if (let x = held as DxRenderPipeline)
			x.Cleanup();
		else if (let x = held as DxComputePipeline)
			x.Cleanup();
		else if (let x = held as DxMeshPipeline)
			x.Cleanup();
		else if (let x = held as DxQuerySet)
			x.Cleanup();
		else if (let x = held as DxAccelStruct)
			x.Cleanup();
		else if (let x = held as DxRayTracingPipeline)
			x.Cleanup();
		delete held;
	}

	private static void FreeSampler(void* context, Object held)
	{
		let sampler = (DxSampler)held;
		sampler.Cleanup();
		delete sampler;
	}

	private static void FreeBuffer(void* context, Object held)
	{
		let device = (DxDevice)Internal.UnsafeCastToObject(context);
		let buffer = (DxBuffer)held;
		device.mCounters.BufferFreed(buffer.Desc.Size);
		buffer.Cleanup();
		delete buffer;
	}

	/// Frees the retired resources no recording and no queue can still use. After each submit,
	/// each destroy and each idle.
	public void CollectRetired()
	{
		uint64[SubmissionTracker.cMaxQueues] completed = .();
		for (int queue < SubmissionTracker.cMaxQueues)
			completed[queue] = uint64.MaxValue; // a slot no queue took holds nothing back
		void Read(List<DxQueue> queues)
		{
			for (let queue in queues)
			{
				if (queue.Timeline.IsValid)
					completed[queue.Timeline.Slot] = queue.Timeline.Completed;
			}
		}
		Read(mGraphicsQueues);
		Read(mComputeQueues);
		Read(mTransferQueues);
		mTracker.Collect(completed);
	}

	private DeviceFeatures mFeatures = .();
	private uint32 mShaderGroupHandleSize = 0;
	private uint32 mShaderGroupHandleAlignment = 0;
	private uint32 mShaderGroupBaseAlignment = 0;

	private List<DxQueue> mGraphicsQueues = new .() ~ DeleteContainerAndItems!(_);
	private List<DxQueue> mComputeQueues = new .() ~ DeleteContainerAndItems!(_);
	private List<DxQueue> mTransferQueues = new .() ~ DeleteContainerAndItems!(_);

	// CPU side staging heaps, single slot at a time.
	private DxDescriptorHeapAllocator mRtvHeap = new .() ~ delete _;
	private DxDescriptorHeapAllocator mDsvHeap = new .() ~ delete _;
	private DxDescriptorHeapAllocator mSrvHeap = new .() ~ delete _;
	private DxDescriptorHeapAllocator mSamplerHeap = new .() ~ delete _;

	// Shader visible, which is what a command list can actually bind.
	private DxGpuDescriptorHeap mGpuSrvHeap = new .() ~ delete _;
	private DxGpuDescriptorHeap mGpuSamplerHeap = new .() ~ delete _;
	/// Shared shader visible sampler tables over mGpuSamplerHeap.
	private DxSamplerTables mSamplerTables = new .() ~ delete _;

	// Not shader visible; bind groups write their descriptors here and they are staged in.
	private DxGpuDescriptorHeap mCpuSrvHeap = new .() ~ delete _;
	private DxGpuDescriptorHeap mCpuSamplerHeap = new .() ~ delete _;

	// Cached command signatures for indirect execution, all owned and released in Destroy.
	private ID3D12CommandSignature* mDrawSignature = null;
	private ID3D12CommandSignature* mDrawIndexedSignature = null;
	private ID3D12CommandSignature* mDispatchSignature = null;
	private ID3D12CommandSignature* mDispatchMeshSignature = null;

	// The internal blit pipeline: a fullscreen triangle that samples one texture. Used by
	// Blit and GenerateMipmaps, which D3D12 has no built in for.
	private ID3D12RootSignature* mBlitRootSignature = null; // owned
	private ID3DBlob* mBlitVsBlob = null; // owned, and the bytecode points INTO it
	private ID3DBlob* mBlitPsBlob = null; // owned
	private Dictionary<DXGI_FORMAT, ID3D12PipelineState*> mBlitPsoCache = new .() ~ delete _;
	private Monitor mBlitMonitor = new .() ~ delete _;

	private bool mMeshEnabled = false;
	private bool mRtEnabled = false;

	// ---- what the rest of the backend reaches for ----
	public ID3D12Device* Handle => mDevice;
	public DxAdapter Adapter => mAdapter;
	/// The counts its encoders, queues and resources bump.
	public DeviceCounterBlock CounterBlock => mCounters;
	public DxDescriptorHeapAllocator RtvHeap => mRtvHeap;
	public DxDescriptorHeapAllocator DsvHeap => mDsvHeap;
	public DxDescriptorHeapAllocator SrvHeap => mSrvHeap;
	public DxDescriptorHeapAllocator SamplerHeap => mSamplerHeap;
	public DxGpuDescriptorHeap GpuSrvHeap => mGpuSrvHeap;
	public DxGpuDescriptorHeap GpuSamplerHeap => mGpuSamplerHeap;
	public DxGpuDescriptorHeap CpuSrvHeap => mCpuSrvHeap;
	public DxGpuDescriptorHeap CpuSamplerHeap => mCpuSamplerHeap;
	public ID3D12CommandSignature* DrawSignature => mDrawSignature;
	public ID3D12CommandSignature* DrawIndexedSignature => mDrawIndexedSignature;
	public ID3D12CommandSignature* DispatchSignature => mDispatchSignature;
	public ID3D12CommandSignature* DispatchMeshSignature => mDispatchMeshSignature;
	public ID3D12RootSignature* BlitRootSignature => mBlitRootSignature;
	public bool MeshEnabled => mMeshEnabled;
	public bool RtEnabled => mRtEnabled;

	// ---- IDevice ----
	public DeviceType Type => .DX12;
	public DeviceFeatures Features => mFeatures;
	/// DXIL, always: there is no other cook D3D12 accepts.
	public ShaderFormat PreferredShaderFormat => .DXIL;
	/// D3D12 and the RHI agree on clip space, so nothing has to be flipped.
	public bool NeedsClipSpaceYFlip => false;

	public DeviceCounters Counters() => mCounters.Snapshot();

	/// The local (device) memory segment's budget and this process's use of it.
	public bool MemoryBudget(out uint64 budgetBytes, out uint64 usedBytes)
	{
		budgetBytes = 0;
		usedBytes = 0;
		if ((mAdapter == null) || (mAdapter.Handle == null))
			return false;
		IDXGIAdapter3* adapter3 = null;
		if (FAILED(mAdapter.Handle.QueryInterface(IDXGIAdapter3.IID, (void**)&adapter3)) || (adapter3 == null))
			return false;
		defer adapter3.Release();
		DXGI_QUERY_VIDEO_MEMORY_INFO info = .();
		if (FAILED(adapter3.QueryVideoMemoryInfo(0, .DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &info)))
			return false;
		budgetBytes = info.Budget;
		usedBytes = info.CurrentUsage;
		return true;
	}

	/// A statistics query resolves to D3D12's own eleven counter record.
	public uint32 QueryResultSize(QueryType type) =>
		(type == .PipelineStatistics) ? (uint32)sizeof(D3D12_QUERY_DATA_PIPELINE_STATISTICS) : 8;

	public PipelineStatistics DecodePipelineStatistics(void* result)
	{
		var statistics = PipelineStatistics();
		if (result == null)
			return statistics;
		let d3d = (D3D12_QUERY_DATA_PIPELINE_STATISTICS*)result;
		statistics.InputVertices = d3d.IAVertices;
		statistics.InputPrimitives = d3d.IAPrimitives;
		statistics.VertexInvocations = d3d.VSInvocations;
		statistics.ClippingPrimitives = d3d.CPrimitives;
		statistics.FragmentInvocations = d3d.PSInvocations;
		statistics.ComputeInvocations = d3d.CSInvocations;
		return statistics;
	}
	public uint32 ShaderGroupHandleSize => mShaderGroupHandleSize;
	public uint32 ShaderGroupHandleAlignment => mShaderGroupHandleAlignment;
	public uint32 ShaderGroupBaseAlignment => mShaderGroupBaseAlignment;

	public Result<void> Initialize(DxAdapter adapter, DeviceDesc desc)
	{
		mAdapter = adapter;

		let hr = D3D12CreateDevice((IUnknown*)adapter.Handle, .D3D_FEATURE_LEVEL_12_0,
			ID3D12Device.IID, (void**)&mDevice);
		if (FAILED(hr))
		{
			GlobalLog(.Error, "DxDevice: D3D12CreateDevice failed (0x{0:X8})", (uint32)hr);
			return .Err;
		}

		// Two debug layer warnings fire on every clear that does not match the optimised
		// clear value, which is most of them, so they are filtered rather than read past.
		if (SUCCEEDED(mDevice.QueryInterface(ID3D12InfoQueue.IID, (void**)&mInfoQueue)))
		{
			D3D12_MESSAGE_ID[2] suppressIds = .(
				.D3D12_MESSAGE_ID_CLEARRENDERTARGETVIEW_MISMATCHINGCLEARVALUE,
				.D3D12_MESSAGE_ID_CLEARDEPTHSTENCILVIEW_MISMATCHINGCLEARVALUE);

			D3D12_INFO_QUEUE_FILTER filter = .();
			filter.DenyList.NumIDs = 2;
			filter.DenyList.pIDList = &suppressIds[0];
			mInfoQueue.AddStorageFilterEntries(&filter);
		}

		mRtvHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 256).IgnoreError();
		mDsvHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_DSV, 64).IgnoreError();
		mSrvHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, 4096).IgnoreError();
		mSamplerHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER, 256).IgnoreError();

		mGpuSrvHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, 1000000, true)
			.IgnoreError();
		mGpuSamplerHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER, 2048, true)
			.IgnoreError();
		mSamplerTables.Initialize(mDevice, mGpuSamplerHeap);

		mCpuSrvHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, 65536, false)
			.IgnoreError();
		mCpuSamplerHeap.Initialize(mDevice, .D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER, 2048, false)
			.IgnoreError();

		// At least one graphics queue, whatever was asked for. A queue that fails to open
		// stops the run for its type rather than leaving a hole in the list.
		CreateQueues(mGraphicsQueues, .Graphics, Math.Max(desc.GraphicsQueueCount, 1));
		CreateQueues(mComputeQueues, .Compute, desc.ComputeQueueCount);
		CreateQueues(mTransferQueues, .Transfer, desc.TransferQueueCount);

		CreateIndirectCommandSignatures();
		CreateBlitPipeline();
		DetectExtensionSupport();

		mFeatures = adapter.BuildFeatures();

		// Fixed by D3D12 rather than queried, and only meaningful once ray tracing is known
		// to be there.
		if (mRtEnabled)
		{
			mShaderGroupHandleSize = 32; // D3D12_SHADER_IDENTIFIER_SIZE_IN_BYTES
			mShaderGroupHandleAlignment = 32; // D3D12_RAYTRACING_SHADER_RECORD_BYTE_ALIGNMENT
			mShaderGroupBaseAlignment = 64; // D3D12_RAYTRACING_SHADER_TABLE_BYTE_ALIGNMENT
		}

		return .Ok;
	}

	private void CreateQueues(List<DxQueue> into, QueueType type, uint32 count)
	{
		for (uint32 i = 0; i < count; i++)
		{
			let q = new DxQueue();
			if (q.Initialize(mDevice, type, this) case .Err)
			{
				delete q;
				break;
			}
			into.Add(q);
		}
	}

	private List<DxQueue> QueuesFor(QueueType t)
	{
		switch (t)
		{
		case .Graphics: return mGraphicsQueues;
		case .Compute: return mComputeQueues;
		case .Transfer: return mTransferQueues;
		}
	}

	public IQueue GetQueue(QueueType type, uint32 index = 0)
	{
		let list = QueuesFor(type);
		if ((int)index < list.Count)
			return list[(int)index];

		// A compute or transfer queue that was never opened falls back to graphics, which can
		// do the work: the alternative is handing back nothing and failing the frame.
		if ((type != .Graphics) && !mGraphicsQueues.IsEmpty)
			return mGraphicsQueues[0];

		return null;
	}

	public uint32 GetQueueCount(QueueType type) => (uint32)QueuesFor(type).Count;

	public bool IsLost()
	{
		return FAILED(mDevice.GetDeviceRemovedReason());
	}

	public void WaitIdle()
	{
		for (let q in mGraphicsQueues) q.WaitIdle();
		for (let q in mComputeQueues) q.WaitIdle();
		for (let q in mTransferQueues) q.WaitIdle();

		// A natural point to empty the queue: the GPU is idle, so whatever it was going to
		// complain about it has complained about by now.
		DrainDebugMessages();
		CollectRetired();
	}

	/// Report and clear whatever the debug layer has stored.
	///
	/// The info queue is a RING that fills and then silently drops, so it has to be emptied or
	/// it stops being useful. Only warnings and worse are reported; the info tier is mostly
	/// state-setting chatter.
	private void DrainDebugMessages()
	{
		if (mInfoQueue == null)
			return;

		let count = mInfoQueue.GetNumStoredMessages();
		for (uint64 i = 0; i < count; i++)
		{
			uint len = 0;
			mInfoQueue.GetMessage(i, null, &len);
			if (len == 0)
				continue;

			// The message is variable length, with its description trailing the struct, so the
			// queue is asked for the size first and the buffer sized to it.
			let buffer = new uint8[len];
			defer delete buffer;

			let msg = (D3D12_MESSAGE*)buffer.Ptr;
			if (mInfoQueue.GetMessage(i, msg, &len) != 0 /* S_OK */)
				continue;

			if (msg.Severity > .D3D12_MESSAGE_SEVERITY_WARNING)
				continue;

			let severity = (msg.Severity == .D3D12_MESSAGE_SEVERITY_ERROR) ? "ERROR"
				: (msg.Severity == .D3D12_MESSAGE_SEVERITY_WARNING) ? "WARN"
				: "CORRUPT";

			let text = StringView((char8*)msg.pDescription, (int)msg.DescriptionByteLength);
			GlobalLog(.Error, "DX12 {0}: {1}", severity, text);
		}

		mInfoQueue.ClearStoredMessages();
	}

	public void Destroy()
	{
		WaitIdle();
		// Freed while the D3D12 device still lives: the device is idle and going.
		mTables.FreeAll();
		mTracker.FreeAll();

		for (let q in mGraphicsQueues) q.Cleanup();
		for (let q in mComputeQueues) q.Cleanup();
		for (let q in mTransferQueues) q.Cleanup();
		ClearAndDeleteItems!(mGraphicsQueues);
		ClearAndDeleteItems!(mComputeQueues);
		ClearAndDeleteItems!(mTransferQueues);

		for (let pso in mBlitPsoCache.Values)
			pso.Release();
		mBlitPsoCache.Clear();
		if (mBlitVsBlob != null) { mBlitVsBlob.Release(); mBlitVsBlob = null; }
		if (mBlitPsBlob != null) { mBlitPsBlob.Release(); mBlitPsBlob = null; }
		if (mBlitRootSignature != null)
		{
			mBlitRootSignature.Release();
			mBlitRootSignature = null;
		}

		if (mDrawSignature != null) { mDrawSignature.Release(); mDrawSignature = null; }
		if (mDrawIndexedSignature != null)
		{
			mDrawIndexedSignature.Release();
			mDrawIndexedSignature = null;
		}
		if (mDispatchSignature != null) { mDispatchSignature.Release(); mDispatchSignature = null; }
		if (mDispatchMeshSignature != null)
		{
			mDispatchMeshSignature.Release();
			mDispatchMeshSignature = null;
		}

		mCpuSrvHeap.Destroy();
		mCpuSamplerHeap.Destroy();
		mGpuSrvHeap.Destroy();
		mGpuSamplerHeap.Destroy();
		mRtvHeap.Destroy();
		mDsvHeap.Destroy();
		mSrvHeap.Destroy();
		mSamplerHeap.Destroy();

		if (mInfoQueue != null)
		{
			mInfoQueue.Release();
			mInfoQueue = null;
		}

		if (mDevice != null)
		{
			mDevice.Release();
			mDevice = null;
		}
	}

	/// A debug name, visible in PIX and the graphics debuggers. Any ID3D12Object takes one.
	/// Names are ASCII, so widening is a cast per character.
	private static void SetDebugName(ID3D12Object* obj, StringView name)
	{
		if ((obj == null) || name.IsEmpty)
			return;

		let wide = scope List<char16>();
		for (int i = 0; i < name.Length; i++)
			wide.Add((char16)(uint8)name[i]);
		wide.Add(0);

		obj.SetName(wide.Ptr);
	}

	// ==================================================================
	// Resource creation. Everything made here is handed to the CALLER, who gives it back
	// through the matching Destroy, which is what the Vulkan device does too.
	// ==================================================================

	public Result<BufferHandle> CreateBuffer(BufferDesc desc)
	{
		let b = new DxBuffer();
		if (b.Initialize(mDevice, desc) case .Err)
		{
			delete b;
			return .Err;
		}
		let handle = mTables.Buffers.Add(b, desc.Label);
		if (!handle.IsValid)
		{
			b.Cleanup();
			delete b;
			return .Err;
		}
		SetDebugName((ID3D12Object*)b.Handle, desc.Label);
		mCounters.BufferMade(desc.Size);
		return .Ok(handle);
	}

	public BufferDesc* Describe(BufferHandle buffer)
	{
		let held = mTables.Buffers.Get(buffer);
		return (held != null) ? held.DescPtr : null;
	}

	public void* Map(BufferHandle buffer) => mTables.Buffers.Get(buffer)?.Map();

	public void Unmap(BufferHandle buffer) => mTables.Buffers.Get(buffer)?.Unmap();

	/// Nothing to flush: an upload heap's memory is coherent.
	public void FlushRange(BufferHandle buffer, uint64 offset, uint64 size) {}

	public Result<TextureHandle> CreateTexture(TextureDesc desc)
	{
		let t = new DxTexture();
		if (t.Initialize(mDevice, desc) case .Err)
		{
			delete t;
			return .Err;
		}
		let handle = mTables.Textures.Add(t, desc.Label);
		if (!handle.IsValid)
		{
			t.Cleanup();
			delete t;
			return .Err;
		}
		SetDebugName((ID3D12Object*)t.Handle, desc.Label);
		// The description's size: the driver may pad (GetResourceAllocationInfo would say).
		mCounters.TextureMade(DeviceCounterBlock.EstimateTextureBytes(desc), DeviceCounterBlock.CountsAsRenderTarget(desc));
		return .Ok(handle);
	}

	/// Refused for a texture that is not live.
	public Result<TextureViewHandle> CreateTextureView(TextureHandle texture, TextureViewDesc desc)
	{
		let dxTex = mTables.Textures.Get(texture);
		if (dxTex == null)
		{
			GlobalLog(.Error, "DxDevice: the texture is not live");
			return .Err;
		}

		let v = new DxTextureView();
		if (v.Initialize(mDevice, dxTex, texture, desc, mSrvHeap, mRtvHeap, mDsvHeap) case .Err)
		{
			v.Cleanup();
			delete v;
			return .Err;
		}
		let handle = mTables.Views.Add(v, desc.Label);
		if (!handle.IsValid)
		{
			v.Cleanup();
			delete v;
			return .Err;
		}
		return .Ok(handle);
	}

	public Result<SamplerHandle> CreateSampler(SamplerDesc desc)
	{
		let s = new DxSampler();
		if (s.Initialize(mDevice, desc, mSamplerHeap) case .Err)
		{
			delete s;
			return .Err;
		}
		let handle = mTables.Samplers.Add(s, desc.Label);
		if (!handle.IsValid)
		{
			s.Cleanup();
			delete s;
			return .Err;
		}
		return .Ok(handle);
	}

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
		let m = new DxShaderModule();
		if (m.Initialize(desc) case .Err)
		{
			delete m;
			return .Err;
		}
		return mTables.ShaderModules.AddOrFree(m, desc.Label);
	}

	public Result<BindGroupLayoutHandle> CreateBindGroupLayout(BindGroupLayoutDesc desc)
	{
		let l = new DxBindGroupLayout();
		if (l.Initialize(desc) case .Err)
		{
			delete l;
			return .Err;
		}
		return mTables.BindGroupLayouts.AddOrFree(l, desc.Label);
	}

	public Result<BindGroupHandle> CreateBindGroup(BindGroupDesc desc)
	{
		let g = new DxBindGroup();
		g.Tables = mTables;
		if (g.Initialize(mDevice, desc, mCpuSrvHeap, mCpuSamplerHeap, mGpuSamplerHeap, mSamplerTables) case .Err)
		{
			delete g;
			return .Err;
		}
		return mTables.BindGroups.AddOrFree(g, desc.Label);
	}

	public Result<PipelineLayoutHandle> CreatePipelineLayout(PipelineLayoutDesc desc)
	{
		let l = new DxPipelineLayout();
		l.Tables = mTables;
		if (l.Initialize(mDevice, desc) case .Err)
		{
			GlobalLog(.Error, "DxDevice: CreatePipelineLayout failed");
			delete l;
			return .Err;
		}
		SetDebugName((ID3D12Object*)l.Handle, desc.Label);
		return mTables.PipelineLayouts.AddOrFree(l, desc.Label);
	}

	public Result<PipelineCacheHandle> CreatePipelineCache(PipelineCacheDesc desc)
	{
		let c = new DxPipelineCache();
		if (c.Initialize(mDevice, desc) case .Err)
		{
			delete c;
			return .Err;
		}
		if (c.Handle != null)
			SetDebugName((ID3D12Object*)c.Handle, desc.Label);
		return mTables.PipelineCaches.AddOrFree(c, desc.Label);
	}

	public Result<RenderPipelineHandle> CreateRenderPipeline(RenderPipelineDesc desc)
	{
		let p = new DxRenderPipeline();
		p.Tables = mTables;
		if (p.Initialize(mDevice, desc) case .Err)
		{
			delete p;
			return .Err;
		}
		SetDebugName((ID3D12Object*)p.Handle, desc.Label);
		return mTables.RenderPipelines.AddOrFree(p, desc.Label);
	}

	public Result<ComputePipelineHandle> CreateComputePipeline(ComputePipelineDesc desc)
	{
		let p = new DxComputePipeline();
		p.Tables = mTables;
		if (p.Initialize(mDevice, desc) case .Err)
		{
			delete p;
			return .Err;
		}
		SetDebugName((ID3D12Object*)p.Handle, desc.Label);
		return mTables.ComputePipelines.AddOrFree(p, desc.Label);
	}

	public Result<IFence> CreateFence(uint64 initialValue)
	{
		let f = new DxFence();
		if (f.Initialize(mDevice, initialValue) case .Err)
		{
			delete f;
			return .Err;
		}
		return .Ok(f);
	}

	public Result<QuerySetHandle> CreateQuerySet(QuerySetDesc desc)
	{
		let q = new DxQuerySet();
		if (q.Initialize(mDevice, desc) case .Err)
		{
			delete q;
			return .Err;
		}
		SetDebugName((ID3D12Object*)q.Handle, desc.Label);
		return mTables.QuerySets.AddOrFree(q, desc.Label);
	}

	// ---- mesh shaders, refused outright when the device has none ----

	public Result<MeshPipelineHandle> CreateMeshPipeline(MeshPipelineDesc desc)
	{
		if (!mMeshEnabled)
			return .Err;

		let p = new DxMeshPipeline();
		p.Tables = mTables;
		if (p.Initialize(mDevice, desc) case .Err)
		{
			delete p;
			return .Err;
		}
		SetDebugName((ID3D12Object*)p.Handle, desc.Label);
		return mTables.MeshPipelines.AddOrFree(p, desc.Label);
	}

	public void DestroyMeshPipeline(ref MeshPipelineHandle pipeline)
	{
		if (mTables.MeshPipelines.Retire(ref pipeline))
			CollectRetired();
	}

	// ---- ray tracing, likewise ----

	public Result<AccelStructHandle> CreateAccelStruct(AccelStructDesc desc)
	{
		if (!mRtEnabled)
			return .Err;

		let a = new DxAccelStruct();
		if (a.Initialize(mDevice, desc) case .Err)
		{
			delete a;
			return .Err;
		}
		return mTables.AccelStructs.AddOrFree(a, desc.Label);
	}

	public void DestroyAccelStruct(ref AccelStructHandle accelStruct)
	{
		if (mTables.AccelStructs.Retire(ref accelStruct))
			CollectRetired();
	}

	public Result<RayTracingPipelineHandle> CreateRayTracingPipeline(RayTracingPipelineDesc desc)
	{
		if (!mRtEnabled)
			return .Err;

		let p = new DxRayTracingPipeline();
		p.Tables = mTables;
		if (p.Initialize(mDevice, desc) case .Err)
		{
			delete p;
			return .Err;
		}
		return mTables.RayTracingPipelines.AddOrFree(p, desc.Label);
	}

	public void DestroyRayTracingPipeline(ref RayTracingPipelineHandle pipeline)
	{
		if (mTables.RayTracingPipelines.Retire(ref pipeline))
			CollectRetired();
	}

	/// The shader identifiers for a run of groups, packed back to back into outData.
	public Result<void> GetShaderGroupHandles(RayTracingPipelineHandle pipeline, uint32 firstGroup,
		uint32 groupCount, Span<uint8> outData)
	{
		let dxPipeline = DxTables.LookUp(mTables, pipeline);
		if (dxPipeline == null)
			return .Err;

		const uint32 cHandleSize = 32; // D3D12_SHADER_IDENTIFIER_SIZE_IN_BYTES
		if ((uint32)outData.Length < groupCount * cHandleSize)
		{
			GlobalLog(.Error, "DxDevice: the output buffer is too small for the group handles");
			return .Err;
		}

		let exportNames = dxPipeline.GroupExportNames;
		for (uint32 i = 0; i < groupCount; i++)
		{
			let groupIdx = (int)(firstGroup + i);
			if (groupIdx >= exportNames.Length)
			{
				GlobalLog(.Error, "DxDevice: the shader group index is out of range");
				return .Err;
			}

			let identifier = dxPipeline.GetShaderIdentifier(exportNames[groupIdx]);
			if (identifier == null)
			{
				GlobalLog(.Error, "DxDevice: GetShaderIdentifier answered null");
				return .Err;
			}

			Internal.MemCpy(&outData[(int)(i * cHandleSize)], identifier, cHandleSize);
		}

		return .Ok;
	}

	// ==================================================================
	// Resource destruction. Cleanup gives up the native handles, then the object goes.
	// ==================================================================

	/// Stale at once; freed when no recording begun before it is open and the submissions that
	/// could use it have completed.
	public void DestroyBuffer(ref BufferHandle buffer)
	{
		if (mTables.Buffers.Retire(ref buffer))
			CollectRetired();
	}

	/// As DestroyBuffer: stale at once, freed when the GPU is done with it.
	public void DestroyTexture(ref TextureHandle texture)
	{
		if (mTables.Textures.Retire(ref texture))
			CollectRetired();
	}

	public void DestroyTextureView(ref TextureViewHandle view)
	{
		if (mTables.Views.Retire(ref view))
			CollectRetired();
	}

	public void DestroySampler(ref SamplerHandle sampler)
	{
		if (mTables.Samplers.Retire(ref sampler))
			CollectRetired();
	}

	public void DestroyShaderModule(ref ShaderModuleHandle module)
	{
		if (mTables.ShaderModules.Retire(ref module))
			CollectRetired();
	}

	public void DestroyBindGroupLayout(ref BindGroupLayoutHandle layout)
	{
		if (mTables.BindGroupLayouts.Retire(ref layout))
			CollectRetired();
	}

	public void DestroyBindGroup(ref BindGroupHandle group)
	{
		if (mTables.BindGroups.Retire(ref group))
			CollectRetired();
	}

	public void DestroyPipelineLayout(ref PipelineLayoutHandle layout)
	{
		if (mTables.PipelineLayouts.Retire(ref layout))
			CollectRetired();
	}

	public void DestroyPipelineCache(ref PipelineCacheHandle cache)
	{
		if (mTables.PipelineCaches.Retire(ref cache))
			CollectRetired();
	}

	public void DestroyRenderPipeline(ref RenderPipelineHandle pipeline)
	{
		if (mTables.RenderPipelines.Retire(ref pipeline))
			CollectRetired();
	}

	public void DestroyComputePipeline(ref ComputePipelineHandle pipeline)
	{
		if (mTables.ComputePipelines.Retire(ref pipeline))
			CollectRetired();
	}

	public void DestroyFence(ref IFence fence)
	{
		if (let r = fence as DxFence) { r.Cleanup(); delete r; }
		fence = null;
	}

	public void DestroyQuerySet(ref QuerySetHandle querySet)
	{
		if (mTables.QuerySets.Retire(ref querySet))
			CollectRetired();
	}

	public void DestroySurface(ref ISurface surface)
	{
		// The backend owns surfaces, so nothing is freed here.
		surface = null;
	}

	/// The blit pipeline: a fullscreen triangle generated from the vertex id, sampling one
	/// texture. D3D12 has no blit of its own, so Blit and GenerateMipmaps draw with this.
	///
	/// The HLSL is compiled at RUN TIME through D3DCompile rather than cooked, because it is
	/// three lines that never change and cooking it would put a backend's private shader into
	/// the asset pipeline.
	private void CreateBlitPipeline()
	{
		let vsSource = """
			struct VSOutput {
				float4 Position : SV_Position;
				float2 UV : TEXCOORD0;
			};
			VSOutput main(uint vertexId : SV_VertexID) {
				VSOutput output;
				output.UV = float2((vertexId << 1) & 2, vertexId & 2);
				output.Position = float4(output.UV * float2(2, -2) + float2(-1, 1), 0, 1);
				return output;
			}
			""";

		let psSource = """
			Texture2D srcTexture : register(t0);
			SamplerState srcSampler : register(s0);
			float4 main(float4 pos : SV_Position, float2 uv : TEXCOORD0) : SV_Target {
				return srcTexture.Sample(srcSampler, uv);
			}
			""";

		ID3DBlob* errorBlob = null;
		defer { if (errorBlob != null) errorBlob.Release(); }

		var hr = D3DCompile(vsSource.Ptr, (uint)vsSource.Length, null, null, null,
			(uint8*)"main".CStr(), (uint8*)"vs_5_0".CStr(), 0, 0, &mBlitVsBlob, &errorBlob);
		if (FAILED(hr))
		{
			if (errorBlob != null)
			{
				GlobalLog(.Error, "DxDevice: the blit vertex shader did not compile: {0}",
					StringView((char8*)errorBlob.GetBufferPointer()));
			}
			return;
		}

		if (errorBlob != null) { errorBlob.Release(); errorBlob = null; }

		hr = D3DCompile(psSource.Ptr, (uint)psSource.Length, null, null, null,
			(uint8*)"main".CStr(), (uint8*)"ps_5_0".CStr(), 0, 0, &mBlitPsBlob, &errorBlob);
		if (FAILED(hr))
		{
			if (errorBlob != null)
			{
				GlobalLog(.Error, "DxDevice: the blit pixel shader did not compile: {0}",
					StringView((char8*)errorBlob.GetBufferPointer()));
			}
			mBlitVsBlob.Release();
			mBlitVsBlob = null;
			return;
		}

		if (errorBlob != null) { errorBlob.Release(); errorBlob = null; }

		// One SRV table at t0, and a STATIC linear clamp sampler at s0: a static sampler costs
		// no descriptor and no heap slot, which suits a pipeline that binds one texture.
		D3D12_DESCRIPTOR_RANGE srvRange = .();
		srvRange.RangeType = .D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
		srvRange.NumDescriptors = 1;
		srvRange.BaseShaderRegister = 0;
		srvRange.RegisterSpace = 0;
		srvRange.OffsetInDescriptorsFromTableStart = 0;

		D3D12_ROOT_PARAMETER rootParam = .();
		rootParam.ParameterType = .D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
		rootParam.ShaderVisibility = .D3D12_SHADER_VISIBILITY_PIXEL;
		rootParam.DescriptorTable.NumDescriptorRanges = 1;
		rootParam.DescriptorTable.pDescriptorRanges = &srvRange;

		D3D12_STATIC_SAMPLER_DESC staticSampler = .();
		staticSampler.Filter = .D3D12_FILTER_MIN_MAG_MIP_LINEAR;
		staticSampler.AddressU = .D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		staticSampler.AddressV = .D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		staticSampler.AddressW = .D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		staticSampler.MaxAnisotropy = 1;
		staticSampler.ComparisonFunc = .D3D12_COMPARISON_FUNC_NEVER;
		staticSampler.MinLOD = 0;
		staticSampler.MaxLOD = float.MaxValue;
		staticSampler.ShaderVisibility = .D3D12_SHADER_VISIBILITY_PIXEL;

		D3D12_ROOT_SIGNATURE_DESC rsDesc = .();
		rsDesc.NumParameters = 1;
		rsDesc.pParameters = &rootParam;
		rsDesc.NumStaticSamplers = 1;
		rsDesc.pStaticSamplers = &staticSampler;

		ID3DBlob* signatureBlob = null;
		defer { if (signatureBlob != null) signatureBlob.Release(); }

		hr = D3D12SerializeRootSignature(&rsDesc, .D3D_ROOT_SIGNATURE_VERSION_1, &signatureBlob,
			&errorBlob);
		if (FAILED(hr))
		{
			if (errorBlob != null)
			{
				GlobalLog(.Error, "DxDevice: the blit root signature did not serialise: {0}",
					StringView((char8*)errorBlob.GetBufferPointer()));
			}
			return;
		}

		mDevice.CreateRootSignature(0, signatureBlob.GetBufferPointer(),
			signatureBlob.GetBufferSize(), ID3D12RootSignature.IID, (void**)&mBlitRootSignature);
	}

	/// The blit pipeline state for one render target format, made on first use.
	///
	/// A pipeline state bakes its target format, so there is one per format rather than one
	/// overall. LOCKED, because render bundles record on job system workers and two could ask
	/// for the same format at once.
	public ID3D12PipelineState* GetOrCreateBlitPSO(DXGI_FORMAT format)
	{
		if (mBlitRootSignature == null)
			return null;

		using (mBlitMonitor.Enter())
		{
			if (mBlitPsoCache.TryGetValue(format, let existing))
				return existing;

			D3D12_GRAPHICS_PIPELINE_STATE_DESC psd = .();
			psd.pRootSignature = mBlitRootSignature;
			psd.VS.pShaderBytecode = mBlitVsBlob.GetBufferPointer();
			psd.VS.BytecodeLength = mBlitVsBlob.GetBufferSize();
			psd.PS.pShaderBytecode = mBlitPsBlob.GetBufferPointer();
			psd.PS.BytecodeLength = mBlitPsBlob.GetBufferSize();
			psd.InputLayout.pInputElementDescs = null;
			psd.InputLayout.NumElements = 0;
			psd.PrimitiveTopologyType = .D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
			psd.RasterizerState.FillMode = .D3D12_FILL_MODE_SOLID;
			psd.RasterizerState.CullMode = .D3D12_CULL_MODE_NONE;
			psd.RasterizerState.DepthClipEnable = FALSE;
			psd.BlendState.RenderTarget[0].BlendEnable = FALSE;
			psd.BlendState.RenderTarget[0].RenderTargetWriteMask = 0x0F;
			psd.DepthStencilState.DepthEnable = FALSE;
			psd.DepthStencilState.StencilEnable = FALSE;
			psd.DSVFormat = .DXGI_FORMAT_UNKNOWN;
			psd.NumRenderTargets = 1;
			psd.RTVFormats[0] = format;
			psd.SampleDesc.Count = 1;
			psd.SampleMask = uint32.MaxValue;

			ID3D12PipelineState* newPso = null;
			if (SUCCEEDED(mDevice.CreateGraphicsPipelineState(&psd, ID3D12PipelineState.IID,
				(void**)&newPso)))
			{
				mBlitPsoCache[format] = newPso;
				return newPso;
			}

			return null;
		}
	}

	/// The indirect argument layouts, cached once because a command signature is immutable
	/// and every indirect draw needs one. The strides are the D3D12 argument structs: four,
	/// five and three uint32 respectively.
	private void CreateIndirectCommandSignatures()
	{
		D3D12_INDIRECT_ARGUMENT_DESC argDesc = .();
		D3D12_COMMAND_SIGNATURE_DESC sigDesc = .();
		sigDesc.NumArgumentDescs = 1;
		sigDesc.pArgumentDescs = &argDesc;
		sigDesc.NodeMask = 0;

		argDesc.Type = .D3D12_INDIRECT_ARGUMENT_TYPE_DRAW;
		sigDesc.ByteStride = 16;
		mDevice.CreateCommandSignature(&sigDesc, null, ID3D12CommandSignature.IID,
			(void**)&mDrawSignature);

		argDesc.Type = .D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED;
		sigDesc.ByteStride = 20;
		mDevice.CreateCommandSignature(&sigDesc, null, ID3D12CommandSignature.IID,
			(void**)&mDrawIndexedSignature);

		argDesc.Type = .D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH;
		sigDesc.ByteStride = 12;
		mDevice.CreateCommandSignature(&sigDesc, null, ID3D12CommandSignature.IID,
			(void**)&mDispatchSignature);
	}

	/// What this device can do beyond the base feature level. The mesh signature is made here
	/// rather than beside the others because it cannot exist without mesh support.
	private void DetectExtensionSupport()
	{
		D3D12_FEATURE_DATA_D3D12_OPTIONS7 options7 = .();
		if (SUCCEEDED(mDevice.CheckFeatureSupport(.D3D12_FEATURE_D3D12_OPTIONS7, &options7,
			(uint32)sizeof(D3D12_FEATURE_DATA_D3D12_OPTIONS7))) &&
			(options7.MeshShaderTier != .D3D12_MESH_SHADER_TIER_NOT_SUPPORTED))
		{
			mMeshEnabled = true;

			D3D12_INDIRECT_ARGUMENT_DESC argDesc = .();
			argDesc.Type = .D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH_MESH;

			D3D12_COMMAND_SIGNATURE_DESC sigDesc = .();
			sigDesc.ByteStride = 12; // D3D12_DISPATCH_MESH_ARGUMENTS: three uint32
			sigDesc.NumArgumentDescs = 1;
			sigDesc.pArgumentDescs = &argDesc;
			sigDesc.NodeMask = 0;

			mDevice.CreateCommandSignature(&sigDesc, null, ID3D12CommandSignature.IID,
				(void**)&mDispatchMeshSignature);
		}

		D3D12_FEATURE_DATA_D3D12_OPTIONS5 options5 = .();
		if (SUCCEEDED(mDevice.CheckFeatureSupport(.D3D12_FEATURE_D3D12_OPTIONS5, &options5,
			(uint32)sizeof(D3D12_FEATURE_DATA_D3D12_OPTIONS5))) &&
			(options5.RaytracingTier != .D3D12_RAYTRACING_TIER_NOT_SUPPORTED))
		{
			mRtEnabled = true;
		}
	}

	/// D3D12 has no device wide sample count mask: the only query is per format, where zero
	/// quality levels means unsupported. The engine's MSAA scene pass binds a whole MRT set at
	/// ONE count, so a count counts as supported only when EVERY attachment format the pass
	/// uses supports it, which is the same colour-and-depth-agree rule the Vulkan device
	/// applies to its two bitmasks.
	private bool SampleCountSupported(uint32 count)
	{
		if (count <= 1)
			return true;
		if ((count != 2) && (count != 4)) // the engine ceiling is 4x, and only powers of two
			return false;

		// The formats the pipeline allocates at the pass sample count: depth, the HDR colour
		// target, and the G-buffer aux targets.
		DXGI_FORMAT[6] passFormats = .(
			.DXGI_FORMAT_D32_FLOAT,          // the default depth format
			.DXGI_FORMAT_R16G16B16A16_FLOAT, // HDR colour
			.DXGI_FORMAT_R16G16_FLOAT,       // G-buffer normal and velocity
			.DXGI_FORMAT_R8G8_UNORM,         // G-buffer material
			.DXGI_FORMAT_R8G8B8A8_UNORM,     // G-buffer albedo
			.DXGI_FORMAT_B8G8R8A8_UNORM);    // the default colour format, non HDR path

		for (let fmt in passFormats)
		{
			D3D12_FEATURE_DATA_MULTISAMPLE_QUALITY_LEVELS q = .();
			q.Format = fmt;
			q.SampleCount = count;
			q.Flags = .D3D12_MULTISAMPLE_QUALITY_LEVELS_FLAG_NONE;

			if (FAILED(mDevice.CheckFeatureSupport(.D3D12_FEATURE_MULTISAMPLE_QUALITY_LEVELS, &q,
				(uint32)sizeof(D3D12_FEATURE_DATA_MULTISAMPLE_QUALITY_LEVELS))) ||
				(q.NumQualityLevels == 0))
			{
				return false;
			}
		}

		return true;
	}

	public uint32 MaxColorDepthSampleCount
	{
		get
		{
			if (SampleCountSupported(4))
				return 4; // the engine ceiling; 8x is out of scope
			if (SampleCountSupported(2))
				return 2;
			return 1;
		}
	}

	public bool SupportsSampleCount(uint32 count) => SampleCountSupported(count);

	/// Asked of the driver per format rather than answered with one broad capability set.
	///
	/// Claiming the same set for everything is not merely imprecise: it reports support for
	/// formats D3D12 cannot represent at all. ASTC is the concrete case, having no DXGI
	/// spelling, so a caller told "supported" would upload and sample garbage where Vulkan and
	/// WebGPU correctly skip.
	public FormatSupport GetFormatSupport(TextureFormat format)
	{
		let dxgi = DxConversions.ToDxgiFormat(format);
		if (dxgi == .DXGI_FORMAT_UNKNOWN)
			return .Unsupported; // no DXGI spelling at all: ASTC, ETC and so on

		D3D12_FEATURE_DATA_FORMAT_SUPPORT fs = .();
		fs.Format = dxgi;
		if (FAILED(mDevice.CheckFeatureSupport(.D3D12_FEATURE_FORMAT_SUPPORT, &fs,
			(uint32)sizeof(D3D12_FEATURE_DATA_FORMAT_SUPPORT))))
			return .Unsupported;

		FormatSupport support = .Unsupported;
		let s1 = fs.Support1;

		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_TEXTURE2D))
			support |= .Texture;
		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_RENDER_TARGET))
			support |= .ColorAttachment;
		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_DEPTH_STENCIL))
			support |= .DepthStencil;
		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_BUFFER))
			support |= .Buffer;
		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_IA_VERTEX_BUFFER))
			support |= .VertexBuffer;
		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_BLENDABLE))
			support |= .BlendableColor;
		// SHADER_SAMPLE is "can be sampled with a filtering sampler"; a point only format
		// exposes SHADER_LOAD without it.
		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE))
			support |= .LinearFilter;
		if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_TYPED_UNORDERED_ACCESS_VIEW))
		{
			support |= .StorageTexture;
			if (s1.HasFlag(.D3D12_FORMAT_SUPPORT1_BUFFER))
				support |= .StorageBuffer;
		}

		return support;
	}

	public Result<ICommandPool> CreateCommandPool(QueueType queueType)
	{
		let pool = new DxCommandPool();
		if (pool.Initialize(this, mDevice, queueType) case .Err)
		{
			delete pool;
			return .Err;
		}
		return .Ok(pool);
	}

	public void DestroyCommandPool(ref ICommandPool pool)
	{
		if (let p = pool as DxCommandPool) { p.Cleanup(); delete p; }
		pool = null;
	}

	public Result<ISwapChain> CreateSwapChain(ISurface surface, SwapChainDesc desc)
	{
		let dxSurface = surface as DxSurface;
		if (dxSurface == null)
		{
			GlobalLog(.Error, "DxDevice: the surface is not a DxSurface");
			return .Err;
		}

		// A swap chain is created AGAINST a queue, which is what it presents on, so there has
		// to be one.
		if (mGraphicsQueues.IsEmpty)
			return .Err;

		let sc = new DxSwapChain();
		sc.Tables = mTables;
		if (sc.Initialize(mDevice, mAdapter.Factory, mGraphicsQueues[0].Handle, dxSurface, desc,
			mSrvHeap, mRtvHeap, mDsvHeap) case .Err)
		{
			delete sc;
			return .Err;
		}

		return .Ok(sc);
	}

	public void DestroySwapChain(ref ISwapChain swapChain)
	{
		if (let r = swapChain as DxSwapChain) { r.Cleanup(); delete r; }
		swapChain = null;
	}
}

#endif // BF_PLATFORM_WINDOWS
