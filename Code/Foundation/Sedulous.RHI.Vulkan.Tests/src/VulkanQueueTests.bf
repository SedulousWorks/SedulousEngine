using System;
using Sedulous.Core;
using Sedulous.RHI;
using Bulkan;
using Sedulous.RHI.Vulkan;

namespace Sedulous.RHI.Vulkan.Tests;

/// Queue family rules: a barrier may only name stages the recording family can execute.
///
/// Found by running the MultiQueue sample on a real dedicated compute queue, where the
/// shared state mapping's ALL_GRAPHICS made every barrier invalid. The mask itself is pure
/// and is pinned exactly; the device case needs an adapter and skips without one.
class VulkanQueueTests
{
	/// A graphics family executes everything, so nothing is taken away.
	[Test]
	public static void AGraphicsQueueKeepsEveryStage()
	{
		let shaderAccess = VkPipelineStageFlags2.VK_PIPELINE_STAGE_2_ALL_GRAPHICS_BIT
			| .VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
		Test.Assert(VulkanBarrierHelper.MaskStagesForQueue(shaderAccess, .Graphics)
			== shaderAccess);
	}

	/// The whole point: on a compute only family the graphics half goes and the compute
	/// half stays.
	[Test]
	public static void AComputeQueueLosesTheGraphicsStages()
	{
		let shaderAccess = VkPipelineStageFlags2.VK_PIPELINE_STAGE_2_ALL_GRAPHICS_BIT
			| .VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT;
		Test.Assert(VulkanBarrierHelper.MaskStagesForQueue(shaderAccess, .Compute)
			== .VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT);
	}

	/// A transfer family executes no shader stage at all, but the transfer stage survives.
	[Test]
	public static void ATransferQueueKeepsOnlyTheTransferStages()
	{
		let mixed = VkPipelineStageFlags2.VK_PIPELINE_STAGE_2_ALL_GRAPHICS_BIT
			| .VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT
			| .VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT;
		Test.Assert(VulkanBarrierHelper.MaskStagesForQueue(mixed, .Transfer)
			== .VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT);
	}

	/// A mask the cut would EMPTY, a render target state on a compute queue, becomes
	/// ALL_COMMANDS. Valid on every family and merely stronger; a zero mask is invalid.
	[Test]
	public static void AMaskTheCutWouldEmptyBecomesAllCommands()
	{
		Test.Assert(VulkanBarrierHelper.MaskStagesForQueue(
			.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT, .Compute)
			== .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT);
	}

	/// Zero in, zero out: what an empty mask means is the caller's decision, not this one's.
	[Test]
	public static void AnEmptyMaskIsLeftEmpty()
	{
		Test.Assert(VulkanBarrierHelper.MaskStagesForQueue(0, .Compute) == 0);
	}

	/// Ray tracing and indirect stages are legal on a compute family and survive the cut.
	[Test]
	public static void RayTracingStagesSurviveOnAComputeQueue()
	{
		let rayTracing = VkPipelineStageFlags2.VK_PIPELINE_STAGE_2_ACCELERATION_STRUCTURE_BUILD_BIT_KHR
			| .VK_PIPELINE_STAGE_2_RAY_TRACING_SHADER_BIT_KHR
			| .VK_PIPELINE_STAGE_2_DRAW_INDIRECT_BIT;
		Test.Assert(VulkanBarrierHelper.MaskStagesForQueue(rayTracing, .Compute) == rayTracing);
	}

	/// The ACCESS mask is cut the same way, which cutting the stages alone does not cover.
	///
	/// This is the second half of the same defect: with only the stage cut, a
	/// VertexBuffer to ShaderWrite transition on a compute queue kept
	/// VERTEX_ATTRIBUTE_READ while its stages collapsed to ALL_COMMANDS, and ALL_COMMANDS
	/// expands PER FAMILY, so the compute expansion supports no such access.
	[Test]
	public static void AComputeQueueLosesTheGraphicsOnlyAccesses()
	{
		let vertexRead = VkAccessFlags2.VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT
			| .VK_ACCESS_2_SHADER_WRITE_BIT;
		Test.Assert(VulkanBarrierHelper.MaskAccessForQueue(vertexRead, .Compute)
			== .VK_ACCESS_2_SHADER_WRITE_BIT);
		Test.Assert(VulkanBarrierHelper.MaskAccessForQueue(vertexRead, .Graphics) == vertexRead);
	}

