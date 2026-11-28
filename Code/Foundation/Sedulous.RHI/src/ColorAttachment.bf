namespace Sedulous.RHI;

/// One colour attachment of a render pass.
struct ColorAttachment
{
	public TextureViewHandle View = .Invalid;
	/// Where a multisampled attachment resolves to. Null means no resolve.
	public TextureViewHandle ResolveTarget = .Invalid;
	public LoadOp LoadOp = .Clear;
	public StoreOp StoreOp = .Store;
	public ClearColor ClearValue = ClearColor.Black;

	public this() {}
}
