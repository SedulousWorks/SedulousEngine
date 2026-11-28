namespace Sedulous.RHI;

/// A backend's view into a subset of a texture's mip levels and array layers.
///
/// It lives in its device's table: everything outside the backend names it by TextureViewHandle
/// and asks the device what it was created with (Describe) and what it is of (TextureOf).
interface ITextureView
{
	TextureViewDesc Desc { get; }
}
