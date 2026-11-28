using Sedulous.RHI;

namespace Sedulous.RenderGraph;

/// A GPU object waiting to be destroyed.
///
/// A resource the frame just finished with may still be referenced by commands that are in
/// flight, so it is destroyed a whole buffering cycle later rather than now.
struct DeferredDeletion
{
	public TextureHandle Texture = .Invalid;
	public TextureViewHandle View = .Invalid;
	/// A second view of the same texture, which is the depth only one.
	public TextureViewHandle SecondView = .Invalid;
	public BufferHandle Buffer = .Invalid;

	public this() {}

	public void Execute(IDevice device) mut
	{
		if (device == null)
			return;

		if (SecondView.IsValid)
			device.DestroyTextureView(ref SecondView);
		if (View.IsValid)
			device.DestroyTextureView(ref View);
		if (Texture.IsValid)
			device.DestroyTexture(ref Texture);
		if (Buffer.IsValid)
			device.DestroyBuffer(ref Buffer);
	}
}
