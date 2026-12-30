using Sedulous.RHI;

namespace Sedulous.Render;

/// One entry of the sprite renderer's pipeline cache, which is keyed by target format, blend
/// mode and whether it distorts: an in scene sprite draws into the scene while a post tone mapping one draws
/// into the final image, both within a single frame.
struct SpritePipelineEntry
{
	public RenderPipelineHandle Pipeline = .Invalid;
	public TextureFormat Format = .Undefined;
	public bool Additive = false;
	/// Draws offsets into the view's distortion image rather than colour.
	public bool Distorts = false;
	/// Writes encoded colour, for a pass that blends encoded.
	public bool Encoded = false;
	/// What the shader's version was when this was built, so a hot reload rebuilds it.
	public uint64 ShaderVersion = 0;

	public this() {}
}
