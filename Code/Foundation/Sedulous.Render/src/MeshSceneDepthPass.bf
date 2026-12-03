namespace Sedulous.Render;

/// Which depth only pass a mesh scene's batches are drawn into (Renderer.ResolveMeshSceneDepth).
enum MeshSceneDepthPass : uint8
{
	/// The camera's depth prepass: opaque meshes only.
	case Prepass;
	/// A cascade or a local tile: opaque and masked casters, culled against the light's frustum.
	case Shadow;
	/// The pick ids: opaque and masked, each instance writing its entity.
	case Pick;
}
