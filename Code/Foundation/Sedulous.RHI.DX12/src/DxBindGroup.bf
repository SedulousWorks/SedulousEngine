#if BF_PLATFORM_WINDOWS
using System;
using System.Collections;
using System.Threading;
using Sedulous.RHI;
using Win32.Graphics.Direct3D12;
using Win32.Graphics.Dxgi.Common;

namespace Sedulous.RHI.DX12;

/// Shader visible sampler tables shared by the bind groups whose samplers are the same, in the
/// same order.
///
/// The shader visible sampler heap holds 2048 descriptors (a D3D12 limit) and every bind group took
/// a table of its own, so the 2049th group with a sampler failed however few distinct samplers there
/// were. Keyed by the samplers' descriptions (an address is reused once a sampler is gone; a
/// description determines the descriptor), counted, and freed with the last group holding it.
class DxSamplerTables
{
	private class Table
	{
		public List<D3D12_SAMPLER_DESC> Descs = new .() ~ delete _;
		public int32 Offset = -1;
		public uint32 Refs = 0;
	}

	private ID3D12Device* mDevice = null; // NOT owned
	private DxGpuDescriptorHeap mHeap = null; // NOT owned, the device's
	private List<Table> mTables = new .() ~ DeleteContainerAndItems!(_);
	/// Bind groups are made and destroyed on whichever thread records (the heap under the tables
	/// locks for the same reason), so the table list is guarded as the heap is.
	private Monitor mMonitor = new .() ~ delete _;

	public int TableCount
	{
		get
		{
			using (mMonitor.Enter())
				return mTables.Count;
		}
	}

	/// The sampler descriptions of the table at `offset`, into `outDescs` (none when there is none).
	public void DescsOf(int32 offset, List<D3D12_SAMPLER_DESC> outDescs)
	{
		using (mMonitor.Enter())
		{
			for (let table in mTables)
			{
				if (table.Offset == offset)
				{
					outDescs.AddRange(table.Descs);
					return;
				}
			}
		}
	}

	public void Initialize(ID3D12Device* device, DxGpuDescriptorHeap gpuSamplerHeap)
	{
		mDevice = device;
		mHeap = gpuSamplerHeap;
	}

	/// The offset of a table holding `sources` (described by `descs`), made or shared; -1 when the
	/// heap has no room. Slots with no source (an array's unwritten tail) are left as they are.
	public int32 Acquire(Span<D3D12_SAMPLER_DESC> descs, Span<D3D12_CPU_DESCRIPTOR_HANDLE> sources)
	{
		using (mMonitor.Enter())
		{
			for (let table in mTables)
			{
				if ((table.Descs.Count == descs.Length)
					&& (Internal.MemCmp(table.Descs.Ptr, descs.Ptr, descs.Length * sizeof(D3D12_SAMPLER_DESC)) == 0))
				{
					table.Refs++;
					return table.Offset;
				}
			}
			if (mHeap == null)
				return -1;
			let offset = mHeap.Allocate((uint32)descs.Length);
			if (offset < 0)
				return -1;
			for (int i < sources.Length)
			{
				if (sources[i].ptr != 0)
					mDevice.CopyDescriptorsSimple(1, mHeap.GetCpuHandle((uint32)offset + (uint32)i), sources[i],
						.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER);
			}
			let table = new Table();
			table.Descs.AddRange(descs);
			table.Offset = offset;
			table.Refs = 1;
			mTables.Add(table);
			return offset;
		}
	}

	public void Release(int32 offset)
	{
		using (mMonitor.Enter())
		{
			for (int i < mTables.Count)
			{
				let table = mTables[i];
				if (table.Offset != offset)
					continue;
				if (--table.Refs == 0)
				{
					mHeap.Free((uint32)offset, (uint32)table.Descs.Count);
					mTables.RemoveAtFast(i);
					delete table;
				}
				return;
			}
		}
	}
}

