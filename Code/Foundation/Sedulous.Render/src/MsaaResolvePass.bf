using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Resolves the multisampled depth and auxiliary targets down to single sampled ones.
///
/// The post effects read a normal, a velocity and a depth per PIXEL rather than per sample,
/// so a multisampled view has to hand them a resolved copy. This takes the FIRST SAMPLE of
/// each rather than averaging: averaging a depth or a normal across an edge produces a value
/// that describes neither surface.
///
/// One instance serves every view, since the pipeline does not depend on the view.
class MsaaResolvePass
{
	private IDevice mDevice;
	private ShaderSystem mShaders;

	private BindGroupLayoutHandle mLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	/// One pipeline per depth format: each declared pass resolves with the pipeline it was
	/// declared with, whatever views later in the frame ask for.
	private struct Pipeline
	{
		public TextureFormat Depth;
		public RenderPipelineHandle Handle;
	}
	private List<Pipeline> mPipelines = new .() ~ delete _;
	/// The shader version they were built at (hot reload).
	private uint64 mPipelineShaderVersion = 0;

	/// Keyed by the depth view, rebuilt when ANY of the five inputs is a different view or
	/// texture: a transient is reallocated between frames, and checking depth alone kept
	/// another frame's normal, velocity or material bound.
	private BindGroupCache<5> mBindGroups = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders)
	{
		mDevice = device;
		mShaders = shaders;
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// Five MULTISAMPLED textures and no sampler: the shader loads a given sample rather
		// than filtering, which is the only thing that makes sense across an edge. The normal,
		// velocity, material and depth, then the diffuse albedo screen space GI reads.
		var entries = BindGroupLayoutEntry[5](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.SampledTexture(1, .Fragment),
			BindGroupLayoutEntry.SampledTexture(2, .Fragment),
			BindGroupLayoutEntry.SampledTexture(3, .Fragment),
			BindGroupLayoutEntry.SampledTexture(4, .Fragment));

		for (int i < 5)
		{
			entries[i].TextureMultisampled = true;
			// A multisampled binding may not declare a FILTERABLE sample type: every one of
			// these is loaded rather than sampled, so unfilterable is both required and
			// correct. One backend tolerates the other spelling; the other rejects it.
			entries[i].TextureSampleType = .UnfilterableFloat;
		}

		var layoutDesc = BindGroupLayoutDesc();
		layoutDesc.Entries = .(&entries[0], 5);
		if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
			return .Err;
		mLayout = layout;

		var layouts = BindGroupLayoutHandle[1](mLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		// The pipeline itself is built lazily, keyed on the scene's depth format, so a host
		// using a different one still gets a valid pipeline.
		return .Ok;
	}

	/// Declares the resolve into fresh single sampled transients. Invalid handles mean no
	/// pass was emitted.
	public MsaaResolveOutputs DeclareResolve(RenderGraph graph, RGHandle msaaDepth,
		RGHandle msaaNormal, RGHandle msaaVelocity, RGHandle msaaMaterial, RGHandle msaaAlbedo,
		TextureFormat depthFormat, uint32 width, uint32 height)
	{
		var outputs = MsaaResolveOutputs();
		if ((width == 0) || (height == 0))
			return outputs;

		let pipeline = PipelineFor(depthFormat);
		if (!pipeline.IsValid)
			return outputs;

		outputs.Normal = graph.CreateTransient("msaa.resolvedNormal",
			.(RenderFormats.GNormal, width, height));
		outputs.Velocity = graph.CreateTransient("msaa.resolvedVelocity",
			.(RenderFormats.GVelocity, width, height));
		outputs.Material = graph.CreateTransient("msaa.resolvedMaterial",
			.(RenderFormats.GMaterial, width, height));
		outputs.Albedo = graph.CreateTransient("msaa.resolvedAlbedo",
			.(RenderFormats.GAlbedo, width, height));
		outputs.Depth = graph.CreateTransient("msaa.resolvedDepth", .(depthFormat, width, height));

		let resolved = outputs;
		graph.AddRenderPass("msaa.resolve", scope (builder) =>
			{
				builder.SetColorTarget(0, resolved.Normal, .DontCare, .Store);
				builder.SetColorTarget(1, resolved.Velocity, .DontCare, .Store);
				builder.SetColorTarget(2, resolved.Material, .DontCare, .Store);
				builder.SetColorTarget(3, resolved.Albedo, .DontCare, .Store);
				// The depth is written wholly through the shader's own depth output, so
				// there is nothing worth loading.
				builder.SetDepthTarget(resolved.Depth, .DontCare, .Store);

				builder.ReadTexture(msaaNormal);
				builder.ReadTexture(msaaVelocity);
				builder.ReadTexture(msaaMaterial);
				builder.ReadTexture(msaaDepth);
				builder.ReadTexture(msaaAlbedo);

				builder.SetViewport(0, 0, width, height);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						var inputs = BindGroupInputs<5>();
						inputs.Set(0, graph.GetTextureView(msaaNormal), graph.GetTextureGeneration(msaaNormal));
						inputs.Set(1, graph.GetTextureView(msaaVelocity), graph.GetTextureGeneration(msaaVelocity));
						inputs.Set(2, graph.GetTextureView(msaaMaterial), graph.GetTextureGeneration(msaaMaterial));
						inputs.Set(3, graph.GetTextureView(msaaDepth), graph.GetTextureGeneration(msaaDepth));
						inputs.Set(4, graph.GetTextureView(msaaAlbedo), graph.GetTextureGeneration(msaaAlbedo));
						let bindGroup = EnsureBindGroup(inputs);
						if (!bindGroup.IsValid)
							return;

						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);
						encoder.Draw(3, 1, 0, 0);
					});
			});

		return outputs;
	}

	private RenderPipelineHandle PipelineFor(TextureFormat depthFormat)
	{
		let shaderVersion = mShaders.Version("msaa_resolve");
		if (shaderVersion != mPipelineShaderVersion)
		{
			// A reload, which lands between frames: each format's pipeline is rebuilt as it is
			// asked for. The device keeps the old ones while frames in flight use them.
			DestroyPipelines();
			mPipelineShaderVersion = shaderVersion;
		}
		for (let cached in mPipelines)
		{
			if (cached.Depth == depthFormat)
				return cached.Handle;
		}
		let made = MakePipeline(depthFormat);
		if (made.IsValid)
			mPipelines.Add(.() { Depth = depthFormat, Handle = made });
		return made;
	}

	private void DestroyPipelines()
	{
		for (var cached in ref mPipelines)
			mDevice.DestroyRenderPipeline(ref cached.Handle);
		mPipelines.Clear();
	}

	private RenderPipelineHandle MakePipeline(TextureFormat depthFormat)
	{
		let vertex = mShaders.GetVariant("msaa_resolve", .Vertex, .None);
		let fragment = mShaders.GetVariant("msaa_resolve", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		var targets = ColorTargetState[4](.(), .(), .(), .());
		targets[0].Format = RenderFormats.GNormal;
		targets[1].Format = RenderFormats.GVelocity;
		targets[2].Format = RenderFormats.GMaterial;
		targets[3].Format = RenderFormats.GAlbedo;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&targets[0], 4);

		// The depth is written from the shader, and a backend gates that write on the depth
		// TEST being enabled, so the test is on and always passes: the target's previous
		// contents are irrelevant to a fullscreen overwrite.
		var depthStencil = DepthStencilState();
		depthStencil.Format = depthFormat;
		depthStencil.DepthTestEnabled = true;
		depthStencil.DepthWriteEnabled = true;
		depthStencil.DepthCompare = .Always;

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.DepthStencil = depthStencil;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		// The OUTPUT is single sampled, whatever the inputs are.
		desc.Multisample.Count = 1;
		desc.Label = "msaa_resolve";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		return pipeline;
	}

	private BindGroupHandle EnsureBindGroup(BindGroupInputs<5> inputs)
	{
		if (!inputs.Complete)
			return .Invalid;

		let depth = inputs.Views[3];
		let cached = mBindGroups.Find(depth, inputs, var stale);
		if (cached.IsValid)
			return cached;
		if (stale.IsValid)
			mDevice.DestroyBindGroup(ref stale); // the device keeps it while a frame in flight uses it

		var entries = BindGroupEntry[5](
			BindGroupEntry.TextureEntry(inputs.Views[0]),
			BindGroupEntry.TextureEntry(inputs.Views[1]),
			BindGroupEntry.TextureEntry(inputs.Views[2]),
			BindGroupEntry.TextureEntry(depth),
			BindGroupEntry.TextureEntry(inputs.Views[4]));

		var desc = BindGroupDesc();
		desc.Layout = mLayout;
		desc.Entries = .(&entries[0], 5);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mBindGroups.Store(depth, inputs, bindGroup);
		return bindGroup;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		mBindGroups.Release(scope (bindGroup) => { var group = bindGroup; mDevice.DestroyBindGroup(ref group); });

		DestroyPipelines();
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mLayout);
	}
}
