using System;
using Bulkan;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Vulkan;

/// A compiled compute pipeline.
class VulkanComputePipeline : IComputePipeline
{
	/// The device's tables, BORROWED: the handles a descriptor names are looked up here.
	public VulkanTables Tables;
	private VkPipeline mPipeline;
	private VulkanPipelineLayout mLayout;

	public IPipelineLayout Layout => mLayout;
	public VkPipeline Handle => mPipeline;

	public Result<void> Initialize(VkDevice device, ComputePipelineDesc desc)
	{
		mLayout = VulkanTables.LookUp(Tables, desc.Layout);
		if (mLayout == null)
			return .Err;

		let module = VulkanTables.LookUp(Tables, desc.Compute.Module);
		if (module == null)
			return .Err;

		// Outlives the create call, which only holds a pointer to it.
		let entryPoint = scope String(desc.Compute.ResolvedEntryPoint(module.EntryPoint));
		if (entryPoint.IsEmpty)
			return .Err; // no entry point named by the stage or its module

		VkPipelineShaderStageCreateInfo stage = .();
		stage.stage = .VK_SHADER_STAGE_COMPUTE_BIT;
		stage.module = module.Handle;
		stage.pName = entryPoint.CStr();

		VkComputePipelineCreateInfo createInfo = .();
		createInfo.stage = stage;
		createInfo.layout = mLayout.Handle;

		VkPipelineCache cache = .Null;
		if (let pipelineCache = VulkanTables.LookUp(Tables, desc.Cache))
			cache = pipelineCache.Handle;

		if (VulkanNative.vkCreateComputePipelines(device, cache, 1, &createInfo, null, &mPipeline)
			!= .VK_SUCCESS)
			return .Err;
		return .Ok;
	}

	public void Cleanup(VkDevice device)
	{
		if (mPipeline != .Null)
		{
			VulkanNative.vkDestroyPipeline(device, mPipeline, null);
			mPipeline = .Null;
		}
	}
}
