using Sedulous.RHI;

namespace Sedulous.RHI.Null;

class NullTexture : ITexture
{
	private TextureDesc mDesc;

	public TextureDesc Desc => mDesc;
	/// The device's Describe answers this.
	public TextureDesc* DescPtr => &mDesc;

	public void Initialize(TextureDesc desc) => mDesc = desc;
}