/// One bind group: descriptors written into the slots its layout reserved.
///
/// A bind group is IMMUTABLE except through UpdateBindless, so its descriptors are written
/// once here and the table is bound by offset thereafter.
///
/// Samplers are treated differently from everything else. CBV/SRV/UAV descriptors live in a
/// CPU heap and are copied into the shader visible one per draw, but the shader visible
/// SAMPLER heap has a hard cap of 2048 and cannot take per draw staging, so a group's sampler
/// table is BAKED into it once at creation and bound directly. A group whose samplers are all given
/// shares its table with every group of the same ones (DxSamplerTables); one with bindless sampler
/// ranges, rewritten in place, keeps its own.
class DxBindGroup : IBindGroup
{
	/// The device's tables, BORROWED: a handle is looked up as its descriptor is written.
	public DxTables Tables;
	private ID3D12Device* mDevice = null; // NOT owned
	private DxBindGroupLayout mLayout = null; // NOT owned
	private DxGpuDescriptorHeap mCpuSrvHeap = null; // none owned, all the device's
	private DxGpuDescriptorHeap mCpuSamplerHeap = null;
	private DxGpuDescriptorHeap mGpuSamplerHeap = null;
	private DxSamplerTables mSamplerTables = null; // the device's
	/// The table is a shared one: released, not freed, and never written through this group.
	private bool mSharedSamplers = false;

	// Cached so Cleanup need not reach into the layout, which may be destroyed first.
	private uint32 mCachedCbvSrvUavCount = 0;
	private uint32 mCachedSamplerCount = 0;

	private int32 mCbvSrvUavOffset = -1;
	private int32 mSamplerOffset = -1;
	private int32 mGpuSamplerOffset = -1; // the baked table in the shader visible sampler heap
	private List<uint64> mDynAddrs = new .() ~ delete _;

	public IBindGroupLayout Layout => mLayout;
	/// The layout it was made against, by handle (the device's LayoutOf).
	public BindGroupLayoutHandle LayoutHandle;
	public int32 CbvSrvUavOffset => mCbvSrvUavOffset;
	public int32 SamplerOffset => mSamplerOffset;
	/// Offset of this group's baked sampler table in the shader visible sampler heap.
	public int32 GpuSamplerOffset => mGpuSamplerOffset;
	public Span<uint64> DynamicGpuAddresses => mDynAddrs;

	public Result<void> Initialize(ID3D12Device* device, BindGroupDesc d,
		DxGpuDescriptorHeap cpuSrvHeap, DxGpuDescriptorHeap cpuSamplerHeap,
		DxGpuDescriptorHeap gpuSamplerHeap, DxSamplerTables samplerTables)
	{
		mDevice = device;
		mSamplerTables = samplerTables;
		LayoutHandle = d.Layout;
		mLayout = DxTables.LookUp(Tables, d.Layout);
		mCpuSrvHeap = cpuSrvHeap;
		mCpuSamplerHeap = cpuSamplerHeap;
		mGpuSamplerHeap = gpuSamplerHeap;

		if (mLayout == null)
			return .Err;

		mCachedCbvSrvUavCount = mLayout.CbvSrvUavCount;
		mCachedSamplerCount = mLayout.SamplerCount;

		if (mCachedCbvSrvUavCount > 0)
		{
			mCbvSrvUavOffset = cpuSrvHeap.Allocate(mCachedCbvSrvUavCount);
			if (mCbvSrvUavOffset < 0)
				return .Err;
		}

		if (mCachedSamplerCount > 0)
		{
			// Only a group with its own table takes slots in the CPU sampler heap (as big as the
			// shader visible one): the copy written there is never read, and a group sharing a
			// table taking them failed there at the 2049th group of one sampler.
			if (!AcquireSharedSamplers(d))
			{
				mSamplerOffset = cpuSamplerHeap.Allocate(mCachedSamplerCount);
				if (mSamplerOffset < 0)
					return .Err;

				mGpuSamplerOffset = gpuSamplerHeap.Allocate(mCachedSamplerCount);
				if (mGpuSamplerOffset < 0)
					return .Err;
			}
		}

		WriteDescriptors(d);
		return .Ok;
	}