	/// A transfer family supports no shader access at all, and an access mask cut to
	/// nothing is LEGAL: it is an execution dependency with no memory dependency.
	[Test]
	public static void ATransferQueueCanBeLeftWithNoAccessAtAll()
	{
		Test.Assert(VulkanBarrierHelper.MaskAccessForQueue(
			.VK_ACCESS_2_SHADER_READ_BIT, .Transfer) == 0);
		Test.Assert(VulkanBarrierHelper.MaskAccessForQueue(
			.VK_ACCESS_2_TRANSFER_WRITE_BIT, .Transfer) == .VK_ACCESS_2_TRANSFER_WRITE_BIT);
	}

	/// The pair is cut TOGETHER, because masking one without the other produces exactly the
	/// mismatch the layers reject.
	[Test]
	public static void MaskingCutsBothHalvesOfTheStageAccessPair()
	{
		// What ResourceState.VertexBuffer maps to.
		var pair = StageAccess();
		pair.StageMask = .VK_PIPELINE_STAGE_2_VERTEX_INPUT_BIT;
		pair.AccessMask = .VK_ACCESS_2_VERTEX_ATTRIBUTE_READ_BIT;

		let cut = VulkanBarrierHelper.MaskForQueue(pair, .Compute);
		// The stage had nothing a compute family can run, so it widened to ALL_COMMANDS.
		Test.Assert(cut.StageMask == .VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT);
		// And the access went with it, rather than being left behind unsupported.
		Test.Assert(cut.AccessMask == 0);
	}

