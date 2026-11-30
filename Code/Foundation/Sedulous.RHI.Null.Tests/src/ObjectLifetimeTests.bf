using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;

namespace Sedulous.RHI.Null.Tests;

/// Shaders, layouts, bind groups, pipelines, caches and query sets by handle: stale at once when
/// destroyed, and what was asked of the object itself (a group's layout, a layout's entries, a
/// module's entry point, a query set's description) is a device call.
class ObjectLifetimeTests
{
	static IDevice MakeDevice(IBackend backend) => backend.EnumerateAdapters()[0].CreateDevice(.()).Value;

	static BindGroupLayoutHandle MakeLayout(IDevice device)
	{
		var entries = BindGroupLayoutEntry[2](
			BindGroupLayoutEntry.UniformBuffer(0, .Vertex),
			BindGroupLayoutEntry.Sampler(0, .Fragment));
		var desc = BindGroupLayoutDesc();
		desc.Entries = entries;
		return device.CreateBindGroupLayout(desc).Value;
	}

	static BindGroupHandle MakeGroup(IDevice device, BindGroupLayoutHandle layout)
	{
		var desc = BindGroupDesc();
		desc.Layout = layout;
		return device.CreateBindGroup(desc).Value;
	}

	[Test]
	public static void ABindGroupNamesItsLayoutAndALayoutItsEntriesUntilTheyAreDestroyed()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		var layout = MakeLayout(device);
		var group = MakeGroup(device, layout);
		Test.Assert(device.LayoutOf(group) == layout);
		Test.Assert(device.LayoutEntries(layout).Length == 2);
		Test.Assert(device.LayoutEntries(layout)[1].Type == .Sampler);

		let keptGroup = group;
		let keptLayout = layout;
		device.DestroyBindGroup(ref group);
		device.DestroyBindGroupLayout(ref layout);
		Test.Assert(!group.IsValid); // the caller's own copies are cleared
		Test.Assert(!layout.IsValid);
		Test.Assert(!device.LayoutOf(keptGroup).IsValid);
		Test.Assert(device.LayoutEntries(keptLayout).IsEmpty);

		// A group made against a destroyed layout is refused.
		var desc = BindGroupDesc();
		desc.Layout = keptLayout;
		Test.Assert(device.CreateBindGroup(desc) case .Err);

		// A new group in the freed slot is another handle.
		var nextLayout = MakeLayout(device);
		var next = MakeGroup(device, nextLayout);
		Test.Assert(next.Index == keptGroup.Index);
		Test.Assert(next != keptGroup);
		Test.Assert(!device.LayoutOf(keptGroup).IsValid);
		device.DestroyBindGroup(ref next);
		device.DestroyBindGroupLayout(ref nextLayout);
	}

	[Test]
	public static void ShadersPipelinesCachesAndQuerySetsAreStaleAtOnceWhenDestroyed()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		uint8[4] code = .(1, 2, 3, 4);
		var moduleDesc = ShaderModuleDesc();
		moduleDesc.Code = code;
		moduleDesc.EntryPoint = "VSMain";
		var module = device.CreateShaderModule(moduleDesc).Value;
		Test.Assert(device.EntryPointOf(module) == "VSMain");

		var pipelineLayout = device.CreatePipelineLayout(.()).Value;
		var renderDesc = RenderPipelineDesc();
		renderDesc.Layout = pipelineLayout;
		renderDesc.Vertex.Shader = .(module, .Vertex);
		var pipeline = device.CreateRenderPipeline(renderDesc).Value;
		var cache = device.CreatePipelineCache(.()).Value;
		var queryDesc = QuerySetDesc();
		queryDesc.Type = .Occlusion;
		queryDesc.Count = 8;
		var queries = device.CreateQuerySet(queryDesc).Value;
		Test.Assert(device.Describe(queries) != null);
		Test.Assert(device.Describe(queries).Type == .Occlusion);
		Test.Assert(device.Describe(queries).Count == 8);
		Test.Assert(device.PipelineCacheData(cache, .()) case .Ok);

		let keptModule = module;
		let keptQueries = queries;
		let keptCache = cache;
		device.DestroyRenderPipeline(ref pipeline);
		device.DestroyPipelineLayout(ref pipelineLayout);
		device.DestroyShaderModule(ref module);
		device.DestroyPipelineCache(ref cache);
		device.DestroyQuerySet(ref queries);
		Test.Assert(!pipeline.IsValid);
		Test.Assert(!pipelineLayout.IsValid);
		Test.Assert(device.EntryPointOf(keptModule).IsEmpty);
		Test.Assert(device.Describe(keptQueries) == null);
		Test.Assert(device.PipelineCacheData(keptCache, .()) case .Err);
	}

	[Test]
	public static void ABindGroupHandleFromOneDeviceIsRefusedByAnother()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let a = MakeDevice(backend);
		let b = MakeDevice(backend);
		var fromA = MakeGroup(a, MakeLayout(a));
		var fromB = MakeGroup(b, MakeLayout(b));
		Test.Assert(fromA.Index == fromB.Index); // the same slot in each device's table
		Test.Assert(!b.LayoutOf(fromA).IsValid);
		Test.Assert(!a.LayoutOf(fromB).IsValid);
		Test.Assert(a.LayoutOf(fromA).IsValid);
		a.DestroyBindGroup(ref fromA);
		b.DestroyBindGroup(ref fromB);
	}

	/// Binding a destroyed pipeline is reported, as every GPU backend reports it: the pass looks
	/// the handle up in the device's table, which says so once, by the label it had.
	[Test]
	public static void BindingADestroyedPipelineIsReportedOnceByItsLabel()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		uint8[4] code = .(1, 2, 3, 4);
		var moduleDesc = ShaderModuleDesc();
		moduleDesc.Code = code;
		moduleDesc.EntryPoint = "VSMain";
		var module = device.CreateShaderModule(moduleDesc).Value;
		var pipelineLayout = device.CreatePipelineLayout(.()).Value;
		var renderDesc = RenderPipelineDesc();
		renderDesc.Layout = pipelineLayout;
		renderDesc.Vertex.Shader = .(module, .Vertex);
		renderDesc.Label = "probe.pipeline";
		var pipeline = device.CreateRenderPipeline(renderDesc).Value;
		let kept = pipeline;
		device.DestroyRenderPipeline(ref pipeline);
		device.DestroyPipelineLayout(ref pipelineLayout);
		device.DestroyShaderModule(ref module);

		var pool = device.CreateCommandPool(.Graphics).Value;
		defer device.DestroyCommandPool(ref pool);
		var encoder = pool.CreateEncoder().Value;
		defer pool.DestroyEncoder(ref encoder);

		let lines = scope BufferLifetimeTests.StaleLines();
		lines.Needle.Set("probe.pipeline");
		RhiLog.SetSink(scope => lines.Take);
		defer RhiLog.SetSink(null);
		let pass = encoder.BeginRenderPass(.());
		pass.SetPipeline(kept);
		pass.SetPipeline(kept);
		pass.End();
		Test.Assert(lines.Count == 1, scope $"reported once, got {lines.Count}");
	}
}
