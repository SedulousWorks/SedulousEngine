using System;
using System.Collections;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.RenderGraph;
using internal Sedulous.RenderGraph;

namespace Sedulous.RenderGraph.Tests;

/// A graph declared anew every frame keeps what a reset lets go: its pass and resource records,
/// the barrier solver's state trackers, and its transient buffers.
class RGSteadyFrameTests
{
	/// A null device, a command pool, an encoder, and an imported back buffer to draw into.
	private class Harness
	{
		public IBackend Backend ~ delete _;
		public IDevice Device;
		public ICommandPool Pool;
		public ICommandEncoder Encoder;
		public TextureHandle Backbuffer;
		public TextureViewHandle BackbufferView;

		public this()
		{
			Backend = NullRhi.CreateBackend();
			Device = Backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
			Pool = Device.CreateCommandPool(.Graphics).Value;
			Encoder = Pool.CreateEncoder().Value;

			var textureDesc = TextureDesc.RenderTarget(.BGRA8Unorm, 64, 64);
			textureDesc.Label = "RGSteadyFrameTests.Harness";
			Backbuffer = Device.CreateTexture(textureDesc).Value;
			BackbufferView = Device.CreateTextureView(Backbuffer, .() { Label = "RGSteadyFrameTests.Harness" }).Value;
		}

		public ~this()
		{
			Device.DestroyTextureView(ref BackbufferView);
			Device.DestroyTexture(ref Backbuffer);
			Pool.DestroyEncoder(ref Encoder);
			Device.DestroyCommandPool(ref Pool);
		}
	}

	/// A compute pass filling a transient buffer, a pass drawing into a transient target from it,
	/// and one drawing that to the back buffer. `compiled` sees the frame once its transients are
	/// allocated, before the graph records and hands them back.
	private static bool RunFrame(RenderGraph graph, Harness harness, int32 slot,
		delegate void(RenderGraph, RGHandle) compiled = null)
	{
		graph.SetOutputSize(64, 64);
		graph.BeginFrame(slot);
		let data = graph.CreateTransientBuffer("Data", .(256, .Storage));
		let target = graph.CreateTransient("Target", .(TextureFormat.RGBA8Unorm, 64, 64));
		let backbuffer = graph.ImportTarget("Backbuffer", harness.Backbuffer, harness.BackbufferView,
			ResourceState.Present);
		graph.AddComputePass("Fill", scope [&] (builder) =>
			{
				builder.WriteStorage(data);
				builder.SetComputeExecute(new (encoder) => {});
			});
		graph.AddRenderPass("Draw", scope [&] (builder) =>
			{
				builder.ReadBuffer(data);
				builder.SetColorTarget(0, target, .Clear, .Store);
				builder.SetExecute(new (encoder) => {});
			});
		graph.AddRenderPass("Present", scope [&] (builder) =>
			{
				builder.ReadTexture(target);
				builder.SetColorTarget(0, backbuffer, .Clear, .Store);
				builder.NeverCull();
				builder.SetExecute(new (encoder) => {});
			});
		var ok = graph.Compile() case .Ok;
		if (compiled != null)
			compiled(graph, data);
		ok = (graph.Execute(harness.Encoder) case .Ok) && ok;
		graph.EndFrame();
		return ok;
	}

	/// Once warm, a frame makes no pass or resource record and no state tracker: it begins again
	/// the ones the last frame let go.
	[Test]
	public static void ASteadyFrameMakesNoNewRecords()
	{
		let harness = scope Harness();
		let graph = scope RenderGraph(harness.Device);
		for (int32 i < 4)
			Test.Assert(RunFrame(graph, harness, i % 2));

		let passes = graph.PassRecordsMade;
		let resources = graph.ResourceRecordsMade;
		let trackers = graph.TrackersMade;
		Test.Assert((passes == 3) && (resources == 3) && (trackers > 0));
		Test.Assert(RunFrame(graph, harness, 0));
		Test.Assert(graph.PassRecordsMade == passes, scope $"{graph.PassRecordsMade} pass records against {passes}");
		Test.Assert(graph.ResourceRecordsMade == resources, scope $"{graph.ResourceRecordsMade} resource records against {resources}");
		Test.Assert(graph.TrackersMade == trackers, scope $"{graph.TrackersMade} trackers against {trackers}");
	}

