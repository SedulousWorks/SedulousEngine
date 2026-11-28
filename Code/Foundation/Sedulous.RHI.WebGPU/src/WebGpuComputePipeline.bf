#if !BF_PLATFORM_ANDROID
using System;
using wgpu_Beef;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// A compute pipeline.
sealed class WebGpuComputePipeline : IComputePipeline
{
	/// The device's tables, BORROWED: the handles a descriptor names are looked up here.
	public WebGpuTables Tables;
	private WGPUComputePipeline mHandle;
	private WebGpuPipelineLayout mLayout;
	/// Snapshotted off the layout so a pass encoder can resolve it on SetPipeline.
	private PushConstantEmulation mPushConstants;

	public IPipelineLayout Layout => mLayout;
	public WGPUComputePipeline Handle => mHandle;
	public PushConstantEmulation PushConstants => mPushConstants;

	public ~this()
	{
		if (mHandle != null)
		{
			wgpuComputePipelineRelease(mHandle);
			mHandle = null;
		}
	}

	public Result<void> Initialize(WGPUDevice device, ComputePipelineDesc desc)
	{
		mLayout = WebGpuTables.LookUp(Tables, desc.Layout);
		let module = WebGpuTables.LookUp(Tables, desc.Compute.Module);
		if ((mLayout == null) || (module == null))
			return .Err;

		mPushConstants = mLayout.EmulationInfo;

		WGPUComputePipelineDescriptor wgpu = .();
		wgpu.label = WebGpuConversions.ToWgpuStringView(desc.Label);
		wgpu.layout = mLayout.Handle;
		let entryPoint = desc.Compute.ResolvedEntryPoint(module.EntryPoint);
		if (entryPoint.IsEmpty)
			return .Err; // no entry point named by the stage or its module
		wgpu.compute.module = module.Handle;
		wgpu.compute.entryPoint = WebGpuConversions.ToWgpuStringView(entryPoint);

		mHandle = wgpuDeviceCreateComputePipeline(device, &wgpu);
		return (mHandle != null) ? .Ok : .Err;
	}
}

#endif // !BF_PLATFORM_ANDROID
