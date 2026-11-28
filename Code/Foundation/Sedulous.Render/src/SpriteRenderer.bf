using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Draws textured billboard quads.
///
/// The quad's six vertices are generated in the vertex shader from the vertex index and
/// hardware instanced, the per sprite data arriving as instance stepped vertex attributes.
/// Sprites register for the TRANSPARENT category and so interleave with transparent meshes by
/// depth, sharing the blended forward pass: alpha or additive blending, depth tested against
/// the scene but never written, and no culling.
///
/// Consecutive sprites that share a texture and a blend mode fuse into one instanced draw.
/// A resolved draw is always indexed, so a static six index buffer drives the generated quad.
class SpriteRenderer : Renderer
{
	/// The view ring's start; it grows to the views a frame has.
	private const uint32 cMinViews = 8;
	/// Two matrices, padded up to the dynamic uniform alignment.
	private const uint64 cViewSlotSize = 256;

	/// Keyed by the view's handle, which never names another view once its own is destroyed.
	private struct TexBindGroup
	{
		public BindGroupHandle BindGroup;
	}

	private static uint16[1] sCategories = .(RenderCategories.Transparent);

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private DynamicUniformRing mInstanceRing ~ delete _;
	private ViewUniformRing mViewRing ~ delete _;
	/// BORROWED. Null idles the device before freeing a replaced view group.
	private GpuRetireQueue mRetire = null;

	private BindGroupLayoutHandle mViewLayout = .Invalid;
	private BindGroupLayoutHandle mTexLayout = .Invalid;
	private PipelineLayoutHandle mPipelineLayout = .Invalid;
	private SamplerHandle mSampler = .Invalid;
	private BufferHandle mIndexBuffer = .Invalid;

	private BindGroupHandle mViewBindGroup = .Invalid;
	private uint32 mViewBindGroupGeneration = 0xFFFFFFFF;

	private List<SpritePipelineEntry> mPipelines = new .() ~ delete _;
	private TextureFormat mDepthFormat = .Depth32Float;
	private Dictionary<TextureViewHandle, TexBindGroup> mTexBindGroups = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;
		mInstanceRing = new .(device, framesInFlight, sizeof(SpriteInstance),
			.Vertex | .CopyDst, "sprite.instances");
		mViewRing = new .(device, framesInFlight, cViewSlotSize, cMinViews, "sprite.view");
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// Group nought is the view's constants, at a dynamic offset; group one the sprite's
		// texture and its sampler.
		var viewEntry = BindGroupLayoutEntry.UniformBuffer(0, .Vertex);
		viewEntry.HasDynamicOffset = true;

		var viewLayoutDesc = BindGroupLayoutDesc();
		viewLayoutDesc.Entries = .(&viewEntry, 1);
		if (!(mDevice.CreateBindGroupLayout(viewLayoutDesc) case .Ok(let viewLayout)))
			return .Err;
		mViewLayout = viewLayout;

		var texEntries = BindGroupLayoutEntry[2](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var texLayoutDesc = BindGroupLayoutDesc();
		texLayoutDesc.Entries = .(&texEntries[0], 2);
		if (!(mDevice.CreateBindGroupLayout(texLayoutDesc) case .Ok(let texLayout)))
			return .Err;
		mTexLayout = texLayout;

		var layouts = BindGroupLayoutHandle[2](mViewLayout, mTexLayout);
		var pipelineLayoutDesc = PipelineLayoutDesc();
		pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 2);
		if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
			return .Err;
		mPipelineLayout = pipelineLayout;

		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Linear;
		samplerDesc.MagFilter = .Linear;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mSampler = sampler;

		// A static six index buffer, so the generated quad draws through an indexed draw.
		var indices = uint16[6](0, 1, 2, 3, 4, 5);
		var bufferDesc = BufferDesc();
		bufferDesc.Size = sizeof(uint16) * 6;
		bufferDesc.Usage = .Index | .CopyDst;
		bufferDesc.Memory = .CpuToGpu;
		bufferDesc.Label = "sprite.indices";
		if (!(mDevice.CreateBuffer(bufferDesc) case .Ok(let indexBuffer)))
			return .Err;
		mIndexBuffer = indexBuffer;

		let mapped = mDevice.Map(mIndexBuffer);
		if (mapped != null)
		{
			Internal.MemCpy(mapped, &indices[0], sizeof(uint16) * 6);
			mDevice.Unmap(mIndexBuffer);
		}

