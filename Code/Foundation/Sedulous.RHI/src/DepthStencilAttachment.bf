namespace Sedulous.RHI;

/// The depth stencil attachment of a render pass.
///
/// Depth and stencil carry their own load and store ops because a pass commonly clears one
/// and preserves the other.
struct DepthStencilAttachment
{
	public TextureViewHandle View = .Invalid;

	public LoadOp DepthLoadOp = .Clear;
	public StoreOp DepthStoreOp = .Store;
	/// One, being the far plane under the usual Less test.
	/// The far plane, so the first fragment anywhere wins: see Depth.
	public float DepthClearValue = Depth.ClearValue;
	/// Declares the pass will not WRITE depth, which lets the same texture be sampled while
	/// it is attached.
	public bool DepthReadOnly = false;

	public LoadOp StencilLoadOp = .Clear;
	public StoreOp StencilStoreOp = .Store;
	public uint32 StencilClearValue = 0;
	public bool StencilReadOnly = false;

	public this() {}
}
