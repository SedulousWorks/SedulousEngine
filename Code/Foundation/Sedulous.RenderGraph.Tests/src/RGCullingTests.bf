using System;
using System.Collections;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using internal Sedulous.RenderGraph;

namespace Sedulous.RenderGraph.Tests;

/// Culling, dependency building and ordering: the whole of compile, with no device.
class RGCullingTests
{
	private static int32 OrderOf(RenderGraph graph, StringView name)
	{
		for (int i < graph.Passes.Length)
		{
			if (graph.Passes[i].Name == name)
				return graph.Passes[i].ExecutionOrder;
		}
		return -1;
	}

	private static bool IsCulled(RenderGraph graph, StringView name)
	{
		for (let pass in graph.Passes)
		{
			if (pass.Name == name)
				return pass.IsCulled;
		}
		return true;
	}

	/// A pass nothing consumes is CULLED: the work would go into a texture that is thrown
	/// away.
	[Test]
	public static void APassNothingConsumesIsCulled()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let unused = graph.CreateTransient("Unused", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("Orphan", scope (builder) =>
			{
				builder.SetColorTarget(0, unused, .Clear, .Store);
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(IsCulled(graph, "Orphan"));
		Test.Assert(graph.CulledPassCount == 1);
	}

	[Test]
	public static void NeverCullKeepsAPass()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let unused = graph.CreateTransient("Unused", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("Kept", scope (builder) =>
			{
				builder.SetColorTarget(0, unused, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(!IsCulled(graph, "Kept"));
		Test.Assert(graph.CulledPassCount == 0);
	}

	/// A pass that does something the graph CANNOT SEE says so, and is kept for the same
	/// reason.
	[Test]
	public static void SideEffectsKeepAPass()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);

		graph.AddComputePass("Readback", scope (builder) => { builder.HasSideEffects(); });

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(!IsCulled(graph, "Readback"));
	}

	/// A live pass keeps ALIVE whatever produced what it reads, and that propagates back up
	/// the chain until it settles.
	[Test]
	public static void CullingPropagatesBackwardThroughTheChain()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let first = graph.CreateTransient("First", .(TextureFormat.RGBA8Unorm));
		let second = graph.CreateTransient("Second", .(TextureFormat.RGBA8Unorm));
		let final = graph.CreateTransient("Final", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("A", scope (builder) =>
			{
				builder.SetColorTarget(0, first, .Clear, .Store);
			});
		graph.AddRenderPass("B", scope (builder) =>
			{
				builder.ReadTexture(first);
				builder.SetColorTarget(0, second, .Clear, .Store);
			});
		graph.AddRenderPass("C", scope (builder) =>
			{
				builder.ReadTexture(second);
				builder.SetColorTarget(0, final, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(!IsCulled(graph, "A"), "kept because B needs it");
		Test.Assert(!IsCulled(graph, "B"));
		Test.Assert(!IsCulled(graph, "C"));
	}

	/// A pass writing an IMPORTED resource that was promised a final state stays: the promise
	/// is to whoever owns that resource rather than to the graph.
	[Test]
	public static void APromisedFinalStateKeepsItsWriter()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let backbuffer = graph.ImportTarget("Backbuffer", .Invalid, .Invalid, ResourceState.Present);

		graph.AddRenderPass("Present", scope (builder) =>
			{
				builder.SetColorTarget(0, backbuffer, .Clear, .Store);
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(!IsCulled(graph, "Present"));
	}

	// ---- dependencies ----

	/// A read depends on the pass that WROTE what it reads, which is what turns declarations
	/// into an order.
	[Test]
	public static void AReaderIsOrderedAfterItsWriter()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let color = graph.CreateTransient("Color", .(TextureFormat.RGBA8Unorm));
		let output = graph.CreateTransient("Output", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("Writer", scope (builder) =>
			{
				builder.SetColorTarget(0, color, .Clear, .Store);
			});
		graph.AddRenderPass("Reader", scope (builder) =>
			{
				builder.ReadTexture(color);
				builder.SetColorTarget(0, output, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(graph.ExecutionOrder.Length == 2);
		Test.Assert(OrderOf(graph, "Writer") < OrderOf(graph, "Reader"));
	}

	/// Several readers of one resource all follow the writer, and none of them depends on
	/// each other.
	[Test]
	public static void SeveralReadersAllFollowTheWriter()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let shared = graph.CreateTransient("Shared", .(TextureFormat.RGBA8Unorm));
		let firstOut = graph.CreateTransient("FirstOut", .(TextureFormat.RGBA8Unorm));
		let secondOut = graph.CreateTransient("SecondOut", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("Writer", scope (builder) =>
			{
				builder.SetColorTarget(0, shared, .Clear, .Store);
			});
		graph.AddRenderPass("ReaderA", scope (builder) =>
			{
				builder.ReadTexture(shared);
				builder.SetColorTarget(0, firstOut, .Clear, .Store);
				builder.NeverCull();
			});
		graph.AddRenderPass("ReaderB", scope (builder) =>
			{
				builder.ReadTexture(shared);
				builder.SetColorTarget(0, secondOut, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(OrderOf(graph, "Writer") < OrderOf(graph, "ReaderA"));
		Test.Assert(OrderOf(graph, "Writer") < OrderOf(graph, "ReaderB"));
	}

	/// Writes to DIFFERENT subresources are independent, and a reader of the whole resource
	/// still comes after both.
	[Test]
	public static void SubresourceWritesAreIndependentAndTheReaderComesLast()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);

		var desc = RGTextureDesc(TextureFormat.Depth32Float, 1024, 1024);
		desc.ArrayLayerCount = 4;
		let cascades = graph.CreateTransient("Cascades", desc);
		let output = graph.CreateTransient("Output", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("Cascade0", scope (builder) =>
			{
				builder.SetDepthTarget(cascades, .Clear, .Store, Depth.ClearValue, .(0, 1, 0, 1));
			});
		graph.AddRenderPass("Cascade1", scope (builder) =>
			{
				builder.SetDepthTarget(cascades, .Clear, .Store, Depth.ClearValue, .(0, 1, 1, 1));
			});
		graph.AddRenderPass("Shade", scope (builder) =>
			{
				builder.SampleDepth(cascades);
				builder.SetColorTarget(0, output, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(OrderOf(graph, "Shade") > OrderOf(graph, "Cascade0"));
		Test.Assert(OrderOf(graph, "Shade") > OrderOf(graph, "Cascade1"));

		// Neither cascade waits on the other: they touch different layers.
		for (let pass in graph.Passes)
		{
			if (pass.Name == "Cascade1")
				Test.Assert(pass.Dependencies.IsEmpty);
		}
	}

	/// LOADING an attachment is a read, so it orders after whoever wrote it even though the
	/// pass declared no read at all.
	[Test]
	public static void LoadingAnAttachmentOrdersAfterItsWriter()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let color = graph.CreateTransient("Color", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("Clear", scope (builder) =>
			{
				builder.SetColorTarget(0, color, .Clear, .Store);
			});
		graph.AddRenderPass("Overlay", scope (builder) =>
			{
				builder.SetColorTarget(0, color, .Load, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(OrderOf(graph, "Clear") < OrderOf(graph, "Overlay"));
	}

	/// The same for depth.
	[Test]
	public static void LoadingADepthAttachmentOrdersAfterItsWriter()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let depth = graph.CreateTransient("Depth", .(TextureFormat.Depth32Float));

		graph.AddRenderPass("Prepass", scope (builder) =>
			{
				builder.SetDepthTarget(depth, .Clear, .Store);
			});
		graph.AddRenderPass("Forward", scope (builder) =>
			{
				builder.SetDepthTarget(depth, .Load, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(OrderOf(graph, "Prepass") < OrderOf(graph, "Forward"));
	}

	/// A chain of writers and readers comes out in one order.
	[Test]
	public static void AChainOrdersEndToEnd()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let a = graph.CreateTransient("A", .(TextureFormat.RGBA8Unorm));
		let b = graph.CreateTransient("B", .(TextureFormat.RGBA8Unorm));
		let c = graph.CreateTransient("C", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("First", scope (builder) =>
			{
				builder.SetColorTarget(0, a, .Clear, .Store);
			});
		graph.AddRenderPass("Second", scope (builder) =>
			{
				builder.ReadTexture(a);
				builder.SetColorTarget(0, b, .Clear, .Store);
			});
		graph.AddRenderPass("Third", scope (builder) =>
			{
				builder.ReadTexture(b);
				builder.SetColorTarget(0, c, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(OrderOf(graph, "First") < OrderOf(graph, "Second"));
		Test.Assert(OrderOf(graph, "Second") < OrderOf(graph, "Third"));
	}

	/// An EXPLICIT dependency orders two passes that share no resource at all.
	[Test]
	public static void AnExplicitDependencyOrdersUnrelatedPasses()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);

		let first = graph.AddComputePass("First", scope (builder) => { builder.HasSideEffects(); });
		graph.AddComputePass("Second", scope (builder) =>
			{
				builder.DependsOn(first);
				builder.HasSideEffects();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(OrderOf(graph, "First") < OrderOf(graph, "Second"));
	}

	/// A CYCLE is a declaration error, and compiling says so rather than running some of it.
	[Test]
	public static void ACycleFailsToCompile()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);

		let first = graph.AddComputePass("First", scope (builder) => { builder.HasSideEffects(); });
		let second = graph.AddComputePass("Second", scope (builder) =>
			{
				builder.DependsOn(first);
				builder.HasSideEffects();
			});

		// Close the loop by hand: no builder can express this, which is the point.
		graph.Passes[0].Dependencies.Add(second);

		Test.Assert(graph.Compile() case .Err);
	}

	/// A pass that overwrites a resource comes after the earlier passes that read it (write after
	/// read), even with no inputs of its own and the reader waiting on something else: here the
	/// reader waits on "Lit" while "Overwrite" is free to run at once.
	[Test]
	public static void ALaterOverwriteWaitsForAnEarlierReader()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let lit = graph.CreateTransient("Lit", .(TextureFormat.RGBA8Unorm));
		let history = graph.ImportTarget("History", .Invalid, .Invalid);
		let output = graph.CreateTransient("Out", .(TextureFormat.RGBA8Unorm));

		graph.AddRenderPass("Light", scope (builder) =>
			{
				builder.SetColorTarget(0, lit, .Clear, .Store);
				builder.NeverCull();
			});
		graph.AddRenderPass("Resolve", scope (builder) =>
			{
				builder.ReadTexture(lit);
				builder.ReadTexture(history); // last frame's content
				builder.SetColorTarget(0, output, .Clear, .Store);
				builder.NeverCull();
			});
		graph.AddRenderPass("Overwrite", scope (builder) =>
			{
				builder.SetColorTarget(0, history, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(graph.ExecutionOrder.Length == 3);
		Test.Assert(OrderOf(graph, "Light") < OrderOf(graph, "Resolve"));
		Test.Assert(OrderOf(graph, "Resolve") < OrderOf(graph, "Overwrite"));
	}

	/// Two passes that overwrite one resource keep their declared order (write after write), so
	/// the later declaration's content is what follows: the first writer waits on "Input", the
	/// second does not.
	[Test]
	public static void TwoOverwritesOfOneResourceKeepTheirDeclaredOrder()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		let input = graph.CreateTransient("Input", .(TextureFormat.RGBA8Unorm));
		let target = graph.ImportTarget("Target", .Invalid, .Invalid);

		graph.AddRenderPass("MakeInput", scope (builder) =>
			{
				builder.SetColorTarget(0, input, .Clear, .Store);
				builder.NeverCull();
			});
		graph.AddRenderPass("FirstWrite", scope (builder) =>
			{
				builder.ReadTexture(input);
				builder.SetColorTarget(0, target, .Clear, .Store);
				builder.NeverCull();
			});
		graph.AddRenderPass("SecondWrite", scope (builder) =>
			{
				builder.SetColorTarget(0, target, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(graph.ExecutionOrder.Length == 3);
		Test.Assert(OrderOf(graph, "MakeInput") < OrderOf(graph, "FirstWrite"));
		Test.Assert(OrderOf(graph, "FirstWrite") < OrderOf(graph, "SecondWrite"));
	}

	/// A reader of a range written in parts depends on every part's writer, not the nearest
	/// alone: three cascades a layer each, read whole, leave the reader unordered against the
	/// first two when only the nearest writer is taken.
	[Test]
	public static void AReaderOfARangeWrittenInPartsDependsOnEveryPartsWriter()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		var desc = RGTextureDesc(TextureFormat.Depth32Float, 1024, 1024);
		desc.ArrayLayerCount = 4;
		let atlas = graph.CreateTransient("ShadowAtlas", desc);
		StringView[3] names = .("Cascade0", "Cascade1", "Cascade2");
		for (uint32 layer < 3) // three cascades, a layer each; layer 3 never written
		{
			graph.AddRenderPass(names[layer], scope (builder) =>
				{
					builder.SetDepthTarget(atlas, .Clear, .Store, Depth.ClearValue, .(0, 1, layer, 1));
					builder.NeverCull();
				});
		}
		graph.AddRenderPass("Forward", scope (builder) =>
			{
				builder.SampleDepth(atlas);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		let forward = graph.Passes[3];
		Test.Assert(forward.Name == "Forward");
		bool[3] needs = .(false, false, false);
		for (let dependency in forward.Dependencies)
		{
			if (dependency.Index < 3)
				needs[(int)dependency.Index] = true;
		}
		Test.Assert(needs[0], "the first cascade's writer");
		Test.Assert(needs[1], "the second's");
		Test.Assert(needs[2], "and the nearest");
	}

	/// A reader of mip 2 to the end keeps the writer of mip 2: culling read a count of 0 ("to the
	/// end") against one mip, so a read from mip 2 onward met no writer past mip 0 and the pass that
	/// wrote mip 2 was culled.
	[Test]
	public static void AReaderOfMip2ToTheEndKeepsTheWriterOfMip2()
	{
		let graph = scope RenderGraph(null);
		graph.BeginFrame(0);
		var desc = RGTextureDesc(TextureFormat.RGBA16Float, 64, 64);
		desc.MipLevelCount = 4;
		let pyramid = graph.CreateTransient("Pyramid", desc);
		let output = graph.CreateTransient("Out", RGTextureDesc(TextureFormat.RGBA8Unorm));

		graph.AddComputePass("WriteMip2", scope (builder) =>
			{
				builder.WriteStorage(pyramid, .(2, 1, 0, 1));
			});
		graph.AddRenderPass("ReadFromMip2", scope (builder) =>
			{
				builder.ReadTexture(pyramid, .(2, 0, 0, 1));
				builder.SetColorTarget(0, output, .Clear, .Store);
				builder.NeverCull();
			});

		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(graph.CulledPassCount == 0);
	}

	/// A chain of `length` passes, each reading what the one before it wrote, the last one kept.
	private static void DeclareChain(RenderGraph graph, int length)
	{
		graph.BeginFrame(0);
		var previous = RGHandle.Invalid;
		for (int i < length)
		{
			let written = graph.CreateTransient("Target", RGTextureDesc(TextureFormat.RGBA8Unorm));
			graph.AddRenderPass("Pass", scope [&] (builder) =>
				{
					if (previous.IsValid)
						builder.ReadTexture(previous);
					builder.SetColorTarget(0, written, .Clear, .Store);
					if (i + 1 == length)
						builder.NeverCull();
				});
			previous = written;
		}
	}

	/// Compiling happens every frame, so the lists it works in are kept: compiling again makes
	/// none.
	[Test]
	public static void CompilingAgainMakesNoNewLists()
	{
		let graph = scope RenderGraph(null);
		DeclareChain(graph, 6);
		Test.Assert(graph.Compile() case .Ok);
		let made = graph.CompileListsMade;
		Test.Assert(made > 0);
		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(graph.CompileListsMade == made, scope $"{graph.CompileListsMade} lists made against {made}");
		DeclareChain(graph, 4);
		Test.Assert(graph.Compile() case .Ok);
		Test.Assert(graph.CompileListsMade == made, "a shorter frame makes none either");
	}

	/// What is kept from a longer frame is not read by a shorter one, nor the other way.
	[Test]
	public static void AFrameOfAnotherLengthOrdersItsOwnPasses()
	{
		let graph = scope RenderGraph(null);
		int[3] lengths = .(5, 2, 7);
		for (let length in lengths)
		{
			DeclareChain(graph, length);
			Test.Assert(graph.Compile() case .Ok);
			Test.Assert(graph.CulledPassCount == 0);
			Test.Assert(graph.ExecutionOrder.Length == length);
			for (int i < length)
			{
				Test.Assert(graph.ExecutionOrder[i] == (int32)i);
				Test.Assert(graph.Passes[i].Dependencies.Count == ((i == 0) ? 0 : 1));
			}
		}
	}
}