		return .Ok;
	}

	public override Span<uint16> SupportedCategories => .(&sCategories[0], 1);

	public override void PrepareFrame(uint32 maxDraws, uint32 frameIndex)
	{
		// One draw pass, the blended forward, so the instance ring only needs the draw count
		// itself: there are no cascades or prepasses re emitting the same sprites. The view
		// ring holds a slot per view, grown to the views a frame has.
		mInstanceRing.Reserve((maxDraws == 0) ? 1 : maxDraws);
		mInstanceRing.BeginFrame(frameIndex);
		mViewRing.BeginFrame(frameIndex);
	}

	public override void Resolve(RenderRecordContext context, Span<DrawItem> items,
		List<ResolvedDraw> outDraws)
	{
		if (items.IsEmpty)
			return;

		// Match the blended pass's own depth attachment, which the pipeline must agree with.
		mDepthFormat = context.DepthFormat;

		let viewBindGroup = EnsureViewBindGroup();
		if (!viewBindGroup.IsValid)
			return;

		// Once a frame per view, however many runs it resolves: a slot per run spent the ring
		// within a view, and its later runs drew nothing.
		var viewUniforms = GpuSpriteView();
		viewUniforms.ViewProj = context.ViewProj;
		viewUniforms.View = context.ViewMatrix;
		uint32 viewOffset = 0;
		if (!mViewRing.SlotFor(&viewUniforms, (uint32)sizeof(GpuSpriteView), out viewOffset))
			return;

		// Fuse consecutive sprites sharing a texture and a blend mode into one instanced draw.
		var i = 0;
		while (i < items.Length)
		{
			let head = (SpriteRenderData)items[i].Data;

			var j = i + 1;
			while (j < items.Length)
			{
				let next = (SpriteRenderData)items[j].Data;
				if ((next.Texture != head.Texture) || (next.Additive != head.Additive))
					break;
				j++;
			}

			let count = (uint32)(j - i);
			let instanceRange = mInstanceRing.AllocateRange(count);
			if (instanceRange.Ok)
			{
				let instances = (SpriteInstance*)instanceRange.Ptr;
				for (int k = i; k < j; k++)
				{
					let sprite = (SpriteRenderData)items[k].Data;
					var instance = SpriteInstance();
					instance.Position = sprite.WorldCenter;
					instance.Width = sprite.Size.X;
					instance.Height = sprite.Size.Y;
					instance.Orientation = (float)sprite.Orientation;
					instance.Tint = .(sprite.Tint.R, sprite.Tint.G, sprite.Tint.B, sprite.Tint.A);
					instance.UvRect = sprite.UvRect;
					instance.AxisRight = sprite.AxisRight;
					instance.AxisUp = sprite.AxisUp;
					instances[k - i] = instance;
				}

				let pipeline = EnsurePipeline(context.ColorFormat, head.Additive);
				let texBindGroup = EnsureTextureBindGroup(head.Texture);
				if ((pipeline.IsValid) && (texBindGroup.IsValid))
				{
					var draw = ResolvedDraw();
					draw.Pso = pipeline;
					draw.ViewSet = viewBindGroup;
					draw.ViewDynamic = true;
					draw.ViewOffset = viewOffset;
					draw.DrawSet = texBindGroup;
					draw.VertexBuffer0 = mInstanceRing.Buffer;
					draw.VertexOffset0 = instanceRange.ByteOffset;
					draw.IndexBuffer = mIndexBuffer;
					draw.IndexFormat = .UInt16;
					draw.IndexCount = 6;
					draw.InstanceCount = count;
					outDraws.Add(draw);
				}
			}

			i = j;
		}
	}

	public override void FinishFrame()
	{
		mInstanceRing.EndFrame();
		mViewRing.EndFrame();
	}

	/// Wires the retire queue the rings hand their outgrown buffers to. Null drains instead.
	public void SetRetireQueue(GpuRetireQueue retire)
	{
		mInstanceRing.SetRetireQueue(retire);
		mViewRing.SetRetireQueue(retire);
		mRetire = retire;
	}

	/// View slots the ring holds per frame, and those this frame took.
	public uint32 ViewSlotsPerFrame => mViewRing.SlotsPerFrame;
	public uint32 ViewSlotsUsed => mViewRing.FrameSlots;

	/// One group over the whole view ring, the view chosen by a dynamic offset. Rebuilt when
	/// the ring grows; the old one is retired, since a frame in flight may still use it.
	private BindGroupHandle EnsureViewBindGroup()
	{
		let generation = mViewRing.Generation;
		if ((mViewBindGroup.IsValid) && (mViewBindGroupGeneration == generation))
			return mViewBindGroup;

		if (mViewBindGroup.IsValid)
			BindGroups.Retire(mDevice, mRetire, ref mViewBindGroup);

		if (!mViewRing.Buffer.IsValid)
			return .Invalid;

		var entry = BindGroupEntry.BufferEntry(mViewRing.Buffer, 0, cViewSlotSize);

		var desc = BindGroupDesc();
		desc.Layout = mViewLayout;
		desc.Entries = .(&entry, 1);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mViewBindGroup = bindGroup;
		mViewBindGroupGeneration = generation;
		return mViewBindGroup;
	}

	private BindGroupHandle EnsureTextureBindGroup(TextureViewHandle texture)
	{
		if (!texture.IsValid)
			return .Invalid;

		if (mTexBindGroups.TryGetValue(texture, let existing))
			return existing.BindGroup;

		var entries = BindGroupEntry[2](
			BindGroupEntry.TextureEntry(texture),
			BindGroupEntry.SamplerEntry(mSampler));

		var desc = BindGroupDesc();
		desc.Layout = mTexLayout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;

		mTexBindGroups[texture] = .() { BindGroup = bindGroup };
		return bindGroup;
	}

	private RenderPipelineHandle EnsurePipeline(TextureFormat colorFormat, bool additive)
	{
		let shaderVersion = mShaders.Version("sprite");

		var index = -1;
		for (int i < mPipelines.Count)
		{
			if ((mPipelines[i].Format == colorFormat) && (mPipelines[i].Additive == additive))
			{
				index = i;
				break;
			}
		}

		if (index < 0)
		{
			var fresh = SpritePipelineEntry();
			fresh.Format = colorFormat;
			fresh.Additive = additive;
			mPipelines.Add(fresh);
			index = mPipelines.Count - 1;
		}

		if ((mPipelines[index].Pipeline.IsValid)
			&& (mPipelines[index].ShaderVersion == shaderVersion))
			return mPipelines[index].Pipeline;

		if (mPipelines[index].Pipeline.IsValid)
		{
			var stale = mPipelines[index].Pipeline;
			mDevice.DestroyRenderPipeline(ref stale);
			mPipelines[index].Pipeline = .Invalid;
		}

		let vertex = mShaders.GetVariant("sprite", .Vertex, .None);
		let fragment = mShaders.GetVariant("sprite", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		// Six float4s, each carrying SpriteInstance's named fields at its tested offsets.
		var attributes = VertexAttribute[6](
			.(.Float32x4, 0, 0),
			.(.Float32x4, 16, 1),
			.(.Float32x4, 32, 2),
			.(.Float32x4, 48, 3),
			.(.Float32x4, 64, 4),
			.(.Float32x4, 80, 5));

		var bufferLayout = VertexBufferLayout();
		bufferLayout.Stride = sizeof(SpriteInstance);
		bufferLayout.StepMode = .Instance;
		bufferLayout.Attributes = .(&attributes[0], 6);

		var target = ColorTargetState();
		target.Format = colorFormat;
		// An additive sprite blends ALPHA WEIGHTED, rather than through the plain accumulate:
		// a texel the texture left transparent then adds nothing, instead of dumping its
		// usually white colour into the scene. Only the opaque part glows.
		target.Blend = additive
			? BlendState(.(.SrcAlpha, .One, .Add), .(.One, .One, .Add))
			: BlendState.AlphaBlend;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&target, 1);

		var depthStencil = DepthStencilState();
		depthStencil.Format = mDepthFormat;
		depthStencil.DepthTestEnabled = true;
		depthStencil.DepthWriteEnabled = false;
		depthStencil.DepthCompare = Depth.NearerOrEqual;

		var desc = RenderPipelineDesc();
		desc.Layout = mPipelineLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Vertex.Buffers = .(&bufferLayout, 1);
		desc.Fragment = fragmentState;
		desc.DepthStencil = depthStencil;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = additive ? "sprite.additive" : "sprite.alpha";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		mPipelines[index].Pipeline = pipeline;
		mPipelines[index].ShaderVersion = shaderVersion;
		return pipeline;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		for (var entry in ref mTexBindGroups.Values)
		{
			if (entry.BindGroup.IsValid)
				mDevice.DestroyBindGroup(ref entry.BindGroup);
		}
		mTexBindGroups.Clear();

		if (mViewBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mViewBindGroup);

		for (var entry in ref mPipelines)
		{
			if (entry.Pipeline.IsValid)
				mDevice.DestroyRenderPipeline(ref entry.Pipeline);
		}
		mPipelines.Clear();

		if (mIndexBuffer.IsValid)
			mDevice.DestroyBuffer(ref mIndexBuffer);
		if (mSampler.IsValid)
			mDevice.DestroySampler(ref mSampler);
		if (mPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPipelineLayout);
		if (mTexLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mTexLayout);
		if (mViewLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mViewLayout);
	}
}
