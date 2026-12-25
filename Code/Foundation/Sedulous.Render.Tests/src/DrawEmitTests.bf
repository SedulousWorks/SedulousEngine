using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// EmitDraw with an encoder's DrawEmitState: a run of draws records only what differs from the draw
/// before (the pipeline, each bind group with its dynamic offset, the cut-out push, the streams), a
/// new pipeline sets everything again, and a fresh state (a new encoder or bundle) starts empty.
class DrawEmitTests
{
	/// Counts what a run of draws records.
	class CountingEncoder : IRenderCommandEncoder
	{
		public int Pipelines = 0;
		public int[4] Groups = .();
		public int Pushes = 0;
		public int VertexBuffers = 0;
		public int IndexBuffers = 0;
		public int Draws = 0;

		public int Binds => Pipelines + Groups[0] + Groups[1] + Groups[2] + Groups[3] + Pushes + VertexBuffers + IndexBuffers;

		public void SetPipeline(RenderPipelineHandle pipeline) { Pipelines++; }
		public void SetBindGroup(uint32 index, BindGroupHandle group, Span<uint32> dynamicOffsets) { Groups[index]++; }
		public void SetPushConstants(ShaderStage stages, uint32 offset, uint32 size, void* data) { Pushes++; }
		public void SetVertexBuffer(uint32 slot, BufferHandle buffer, uint64 offset) { VertexBuffers++; }
		public void SetIndexBuffer(BufferHandle buffer, IndexFormat format, uint64 offset) { IndexBuffers++; }
		public void Draw(uint32 vertexCount, uint32 instanceCount, uint32 firstVertex, uint32 firstInstance) {}
		public void DrawIndexed(uint32 indexCount, uint32 instanceCount, uint32 firstIndex, int32 baseVertex, uint32 firstInstance) { Draws++; }
		public void DrawIndirect(BufferHandle buffer, uint64 offset, uint32 drawCount, uint32 stride) {}
		public void DrawIndexedIndirect(BufferHandle buffer, uint64 offset, uint32 drawCount, uint32 stride) {}
	}

	private static ResolvedDraw Sphere()
	{
		var draw = ResolvedDraw();
		draw.Pso = .(1, 1);
		draw.ViewSet = .(10, 1);
		draw.ViewDynamic = true;
		draw.ViewOffset = 256;
		draw.DrawSet = .(11, 1);
		draw.DrawDynamic = true;
		draw.DrawOffset = 0;
		draw.MaterialSet = .(12, 1);
		draw.ClusterSet = .(13, 1);
		draw.VertexBuffer0 = .(20, 1);
		draw.VertexBuffer1 = .(21, 1);
		draw.IndexBuffer = .(22, 1);
		draw.IndexCount = 36;
		return draw;
	}

	[Test]
	public static void ARunOfDrawsRecordsOnlyWhatDiffersFromTheDrawBefore()
	{
		let encoder = scope CountingEncoder();
		var state = DrawEmitState();
		let first = Sphere();
		DrawEmitter.EmitDraw(encoder, first, ref state);
		Test.Assert(encoder.Binds == 8, "pipeline, four groups, two vertex streams, the index stream");
		Test.Assert(encoder.Draws == 1);

		// The same draw again: nothing to bind.
		DrawEmitter.EmitDraw(encoder, first, ref state);
		Test.Assert(encoder.Binds == 8);
		Test.Assert(encoder.Draws == 2);

		// Another object of the same material: its draw group's dynamic offset moves, nothing else.
		var second = first;
		second.DrawOffset = 256;
		DrawEmitter.EmitDraw(encoder, second, ref state);
		Test.Assert(encoder.Groups[1] == 2);
		Test.Assert(encoder.Binds == 9);

		// Another material on the same pipeline: its group, nothing else.
		var third = second;
		third.MaterialSet = .(30, 1);
		DrawEmitter.EmitDraw(encoder, third, ref state);
		Test.Assert(encoder.Groups[2] == 2);
		Test.Assert(encoder.Binds == 10);

		// A cut-out on the same pipeline is pushed once for its threshold.
		var cut = third;
		cut.AlphaThreshold = 0.5f;
		DrawEmitter.EmitDraw(encoder, cut, ref state);
		DrawEmitter.EmitDraw(encoder, cut, ref state);
		Test.Assert(encoder.Pushes == 1);
		cut.AlphaThreshold = 0.25f;
		DrawEmitter.EmitDraw(encoder, cut, ref state);
		Test.Assert(encoder.Pushes == 2);
		Test.Assert(encoder.Draws == 7);
	}

