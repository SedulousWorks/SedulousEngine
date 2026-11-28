namespace Sedulous.RHI;

/// A backend's GPU texture (1D, 2D or 3D, with mip levels and array layers).
///
/// It lives in its device's table: everything outside the backend names it by TextureHandle and
/// asks the device what it was created with (Describe).
interface ITexture
{
	TextureDesc Desc { get; }
}