	/// A requested compute queue is granted exactly when the adapter HAS a compute only
	/// family, and a shader access barrier recorded on it finishes cleanly.
	///
	/// The pure cases pin the mask; this drives the real path, so a driver rejection or a
	/// crash shows up here. The backend is created WITH the layers on, so a bad mask also
	/// prints its VUID alongside the run, though nothing here can fail the test on it.
	[Test]
	public static void AComputeQueueRecordsAShaderBarrierCleanly()
	{
		if (!(VulkanRhi.CreateBackend(true) case .Ok(let backend)))
		{
			Console.WriteLine("SKIP: no Vulkan");
			return;
		}
		defer { backend.Destroy(); delete backend; }

		let adapters = backend.EnumerateAdapters();
		if (adapters.IsEmpty)
		{
			Console.WriteLine("SKIP: no Vulkan adapter");
			return;
		}

		var desc = DeviceDesc();
		desc.GraphicsQueueCount = 1;
		desc.ComputeQueueCount = 1;
		if (!(adapters[0].CreateDevice(desc) case .Ok(let device)))
		{
			Console.WriteLine("SKIP: no Vulkan device");
			return;
		}
		defer device.Destroy();

		Test.Assert(device.GetQueueCount(.Graphics) >= 1);
		if (device.GetQueueCount(.Compute) == 0)
		{
			Console.WriteLine("SKIP: the adapter has no compute only family");
			return;
		}

		Test.Assert(device.CreateCommandPool(.Compute) case .Ok(var pool));
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));

		// ShaderWrite to ShaderRead: the state whose mapping names ALL_GRAPHICS.
		var memoryBarrier = MemoryBarrier();
		memoryBarrier.OldState = .ShaderWrite;
		memoryBarrier.NewState = .ShaderRead;
		var memoryBarriers = MemoryBarrier[1](memoryBarrier);

		// Sample017's exact hand over: a vertex buffer given to compute as storage. This is
		// the barrier that carries VERTEX_ATTRIBUTE_READ onto a compute family, which the
		// stage cut alone does not remove.
		var bufferDesc = BufferDesc();
		bufferDesc.Label = "VulkanQueueTests.AComputeQueueRecordsAShaderBarrierCleanly";
		bufferDesc.Size = 256;
		bufferDesc.Usage = .Vertex | .Storage;
		bufferDesc.Label = "queue_test_vertices";
		Test.Assert(device.CreateBuffer(bufferDesc) case .Ok(var buffer));

		var bufferBarrier = BufferBarrier();
		bufferBarrier.Buffer = buffer;
		bufferBarrier.OldState = .VertexBuffer;
		bufferBarrier.NewState = .ShaderWrite;
		var bufferBarriers = BufferBarrier[1](bufferBarrier);

		var group = BarrierGroup();
		group.MemoryBarriers = memoryBarriers;
		group.BufferBarriers = bufferBarriers;
		encoder.Barrier(group);

		Test.Assert(encoder.Finish() != null, "the barriers recorded and the buffer closed");

		pool.DestroyEncoder(ref encoder);
		device.DestroyBuffer(ref buffer);
		device.DestroyCommandPool(ref pool);
	}

	/// ShaderRead | ShaderWrite (the render graph's ReadWriteStorage) was tested for its read first and
	/// took SHADER_READ_ONLY_OPTIMAL, a layout a storage write may not use.
	[Test]
	public static void AStorageImageReadAndWrittenTakesTheGeneralLayout()
	{
		Test.Assert(VulkanBarrierHelper.GetImageLayout(.ShaderRead | .ShaderWrite, .RGBA16Float) == .VK_IMAGE_LAYOUT_GENERAL);
		Test.Assert(VulkanBarrierHelper.GetImageLayout(.ShaderRead, .RGBA16Float) == .VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL);
	}

	/// A buffer destroyed after commands naming it were recorded lives until those commands
	/// ran: the commands copy into it and it is destroyed before they are submitted, so its
	/// memory stays until the queue's timeline passes their submission, and goes after.
	[Test]
	public static void ABufferDestroyedAfterCommandsNamingItWereRecordedLivesUntilTheyRan()
	{
		if (!(VulkanRhi.CreateBackend(false) case .Ok(let backend)))
		{
			Console.WriteLine("SKIP: no Vulkan");
			return;
		}
		defer { backend.Destroy(); delete backend; }
		let adapters = backend.EnumerateAdapters();
		if (adapters.IsEmpty)
		{
			Console.WriteLine("SKIP: no Vulkan adapter");
			return;
		}
		if (!(adapters[0].CreateDevice(.()) case .Ok(let device)))
		{
			Console.WriteLine("SKIP: no Vulkan device");
			return;
		}
		defer device.Destroy();

		var desc = BufferDesc();
		desc.Size = 4096;
		desc.Memory = .CpuToGpu;
		desc.Usage = .CopySrc;
		desc.Label = "VulkanQueueTests.lifetime.src";
		Test.Assert(device.CreateBuffer(desc) case .Ok(var source));
		desc.Memory = .GpuOnly;
		desc.Usage = .CopyDst;
		desc.Label = "VulkanQueueTests.lifetime.dst";
		Test.Assert(device.CreateBuffer(desc) case .Ok(var destination));
		let held = device.Counters().BufferBytes;

		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		encoder.CopyBufferToBuffer(source, 0, destination, 0, 4096);
		let kept = destination;
		device.DestroyBuffer(ref destination);
		Test.Assert(device.Describe(kept) == null); // stale at once
		Test.Assert(device.Counters().BufferBytes == held); // its memory stays: the recording names it
		let commandBuffer = encoder.Finish();
		pool.DestroyEncoder(ref encoder);
		Test.Assert(device.Counters().BufferBytes == held); // finished, not submitted
		ICommandBuffer[1] commandBuffers = .(commandBuffer);
		device.GetQueue(.Graphics, 0).Submit(commandBuffers);
		device.WaitIdle(); // the timeline passes the submission
		Test.Assert(device.Counters().BufferBytes < held); // freed

		device.DestroyCommandPool(ref pool);
		device.DestroyBuffer(ref source);
	}
}