	public void UpdateBindless(Span<BindlessUpdateEntry> entries)
	{
		let ranges = mLayout.Ranges;
		for (let e in entries)
		{
			if (e.LayoutIndex >= (uint32)ranges.Length)
				continue;

			let r = ranges[(int)e.LayoutIndex];

			BindGroupEntry bgEntry = .();
			bgEntry.Buffer = e.Buffer;
			bgEntry.BufferOffset = e.BufferOffset;
			bgEntry.BufferSize = e.BufferSize;
			bgEntry.TextureView = e.TextureView;
			bgEntry.Sampler = e.Sampler;

			if (r.IsSampler)
			{
				// A shared table is every group's with these samplers: rewritten in place it would
				// change them all (and WriteSampler skips it, so the update was lost). The group takes
				// a private table first.
				if (mSharedSamplers && !MakeSamplersPrivate())
					continue;
				WriteSampler(bgEntry, r, e.ArrayIndex);
			}
			else
				WriteCbvSrvUav(bgEntry, r, e.ArrayIndex);
		}
	}

	public void Cleanup()
	{
		if ((mCbvSrvUavOffset >= 0) && (mCachedCbvSrvUavCount > 0))
			mCpuSrvHeap.Free((uint32)mCbvSrvUavOffset, mCachedCbvSrvUavCount);
		if ((mSamplerOffset >= 0) && (mCachedSamplerCount > 0))
			mCpuSamplerHeap.Free((uint32)mSamplerOffset, mCachedSamplerCount);
		if ((mGpuSamplerOffset >= 0) && (mCachedSamplerCount > 0))
		{
			if (mSharedSamplers)
				mSamplerTables.Release(mGpuSamplerOffset);
			else
				mGpuSamplerHeap.Free((uint32)mGpuSamplerOffset, mCachedSamplerCount);
		}

		mSharedSamplers = false;
		mCbvSrvUavOffset = -1;
		mSamplerOffset = -1;
		mGpuSamplerOffset = -1;
	}

	/// Moves the group off its shared sampler table onto a table of its own, made from the shared
	/// one's descriptions (a shader visible heap is no copy source). False, and the group as it was,
	/// when the heaps have no room.
	private bool MakeSamplersPrivate()
	{
		let descs = scope List<D3D12_SAMPLER_DESC>();
		mSamplerTables.DescsOf(mGpuSamplerOffset, descs);
		let cpu = mCpuSamplerHeap.Allocate(mCachedSamplerCount);
		let gpu = (cpu >= 0) ? mGpuSamplerHeap.Allocate(mCachedSamplerCount) : -1;
		if (gpu < 0)
		{
			if (cpu >= 0)
				mCpuSamplerHeap.Free((uint32)cpu, mCachedSamplerCount);
			return false;
		}
		for (int i < Math.Min(descs.Count, (int)mCachedSamplerCount))
		{
			var desc = descs[i];
			if ((int32)desc.AddressU == 0)
				continue; // a slot the shared table left unwritten
			mDevice.CreateSampler(&desc, mCpuSamplerHeap.GetCpuHandle((uint32)cpu + (uint32)i));
			mDevice.CreateSampler(&desc, mGpuSamplerHeap.GetCpuHandle((uint32)gpu + (uint32)i));
		}
		mSamplerTables.Release(mGpuSamplerOffset);
		mSharedSamplers = false;
		mSamplerOffset = cpu;
		mGpuSamplerOffset = gpu;
		return true;
	}

