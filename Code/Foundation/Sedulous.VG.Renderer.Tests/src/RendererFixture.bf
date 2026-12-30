using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.VG.Renderer;

namespace Sedulous.VG.Renderer.Tests;

/// A null device, two shader modules, and a renderer brought up on them.
///
/// The modules carry no real code: the null backend takes whatever it is handed, and every
/// decision under test is about which pipeline and bind group a command picks rather than
/// about what a shader computes.
class RendererFixture
{
	public IBackend Backend;
	public IDevice Device;
	public ShaderModuleHandle VertexShader;
	public ShaderModuleHandle FragmentShader;
	public ShaderModuleHandle DistanceFieldShader;
	public ShaderModuleHandle GradRadialShader;
	public ShaderModuleHandle GradConicShader;
	public ShaderModuleHandle BoxShadowShader;
	public ShaderModuleHandle BoxVertexShader;
	public ShaderModuleHandle BoxFragmentShader;
	public ShaderModuleHandle LayerFragmentShader;
	public ShaderModuleHandle BlurVertexShader;
	public ShaderModuleHandle BlurFragmentShader;
	public ShaderModuleHandle ColorFragmentShader;
	public VGRenderer Renderer = new .() ~ delete _;

	public const int32 FrameCount = 2;

	/// How many textures the device holds live: a destroyed one leaves its table at once.
	public uint32 LiveTextures => ((NullDevice)Device).Textures.Count;

	public this(bool withStencil = false, bool withOptionalShaders = false)
	{
		Backend = NullRhi.CreateBackend();
		Device = Backend.EnumerateAdapters()[0].CreateDevice(.()).Value;

		VertexShader = CreateModule();
		FragmentShader = CreateModule();

		if (withOptionalShaders)
		{
			DistanceFieldShader = CreateModule();
			GradRadialShader = CreateModule();
			GradConicShader = CreateModule();
			BoxShadowShader = CreateModule();
			BoxVertexShader = CreateModule();
			BoxFragmentShader = CreateModule();
			LayerFragmentShader = CreateModule();
			BlurVertexShader = CreateModule();
			BlurFragmentShader = CreateModule();
			ColorFragmentShader = CreateModule();
		}

		var config = VGTargetConfig();
		if (withStencil)
			config.DepthStencilFormat = VGRenderer.PickStencilCapableFormat(Device, 1);

		Test.Assert(Renderer.Initialize(Device, VertexShader, FragmentShader, .BGRA8Unorm,
			FrameCount, DistanceFieldShader, GradRadialShader, GradConicShader, config,
			BoxShadowShader, BoxVertexShader, BoxFragmentShader) case .Ok);
	}

	private ShaderModuleHandle CreateModule()
	{
		uint8[4] code = .(1, 2, 3, 4);
		var desc = ShaderModuleDesc();
		desc.Label = "RendererFixture.CreateModule";
		desc.Code = .(&code[0], 4);
		desc.EntryPoint = "main";
		return Device.CreateShaderModule(desc).Value;
	}

	public ~this()
	{
		// The renderer holds pipelines and buffers built on the device, so it goes first.
		delete Renderer;
		Renderer = null;

		DestroyModule(ref ColorFragmentShader);
		DestroyModule(ref BlurFragmentShader);
		DestroyModule(ref BlurVertexShader);
		DestroyModule(ref LayerFragmentShader);
		DestroyModule(ref BoxFragmentShader);
		DestroyModule(ref BoxVertexShader);
		DestroyModule(ref BoxShadowShader);
		DestroyModule(ref GradConicShader);
		DestroyModule(ref GradRadialShader);
		DestroyModule(ref DistanceFieldShader);
		DestroyModule(ref FragmentShader);
		DestroyModule(ref VertexShader);

		if (Device != null)
			Device.Destroy();
		if (Backend != null)
		{
			Backend.Destroy();
			delete Backend;
		}
	}

	private void DestroyModule(ref ShaderModuleHandle module)
	{
		if (module.IsValid)
			Device.DestroyShaderModule(ref module);
		module = .Invalid;
	}
}
