using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Validation;

namespace Sedulous.RHI.Validation.Tests;

/// The device's creation rules, and its resource tracking.
class DeviceValidationTests
{
	[Test]
	public static void TheLayerIsTransparentWhenNothingIsWrong()
	{
		let fixture = scope ValidationFixture();

		// A correct sequence reports NOTHING. A layer that cried wolf on valid usage would
		// be turned off, which is the only way it can fail completely.
		var desc = BufferDesc();
		desc.Label = "DeviceValidationTests.TheLayerIsTransparentWhenNothingIsWrong";
		desc.Size = 64;
		Test.Assert(fixture.Device.CreateBuffer(desc) case .Ok(var buffer));
		fixture.Own(buffer);
		fixture.Device.DestroyBuffer(ref buffer);

		let described = scope String();
		fixture.Messages.Describe(described);
		Test.Assert(fixture.Messages.Count == 0, scope $"reported: {described}");

		// And it forwards: the device under it still answers for itself.
		Test.Assert(fixture.Device.Type == .Null);
		Test.Assert(fixture.Device.PreferredShaderFormat == .SpirV);
		Test.Assert(fixture.Device.GetQueueCount(.Graphics) == 1);
	}

	[Test]
	public static void AZeroSizedBufferIsRefused()
	{
		let fixture = scope ValidationFixture();
		Test.Assert(fixture.Device.CreateBuffer(.() { Label = "DeviceValidationTests.AZeroSizedBufferIsRefused" }) case .Err);
		Test.Assert(fixture.Messages.HasError("size is zero"));
	}

	/// A DX12 upload heap cannot allow unordered access, so this combination works on
	/// Vulkan and fails on DX12. Catching it here is the point: the bug would otherwise be
	/// found only on the other backend.
	[Test]
	public static void StorageOnCpuVisibleMemoryIsRefused()
	{
		let fixture = scope ValidationFixture();

		var upload = BufferDesc();
		upload.Label = "DeviceValidationTests.StorageOnCpuVisibleMemoryIsRefused";
		upload.Size = 64;
		upload.Usage = .Storage;
		upload.Memory = .CpuToGpu;
		Test.Assert(fixture.Device.CreateBuffer(upload) case .Err);
		Test.Assert(fixture.Messages.HasError("not compatible with CpuToGpu"));

		fixture.Messages.Clear();
		var readback = BufferDesc();
		readback.Label = "DeviceValidationTests.StorageOnCpuVisibleMemoryIsRefused";
		readback.Size = 64;
		readback.Usage = .Storage;
		readback.Memory = .GpuToCpu;
		Test.Assert(fixture.Device.CreateBuffer(readback) case .Err);
		Test.Assert(fixture.Messages.HasError("not compatible with GpuToCpu"));

		// StorageRead is the way to have a mappable buffer a shader reads, so it passes.
		fixture.Messages.Clear();
		var readOnly = BufferDesc();
		readOnly.Label = "DeviceValidationTests.StorageOnCpuVisibleMemoryIsRefused";
		readOnly.Size = 64;
		readOnly.Usage = .StorageRead;
		readOnly.Memory = .CpuToGpu;
		Test.Assert(fixture.Device.CreateBuffer(readOnly) case .Ok(var buffer));
		fixture.Own(buffer);
		Test.Assert(fixture.Messages.Count == 0, "the documented alternative is not flagged");
		fixture.Device.DestroyBuffer(ref buffer);
	}