	/// Takes a shared table for the group's samplers when every sampler range is a plain one and
	/// given; false leaves the group to make its own.
	private bool AcquireSharedSamplers(BindGroupDesc d)
	{
		if (mSamplerTables == null)
			return false;
		let descs = scope List<D3D12_SAMPLER_DESC>();
		descs.Resize((int)mCachedSamplerCount); // zeroed
		let sources = scope List<D3D12_CPU_DESCRIPTOR_HANDLE>();
		sources.Resize((int)mCachedSamplerCount); // zero handles
		int entryIdx = 0; // walked as WriteDescriptors walks them
		for (let r in mLayout.Ranges)
		{
			if (r.Type == .BindlessSamplers)
				return false; // rewritten in place by UpdateBindless: its own
			if ((r.Type == .BindlessTextures) || (r.Type == .BindlessStorageBuffers)
				|| (r.Type == .BindlessStorageTextures))
				continue;
			if (entryIdx >= d.Entries.Length)
				break;
			let e = d.Entries[entryIdx++];
			if (!r.IsSampler || r.HasDynamicOffset)
				continue;
			let sampler = DxTables.LookUp(Tables, e.Sampler);
			if ((sampler == null) || (r.HeapOffset >= mCachedSamplerCount))
				return false;
			descs[(int)r.HeapOffset] = sampler.D3DDesc;
			sources[(int)r.HeapOffset] = sampler.Handle;
		}
		let offset = mSamplerTables.Acquire(descs, sources);
		if (offset < 0)
			return false;
		mGpuSamplerOffset = offset;
		mSharedSamplers = true;
		return true;
	}

	private void WriteDescriptors(BindGroupDesc d)
	{
		let ranges = mLayout.Ranges;
		int entryIdx = 0;

		for (let r in ranges)
		{
			// A bindless range has no entry of its own; it is filled through UpdateBindless.
			switch (r.Type)
			{
			case .BindlessTextures, .BindlessSamplers, .BindlessStorageBuffers,
				.BindlessStorageTextures:
				continue;
			default:
			}

			if (entryIdx >= d.Entries.Length)
				break;

			let e = d.Entries[entryIdx++];

			if (r.HasDynamicOffset)
			{
				// Bound as a root descriptor, so what is recorded is the ADDRESS rather than
				// a descriptor written into a table.
				if (let buf = DxTables.LookUp(Tables, e.Buffer))
					mDynAddrs.Add(buf.GpuAddress + e.BufferOffset);
				else
					mDynAddrs.Add(0);
				continue;
			}

			if (r.IsSampler)
				WriteSampler(e, r);
			else
				WriteCbvSrvUav(e, r);
		}
	}

