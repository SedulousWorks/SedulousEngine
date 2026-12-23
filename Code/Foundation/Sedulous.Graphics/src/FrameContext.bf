using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.Graphics;

/// One window's hand off for one frame.
///
/// The HOST owns acquire, fence synchronisation, submit, present and the back buffer's
/// state transitions; a consumer records content into `Encoder` and nothing else. That
/// split is what lets a UI, a sample and a renderer share one presentation path.
struct FrameContext
{
	/// False means SKIP this window this frame: it is minimised, zero sized, the device
	/// is lost, or the acquire failed. Everything else here is meaningless when it is.
	public bool Valid = false;

	public RenderWindow Window = null;

	/// The device's ring index, 0 to FramesInFlight - 1. A consumer keys its own per
	/// frame resources on this.
	public uint32 FrameIndex = 0;

	/// The BACK BUFFER's size, not the live window's.
	///
	/// The two differ for a frame after a resize the host has not synced yet, and every
	/// viewport and scissor downstream has to agree with the attachment actually being
	/// rendered into: a viewport outside it is rejected, and on WebGPU that drops the
	/// whole command buffer rather than the one call.
	public uint32 Width = 0;
	public uint32 Height = 0;

	/// How the backbuffer's content is turned from the window's picture, clockwise (the window's
	/// RenderWindowDesc.PreRotate on a display that presents turned; else None), and the window's
	/// own size: the backbuffer's with its sides swapped on a quarter turn. The window's picture
	/// lands in the backbuffer at ContentFit.TurnPoint(point, PreRotation, window).
	public ContentRotation PreRotation = .None;
	public uint32 WindowWidth = 0;
	public uint32 WindowHeight = 0;

	/// The primary encoder, created by the host and already open.
	public ICommandEncoder Encoder = null;

	/// This frame's pool, for a consumer that wants a second encoder.
	public ICommandPool Pool = null;

	/// The fence this frame signals, with FenceValue, once the GPU has run it: what a consumer
	/// reading back something it recorded waits on, rather than on the whole GPU.
	public IFence Fence = null;
	public uint64 FenceValue = 0;

	public TextureHandle Backbuffer = .Invalid;
	public TextureViewHandle BackbufferView = .Invalid;
	/// The backbuffer viewed in its sRGB or UNORM twin (the window's swap chain asks for it);
	/// invalid where the device or surface could not. VG's Encoded blend space draws through it.
	public TextureViewHandle BackbufferAlternateView = .Invalid;

	private IRenderPassEncoder mPass = null;

	public this() {}

	/// Opens a pass that clears and targets the back buffer.
	///
	/// The common 2D and UI case. The Undefined to RenderTarget transition already
	/// happened in BeginFrame, so this is only the pass. A render graph driven renderer
	/// ignores it and records on Encoder directly.
	public IRenderPassEncoder BeginBackbufferPass(ClearColor clear) mut
	{
		return BeginBackbufferPass(clear, BackbufferView);
	}

	/// The same through a chosen view of the backbuffer (BackbufferAlternateView).
	public IRenderPassEncoder BeginBackbufferPass(ClearColor clear, TextureViewHandle view) mut
	{
		if (Encoder == null)
		{
			mPass = null;
			return null;
		}

		var colorAttachment = ColorAttachment();
		colorAttachment.View = view;
		colorAttachment.LoadOp = .Clear;
		colorAttachment.StoreOp = .Store;
		colorAttachment.ClearValue = clear;

		var passDesc = RenderPassDesc();
		passDesc.ColorAttachments.Add(colorAttachment);

		mPass = Encoder.BeginRenderPass(passDesc);
		return mPass;
	}

	public void EndBackbufferPass() mut
	{
		if (mPass != null)
		{
			mPass.End();
			mPass = null;
		}
	}

	/// Clears the back buffer and nothing else, for an app that wants a visible window
	/// without touching an RHI type.
	public void Clear(float r, float g, float b, float a = 1.0f) mut
	{
		BeginBackbufferPass(.(r, g, b, a));
		EndBackbufferPass();
	}
}
