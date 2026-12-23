using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using Sedulous.Image;

namespace Sedulous.VG;

/// The geometry and draw commands a context produces, for a renderer to consume.
///
/// The fields are public because the tessellation and clip code writes straight into them:
/// this is a buffer being filled, not an object with an invariant to protect.
class VGBatch
{
	private static int64 sNextRevision;

	public List<VGVertex> Vertices = new .() ~ delete _;
	public List<uint32> Indices = new .() ~ delete _;
	public List<VGCommand> Commands = new .() ~ delete _;
	/// Analytic boxes' vertices, six to a box, for Box mode commands (no indices).
	public List<VGBoxVertex> BoxVertices = new .() ~ delete _;
	/// Offscreen layers, in the order they were pushed (a child after its parent).
	public List<VGLayer> Layers = new .() ~ delete _;

	/// The textures commands refer to by index. NOT OWNED: the context manages their
	/// lifetime. By convention index zero is a one by one white texture, which is what
	/// lets a solid colour draw share the textured pipeline.
	public List<ImageData> Textures = new .() ~ delete _;

	/// Sources whose renderer side GPU cache entries must be DROPPED before this batch's
	/// textures are considered, such as an evicted gradient ramp.
	///
	/// Identity keys only. The renderer compares references and never dereferences them,
	/// because by the time it sees this list the object may already be gone.
	public List<ImageData> EvictedTextures = new .() ~ delete _;

	/// What a distance field command's shader needs for its screen space antialiasing: the
	/// spread in texels, and the atlas it was baked against.
	public float DistanceFieldPixelRange = 4.0f;
	public float DistanceFieldAtlasWidth = 512.0f;
	public float DistanceFieldAtlasHeight = 512.0f;

	private uint64 mRevision = NextRevision();

	/// Which content this is: unique among every batch, and new at each Clear. With the same
	/// revision and the same counts a batch holds the same geometry, so a renderer that uploaded it
	/// need not upload it again (a window whose GUI did not change draws its last batch again).
	/// Appending changes the counts; a writer that edits geometry in place after it was drawn calls
	/// MarkChanged.
	public uint64 Revision => mRevision;

	/// Says the geometry is no longer what was uploaded: an edit that leaves the counts alone.
	public void MarkChanged()
	{
		mRevision = NextRevision();
	}

	/// One counter for every batch in the process, so no two share a revision.
	private static uint64 NextRevision() => (uint64)Interlocked.Increment(ref sNextRevision);

	public Span<VGVertex> GetVertexData() => Vertices;
	public Span<uint32> GetIndexData() => Indices;

	public int CommandCount => Commands.Count;
	public int VertexCount => Vertices.Count;
	public int IndexCount => Indices.Count;

	public VGCommand GetCommand(int index) => Commands[index];

	/// The texture a command draws with, or null when it has none or names one that is not
	/// there.
	public ImageData GetTextureForCommand(int index)
	{
		let command = Commands[index];
		if ((command.TextureIndex >= 0) && (command.TextureIndex < Textures.Count))
			return Textures[command.TextureIndex];
		return null;
	}

	/// Empties everything for reuse, the TEXTURE LIST INCLUDED. The caller re-adds what it
	/// needs, starting with the white fallback at index zero.
	public void Clear()
	{
		MarkChanged();
		Vertices.Clear();
		Indices.Clear();
		Commands.Clear();
		BoxVertices.Clear();
		Layers.Clear();
		Textures.Clear();
		EvictedTextures.Clear();
	}

	public void Reserve(int vertexCount, int indexCount, int commandCount)
	{
		Vertices.Reserve(vertexCount);
		Indices.Reserve(indexCount);
		Commands.Reserve(commandCount);
	}

	/// Nothing to draw: no command, or no geometry of either kind. Geometry with no command is
	/// never submitted, and a command with no geometry draws nothing.
	public bool IsEmpty => Commands.IsEmpty || ((Vertices.IsEmpty || Indices.IsEmpty) && BoxVertices.IsEmpty);
}