	[Test]
	public static void ANewPipelineSetsEverythingAgainAndANewEncoderStartsEmpty()
	{
		let encoder = scope CountingEncoder();
		var state = DrawEmitState();
		var draw = Sphere();
		DrawEmitter.EmitDraw(encoder, draw, ref state);
		Test.Assert(encoder.Binds == 8);

		// Its layout may differ, so nothing bound under the last pipeline is trusted.
		draw.Pso = .(2, 1);
		DrawEmitter.EmitDraw(encoder, draw, ref state);
		Test.Assert(encoder.Binds == 16);

		// A bundle inherits no bindings: its own state sets them all.
		let bundle = scope CountingEncoder();
		var bundleState = DrawEmitState();
		DrawEmitter.EmitDraw(bundle, draw, ref bundleState);
		Test.Assert(bundle.Binds == 8);

		// A draw without an index buffer or a pipeline records nothing and leaves the state alone.
		DrawEmitter.EmitDraw(bundle, ResolvedDraw(), ref bundleState);
		DrawEmitter.EmitDraw(bundle, draw, ref bundleState);
		Test.Assert(bundle.Binds == 8);
		Test.Assert(bundle.Draws == 2);
	}

	private static int32 Run(InstancedDrawMerger merger, BindGroupHandle material, float threshold)
	{
		let draws = merger.Open();
		var draw = Sphere();
		draw.MaterialSet = material;
		draw.AlphaThreshold = threshold;
		draw.DrawOffset = 999; // a run's own offset and count are not compared
		draw.InstanceCount = 999;
		draws.Add(draw);
		return merger.Join();
	}

	/// Runs that record the same commands join, their instances one draw's; a cut-out, or another
	/// threshold, keeps its own.
	[Test]
	public static void RunsThatRecordTheSameCommandsJoinTheirInstancesOneDraws()
	{
		let merger = scope InstancedDrawMerger();
		// Two materials whose depth draws bind nothing of theirs: one group. A cut-out keeps its
		// own, and so does a different cut-out threshold.
		let a = Run(merger, .Invalid, -1.0f);
		let b = Run(merger, .Invalid, -1.0f);
		let cut = Run(merger, .(40, 1), 0.5f);
		let cutOther = Run(merger, .(40, 1), 0.25f);
		Test.Assert(a == b);
		Test.Assert(cut != a);
		Test.Assert(cutOther != cut);
		Test.Assert(merger.GroupCount == 3);

		// Instances land in each group's place in the order they came; a group placed nowhere
		// draws nothing.
		merger.Add(a, MeshDrawOffsets(1, 0, 0, 0.0f));
		merger.Add(cut, MeshDrawOffsets(2, 0, 0, 0.0f));
		merger.Add(b, MeshPickDrawOffsets(3, 0, 7, 8));
		merger.Add(cutOther, MeshDrawOffsets(4, 0, 0, 0.0f));
		Test.Assert(merger.CountOf(a) == 2);
		MeshDrawOffsets[2] joined = .();
		MeshDrawOffsets[1] lone = .();
		merger.Place(a, &joined, 512);
		merger.Place(cut, &lone, 1024);
		let outDraws = scope System.Collections.List<ResolvedDraw>();
		Test.Assert(merger.Emit(outDraws) == 2);
		Test.Assert(outDraws.Count == 2);
		Test.Assert(outDraws[0].DrawOffset == 512);
		Test.Assert(outDraws[0].InstanceCount == 2);
		Test.Assert(outDraws[1].DrawOffset == 1024);
		Test.Assert(outDraws[1].InstanceCount == 1);
		Test.Assert(joined[0].InstanceIndex == 1);
		Test.Assert(joined[1].InstanceIndex == 3);
		Test.Assert(lone[0].InstanceIndex == 2);

		// A run that resolved to nothing joins nothing.
		merger.Open();
		Test.Assert(merger.Join() == -1);
		Test.Assert(merger.JoinLast() == -1);

		// Where the order is seen a run joins only the group before it, not one further back.
		merger.Clear();
		int32 Next(BindGroupHandle material)
		{
			let draws = merger.Open();
			var draw = Sphere();
			draw.MaterialSet = material;
			draws.Add(draw);
			return merger.JoinLast();
		}
		BindGroupHandle other = .(41, 1);
		Test.Assert(Next(.Invalid) == 0);
		Test.Assert(Next(.Invalid) == 0);
		Test.Assert(Next(other) == 1);
		Test.Assert(Next(.Invalid) == 2);
		Test.Assert(merger.GroupCount == 3);
	}
}
