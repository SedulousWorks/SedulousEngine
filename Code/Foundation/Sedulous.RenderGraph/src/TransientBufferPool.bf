using System;
using System.Collections;
using Sedulous.RHI;

namespace Sedulous.RenderGraph;

/// Keeps GPU buffers alive between frames so the transient buffers reuse them, as the texture
/// pool does for targets: a frame's transient buffers were made and destroyed every frame.
///
/// Matching is by the exact size and usage, and an entry nothing has asked for in
/// MaxUnusedFrames frames is let go. The graph's buffers are written on the GPU's queue (no usage
/// maps them), so a buffer reused the next frame is ordered after the frame that used it last.
class TransientBufferPool
{
	private struct PooledBuffer
	{
		public RGBufferDesc Desc;
		public BufferHandle Buffer;
		public int32 UnusedFrames;

		public this(RGBufferDesc desc, BufferHandle buffer)
		{
			Desc = desc;
			Buffer = buffer;
			UnusedFrames = 0;
		}
	}

	private IDevice mDevice;
	private List<PooledBuffer> mPool = new .() ~ delete _;

	public int32 MaxUnusedFrames = 4;

	public this(IDevice device)
	{
		mDevice = device;
	}

	public ~this()
	{
		DestroyAll();
	}

	public int Count => mPool.Count;

	/// Takes a matching buffer out of the pool; true if there was one.
	public bool TryAcquire(RGBufferDesc desc, out BufferHandle outBuffer)
	{
		for (int i < mPool.Count)
		{
			if ((mPool[i].Desc.Size != desc.Size) || (mPool[i].Desc.Usage != desc.Usage))
				continue;

			outBuffer = mPool[i].Buffer;
			mPool.RemoveAt(i);
			return true;
		}

		outBuffer = .Invalid;
		return false;
	}

	public void ReturnToPool(RGBufferDesc desc, BufferHandle buffer)
	{
		mPool.Add(.(desc, buffer));
	}

	/// Ages the pool, freeing whatever has gone unwanted for longer than MaxUnusedFrames.
	public void EndFrame()
	{
		for (int i = mPool.Count - 1; i >= 0; i--)
		{
			var entry = mPool[i];
			entry.UnusedFrames++;
			mPool[i] = entry;

			if (entry.UnusedFrames <= MaxUnusedFrames)
				continue;

			mDevice.DestroyBuffer(ref entry.Buffer);
			mPool.RemoveAt(i);
		}
	}

	public void DestroyAll()
	{
		for (var entry in ref mPool)
			mDevice.DestroyBuffer(ref entry.Buffer);
		mPool.Clear();
	}
}
