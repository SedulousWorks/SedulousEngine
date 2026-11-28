#if !BF_PLATFORM_ANDROID
using System;
using wgpu_Beef;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// A view onto a texture: which mips, which layers, read as which format.
sealed class WebGpuTextureView : ITextureView
{
	private WGPUTextureView mHandle;
	private TextureViewDesc mDesc;
	/// By handle: a view outlives its texture's destroy without pointing at freed memory. What
	/// the texture was created with is kept beside it, for a pass that sizes itself from it.
	private TextureHandle mTexture;
	private TextureDesc mTextureDesc;

	public TextureViewDesc Desc => mDesc;
	/// The device's Describe answers this.
	public TextureViewDesc* DescPtr => &mDesc;
	public TextureHandle Texture => mTexture;
	public TextureDesc TextureDesc => mTextureDesc;
	public WGPUTextureView Handle => mHandle;

	public ~this()
	{
		if (mHandle != null)
		{
			wgpuTextureViewRelease(mHandle);
			mHandle = null;
		}
	}

	public Result<void> Initialize(WGPUTexture texture, TextureHandle owner, TextureDesc ownerDesc, TextureViewDesc desc)
	{
		mDesc = desc;
		mTexture = owner;
		mTextureDesc = ownerDesc;

		// A 1D array has no WebGPU spelling, so it fails here rather than silently
		// becoming something else.
		let dimension = WebGpuConversions.ToWgpuTextureViewDimension(desc.Dimension);
		if (dimension == .WGPUTextureViewDimension_Undefined)
			return .Err;

		WGPUTextureViewDescriptor wgpu = .();
		wgpu.label = WebGpuConversions.ToWgpuStringView(desc.Label);
		wgpu.format = WebGpuConversions.ToWgpuTextureFormat(desc.Format);
		wgpu.dimension = dimension;
		wgpu.baseMipLevel = desc.BaseMipLevel;
		wgpu.mipLevelCount = desc.MipLevelCount;
		wgpu.baseArrayLayer = desc.BaseArrayLayer;
		wgpu.arrayLayerCount = desc.ArrayLayerCount;
		wgpu.aspect = WebGpuConversions.ToWgpuTextureAspect(desc.Aspect);

		mHandle = wgpuTextureCreateView(texture, &wgpu);
		return (mHandle != null) ? .Ok : .Err;
	}
}

#endif // !BF_PLATFORM_ANDROID
