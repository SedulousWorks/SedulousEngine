#if !BF_PLATFORM_ANDROID
using Sedulous.RHI;

namespace Sedulous.RHI.WebGPU;

/// A device's buffers, textures, views and samplers by handle, each table freeing its objects
/// through the device. Encoders, bind groups and transfer batches look a handle up here as they
/// record; a stale handle answers null.
class WebGpuTables
{
	public ResourceTable<BufferTag, WebGpuBuffer> Buffers ~ delete _;
	public ResourceTable<TextureTag, WebGpuTexture> Textures ~ delete _;
	public ResourceTable<TextureViewTag, WebGpuTextureView> Views ~ delete _;
	public ResourceTable<SamplerTag, WebGpuSampler> Samplers ~ delete _;

	public this(SubmissionTracker tracker, void* context, SubmissionTracker.FreeFn buffer, SubmissionTracker.FreeFn texture,
		SubmissionTracker.FreeFn other)
	{
		Buffers = new .(tracker, buffer, context);
		Textures = new .(tracker, texture, context);
		Views = new .(tracker, other, context);
		Samplers = new .(tracker, other, context);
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
	public static WebGpuBuffer LookUp(WebGpuTables tables, BufferHandle handle) => (tables != null) ? tables.Buffers.Get(handle) : null;
	public static WebGpuTexture LookUp(WebGpuTables tables, TextureHandle handle) => (tables != null) ? tables.Textures.Get(handle) : null;
	public static WebGpuTextureView LookUp(WebGpuTables tables, TextureViewHandle handle) => (tables != null) ? tables.Views.Get(handle) : null;
	public static WebGpuSampler LookUp(WebGpuTables tables, SamplerHandle handle) => (tables != null) ? tables.Samplers.Get(handle) : null;
}

#endif // !BF_PLATFORM_ANDROID
