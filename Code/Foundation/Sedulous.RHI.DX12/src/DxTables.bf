#if BF_PLATFORM_WINDOWS
using Sedulous.RHI;

namespace Sedulous.RHI.DX12;

/// A device's buffers, textures, views and samplers by handle, each table freeing its objects
/// through the device. Encoders, bind groups and transfer batches look a handle up here as they
/// record; a stale handle answers null.
class DxTables
{
	public ResourceTable<BufferTag, DxBuffer> Buffers ~ delete _;
	public ResourceTable<TextureTag, DxTexture> Textures ~ delete _;
	public ResourceTable<TextureViewTag, DxTextureView> Views ~ delete _;
	public ResourceTable<SamplerTag, DxSampler> Samplers ~ delete _;

	public this(SubmissionTracker tracker, void* context, SubmissionTracker.FreeFn buffer, SubmissionTracker.FreeFn texture,
		SubmissionTracker.FreeFn view, SubmissionTracker.FreeFn sampler)
	{
		Buffers = new .(tracker, buffer, context);
		Textures = new .(tracker, texture, context);
		Views = new .(tracker, view, context);
		Samplers = new .(tracker, sampler, context);
	}

	/// Frees what is still in them; views before the textures they are of.
	public void FreeAll()
	{
		Samplers.FreeAll();
		Views.FreeAll();
		Textures.FreeAll();
		Buffers.FreeAll();
	}

	/// The object a handle names in `tables`, or null for a stale handle or no tables.
	public static DxBuffer LookUp(DxTables tables, BufferHandle handle) => (tables != null) ? tables.Buffers.Get(handle) : null;
	public static DxTexture LookUp(DxTables tables, TextureHandle handle) => (tables != null) ? tables.Textures.Get(handle) : null;
	public static DxTextureView LookUp(DxTables tables, TextureViewHandle handle) => (tables != null) ? tables.Views.Get(handle) : null;
	public static DxSampler LookUp(DxTables tables, SamplerHandle handle) => (tables != null) ? tables.Samplers.Get(handle) : null;
}

#endif // BF_PLATFORM_WINDOWS
