using System;
using Sedulous.Core;
using Sedulous.RHI;
using Samples.Framework;

namespace Samples.RHI.Sample001_Triangle;

/// A coloured triangle from a vertex buffer through a render pipeline.
///
/// The smallest thing that exercises the whole path: compile, upload, build a pipeline,
/// record a pass, submit, present.
class TriangleSample : SampleApp
{
	/// Position then colour, interleaved, one vertex per row.
	private static float[18] sVertexData = .(
		 0.0f,  0.5f, 0.0f,   1.0f, 0.0f, 0.0f,
		 0.5f, -0.5f, 0.0f,   0.0f, 1.0f, 0.0f,
		-0.5f, -0.5f, 0.0f,   0.0f, 0.0f, 1.0f);

	private BufferHandle mVertexBuffer = .Invalid;
	private ShaderModuleHandle mVertexShader = .Invalid;
	private ShaderModuleHandle mPixelShader = .Invalid;
	private BindGroupLayoutHandle mBindGroupLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private RenderPipelineHandle mPipeline = .Invalid;
	private ICommandPool mPool = null;
	private IFence mFence = null;
	private uint64 mFenceValue = 0;

	protected override StringView Title => "Sample001 - Triangle";

	protected override Result<void> OnInit()
	{
		if (!(LoadShader("Sample001_Triangle/Shader.hlsl", .Vertex,
			"VSMain", "TriangleVS") case .Ok(let vertexShader)))
			return .Err;
		mVertexShader = vertexShader;

		if (!(LoadShader("Sample001_Triangle/Shader.hlsl", .Fragment,
			"PSMain", "TrianglePS") case .Ok(let pixelShader)))
			return .Err;
		mPixelShader = pixelShader;

		if (CreateVertexBuffer() case .Err)
			return .Err;
		if (CreatePipeline() case .Err)
			return .Err;

		if (!(mDevice.CreateCommandPool(.Graphics) case .Ok(let pool)))
			return .Err;
		mPool = pool;
		if (!(mDevice.CreateFence(0) case .Ok(let fence)))
			return .Err;
		mFence = fence;

		return .Ok;
	}

	private Result<void> CreateVertexBuffer()
	{
		var desc = BufferDesc();
		desc.Size = sizeof(float) * sVertexData.Count;
		desc.Usage = .Vertex | .CopyDst;
		desc.Memory = .GpuOnly;
		desc.Label = "TriangleVB";
		if (!(mDevice.CreateBuffer(desc) case .Ok(let buffer)))
			return .Err;
		mVertexBuffer = buffer;

		// Device local memory cannot be written directly, so the data goes through a
		// staging batch. Submit BLOCKS, which is what a one time upload at startup wants.
		if (!(mGraphicsQueue.CreateTransferBatch() case .Ok(var batch)))
			return .Err;
		batch.WriteBuffer(mVertexBuffer, 0, .((uint8*)&sVertexData[0], (int)desc.Size));
		batch.Submit().IgnoreError();
		mGraphicsQueue.DestroyTransferBatch(ref batch);
		return .Ok;
	}

	private Result<void> CreatePipeline()
	{
		// The shaders bind nothing, but a pipeline still needs a layout to be built from.
		var bindGroupLayoutDesc = BindGroupLayoutDesc();
		bindGroupLayoutDesc.Label = "EmptyBGL";
		if (!(mDevice.CreateBindGroupLayout(bindGroupLayoutDesc) case .Ok(let bindGroupLayout)))
			return .Err;
		mBindGroupLayout = bindGroupLayout;

		var layouts = BindGroupLayoutHandle[1](mBindGroupLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = layouts;
		pipelineLayoutDesc.Label = "TrianglePL";
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		// Position at offset zero, colour twelve bytes later, both three floats.
		var attributes = VertexAttribute[2](
			.() { Format = .Float32x3, Offset = 0, ShaderLocation = 0 },
			.() { Format = .Float32x3, Offset = 12, ShaderLocation = 1 });
		var vertexLayout = VertexBufferLayout();
		vertexLayout.Stride = 24;
		vertexLayout.Attributes = attributes;

		var colorTarget = ColorTargetState();
		colorTarget.Format = mSwapChain.Format;
		colorTarget.WriteMask = .All;

		var buffers = VertexBufferLayout[1](vertexLayout);
		var targets = ColorTargetState[1](colorTarget);

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(mVertexShader, "VSMain", .Vertex);
		desc.Vertex.Buffers = buffers;
		var fragment = FragmentState();
		fragment.Shader = .(mPixelShader, "PSMain", .Fragment);
		fragment.Targets = targets;
		desc.Fragment = fragment;
		desc.Primitive.Topology = .TriangleList;
		desc.Label = "TrianglePipeline";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Err;
		mPipeline = pipeline;
		return .Ok;
	}

	protected override void OnRender()
	{
		// Waits for the PREVIOUS frame before reusing the pool, since resetting it while
		// the GPU is still reading its buffers is a use after free.
		if (mFenceValue > 0)
			mFence.Wait(mFenceValue);

		if (mSwapChain.AcquireNextImage() case .Err)
			return;

		mPool.Reset();
		if (!(mPool.CreateEncoder() case .Ok(var encoder)))
			return;

		// A freshly acquired image has undefined contents, so there is nothing to preserve.
		encoder.TransitionTexture(mSwapChain.CurrentTexture, .Undefined, .RenderTarget);

		var colorAttachment = ColorAttachment();
		colorAttachment.View = mSwapChain.CurrentTextureView;
		colorAttachment.LoadOp = .Clear;
		colorAttachment.StoreOp = .Store;
		colorAttachment.ClearValue = .(0.1f, 0.1f, 0.15f, 1.0f);

		var passDesc = RenderPassDesc();
		passDesc.ColorAttachments.Add(colorAttachment);

		let pass = encoder.BeginRenderPass(passDesc);
		pass.SetPipeline(mPipeline);
		pass.SetViewport(0, 0, (float)mWidth, (float)mHeight, 0, 1);
		pass.SetScissor(0, 0, mWidth, mHeight);
		pass.SetVertexBuffer(0, mVertexBuffer, 0);
		pass.Draw(3);
		pass.End();

		encoder.TransitionTexture(mSwapChain.CurrentTexture, .RenderTarget, .Present);

		let commandBuffer = encoder.Finish();
		mFenceValue++;
		var buffers = ICommandBuffer[1](commandBuffer);
		// The frame's submit names its swap chain, which is what waits on the image's acquire
		// and signals what the present waits for.
		mGraphicsQueue.SubmitFrame(buffers, mSwapChain, mFence, mFenceValue);

		mSwapChain.Present(mGraphicsQueue).IgnoreError();
		mPool.DestroyEncoder(ref encoder);
	}

	protected override void OnShutdown()
	{
		if (mFence != null)
			mDevice.DestroyFence(ref mFence);
		if (mPool != null)
			mDevice.DestroyCommandPool(ref mPool);
		if (mPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPipeline);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mBindGroupLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mBindGroupLayout);
		if (mPixelShader.IsValid)
			mDevice.DestroyShaderModule(ref mPixelShader);
		if (mVertexShader.IsValid)
			mDevice.DestroyShaderModule(ref mVertexShader);
		if (mVertexBuffer.IsValid)
			mDevice.DestroyBuffer(ref mVertexBuffer);
	}
}

class Program
{
	public static int Main(String[] args)
	{
		let app = scope TriangleSample();
		return app.Run(args);
	}
}
