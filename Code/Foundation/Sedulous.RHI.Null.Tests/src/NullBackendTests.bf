using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;

namespace Sedulous.RHI.Null.Tests;

/// Bringing the null backend up and walking the whole create and destroy surface.
class NullBackendTests
{
	[Test]
	public static void TheBackendEnumeratesOneAdapterAndMakesADevice()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		Test.Assert(backend.IsInitialized);

		let adapters = backend.EnumerateAdapters();
		Test.Assert(adapters.Length == 1);

		let info = scope AdapterInfo();
		adapters[0].GetInfo(info);
		Test.Assert(info.Name == "Null Device");
		// Cpu so it sorts LAST: a process with a real GPU must never pick this by taking
		// element zero.
		Test.Assert(info.Type == .Cpu);

		Test.Assert(adapters[0].CreateDevice(.()) case .Ok(let device));
		Test.Assert(device.Type == .Null);
		Test.Assert(device.PreferredShaderFormat == .SpirV);
		Test.Assert(!device.NeedsClipSpaceYFlip);
		Test.Assert(!device.IsLost(), "a null device cannot be lost");
	}

	/// The requested features come back on the device, so a caller reads what it asked for
	/// rather than a fixed set.
	[Test]
	public static void TheDeviceReportsTheRequestedFeatures()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;

		var desc = DeviceDesc();
		desc.RequiredFeatures.MeshShaders = true;
		desc.RequiredFeatures.MaxBindGroups = 8;

		Test.Assert(backend.EnumerateAdapters()[0].CreateDevice(desc) case .Ok(let device));
		Test.Assert(device.Features.MeshShaders);
		Test.Assert(device.Features.MaxBindGroups == 8);
	}

	[Test]
	public static void EveryQueueTypeResolvesAndCarriesItsType()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		Test.Assert(backend.EnumerateAdapters()[0].CreateDevice(.()) case .Ok(let device));

		for (let type in QueueType[](.Graphics, .Compute, .Transfer))
		{
			let queue = device.GetQueue(type);
			Test.Assert(queue != null, scope $"{type} queue exists");
			Test.Assert(queue.QueueType == type, "and knows which it is");
			Test.Assert(device.GetQueueCount(type) == 1);
		}

		// Distinct objects, not one queue answering for all three.
		Test.Assert(device.GetQueue(.Graphics) !== device.GetQueue(.Compute));
		Test.Assert(device.GetQueue(.Compute) !== device.GetQueue(.Transfer));

		Test.Assert(device.GetQueue(.Graphics).TimestampPeriod() == 1.0f,
			"one nanosecond per tick, so a difference reads as nanoseconds");
	}

	/// A buffer is backed by REAL memory, which is what makes the null backend worth having:
	/// an upload or readback path can be exercised end to end.
	[Test]
	public static void ABufferMapsToRealMemoryThatRoundTrips()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		Test.Assert(backend.EnumerateAdapters()[0].CreateDevice(.()) case .Ok(let device));

		var desc = BufferDesc();
		desc.Label = "NullBackendTests.ABufferMapsToRealMemoryThatRoundTrips";
		desc.Size = 256;
		desc.Usage = .Vertex | .CopyDst;
		desc.Memory = .CpuToGpu;

		Test.Assert(device.CreateBuffer(desc) case .Ok(var buffer));
		Test.Assert(device.Describe(buffer).Size == 256, "the descriptor came back through the device");
		Test.Assert(device.Describe(buffer).Usage.HasFlag(.Vertex));

		let mapped = (uint8*)device.Map(buffer);
		Test.Assert(mapped != null);
		for (int i < 256)
			mapped[i] = (uint8)i;
		device.Unmap(buffer);

		// Mapping again sees the same storage.
		let again = (uint8*)device.Map(buffer);
		Test.Assert(again[0] == 0);
		Test.Assert(again[255] == 255, "the writes stuck");
		device.Unmap(buffer);

		device.DestroyBuffer(ref buffer);
		Test.Assert(!buffer.IsValid, "destroy clears the caller's handle");
	}

	/// A zero sized buffer maps to nothing rather than to a dangling pointer.
	[Test]
	public static void AnEmptyBufferMapsToNull()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		Test.Assert(backend.EnumerateAdapters()[0].CreateDevice(.()) case .Ok(let device));

		Test.Assert(device.CreateBuffer(.() { Label = "NullBackendTests.AnEmptyBufferMapsToNull" }) case .Ok(var buffer));
		Test.Assert(device.Map(buffer) == null);
		device.DestroyBuffer(ref buffer);
	}

	[Test]
	public static void TexturesAndViewsCarryTheirDescriptors()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		Test.Assert(backend.EnumerateAdapters()[0].CreateDevice(.()) case .Ok(let device));

		var textureDesc = TextureDesc.RenderTarget(.RGBA8Unorm, 320, 240);
		textureDesc.Label = "NullBackendTests.TexturesAndViewsCarryTheirDescriptors";
		Test.Assert(device.CreateTexture(textureDesc) case .Ok(var texture));
		Test.Assert(device.Describe(texture).Width == 320);
		Test.Assert(device.Describe(texture).Format == .RGBA8Unorm);

		var viewDesc = TextureViewDesc();
		viewDesc.Label = "NullBackendTests.TexturesAndViewsCarryTheirDescriptors";
		viewDesc.Format = .RGBA8Unorm;
		Test.Assert(device.CreateTextureView(texture, viewDesc) case .Ok(var view));
		Test.Assert(device.TextureOf(view) == texture, "the view remembers what it views");
		Test.Assert(device.Describe(view).Format == .RGBA8Unorm);

		device.DestroyTextureView(ref view);
		device.DestroyTexture(ref texture);
		Test.Assert(!view.IsValid && !texture.IsValid);
	}

	[Test]
	public static void TheRestOfTheCreationSurfaceRoundTrips()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		Test.Assert(backend.EnumerateAdapters()[0].CreateDevice(.()) case .Ok(let device));

		Test.Assert(device.CreateSampler(.() { Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips" }) case .Ok(var sampler));
		Test.Assert(device.Describe(sampler).MinFilter == .Linear);
		device.DestroySampler(ref sampler);

		Test.Assert(device.CreateShaderModule(.() { Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips" }) case .Ok(var module));
		device.DestroyShaderModule(ref module);

		Test.Assert(device.CreateBindGroupLayout(.() { Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips" }) case .Ok(var layout));
		Test.Assert(device.LayoutEntries(layout).IsEmpty);

		Test.Assert(device.CreateBindGroup(.() { Layout = layout, Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips" }) case .Ok(var group));
		Test.Assert(device.LayoutOf(group) == layout);
		device.DestroyBindGroup(ref group);
		device.DestroyBindGroupLayout(ref layout);

		Test.Assert(device.CreatePipelineLayout(.() { Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips" }) case .Ok(var pipelineLayout));

		Test.Assert(device.CreatePipelineCache(.() { Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips" }) case .Ok(var cache));
		Test.Assert(device.PipelineCacheDataSize(cache) == 0);
		Test.Assert(device.PipelineCacheData(cache, .()) case .Ok, "writing nothing matches the zero size");
		device.DestroyPipelineCache(ref cache);

		var renderDesc = RenderPipelineDesc();
		renderDesc.Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips";
		renderDesc.Layout = pipelineLayout;
		Test.Assert(device.CreateRenderPipeline(renderDesc) case .Ok(var renderPipeline));
		Test.Assert(renderPipeline.IsValid);
		device.DestroyRenderPipeline(ref renderPipeline);

		var computeDesc = ComputePipelineDesc();
		computeDesc.Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips";
		computeDesc.Layout = pipelineLayout;
		Test.Assert(device.CreateComputePipeline(computeDesc) case .Ok(var computePipeline));
		Test.Assert(computePipeline.IsValid);
		device.DestroyComputePipeline(ref computePipeline);

		device.DestroyPipelineLayout(ref pipelineLayout);

		var querySetDesc = QuerySetDesc();
		querySetDesc.Label = "NullBackendTests.TheRestOfTheCreationSurfaceRoundTrips";
		querySetDesc.Type = .Occlusion;
		querySetDesc.Count = 16;
		Test.Assert(device.CreateQuerySet(querySetDesc) case .Ok(var querySet));
		Test.Assert(device.Describe(querySet).Type == .Occlusion);
		Test.Assert(device.Describe(querySet).Count == 16);
		device.DestroyQuerySet(ref querySet);

		device.WaitIdle();
	}

	[Test]
	public static void FormatSupportIsHonestAboutWhatItClaims()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		Test.Assert(backend.EnumerateAdapters()[0].CreateDevice(.()) case .Ok(let device));

		let support = device.GetFormatSupport(.RGBA8Unorm);
		Test.Assert(support.HasFlag(.Texture));
		Test.Assert(support.HasFlag(.ColorAttachment));
		// NOT everything: a caller asking about storage images gets an honest no rather
		// than a yes it cannot rely on.
		Test.Assert(!support.HasFlag(.StorageTexture));

		// MSAA is refused by default, which is the safe answer for a backend that does not
		// implement the query.
		Test.Assert(device.MaxColorDepthSampleCount == 1);
		Test.Assert(device.SupportsSampleCount(1));
		Test.Assert(!device.SupportsSampleCount(4));
	}
}