	[Test]
	public static void ZeroSizedTexturesAndEmptyShadersAreRefused()
	{
		let fixture = scope ValidationFixture();

		var texture = TextureDesc();
		texture.Label = "DeviceValidationTests.ZeroSizedTexturesAndEmptyShadersAreRefused";
		texture.Width = 0;
		texture.Height = 16;
		Test.Assert(fixture.Device.CreateTexture(texture) case .Err);
		Test.Assert(fixture.Messages.HasError("width or height is zero"));

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.CreateShaderModule(.() { Label = "DeviceValidationTests.ZeroSizedTexturesAndEmptyShadersAreRefused" }) case .Err);
		Test.Assert(fixture.Messages.HasError("code is empty"));

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.CreateQuerySet(.() { Label = "DeviceValidationTests.ZeroSizedTexturesAndEmptyShadersAreRefused" }) case .Err);
		Test.Assert(fixture.Messages.HasError("count is zero"));
	}

	[Test]
	public static void PipelinesNeedALayoutAndAShader()
	{
		let fixture = scope ValidationFixture();
		Test.Assert(fixture.Device.CreatePipelineLayout(.() { Label = "DeviceValidationTests.PipelinesNeedALayoutAndAShader" }) case .Ok(var layout));
		fixture.Own(layout);
		Test.Assert(fixture.Device.CreateShaderModule(
			.() { Code = scope uint8[4](1, 2, 3, 4), EntryPoint = "main" }) case .Ok(var module));
			fixture.Own(module);
		fixture.Messages.Clear();

		// Render: layout, then vertex shader.
		Test.Assert(fixture.Device.CreateRenderPipeline(.() { Label = "DeviceValidationTests.PipelinesNeedALayoutAndAShader" }) case .Err);
		Test.Assert(fixture.Messages.HasError("CreateRenderPipeline: layout is null"));

		fixture.Messages.Clear();
		var render = RenderPipelineDesc();
		render.Label = "DeviceValidationTests.PipelinesNeedALayoutAndAShader";
		render.Layout = layout;
		Test.Assert(fixture.Device.CreateRenderPipeline(render) case .Err);
		Test.Assert(fixture.Messages.HasError("vertex shader module is null"));

		fixture.Messages.Clear();
		render.Vertex.Shader.Module = module;
		Test.Assert(fixture.Device.CreateRenderPipeline(render) case .Ok(var renderPipeline));
		fixture.Own(renderPipeline);
		Test.Assert(fixture.Messages.Count == 0, "a complete descriptor passes");
		fixture.Device.DestroyRenderPipeline(ref renderPipeline);

		// Compute: the same two.
		fixture.Messages.Clear();
		Test.Assert(fixture.Device.CreateComputePipeline(.() { Label = "DeviceValidationTests.PipelinesNeedALayoutAndAShader" }) case .Err);
		Test.Assert(fixture.Messages.HasError("CreateComputePipeline: layout is null"));

		fixture.Messages.Clear();
		var compute = ComputePipelineDesc();
		compute.Label = "DeviceValidationTests.PipelinesNeedALayoutAndAShader";
		compute.Layout = layout;
		Test.Assert(fixture.Device.CreateComputePipeline(compute) case .Err);
		Test.Assert(fixture.Messages.HasError("compute shader module is null"));

		fixture.Device.DestroyShaderModule(ref module);
		fixture.Device.DestroyPipelineLayout(ref layout);
	}

	/// A stage runs the entry it names or its module's; with neither, nothing says which
	/// function to run, and the pipeline is refused rather than guessing `main`.
	[Test]
	public static void AStageWithNoEntryPointAnywhereIsRefused()
	{
		let fixture = scope ValidationFixture();
		Test.Assert(fixture.Device.CreatePipelineLayout(.() { Label = "DeviceValidationTests.AStageWithNoEntryPointAnywhereIsRefused" }) case .Ok(var layout));
		fixture.Own(layout);
		Test.Assert(fixture.Device.CreateShaderModule(
			.() { Code = scope uint8[4](1, 2, 3, 4) }) case .Ok(var module));
			fixture.Own(module);
		fixture.Messages.Clear();

		var render = RenderPipelineDesc();
		render.Label = "DeviceValidationTests.AStageWithNoEntryPointAnywhereIsRefused";
		render.Layout = layout;
		render.Vertex.Shader = .(module, .Vertex);
		Test.Assert(fixture.Device.CreateRenderPipeline(render) case .Err);
		Test.Assert(fixture.Messages.HasError("names no entry point"));

		// The stage naming one is enough.
		fixture.Messages.Clear();
		render.Vertex.Shader = .(module, "VSMain", .Vertex);
		Test.Assert(fixture.Device.CreateRenderPipeline(render) case .Ok(var renderPipeline));
		fixture.Own(renderPipeline);
		fixture.Device.DestroyRenderPipeline(ref renderPipeline);

		fixture.Messages.Clear();
		var compute = ComputePipelineDesc();
		compute.Label = "DeviceValidationTests.AStageWithNoEntryPointAnywhereIsRefused";
		compute.Layout = layout;
		compute.Compute = .(module, .Compute);
		Test.Assert(fixture.Device.CreateComputePipeline(compute) case .Err);
		Test.Assert(fixture.Messages.HasError("names no entry point"));

		fixture.Device.DestroyShaderModule(ref module);
		fixture.Device.DestroyPipelineLayout(ref layout);
	}

	/// Viewing a texture the device does not know about reads freed memory. Tracking is
	/// what makes that detectable at all.
	[Test]
	public static void ViewingADestroyedTextureIsReported()
	{
		let fixture = scope ValidationFixture();

		var texture = fixture.MakeTexture();
		fixture.Messages.Clear();

		// While it is alive, no complaint.
		Test.Assert(fixture.Device.CreateTextureView(texture, .() { Label = "DeviceValidationTests.ViewingADestroyedTextureIsReported" }) case .Ok(var view));
		fixture.Own(view);
		Test.Assert(fixture.Messages.Count == 0);

		fixture.Device.DestroyTextureView(ref view);
		let stale = texture;
		fixture.Device.DestroyTexture(ref texture);
		fixture.Messages.Clear();

		// Through the stale handle, it is caught and refused, named by the texture's label.
		Test.Assert(fixture.Device.CreateTextureView(stale, .() { Label = "DeviceValidationTests.ViewingADestroyedTextureIsReported" }) case .Err);
		Test.Assert(fixture.Messages.HasError("was destroyed, or was not created by this device"));

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.CreateTextureView(.Invalid, .() { Label = "DeviceValidationTests.ViewingADestroyedTextureIsReported" }) case .Err);
		Test.Assert(fixture.Messages.HasError("texture is null"));
	}

	[Test]
	public static void DestroyingTwiceIsReported()
	{
		let fixture = scope ValidationFixture();

		var buffer = fixture.MakeBuffer();
		let stale = buffer;
		fixture.Device.DestroyBuffer(ref buffer);
		Test.Assert(!buffer.IsValid);
		fixture.Messages.Clear();

		// The same handle again: the device no longer knows it.
		var again = stale;
		fixture.Device.DestroyBuffer(ref again);
		Test.Assert(fixture.Messages.HasError("stale or foreign buffer handle"));
	}

	/// A destroyed buffer's handle used again is reported, each time, by the label the buffer
	/// was created with.
	/// A destroyed texture's, view's or sampler's handle used again is reported by the label it was
	/// created with.
	[Test]
	public static void DestroyedTexturesViewsAndSamplersHandlesUsedAgainAreReportedWithTheirLabels()
	{
		let fixture = scope ValidationFixture();
		var textureDesc = TextureDesc.RenderTarget(.RGBA8Unorm, 16, 16);
		textureDesc.Label = "stale.probe.texture";
		Test.Assert(fixture.Device.CreateTexture(textureDesc) case .Ok(var texture));
		Test.Assert(fixture.Device.CreateTextureView(texture, .() { Label = "stale.probe.view" }) case .Ok(var view));
		Test.Assert(fixture.Device.CreateSampler(.() { Label = "stale.probe.sampler" }) case .Ok(var sampler));
		let keptTexture = texture;
		let keptView = view;
		let keptSampler = sampler;
		fixture.Device.DestroySampler(ref sampler);
		fixture.Device.DestroyTextureView(ref view);
		fixture.Device.DestroyTexture(ref texture);
		Test.Assert(!texture.IsValid && !view.IsValid && !sampler.IsValid);

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.Describe(keptTexture) == null);
		Test.Assert(fixture.Messages.HasError("'stale.probe.texture'"));
		Test.Assert(fixture.Device.Describe(keptView) == null);
		Test.Assert(fixture.Messages.HasError("'stale.probe.texture/view'"));
		Test.Assert(!fixture.Device.TextureOf(keptView).IsValid);
		Test.Assert(fixture.Device.Describe(keptSampler) == null);
		Test.Assert(fixture.Messages.HasError("'stale.probe.sampler'"));
		Test.Assert(fixture.Messages.CountOf(.Error) == 4); // each call, named

		// Destroying one again is a stale or foreign handle.
		fixture.Messages.Clear();
		var again = keptTexture;
		fixture.Device.DestroyTexture(ref again);
		Test.Assert(fixture.Messages.HasError("stale or foreign texture handle"));
	}

	/// A destroyed shader, bind group or pipeline asked about, or destroyed again, is reported
	/// with its kind.
	[Test]
	public static void DestroyedShadersGroupsAndPipelinesUsedAgainAreReported()
	{
		let fixture = scope ValidationFixture();
		Test.Assert(fixture.Device.CreateShaderModule(
			.() { Code = scope uint8[4](1, 2, 3, 4), EntryPoint = "main", Label = "stale.probe.module" }) case .Ok(var module));
		Test.Assert(fixture.Device.CreateBindGroupLayout(.() { Label = "stale.probe.layout" }) case .Ok(var layout));
		Test.Assert(fixture.Device.CreateBindGroup(.() { Layout = layout, Label = "stale.probe.group" }) case .Ok(var group));
		Test.Assert(fixture.Device.CreatePipelineLayout(.() { Label = "stale.probe.pipelineLayout" }) case .Ok(var pipelineLayout));
		var render = RenderPipelineDesc();
		render.Label = "stale.probe.pipeline";
		render.Layout = pipelineLayout;
		render.Vertex.Shader = .(module, .Vertex);
		Test.Assert(fixture.Device.CreateRenderPipeline(render) case .Ok(var pipeline));

		let keptModule = module;
		let keptGroup = group;
		let keptPipeline = pipeline;
		fixture.Device.DestroyRenderPipeline(ref pipeline);
		fixture.Device.DestroyPipelineLayout(ref pipelineLayout);
		fixture.Device.DestroyBindGroup(ref group);
		fixture.Device.DestroyBindGroupLayout(ref layout);
		fixture.Device.DestroyShaderModule(ref module);
		Test.Assert(!pipeline.IsValid && !group.IsValid && !module.IsValid);

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.EntryPointOf(keptModule).IsEmpty);
		Test.Assert(fixture.Messages.HasError("'stale.probe.module'"));
		Test.Assert(!fixture.Device.LayoutOf(keptGroup).IsValid);
		Test.Assert(fixture.Messages.HasError("'stale.probe.group'"));

		fixture.Messages.Clear();
		var again = keptPipeline;
		fixture.Device.DestroyRenderPipeline(ref again);
		Test.Assert(fixture.Messages.HasError("stale or foreign render pipeline handle"));
		var groupAgain = keptGroup;
		fixture.Device.DestroyBindGroup(ref groupAgain);
		Test.Assert(fixture.Messages.HasError("stale or foreign bind group handle"));
	}

	[Test]
	public static void ADestroyedBuffersHandleUsedAgainIsReportedWithItsCreationLabel()
	{
		let fixture = scope ValidationFixture();
		var desc = BufferDesc();
		desc.Size = 64;
		desc.Usage = .Uniform;
		desc.Memory = .CpuToGpu;
		desc.Label = "stale.probe.buffer";
		Test.Assert(fixture.Device.CreateBuffer(desc) case .Ok(var buffer));
		let kept = buffer;
		fixture.Device.DestroyBuffer(ref buffer);

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.Map(kept) == null);
		fixture.Device.Unmap(kept);
		Test.Assert(fixture.Device.Describe(kept) == null);
		Test.Assert(fixture.Messages.HasError("'stale.probe.buffer'"));
		Test.Assert(fixture.Messages.CountOf(.Error) == 3); // each call, named
	}

	/// A resource outliving its device is a leak everywhere and a crash on some backends.
	[Test]
	public static void DestroyingADeviceWithLiveResourcesIsReported()
	{
		let fixture = scope ValidationFixture();

		fixture.MakeBuffer();
		fixture.MakeBuffer();
		fixture.MakeTexture();
		fixture.Messages.Clear();

		fixture.Device.Destroy();

		Test.Assert(fixture.Messages.HasWarning("2 live Buffer(s)"), "the count and the kind");
		Test.Assert(fixture.Messages.HasWarning("1 live Texture(s)"));
		// And WHICH ones, by their creation label: a count alone cannot be chased.
		Test.Assert(fixture.Messages.HasWarning("live Texture: ValidationFixture.MakeTexture"));
		Test.Assert(fixture.Messages.HasWarning("live Buffer: ValidationFixture.MakeBuffer"));

		// And destroying it again is itself an error.
		fixture.Messages.Clear();
		fixture.Device.Destroy();
		Test.Assert(fixture.Messages.HasError("already destroyed"));
	}

	[Test]
	public static void UsingADestroyedDeviceIsRefused()
	{
		let fixture = scope ValidationFixture();
		fixture.Device.Destroy();
		fixture.Messages.Clear();

		var desc = BufferDesc();
		desc.Label = "DeviceValidationTests.UsingADestroyedDeviceIsRefused";
		desc.Size = 64;
		Test.Assert(fixture.Device.CreateBuffer(desc) case .Err);
		Test.Assert(fixture.Messages.HasError("the device is destroyed"));

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Err);
		Test.Assert(fixture.Messages.HasError("the device is destroyed"));

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.CreateFence(0) case .Err);
		Test.Assert(fixture.Messages.HasError("the device is destroyed"));
	}

	[Test]
	public static void ASwapChainNeedsASurfaceAndASize()
	{
		let fixture = scope ValidationFixture();

		var desc = SwapChainDesc();
		desc.Width = 64; desc.Height = 64;
		Test.Assert(fixture.Device.CreateSwapChain(null, desc) case .Err);
		Test.Assert(fixture.Messages.HasError("surface is null"));

		fixture.Messages.Clear();
		Test.Assert(fixture.Backend.CreateSurface((void*)(int)1) case .Ok(let surface));
		fixture.Messages.Clear();

		var zeroSize = SwapChainDesc();
		Test.Assert(fixture.Device.CreateSwapChain(surface, zeroSize) case .Err);
		Test.Assert(fixture.Messages.HasError("width or height is zero"));
	}

	/// The bind group entries are POSITIONAL against the layout's non bindless slots, so a
	/// count mismatch binds every resource one slot out and nothing looks wrong.
	[Test]
	public static void ABindGroupMustMatchItsLayout()
	{
		let fixture = scope ValidationFixture();

		Test.Assert(fixture.Device.CreateBindGroup(.() { Label = "DeviceValidationTests.ABindGroupMustMatchItsLayout" }) case .Err);
		Test.Assert(fixture.Messages.HasError("layout is null"));

		fixture.Messages.Clear();
		Test.Assert(fixture.Device.CreateBindGroupLayout(.() { Label = "DeviceValidationTests.ABindGroupMustMatchItsLayout" }) case .Ok(var layout));
		fixture.Own(layout);
		fixture.Messages.Clear();

		// The null backend's layout reports no entries, so ONE entry is one too many.
		var desc = BindGroupDesc();
		desc.Label = "DeviceValidationTests.ABindGroupMustMatchItsLayout";
		desc.Layout = layout;
		let entries = scope BindGroupEntry[1];
		desc.Entries = entries;
		Test.Assert(fixture.Device.CreateBindGroup(desc) case .Err);
		Test.Assert(fixture.Messages.HasError("does not match"));

		fixture.Messages.Clear();
		var matching = BindGroupDesc();
		matching.Label = "DeviceValidationTests.ABindGroupMustMatchItsLayout";
		matching.Layout = layout;
		Test.Assert(fixture.Device.CreateBindGroup(matching) case .Ok(var group));
		fixture.Own(group);
		Test.Assert(fixture.Messages.Count == 0);
		fixture.Device.DestroyBindGroup(ref group);
		fixture.Device.DestroyBindGroupLayout(ref layout);
	}

	/// A leak report NAMES what leaked: a texture and its view by their creation labels, and
	/// a destroyed one is not named at all.
	[Test]
	public static void ALeakReportNamesTheSurvivorsByLabel()
	{
		let fixture = scope ValidationFixture();

		var leakedDesc = TextureDesc.RenderTarget(.RGBA8Unorm, 4, 4);
		leakedDesc.Label = "leak.probe.texture";
		Test.Assert(fixture.Device.CreateTexture(leakedDesc) case .Ok(let leaked));
		fixture.Own(leaked);
		Test.Assert(fixture.Device.CreateTextureView(leaked, .()) case .Ok(let view));
		fixture.Own(view);

		var freedDesc = TextureDesc.RenderTarget(.RGBA8Unorm, 4, 4);
		freedDesc.Label = "freed.texture";
		Test.Assert(fixture.Device.CreateTexture(freedDesc) case .Ok(var freed));
		fixture.Device.DestroyTexture(ref freed); // destroyed: forgotten, never reported

		fixture.Messages.Clear();
		fixture.Device.Destroy();

		Test.Assert(fixture.Messages.HasWarning("live Texture: leak.probe.texture"));
		// A view is named after its texture, so a leaked view says whose it is.
		Test.Assert(fixture.Messages.HasWarning("live TextureView: leak.probe.texture/view"));
		Test.Assert(!fixture.Messages.HasWarning("freed.texture"));
	}

	/// A view in a texture's sRGB or UNORM twin is the one reinterpretation every backend allows,
	/// and only when the texture declared it at creation: Vulkan has to make the image mutable,
	/// WebGPU has to list the view format, DX12 has to make the resource typeless.
	[Test]
	public static void ATwinViewNeedsTheTextureToDeclareIt()
	{
		let fixture = scope ValidationFixture();

		// Without the declaration, a UNORM view of an sRGB texture is refused.
		var plain = TextureDesc.RenderTarget(.RGBA8UnormSrgb, 4, 4);
		plain.Label = "DeviceValidationTests.ATwinViewNeedsTheTextureToDeclareIt";
		Test.Assert(fixture.Device.CreateTexture(plain) case .Ok(let undeclared));
		fixture.Own(undeclared);
		var unorm = TextureViewDesc();
		unorm.Format = .RGBA8Unorm;
		Test.Assert(fixture.Device.CreateTextureView(undeclared, unorm) case .Err);
		Test.Assert(fixture.Messages.HasError("needs TextureDesc.AlternateViewFormat"));

		// Declared, it is made, and so is a view in the texture's own format.
		fixture.Messages.Clear();
		var twin = plain;
		twin.AlternateViewFormat = .RGBA8Unorm;
		Test.Assert(fixture.Device.CreateTexture(twin) case .Ok(let declared));
		fixture.Own(declared);
		Test.Assert(fixture.Device.CreateTextureView(declared, unorm) case .Ok(let twinView));
		fixture.Own(twinView);
		Test.Assert(fixture.Device.CreateTextureView(declared, .()) case .Ok(let ownView));
		fixture.Own(ownView);
		Test.Assert(fixture.Messages.Count == 0);

		// An alternate that is not the twin is refused at creation.
		var wrong = plain;
		wrong.AlternateViewFormat = .RGBA16Float;
		Test.Assert(fixture.Device.CreateTexture(wrong) case .Err);
		Test.Assert(fixture.Messages.HasError("must be the format's sRGB or UNORM twin"));
	}

	/// A fixture without a device still frees its backends and lists: its destructor once
	/// returned early there, which in Beef skips the fields' deletes (asan-test.py shows it).
	[Test]
	public static void AFixtureWithoutADeviceFreesWhatItHolds()
	{
		let fixture = scope ValidationFixture(false);
		Test.Assert(fixture.Device == null);
		Test.Assert(fixture.Backend != null);
	}
}
