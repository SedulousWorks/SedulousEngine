using System;
using Sedulous.RHI;

namespace Sedulous.Render;

/// What one encoder has bound so far, so a run of draws records only what differs from the draw
/// before it: the pipeline, each bind group with its dynamic offset, the cut-out push, the streams.
///
/// It belongs to ONE encoder and starts empty with it: a render bundle inherits no bindings, so a
/// state carried over from another encoder would skip a bind the new one needs. A local of the
/// recording loop, it keeps emission free of shared state, so bundles still record in parallel.
struct DrawEmitState
{
	public struct Group
	{
		public BindGroupHandle Bound = .Invalid;
		public uint32 Offset = 0;
		public bool Dynamic = false;
		public bool IsBound = false;

		public this() {}

		/// Takes the group, answering whether it has to be set.
		public bool Take(BindGroupHandle group, bool dynamic, uint32 offset) mut
		{
			if (IsBound && (Bound == group) && (Dynamic == dynamic) && (!dynamic || (Offset == offset)))
				return false;
			Bound = group;
			Dynamic = dynamic;
			Offset = offset;
			IsBound = true;
			return true;
		}
	}

	public struct Stream
	{
		public BufferHandle Buffer = .Invalid;
		public uint64 Offset = 0;
		public bool IsBound = false;

		public this() {}

		/// Takes the stream, answering whether it has to be set.
		public bool Take(BufferHandle buffer, uint64 offset) mut
		{
			if (IsBound && (Buffer == buffer) && (Offset == offset))
				return false;
			Buffer = buffer;
			Offset = offset;
			IsBound = true;
			return true;
		}
	}

	public RenderPipelineHandle Pso = .Invalid;
	public bool HasPipeline = false;
	public Group View = .();
	public Group Draw = .();
	public Group Material = .();
	public Group Cluster = .();
	public float AlphaThreshold = 0.0f;
	public bool HasAlphaThreshold = false;
	public Stream Vertex0 = .();
	public Stream Vertex1 = .();
	public Stream Index = .();
	public IndexFormat IndexFormat = .UInt32;

	public this() {}

	/// Takes the pipeline, answering whether it has to be set. A new pipeline forgets EVERYTHING
	/// else: its layout may differ, which can disturb the groups and constants bound under the last
	/// one, and a backend may take the vertex stride from it.
	public bool TakePipeline(RenderPipelineHandle pso) mut
	{
		if (HasPipeline && (Pso == pso))
			return false;
		this = .();
		Pso = pso;
		HasPipeline = true;
		return true;
	}

	public bool TakeAlphaThreshold(float threshold) mut
	{
		if (HasAlphaThreshold && (AlphaThreshold == threshold))
			return false;
		AlphaThreshold = threshold;
		HasAlphaThreshold = true;
		return true;
	}

	public bool TakeIndex(BufferHandle buffer, uint64 offset, IndexFormat format) mut
	{
		let changed = Index.Take(buffer, offset) || (IndexFormat != format);
		IndexFormat = format;
		return changed;
	}
}

/// Replaying resolved draws into a command sink.
static class DrawEmitter
{
	/// Emits one resolved draw into any recording surface, a live pass or an off thread bundle
	/// alike, recording only what `state`, the encoder's own, says differs from the draw before.
	///
	/// PURE COMMAND EMISSION: it touches no shared state, so several of these can run at once, each
	/// encoder with its own state. A draw with no pipeline or no indices is skipped rather than
	/// recorded, since the path is indexed only.
	public static void EmitDraw(IRenderCommandEncoder encoder, ResolvedDraw draw, ref DrawEmitState state)
	{
		if ((!draw.Pso.IsValid) || (!draw.IndexBuffer.IsValid))
			return;

		if (state.TakePipeline(draw.Pso))
			encoder.SetPipeline(draw.Pso);

		if (draw.ViewSet.IsValid && state.View.Take(draw.ViewSet, draw.ViewDynamic, draw.ViewOffset))
		{
			if (draw.ViewDynamic)
			{
				var offset = draw.ViewOffset;
				encoder.SetBindGroup(0, draw.ViewSet, .(&offset, 1));
			}
			else
			{
				encoder.SetBindGroup(0, draw.ViewSet);
			}
		}

		if (draw.DrawSet.IsValid && state.Draw.Take(draw.DrawSet, draw.DrawDynamic, draw.DrawOffset))
		{
			if (draw.DrawDynamic)
			{
				var offset = draw.DrawOffset;
				encoder.SetBindGroup(1, draw.DrawSet, .(&offset, 1));
			}
			else
			{
				encoder.SetBindGroup(1, draw.DrawSet);
			}
		}

		if (draw.MaterialSet.IsValid && state.Material.Take(draw.MaterialSet, false, 0))
			encoder.SetBindGroup(2, draw.MaterialSet);
		if (draw.ClusterSet.IsValid && state.Cluster.Take(draw.ClusterSet, false, 0))
			encoder.SetBindGroup(3, draw.ClusterSet);
		if ((draw.AlphaThreshold >= 0.0f) && state.TakeAlphaThreshold(draw.AlphaThreshold))
		{
			var push = GpuCutoutPush();
			push.AlphaThreshold = draw.AlphaThreshold;
			encoder.SetPushConstants(.Fragment, 0, sizeof(GpuCutoutPush), &push);
		}

		if (draw.VertexBuffer0.IsValid && state.Vertex0.Take(draw.VertexBuffer0, draw.VertexOffset0))
			encoder.SetVertexBuffer(0, draw.VertexBuffer0, draw.VertexOffset0);
		if (draw.VertexBuffer1.IsValid && state.Vertex1.Take(draw.VertexBuffer1, draw.VertexOffset1))
			encoder.SetVertexBuffer(1, draw.VertexBuffer1, draw.VertexOffset1);

		if (state.TakeIndex(draw.IndexBuffer, draw.IndexOffset, draw.IndexFormat))
			encoder.SetIndexBuffer(draw.IndexBuffer, draw.IndexFormat, draw.IndexOffset);
		encoder.DrawIndexed(draw.IndexCount, draw.InstanceCount);
	}
}
