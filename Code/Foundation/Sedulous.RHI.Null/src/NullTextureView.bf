using Sedulous.RHI;

namespace Sedulous.RHI.Null;

class NullTextureView : ITextureView
{
	private TextureViewDesc mDesc;
	/// By handle: a view outlives its texture's destroy without pointing at freed memory.
	private TextureHandle mTexture;

	public TextureViewDesc Desc => mDesc;
	/// The device's Describe answers this.
	public TextureViewDesc* DescPtr => &mDesc;
	public TextureHandle Texture => mTexture;

	public void Initialize(TextureHandle texture, TextureViewDesc desc)
	{
		mTexture = texture;
		mDesc = desc;
	}
}
