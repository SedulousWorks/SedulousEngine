using System;
using Sedulous.RHI;

namespace Sedulous.Materials;

/// The predefined vertex layouts, as concrete RHI attributes and strides.
///
/// ONE place that says what a mesh vertex looks like. A renderer, a pipeline builder and a
/// geometry cook all read it here, so a layout change is one edit rather than three that
/// have to agree.
static class VertexLayouts
{
	private static VertexAttribute[1] cPositionOnly = .(
		.(.Float32x3, 0, 0));

	private static VertexAttribute[3] cPositionUVColor = .(
		.(.Float32x3, 0, 0), .(.Float32x2, 12, 1), .(.Float32x4, 20, 2));

	private static VertexAttribute[3] cMeshNoTangent = .(
		.(.Float32x3, 0, 0), .(.Float32x3, 12, 1), .(.Float32x2, 24, 2));

	/// Position, normal, uv, a packed colour, and a tangent whose fourth component carries
	/// the handedness.
	private static VertexAttribute[5] cMesh = .(
		.(.Float32x3, 0, 0), .(.Float32x3, 12, 1), .(.Float32x2, 24, 2),
		.(.Unorm8x4, 32, 3), .(.Float32x4, 36, 4));

	/// Position at location 0 and uv at location 2, the full mesh layout's locations, so a depth
	/// shader reads them by the same semantics from either stream.
	private static VertexAttribute[2] cDepthStream = .(
		.(.Float32x3, 0, 0), .(.Float32x2, 12, 2));

	/// Joints packed as two uint32s, then weights, at locations SIX and SEVEN, where the shaders
	/// pin them.
	private static VertexAttribute[2] cSkinningStream = .(
		.(.Uint32x2, 0, 6), .(.Float32x4, 8, 7));

	public static uint32 Stride(VertexLayoutType layout)
	{
		switch (layout)
		{
		case .None: return 0;
		case .PositionOnly: return 12;
		case .PositionUVColor: return 36;
		case .MeshNoTangent: return 32;
		case .Mesh: return 52;
		// A skinned mesh's buffer zero IS the static stream: the skinning data lives in a
		// SEPARATE buffer, which mirrors how a skinned mesh extends a static one in the
		// geometry module. So a skinned draw binds two vertex buffers.
		case .SkinnedMesh: return 52;
		// The caller supplies its own, so there is nothing predefined to report.
		case .Custom: return 0;
		case .DepthStream: return 20;
		}
	}

	public static Span<VertexAttribute> Attributes(VertexLayoutType layout)
	{
		switch (layout)
		{
		case .PositionOnly: return .(&cPositionOnly[0], cPositionOnly.Count);
		case .PositionUVColor: return .(&cPositionUVColor[0], cPositionUVColor.Count);
		case .MeshNoTangent: return .(&cMeshNoTangent[0], cMeshNoTangent.Count);
		case .Mesh, .SkinnedMesh: return .(&cMesh[0], cMesh.Count);
		case .DepthStream: return .(&cDepthStream[0], cDepthStream.Count);
		case .None, .Custom: return .();
		}
	}

	public static VertexBufferLayout BufferLayout(VertexLayoutType layout)
	{
		var result = VertexBufferLayout();
		result.Stride = Stride(layout);
		result.StepMode = .Vertex;
		result.Attributes = Attributes(layout);
		return result;
	}

	/// The skinning stream's stride. An instanced draw reads its per instance offsets from a
	/// storage buffer indexed by SV_InstanceID, not from an instance stepped stream: every such
	/// draw starts at instance nought, where SV_InstanceID counts from nought on every backend.
	public static uint32 SkinningStreamStride() => 24;

	public static Span<VertexAttribute> SkinningStreamAttributes()
		=> .(&cSkinningStream[0], cSkinningStream.Count);

	public static VertexBufferLayout SkinningStreamBufferLayout()
	{
		var result = VertexBufferLayout();
		result.Stride = SkinningStreamStride();
		result.StepMode = .Vertex;
		result.Attributes = SkinningStreamAttributes();
		return result;
	}
}