	/// A transient buffer goes back to a pool when the frame is done, and the same size and usage
	/// gets the same GPU buffer the next frame.
	[Test]
	public static void ATransientBufferIsTheSameGpuBufferTheNextFrame()
	{
		let harness = scope Harness();
		let graph = scope RenderGraph(harness.Device);
		BufferHandle first = .Invalid;
		BufferHandle second = .Invalid;
		Test.Assert(RunFrame(graph, harness, 0, scope [&first] (g, data) => { first = g.GetBuffer(data); }));
		Test.Assert(graph.PooledBufferCount == 1);
		Test.Assert(RunFrame(graph, harness, 1, scope [&second] (g, data) => { second = g.GetBuffer(data); }));
		Test.Assert(first.IsValid);
		Test.Assert(second == first);
	}

	/// A pooled buffer nothing asks for is freed once it has gone unwanted for longer than the
	/// pool keeps one.
	[Test]
	public static void AnUnwantedPooledBufferIsFreed()
	{
		let harness = scope Harness();
		let graph = scope RenderGraph(harness.Device);
		Test.Assert(RunFrame(graph, harness, 0));
		Test.Assert(graph.PooledBufferCount == 1);
		for (int32 i < 5)
		{
			graph.BeginFrame(i % 2);
			graph.EndFrame();
		}
		Test.Assert(graph.PooledBufferCount == 0);
	}

	/// A pass record begun again keeps nothing of the pass it was: the last frame's condition
	/// does not skip this frame's pass.
	[Test]
	public static void APassRecordUsedAgainKeepsNothingOfItsLastPass()
	{
		let harness = scope Harness();
		let graph = scope RenderGraph(harness.Device);
		var ran = false;
		for (int32 frame < 2)
		{
			graph.SetOutputSize(64, 64);
			graph.BeginFrame(frame);
			let backbuffer = graph.ImportTarget("Backbuffer", harness.Backbuffer, harness.BackbufferView,
				ResourceState.Present);
			let skipped = frame == 0;
			graph.AddRenderPass("Draw", scope [&] (builder) =>
				{
					builder.SetColorTarget(0, backbuffer, .Clear, .Store);
					builder.NeverCull();
					if (skipped)
						builder.EnableIf(new () => false);
					builder.SetExecute(new [&ran] (encoder) => { ran = true; });
				});
			Test.Assert(graph.Compile() case .Ok);
			Test.Assert(graph.Execute(harness.Encoder) case .Ok);
			graph.EndFrame();
			Test.Assert(ran == !skipped, scope $"frame {frame}");
		}
		Test.Assert(graph.PassRecordsMade == 1);
	}

	/// The solver keeps its trackers between frames. One that tracked a texture whose layers
	/// disagreed starts the next frame's texture with its size and one state throughout.
	[Test]
	public static void AStateTrackerUsedAgainStartsAsANewOne()
	{
		let solver = scope BarrierSolver();
		let cascades = scope RenderGraphResource("Cascades", .Texture, .Imported);
		cascades.Texture = TextureHandle(9001, (1 << 24) | 1); // made up: the solver only keys on it
		cascades.TextureLayerCount = 4;
		var first = RenderGraphResource[1](cascades);
		solver.Reset(.(&first[0], 1));
		let tracker = solver.GetTextureTracker(cascades.Texture);
		Test.Assert(tracker != null);
		tracker.SetState(0, 1, 1, 1, .RenderTarget);
		Test.Assert(!tracker.IsUniform);

		let color = scope RenderGraphResource("Color", .Texture, .Transient);
		color.Texture = TextureHandle(9002, (1 << 24) | 1);
		color.TextureMipCount = 2;
		var next = RenderGraphResource[1](color);
		solver.Reset(.(&next[0], 1));

		let reused = solver.GetTextureTracker(color.Texture);
		Test.Assert(reused === tracker);
		Test.Assert(solver.GetTextureTracker(cascades.Texture) == null);
		Test.Assert(reused.IsUniform);
		Test.Assert(reused.UniformState == .Undefined);
		Test.Assert(reused.MipCount == 2);
		Test.Assert(reused.LayerCount == 1);
	}
}
