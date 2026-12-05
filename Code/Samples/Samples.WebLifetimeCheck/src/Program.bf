using System;
using Sedulous.RHI;
using Sedulous.RHI.WebGPU;
using Sedulous.Shell;
using Sedulous.Shell.Web;

namespace Samples.WebLifetimeCheck;

/// In a browser, GPU resources destroyed while work still uses them stay alive for that work.
///
/// The WebGPU backend frees a destroyed buffer, texture, view or sampler at once, releasing its
/// reference, on the ground that what recorded and submitted work uses holds references of its
/// own. This app tests that every frame. It makes a texture, its view, a sampler, a uniform buffer
/// and a bind group, records a full screen draw that samples them, and then destroys them: on even
/// frames right after recording, before the frame's commands are submitted, and on odd frames at
/// the start of the next frame, after the submit and before the browser has run it. If the browser
/// did not keep them, it reports "Destroyed ... used in a submit" (or a lost device) to the console
/// and the frame is dropped. The app logs its frame count; a clean console beside it is the pass.
///
/// The wasm32 build writes dist/Samples.WebLifetimeCheck.html, .js and .wasm; open the .html in a
/// WebGPU browser over https.
class Program
{
	/// A full screen triangle sampling the frame's texture, tinted by its uniform. Bindings are the
	/// WebGPU backend's shifted ones: uniforms from 0, textures from 100, samplers from 300.
	private const String LifetimeWgsl = """
		struct Tint { color : vec4f };
		@group(0) @binding(0) var<uniform> tint : Tint;
		@group(0) @binding(100) var image : texture_2d<f32>;
		@group(0) @binding(300) var imageSampler : sampler;

		struct VSOut {
			@builtin(position) position : vec4f,
			@location(0) uv : vec2f,
		};
		@vertex fn vs(@builtin(vertex_index) index : u32) -> VSOut {
			var corners = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
			var out : VSOut;
			out.position = vec4f(corners[index], 0.0, 1.0);
			out.uv = corners[index] * vec2f(0.5, -0.5) + vec2f(0.5, 0.5);
			return out;
		}
		@fragment fn fs(in : VSOut) -> @location(0) vec4f {
			return textureSample(image, imageSampler, in.uv * 4.0) * tint.color;
		}
		""";

	private const uint32 cImageSize = 8;
	private const uint32 cReportEvery = 300;

	/// What one frame makes and destroys.
	private struct FrameSet
	{
		public TextureHandle Texture;
		public TextureViewHandle View;
		public SamplerHandle Sampler;
		public BufferHandle Tint;
		public BindGroupHandle Group;
	}

	private static WebShell sShell;
	private static IBackend sBackend;
	private static IDevice sDevice;
	private static ISurface sSurface;
	private static ISwapChain sSwapChain;
	private static ICommandPool sPool;
	private static ShaderModuleHandle sShader;
	private static BindGroupLayoutHandle sLayout;
	private static PipelineLayoutHandle sPipelineLayout;
	private static RenderPipelineHandle sPipeline;
	/// Last frame's set: submitted, and the browser may not have run it yet.
	private static FrameSet sSubmitted;
	private static uint32 sFrames;

	public static int Main(String[] args)
	{
		sShell = new WebShell();
		let window = sShell.MainWindow;
		if (window == null)
		{
			Console.Error.WriteLine("WebLifetimeCheck: the shell produced no canvas");
			return 1;
		}
		if (!(WebGpuRhi.CreateBackend() case .Ok(let backend)))
		{
			Console.Error.WriteLine("WebLifetimeCheck: no WebGPU. A recent Chrome or Edge is needed.");
			return 1;
		}
		sBackend = backend;
		let native = window.Native;
		if (!(sBackend.CreateSurface(native.Window, native.Display, .Web) case .Ok(let surface)))
		{
			Console.Error.WriteLine("WebLifetimeCheck: the canvas surface could not be created");
			return 1;
		}
		sSurface = surface;
		let adapters = sBackend.EnumerateAdapters();
		if (adapters.IsEmpty)
		{
			Console.Error.WriteLine("WebLifetimeCheck: no adapters - nothing to check");
			return 1;
		}
		if (!(adapters[0].CreateDevice(.()) case .Ok(let device)))
		{
			Console.Error.WriteLine("WebLifetimeCheck: no device - nothing to check");
			return 1;
		}
		sDevice = device;

		var desc = SwapChainDesc();
		desc.Width = window.Width;
		desc.Height = window.Height;
		desc.Format = .BGRA8Unorm;
		desc.PresentMode = .Fifo;
		desc.BufferCount = 2;
		desc.Label = "canvas";
		if (!(sDevice.CreateSwapChain(sSurface, desc) case .Ok(let swapChain)))
		{
			Console.Error.WriteLine("WebLifetimeCheck: the swap chain could not be created");
			return 1;
		}
		sSwapChain = swapChain;
		if (!(sDevice.CreateCommandPool(.Graphics) case .Ok(let pool)))
			return 1;
		sPool = pool;

		if (CreatePipeline() case .Err)
			Console.Error.WriteLine("WebLifetimeCheck: no pipeline, clearing only");

		// The browser owns the cadence; see WebRunner for why this cannot be a loop.
		EmscriptenHtml5.emscripten_set_main_loop_arg(=> Frame, null, 0, 0);
		return 0;
	}