	private void WriteCbvSrvUav(BindGroupEntry e, DxBindingRangeInfo r, uint32 arrayIdx = 0)
	{
		let off = (uint32)mCbvSrvUavOffset + r.HeapOffset + arrayIdx;
		let dest = mCpuSrvHeap.GetCpuHandle(off);

		switch (r.Type)
		{
		case .UniformBuffer:
			if (let buf = DxTables.LookUp(Tables, e.Buffer))
			{
				D3D12_CONSTANT_BUFFER_VIEW_DESC cbv = .();
				cbv.BufferLocation = buf.GpuAddress + e.BufferOffset;
				let sz = (e.BufferSize > 0) ? e.BufferSize : buf.Desc.Size;
				cbv.SizeInBytes = (uint32)((sz + 255) & ~(uint64)255);
				mDevice.CreateConstantBufferView(&cbv, dest);
			}

		case .StorageBufferReadOnly:
			if (let buf = DxTables.LookUp(Tables, e.Buffer))
			{
				let sz = (e.BufferSize > 0) ? e.BufferSize : buf.Desc.Size;

				D3D12_SHADER_RESOURCE_VIEW_DESC srv = .();
				srv.ViewDimension = .D3D12_SRV_DIMENSION_BUFFER;
				srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;

				// A stride makes it STRUCTURED; without one it is a raw byte address buffer,
				// which is what an unsized storage buffer becomes.
				if (r.StorageBufferStride > 0)
				{
					srv.Format = .DXGI_FORMAT_UNKNOWN;
					srv.Buffer.FirstElement = e.BufferOffset / r.StorageBufferStride;
					srv.Buffer.NumElements = (uint32)(sz / r.StorageBufferStride);
					srv.Buffer.StructureByteStride = r.StorageBufferStride;
				}
				else
				{
					srv.Format = .DXGI_FORMAT_R32_TYPELESS;
					srv.Buffer.FirstElement = e.BufferOffset / 4;
					srv.Buffer.NumElements = (uint32)(sz / 4);
					srv.Buffer.Flags = .D3D12_BUFFER_SRV_FLAG_RAW;
				}

				mDevice.CreateShaderResourceView(buf.Handle, &srv, dest);
			}

		case .StorageBufferReadWrite:
			if (let buf = DxTables.LookUp(Tables, e.Buffer))
			{
				let sz = (e.BufferSize > 0) ? e.BufferSize : buf.Desc.Size;

				D3D12_UNORDERED_ACCESS_VIEW_DESC uav = .();
				uav.ViewDimension = .D3D12_UAV_DIMENSION_BUFFER;

				if (r.StorageBufferStride > 0)
				{
					uav.Format = .DXGI_FORMAT_UNKNOWN;
					uav.Buffer.FirstElement = e.BufferOffset / r.StorageBufferStride;
					uav.Buffer.NumElements = (uint32)(sz / r.StorageBufferStride);
					uav.Buffer.StructureByteStride = r.StorageBufferStride;
				}
				else
				{
					uav.Format = .DXGI_FORMAT_R32_TYPELESS;
					uav.Buffer.FirstElement = e.BufferOffset / 4;
					uav.Buffer.NumElements = (uint32)(sz / 4);
					uav.Buffer.Flags = .D3D12_BUFFER_UAV_FLAG_RAW;
				}

				mDevice.CreateUnorderedAccessView(buf.Handle, null, &uav, dest);
			}

		case .SampledTexture, .BindlessTextures:
			// A view whose descriptor heap had no room has a zero handle: no copy source (copying from
			// it is invalid and can remove the device), so the slot is left.
			if ((let v = DxTables.LookUp(Tables, e.TextureView)) && (v.GetSrv().ptr != 0))
			{
				mDevice.CopyDescriptorsSimple(1, dest, v.GetSrv(),
					.D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
			}

		case .StorageTextureReadOnly, .StorageTextureReadWrite, .BindlessStorageTextures:
			if ((let v = DxTables.LookUp(Tables, e.TextureView)) && (v.GetUav().ptr != 0))
			{
				mDevice.CopyDescriptorsSimple(1, dest, v.GetUav(),
					.D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
			}

		case .AccelerationStructure:
			if (let dxAs = DxTables.LookUp(Tables, e.AccelStruct))
			{
				// An acceleration structure SRV names no resource: the address IS the view.
				D3D12_SHADER_RESOURCE_VIEW_DESC asSrv = .();
				asSrv.Format = .DXGI_FORMAT_UNKNOWN;
				asSrv.ViewDimension = .D3D12_SRV_DIMENSION_RAYTRACING_ACCELERATION_STRUCTURE;
				asSrv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
				asSrv.RaytracingAccelerationStructure.Location = dxAs.DeviceAddress;
				mDevice.CreateShaderResourceView(null, &asSrv, dest);
			}

		default:
		}
	}

	private void WriteSampler(BindGroupEntry e, DxBindingRangeInfo r, uint32 arrayIdx = 0)
	{
		let s = DxTables.LookUp(Tables, e.Sampler);
		if ((s == null) || mSharedSamplers)
			return; // a shared table was written when it was made

		let off = (uint32)mSamplerOffset + r.HeapOffset + arrayIdx;
		mDevice.CopyDescriptorsSimple(1, mCpuSamplerHeap.GetCpuHandle(off), s.Handle,
			.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER);

		// And mirror it into the baked shader visible table, which SetBindGroup binds
		// directly rather than staging per draw.
		let gpuOff = (uint32)mGpuSamplerOffset + r.HeapOffset + arrayIdx;
		mDevice.CopyDescriptorsSimple(1, mGpuSamplerHeap.GetCpuHandle(gpuOff), s.Handle,
			.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER);
	}
}

#endif // BF_PLATFORM_WINDOWS
