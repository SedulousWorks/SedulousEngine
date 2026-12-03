namespace Sedulous.Shaders;

/// Compile time permutation bits.
///
/// Each set flag becomes a `#define` prepended before the compile, so a shader `#ifdef`s
/// features into specialised, branch free permutations rather than branching at runtime.
///
/// Render state, blending, culling and depth, is NOT here: that is the material layer's
/// pipeline configuration. These are only the bits that change the CODE.
enum ShaderFlags : uint32
{
	case None = 0;
	case Skinned = 1;
	case Instanced = 2;
	case AlphaTest = 4;
	case NormalMap = 8;
	case Emissive = 16;
	case VertexColors = 32;
	case ReceiveShadows = 64;
	/// Forward MRT: the stage also writes a view space normal and motion.
	case GBuffer = 128;
	/// A vertex sway driven by the material's Wind group (the Wind effect, wind.hlsli).
	case Wind = 256;
	/// Terrain: a holed chunk's fragments discard against the bilinear hole mask.
	case Holes = 512;
	/// A faded mesh: its fragments discard by a screen door pattern (a cutaway).
	case Dither = 1024;
	/// A depth only pass reading the mesh's slim position + uv stream
	/// (VertexLayoutType.DepthStream) instead of the full 52 byte vertex.
	case DepthStream = 2048;
	/// Nothing in the view reads motion vectors: the forward family's vertex stage passes on
	/// no clip positions for them and the G-buffer pass writes no motion. Absent from a stage's
	/// variants, the stage keeps its motion, so a shader that does not declare it works as it
	/// did; a shader declares it in both stages or neither.
	case NoMotion = 4096;
}