	/// In the swap chain's format, which the browser picks (RGBA or BGRA).
	private static Result<void> CreatePipeline()
	{
		var moduleDesc = ShaderModuleDesc();
		moduleDesc.Code = .((uint8*)LifetimeWgsl.Ptr, LifetimeWgsl.Length);
		moduleDesc.Label = "LifetimeCheckWGSL";
		if (!(sDevice.CreateShaderModule(moduleDesc) case .Ok(let shader)))
			return .Err;
		sShader = shader;

		var entries = BindGroupLayoutEntry[3](
			BindGroupLayoutEntry.UniformBuffer(0, .Fragment),
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));
		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = entries;
		layoutDesc.Label = "LifetimeCheckBGL";
		if (!(sDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		sLayout = layout;

		var sets = BindGroupLayoutHandle[1](sLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = sets;
		pipelineLayoutDesc.Label = "LifetimeCheckPL";
		if (!(sDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		sPipelineLayout = pipelineLayout;

		var colorTarget = ColorTargetState();
		colorTarget.Format = sSwapChain.Format;
		colorTarget.WriteMask = .All;
		var targets = ColorTargetState[1](colorTarget);
		var fragment = FragmentState();
		fragment.Shader = .(sShader, "fs", .Fragment);
		fragment.Targets = targets;
		var pipelineDesc = RenderPipelineDesc();
		pipelineDesc.Layout = sPipelineLayout;
		pipelineDesc.Vertex.Shader = .(sShader, "vs", .Vertex);
		pipelineDesc.Fragment = fragment;
		pipelineDesc.Primitive.Topology = .TriangleList;
		pipelineDesc.Label = "LifetimeCheckPipeline";
		if (!(sDevice.CreateRenderPipeline(pipelineDesc) case .Ok(let pipeline)))
			return .Err;
		sPipeline = pipeline;
		return .Ok;
	}

	private static void Frame(void* userData)
	{
		sShell.ProcessEvents();
		if (!sShell.IsRunning)
		{
			Destroy(ref sSubmitted);
			EmscriptenHtml5.emscripten_cancel_main_loop();
			return;
		}
		if (!(sSwapChain.AcquireNextImage() case .Ok))
			return;

		// Last frame's set was submitted and the browser may not have run it yet.
		Destroy(ref sSubmitted);

		var set = FrameSet();
		let made = (sPipeline.IsValid) && Make(ref set);

		if (!(sPool.CreateEncoder() case .Ok(var encoder)))
		{
			Destroy(ref set);
			return;
		}
		var colorAttachment = ColorAttachment();
		colorAttachment.View = sSwapChain.CurrentTextureView;
		colorAttachment.LoadOp = .Clear;
		colorAttachment.StoreOp = .Store;
		colorAttachment.ClearValue = .(0.05f, 0.06f, 0.10f, 1.0f);
		var passDesc = RenderPassDesc();
		passDesc.ColorAttachments.Add(colorAttachment);
		let pass = encoder.BeginRenderPass(passDesc);
		if (made)
		{
			pass.SetPipeline(sPipeline);
			pass.SetBindGroup(0, set.Group);
			pass.SetViewport(0, 0, sSwapChain.Width, sSwapChain.Height);
			pass.SetScissor(0, 0, sSwapChain.Width, sSwapChain.Height);
			pass.Draw(3);
		}
		pass.End();
		encoder.TransitionTexture(sSwapChain.CurrentTexture, .RenderTarget, .Present);

		// Even frames: gone before the commands that use them are submitted.
		if ((sFrames & 1) == 0)
			Destroy(ref set);
		else
			sSubmitted = set;

		let commands = encoder.Finish();
		if (commands != null)
		{
			let queue = sDevice.GetQueue(.Graphics);
			var buffers = ICommandBuffer[1](commands);
			queue.Submit(buffers);
			sSwapChain.Present(queue).IgnoreError();
		}
		sPool.DestroyEncoder(ref encoder);

		sFrames++;
		if (made && ((sFrames % cReportEvery) == 0))
			Console.WriteLine(scope $"[lifetime-check] {sFrames} frames drawn with resources destroyed before their commands ran");
	}

	/// A checker whose colours turn with the frame, its view and a sampler, a tint, and the group
	/// that binds them.
	private static bool Make(ref FrameSet set)
	{
		var textureDesc = TextureDesc();
		textureDesc.Width = cImageSize;
		textureDesc.Height = cImageSize;
		textureDesc.Format = .RGBA8Unorm;
		textureDesc.Usage = .Sampled | .CopyDst;
		textureDesc.Label = "lifetime.image";
		if (!(sDevice.CreateTexture(textureDesc) case .Ok(let texture)))
			return false;
		set.Texture = texture;

		uint8[cImageSize * cImageSize * 4] pixels = .();
		let turn = (uint8)(sFrames * 3);
		for (uint32 y < cImageSize)
		{
			for (uint32 x < cImageSize)
			{
				let light = ((x + y) & 1) == 0;
				let p = (int)((y * cImageSize + x) * 4);
				pixels[p] = light ? turn : 40;
				pixels[p + 1] = light ? 200 : 40;
				pixels[p + 2] = light ? (uint8)(255 - turn) : 60;
				pixels[p + 3] = 255;
			}
		}
		let queue = sDevice.GetQueue(.Graphics);
		if (queue == null)
		{
			Destroy(ref set);
			return false;
		}
		if (!(queue.CreateTransferBatch() case .Ok(var batch)))
		{
			Destroy(ref set);
			return false;
		}
		TextureDataLayout layout = .();
		layout.BytesPerRow = cImageSize * 4;
		layout.RowsPerImage = cImageSize;
		batch.WriteTexture(set.Texture, .(&pixels[0], pixels.Count), layout, .(cImageSize, cImageSize, 1));
		batch.Submit().IgnoreError();
		queue.DestroyTransferBatch(ref batch);

		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Nearest;
		samplerDesc.MagFilter = .Nearest;
		var tintDesc = BufferDesc();
		tintDesc.Size = 16;
		tintDesc.Usage = .Uniform;
		tintDesc.Memory = .CpuToGpu;
		tintDesc.Label = "lifetime.tint";
		if (!(sDevice.CreateTextureView(set.Texture, .()) case .Ok(let view)))
		{
			Destroy(ref set);
			return false;
		}
		set.View = view;
		if (!(sDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
		{
			Destroy(ref set);
			return false;
		}
		set.Sampler = sampler;
		if (!(sDevice.CreateBuffer(tintDesc) case .Ok(let tint)))
		{
			Destroy(ref set);
			return false;
		}
		set.Tint = tint;
		if (let mapped = (float*)sDevice.Map(set.Tint))
		{
			for (int i < 4)
				mapped[i] = 1.0f;
			sDevice.FlushRange(set.Tint, 0, 16);
			sDevice.Unmap(set.Tint);
		}

		var groupEntries = BindGroupEntry[3](
			BindGroupEntry.BufferEntry(set.Tint, 0, 16),
			BindGroupEntry.TextureEntry(set.View),
			BindGroupEntry.SamplerEntry(set.Sampler));
		var groupDesc = BindGroupDesc();
		groupDesc.Layout = sLayout;
		groupDesc.Entries = groupEntries;
		groupDesc.Label = "lifetime.group";
		if (!(sDevice.CreateBindGroup(groupDesc) case .Ok(let group)))
		{
			Destroy(ref set);
			return false;
		}
		set.Group = group;
		return true;
	}

	private static void Destroy(ref FrameSet set)
	{
		if (set.Group != null)
			sDevice.DestroyBindGroup(ref set.Group);
		sDevice.DestroyBuffer(ref set.Tint);
		sDevice.DestroySampler(ref set.Sampler);
		sDevice.DestroyTextureView(ref set.View);
		sDevice.DestroyTexture(ref set.Texture);
		set = .();
	}
}
