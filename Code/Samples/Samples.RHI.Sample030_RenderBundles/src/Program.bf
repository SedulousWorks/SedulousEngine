using System;
using Sedulous.Core;
using Sedulous.RHI;
using Samples.Framework;

namespace Samples.RHI.Sample030_RenderBundles;

/// A triangle recorded into a RENDER BUNDLE and executed from a pass.
///
/// A bundle is a reusable piece of a pass: the draws are recorded once and then replayed
/// without re-issuing each command. A pass that executes bundles declares that its body
/// comes from them, which is what lets a backend implement them as secondary command
/// buffers.
class RenderBundlesSample : SampleApp
{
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

	protected override StringView Title => "Sample030 - Render Bundles";

	protected override Result<void> OnInit()
	{
		if (!(LoadShader("Sample030_RenderBundles/Shader.hlsl", .Vertex,
			"VSMain", "BundleVS") case .Ok(let vertexShader)))
			return .Err;
		mVertexShader = vertexShader;
		if (!(LoadShader("Sample030_RenderBundles/Shader.hlsl", .Fragment,
			"PSMain", "BundlePS") case .Ok(let pixelShader)))
			return .Err;
		mPixelShader = pixelShader;

		var vertexDesc = BufferDesc();
		vertexDesc.Size = sizeof(float) * sVertexData.Count;
		vertexDesc.Usage = .Vertex | .CopyDst;
		vertexDesc.Memory = .GpuOnly;
		if (!(mDevice.CreateBuffer(vertexDesc) case .Ok(let vertexBuffer)))
			return .Err;
		mVertexBuffer = vertexBuffer;

		if (!(mGraphicsQueue.CreateTransferBatch() case .Ok(var batch)))
			return .Err;
		batch.WriteBuffer(mVertexBuffer, 0,
			.((uint8*)&sVertexData[0], sizeof(float) * sVertexData.Count));
		batch.Submit().IgnoreError();
		mGraphicsQueue.DestroyTransferBatch(ref batch);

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

	private Result<void> CreatePipeline()
	{
		var bindGroupLayoutDesc = BindGroupLayoutDesc();
		if (!(mDevice.CreateBindGroupLayout(bindGroupLayoutDesc) case .Ok(let bindGroupLayout)))
			return .Err;
		mBindGroupLayout = bindGroupLayout;

		var layouts = BindGroupLayoutHandle[1](mBindGroupLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = layouts;
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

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

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Err;
		mPipeline = pipeline;
		return .Ok;
	}

	protected override void OnRender()
	{
		if (mFenceValue > 0)
			mFence.Wait(mFenceValue);
		if (mSwapChain.AcquireNextImage() case .Err)
			return;

		mPool.Reset();
		if (!(mPool.CreateEncoder() case .Ok(var encoder)))
			return;

		encoder.TransitionTexture(mSwapChain.CurrentTexture, .Undefined, .RenderTarget);

		// The bundle declares the formats and size it will be replayed against, because a
		// backend recording it as a secondary buffer has to know them BEFORE the pass it
		// will run inside has begun.
		var bundleDesc = RenderBundleDesc();
		bundleDesc.ColorFormats[0] = mSwapChain.Format;
		bundleDesc.ColorFormatCount = 1;
		bundleDesc.Width = mWidth;
		bundleDesc.Height = mHeight;
		bundleDesc.Label = "TriangleBundle";

		IRenderBundle bundle = null;
		if (let bundleEncoder = encoder.CreateRenderBundleEncoder(bundleDesc))
		{
			bundleEncoder.SetPipeline(mPipeline);
			bundleEncoder.SetVertexBuffer(0, mVertexBuffer, 0);
			bundleEncoder.Draw(3);
			bundle = bundleEncoder.Finish();
		}

		var colorAttachment = ColorAttachment();
		colorAttachment.View = mSwapChain.CurrentTextureView;
		colorAttachment.LoadOp = .Clear;
		colorAttachment.StoreOp = .Store;
		colorAttachment.ClearValue = .(0.1f, 0.1f, 0.15f, 1.0f);

		var passDesc = RenderPassDesc();
		passDesc.ColorAttachments.Add(colorAttachment);
		// The pass body comes from BUNDLES rather than from inline commands, which the
		// pass has to declare up front.
		passDesc.Contents = .SecondaryCommandBuffers;

		let pass = encoder.BeginRenderPass(passDesc);
		// Viewport and scissor still come from the PASS: a bundle inherits no dynamic
		// state, so setting them inside it would not carry.
		pass.SetViewport(0, 0, (float)mWidth, (float)mHeight, 0, 1);
		pass.SetScissor(0, 0, mWidth, mHeight);
		if (bundle != null)
		{
			var bundles = IRenderBundle[1](bundle);
			pass.ExecuteBundles(bundles);
		}
		pass.End();

		encoder.TransitionTexture(mSwapChain.CurrentTexture, .RenderTarget, .Present);

		let commandBuffer = encoder.Finish();
		mFenceValue++;
		var buffers = ICommandBuffer[1](commandBuffer);
		mGraphicsQueue.SubmitFrame(buffers, mSwapChain, mFence, mFenceValue);
		mSwapChain.Present(mGraphicsQueue).IgnoreError();
		mPool.DestroyEncoder(ref encoder);
	}

	protected override void OnShutdown()
	{
		if (mFence != null) mDevice.DestroyFence(ref mFence);
		if (mPool != null) mDevice.DestroyCommandPool(ref mPool);
		if (mPipeline.IsValid) mDevice.DestroyRenderPipeline(ref mPipeline);
		if (mPipelineLayout.IsValid) mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mBindGroupLayout.IsValid) mDevice.DestroyBindGroupLayout(ref mBindGroupLayout);
		if (mVertexBuffer.IsValid) mDevice.DestroyBuffer(ref mVertexBuffer);
		if (mPixelShader.IsValid) mDevice.DestroyShaderModule(ref mPixelShader);
		if (mVertexShader.IsValid) mDevice.DestroyShaderModule(ref mVertexShader);
	}
}

class Program
{
	public static int Main(String[] args)
	{
		let app = scope RenderBundlesSample();
		return app.Run(args);
	}
}
