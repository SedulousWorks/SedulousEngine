using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// The GPU side of the debug drawing.
///
/// It owns the font atlas, the per view and frame vertex buffers, and the pipelines, and
/// declares two passes PER VIEW: the world space geometry, and the screen space text and
/// rectangles. Each merges a GLOBAL accumulator, the SCENE's own, and the VIEW's private one,
/// and projects through that view's matrix into its own sub rectangle of the target, which is
/// what keeps two scenes side by side from bleeding into each other.
///
/// The geometry has a depth tested bucket and an overlay one; the screen work is always drawn
/// on top.
class DebugDrawPass
{
	private const int cMaxGeomFormats = 4;

	private IDevice mDevice;
	private ShaderSystem mShaders;
	private uint32 mFramesInFlight;

	private PipelineLayoutHandle mGeomLayout = .Invalid;
	/// The shader grid's push block, read by both stages.
	private PipelineLayoutHandle mGridLayout = .Invalid;
	private PipelineLayoutHandle mScreenLayout = .Invalid;
	private BindGroupLayoutHandle mScreenBindGroupLayout = .Invalid;
	private SamplerHandle mSampler = .Invalid;

	private TextureHandle mFontTexture = .Invalid;
	private TextureViewHandle mFontView = .Invalid;
	private BindGroupHandle mFontBindGroup = .Invalid;

	private DebugGeomPipelines[cMaxGeomFormats] mGeomPipelines = .();
	private RenderPipelineHandle mScreenPipeline = .Invalid;
	private TextureFormat mScreenFormat = .Undefined;
	private uint64 mScreenShaderVersion = 0;

	/// A view's vertex buffers for one frame in flight, each with its capacity.
	private struct Slot
	{
		public BufferHandle Geom;
		public uint64 GeomCapacity;
		public BufferHandle Screen;
		public uint64 ScreenCapacity;
	}
	/// Per (view, frame in flight), however many views a frame has.
	private ViewSlots<Slot> mSlots = new .() ~ delete _;

	/// The staging the declares build into, reused rather than allocated per view.
	private List<DebugVertex> mGeomScratch = new .() ~ delete _;
	private List<DebugTextVertex> mScreenScratch = new .() ~ delete _;

	public this(IDevice device, ShaderSystem shaders, uint32 framesInFlight)
	{
		mDevice = device;
		mShaders = shaders;
		mFramesInFlight = (framesInFlight < 1) ? 1 : framesInFlight;
		mSlots.SetFramesInFlight(mFramesInFlight);
	}

	public ~this()
	{
		Shutdown();
	}

	public Result<void> Initialize()
	{
		// The geometry takes only the view matrix as a push, and no groups at all.
		var geomPush = PushConstantRange();
		geomPush.Stages = .Vertex;
		geomPush.Offset = 0;
		geomPush.Size = sizeof(DebugGeomPush);
		// With no groups the push block sits at the FIRST space, not the second every other
		// shader uses, so a backend that emulates pushes with a uniform must put it there too.
		geomPush.BindGroupIndex = 0;

		var geomLayoutDesc = PipelineLayoutDesc();
		geomLayoutDesc.PushConstantRanges = .(&geomPush, 1);
		if (!(mDevice.CreatePipelineLayout(geomLayoutDesc) case .Ok(let geomLayout)))
			return .Err;
		mGeomLayout = geomLayout;

		// The shader grid: the view matrix and its parameters (debug_grid.*.hlsl, GridPush),
		// read by both stages, at the first space like the geometry's.
		var gridPush = PushConstantRange();
		gridPush.Stages = .Vertex | .Fragment;
		gridPush.Offset = 0;
		gridPush.Size = (uint32)sizeof(GridPush);
		gridPush.BindGroupIndex = 0;
		var gridLayoutDesc = PipelineLayoutDesc();
		gridLayoutDesc.PushConstantRanges = .(&gridPush, 1);
		if (!(mDevice.CreatePipelineLayout(gridLayoutDesc) case .Ok(let gridLayout)))
			return .Err;
		mGridLayout = gridLayout;

		// The screen work takes the font atlas and its sampler, and the inverse of the
		// viewport's size as a push.
		var screenEntries = BindGroupLayoutEntry[2](
			BindGroupLayoutEntry.SampledTexture(0, .Fragment),
			BindGroupLayoutEntry.Sampler(0, .Fragment));

		var screenBindGroupDesc = BindGroupLayoutDesc();
		screenBindGroupDesc.Entries = .(&screenEntries[0], 2);
		if (!(mDevice.CreateBindGroupLayout(screenBindGroupDesc) case .Ok(let screenBgLayout)))
			return .Err;
		mScreenBindGroupLayout = screenBgLayout;

		var screenLayouts = BindGroupLayoutHandle[1](mScreenBindGroupLayout);
		var screenPush = PushConstantRange();
		screenPush.Stages = .Vertex;
		screenPush.Offset = 0;
		screenPush.Size = sizeof(DebugScreenPush);

		var screenLayoutDesc = PipelineLayoutDesc();
		screenLayoutDesc.BindGroupLayouts = .(&screenLayouts[0], 1);
		screenLayoutDesc.PushConstantRanges = .(&screenPush, 1);
		if (!(mDevice.CreatePipelineLayout(screenLayoutDesc) case .Ok(let screenLayout)))
			return .Err;
		mScreenLayout = screenLayout;

		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Nearest;
		samplerDesc.MagFilter = .Nearest;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		samplerDesc.Label = "debug.fontSampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return .Err;
		mSampler = sampler;

		return CreateFontAtlas();
	}

	/// Declares one view's world space geometry: the three accumulators' lines and triangles,
	/// depth tested and overlaid, drawn through the view's matrix into its sub rectangle.
	public void DeclareGeometry(RenderGraph graph, RGHandle color, RGHandle depth,
		Float4x4 viewProj, DebugDraw global, DebugDraw scene, DebugDraw view,
		TextureFormat colorFormat, TextureFormat depthFormat, int32 viewportX, int32 viewportY,
		uint32 viewportWidth, uint32 viewportHeight, uint32 frameIndex, uint32 viewIndex)
	{
		// The four streams pack into ONE buffer, each drawn as its own range.
		mGeomScratch.Clear();

		AppendVertices(mGeomScratch, (global != null) ? global.LineVertices : default,
			(scene != null) ? scene.LineVertices : default,
			(view != null) ? view.LineVertices : default);
		let overlayLineStart = (uint32)mGeomScratch.Count;

		AppendVertices(mGeomScratch, (global != null) ? global.OverlayLineVertices : default,
			(scene != null) ? scene.OverlayLineVertices : default,
			(view != null) ? view.OverlayLineVertices : default);
		let triangleStart = (uint32)mGeomScratch.Count;

		AppendVertices(mGeomScratch, (global != null) ? global.TriangleVertices : default,
			(scene != null) ? scene.TriangleVertices : default,
			(view != null) ? view.TriangleVertices : default);
		let overlayTriangleStart = (uint32)mGeomScratch.Count;

		AppendVertices(mGeomScratch, (global != null) ? global.OverlayTriangleVertices : default,
			(scene != null) ? scene.OverlayTriangleVertices : default,
			(view != null) ? view.OverlayTriangleVertices : default);
		let total = (uint32)mGeomScratch.Count;

		// The shader grid: the view's own list wins (editor chrome), then the scene's, then the
		// global one.
		GridPlaneDesc? gridDesc = null;
		DebugDraw[3] lists = .(view, scene, global);
		for (let list in lists)
		{
			if (!gridDesc.HasValue && (list != null))
				gridDesc = list.GridPlane;
		}
		if ((total == 0) && !gridDesc.HasValue)
			return;

		let buffer = (total > 0) ? UploadGeometry(viewIndex, frameIndex, mGeomScratch) : BufferHandle.Invalid;
		if ((total > 0) && (!buffer.IsValid))
			return;

		let pipelines = EnsurePipelines(colorFormat, depthFormat);
		if (pipelines < 0)
			return;

		let lineCount = overlayLineStart;
		let overlayLineCount = (uint32)(triangleStart - overlayLineStart);
		let triangleCount = (uint32)(overlayTriangleStart - triangleStart);
		let overlayTriangleCount = (uint32)(total - overlayTriangleStart);
		let entry = mGeomPipelines[pipelines];
		let drawGrid = gridDesc.HasValue && (entry.Grid.IsValid);
		var gridPush = GridPush();
		if (drawGrid)
		{
			let g = gridDesc.Value;
			gridPush.ViewProj = viewProj;
			gridPush.OriginExtent = .(g.Origin.X, g.Origin.Y, g.Origin.Z, g.Extent);
			gridPush.AxisUSpacing = .(g.AxisU.X, g.AxisU.Y, g.AxisU.Z, g.Spacing);
			gridPush.AxisVBlend = .(g.AxisV.X, g.AxisV.Y, g.AxisV.Z, g.Blend);
			gridPush.CameraFade = .(g.CameraPosition.X, g.CameraPosition.Y, g.CameraPosition.Z, g.FadeDistance);
		}

		graph.AddRenderPass("debug.geom", scope (builder) =>
			{
				builder.SetColorTarget(0, color, .Load, .Store, .Black);
				// Depth TESTED, never sampled, so it is not read as a texture: doing both
				// would put the attachment in two layouts at once.
				builder.SetReadOnlyDepthTarget(depth);
				builder.SetViewport(viewportX, viewportY, viewportWidth, viewportHeight);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						// The grid first, so lines and gizmos draw over it: six vertices, the
						// quad made in the vertex shader from the push block (no vertex buffer).
						if (drawGrid)
						{
							var push = gridPush;
							encoder.SetPipeline(entry.Grid);
							encoder.SetPushConstants(.Vertex | .Fragment, 0, (uint32)sizeof(GridPush), &push);
							encoder.Draw(6, 1, 0, 0);
						}
						if (!buffer.IsValid)
							return;
						encoder.SetVertexBuffer(0, buffer, 0);

						// The pipeline is bound before the push, a push needing a bound layout.
						// All four share the one layout, so pushing the matrix again per
						// stream costs nothing.
						void Draw(RenderPipelineHandle pipeline, uint32 count, uint32 first)
						{
							var geom = DebugGeomPush();
							geom.ViewProj = viewProj;
							encoder.SetPipeline(pipeline);
							encoder.SetPushConstants(.Vertex, 0, sizeof(DebugGeomPush), &geom);
							encoder.Draw(count, 1, first, 0);
						}

						if (lineCount > 0)
							Draw(entry.LineDepth, lineCount, 0);
						if (overlayLineCount > 0)
							Draw(entry.LineOverlay, overlayLineCount, overlayLineStart);
						if (triangleCount > 0)
							Draw(entry.TriangleDepth, triangleCount, triangleStart);
						if (overlayTriangleCount > 0)
							Draw(entry.TriangleOverlay, overlayTriangleCount,
								overlayTriangleStart);
					});
			});
	}

	/// Declares one view's screen space text and rectangles, built into pixel space quads and
	/// drawn over everything.
	public void DeclareScreen(RenderGraph graph, RGHandle color, Float4x4 viewProj,
		DebugDraw global, DebugDraw scene, DebugDraw view, TextureFormat colorFormat,
		int32 viewportX, int32 viewportY, uint32 viewportWidth, uint32 viewportHeight,
		uint32 frameIndex, uint32 viewIndex)
	{
		mScreenScratch.Clear();
		BuildScreenQuads(mScreenScratch, global, viewProj, viewportWidth, viewportHeight);
		BuildScreenQuads(mScreenScratch, scene, viewProj, viewportWidth, viewportHeight);
		BuildScreenQuads(mScreenScratch, view, viewProj, viewportWidth, viewportHeight);

		if (mScreenScratch.IsEmpty)
			return;

		let buffer = UploadScreen(viewIndex, frameIndex, mScreenScratch);
		if (!buffer.IsValid)
			return;

		let pipeline = EnsureScreenPipeline(colorFormat);
		if (!pipeline.IsValid)
			return;

		let count = (uint32)mScreenScratch.Count;
		var push = DebugScreenPush();
		push.InvSize = .(1.0f / (float)viewportWidth, 1.0f / (float)viewportHeight);
		let bindGroup = mFontBindGroup;

		graph.AddRenderPass("debug.screen", scope (builder) =>
			{
				builder.SetColorTarget(0, color, .Load, .Store, .Black);
				builder.SetViewport(viewportX, viewportY, viewportWidth, viewportHeight);
				builder.NeverCull();

				builder.SetExecute(new (encoder) =>
					{
						encoder.SetPipeline(pipeline);
						encoder.SetBindGroup(0, bindGroup);
						encoder.SetVertexBuffer(0, buffer, 0);

						var constants = push;
						encoder.SetPushConstants(.Vertex, 0, sizeof(DebugScreenPush), &constants);
						encoder.Draw(count, 1, 0, 0);
					});
			});
	}

	private static void AppendVertices(List<DebugVertex> destination, Span<DebugVertex> a,
		Span<DebugVertex> b, Span<DebugVertex> c)
	{
		for (let vertex in a)
			destination.Add(vertex);
		for (let vertex in b)
			destination.Add(vertex);
		for (let vertex in c)
			destination.Add(vertex);
	}

	/// Emits pixel space quads for one accumulator's two dimensional commands and its world
	/// anchored text.
	private void BuildScreenQuads(List<DebugTextVertex> outVertices, DebugDraw draw,
		Float4x4 viewProj, uint32 viewportWidth, uint32 viewportHeight)
	{
		if (draw == null)
			return;

		let chars = draw.TextChars;

		for (let command in draw.Commands2D)
		{
			let packed = DebugDraw.PackColor(command.Color);

			if (command.Kind == .Rectangle)
			{
				let uv = DebugFont.SolidBlockUV;
				EmitQuad(outVertices, command.Position.X, command.Position.Y, command.Size.X,
					command.Size.Y, uv, packed);
				continue;
			}
			if (command.Kind == .Line)
			{
				// Two triangles over the widened segment, sampling inside the solid block.
				let block = DebugFont.SolidBlockUV;
				let uv = Float2(0.5f * (block.X + block.Z), 0.5f * (block.Y + block.W));
				Float2[4] corners = default;
				DebugDraw.ScreenLineQuad(command.Position, command.Size, command.Scale, ref corners);
				int32[6] order = .(0, 1, 2, 0, 2, 3);
				for (let i in order)
					outVertices.Add(DebugTextVertex(.(corners[i].X, corners[i].Y, 0), uv, packed));
				continue;
			}

			let width = (float)DebugFont.cCharWidth * command.Scale;
			let height = (float)DebugFont.cCharHeight * command.Scale;
			// A NEGATIVE x is DrawScreenTextRight's margin encoding: the pass drew those at
			// the raw negative x, which put right-aligned text off the LEFT edge.
			var x = DebugDraw.ResolveScreenTextX(command.Position.X, command.TextLength, width,
				viewportWidth);
			let y = command.Position.Y;

			for (int32 i = 0; i < command.TextLength; i++)
			{
				if (DebugFont.TryGetCharUV((char32)chars[command.TextStart + i], let uv))
					EmitQuad(outVertices, x, y, width, height, uv, packed);
				x += width;
			}
		}

		// The world anchored text: projected to pixels, then emitted as glyph quads.
		for (let command in draw.TextCommands3D)
		{
			let world = command.WorldPosition;
			let clipX = world.X * viewProj.M[0][0] + world.Y * viewProj.M[1][0]
				+ world.Z * viewProj.M[2][0] + viewProj.M[3][0];
			let clipY = world.X * viewProj.M[0][1] + world.Y * viewProj.M[1][1]
				+ world.Z * viewProj.M[2][1] + viewProj.M[3][1];
			let clipW = world.X * viewProj.M[0][3] + world.Y * viewProj.M[1][3]
				+ world.Z * viewProj.M[2][3] + viewProj.M[3][3];

			// Behind the camera.
			if (clipW <= 0.0f)
				continue;

			let ndcX = clipX / clipW;
			let ndcY = clipY / clipW;
			var x = (ndcX * 0.5f + 0.5f) * (float)viewportWidth;
			let y = (1.0f - (ndcY * 0.5f + 0.5f)) * (float)viewportHeight;

			let packed = DebugDraw.PackColor(command.Color);
			let width = (float)DebugFont.cCharWidth;
			let height = (float)DebugFont.cCharHeight;

			for (int32 i = 0; i < command.TextLength; i++)
			{
				if (DebugFont.TryGetCharUV((char32)chars[command.TextStart + i], let uv))
					EmitQuad(outVertices, x, y, width, height, uv, packed);
				x += width;
			}
		}
	}

	/// Two triangles, wound the same way as everything else the pass emits. The coordinates
	/// arrive as an origin and an opposite corner.
	private static void EmitQuad(List<DebugTextVertex> outVertices, float x, float y, float width,
		float height, Float4 uv, uint32 color)
	{
		let topLeft = DebugTextVertex(.(x, y, 0), .(uv.X, uv.Y), color);
		let topRight = DebugTextVertex(.(x + width, y, 0), .(uv.Z, uv.Y), color);
		let bottomRight = DebugTextVertex(.(x + width, y + height, 0), .(uv.Z, uv.W), color);
		let bottomLeft = DebugTextVertex(.(x, y + height, 0), .(uv.X, uv.W), color);

		outVertices.Add(topLeft);
		outVertices.Add(topRight);
		outVertices.Add(bottomRight);
		outVertices.Add(topLeft);
		outVertices.Add(bottomRight);
		outVertices.Add(bottomLeft);
	}

	private BufferHandle UploadGeometry(uint32 viewIndex, uint32 frameIndex, List<DebugVertex> vertices)
	{
		ref Slot slot = ref mSlots.At(viewIndex, frameIndex);
		let bytes = (uint64)vertices.Count * sizeof(DebugVertex);
		if (!EnsureBuffer(ref slot.Geom, ref slot.GeomCapacity, bytes))
			return .Invalid;

		let mapped = mDevice.Map(slot.Geom);
		if (mapped != null)
		{
			Internal.MemCpy(mapped, vertices.Ptr, (int)bytes);
			mDevice.Unmap(slot.Geom);
		}
		return slot.Geom;
	}

	private BufferHandle UploadScreen(uint32 viewIndex, uint32 frameIndex, List<DebugTextVertex> vertices)
	{
		ref Slot slot = ref mSlots.At(viewIndex, frameIndex);
		let bytes = (uint64)vertices.Count * sizeof(DebugTextVertex);
		if (!EnsureBuffer(ref slot.Screen, ref slot.ScreenCapacity, bytes))
			return .Invalid;

		let mapped = mDevice.Map(slot.Screen);
		if (mapped != null)
		{
			Internal.MemCpy(mapped, vertices.Ptr, (int)bytes);
			mDevice.Unmap(slot.Screen);
		}
		return slot.Screen;
	}

	/// Grows a slot's buffer by doubling, so a frame that draws steadily stops reallocating.
	private bool EnsureBuffer(ref BufferHandle buffer, ref uint64 capacity, uint64 bytes)
	{
		if ((buffer.IsValid) && (capacity >= bytes))
			return true;

		if (buffer.IsValid)
		{
			mDevice.DestroyBuffer(ref buffer);
			capacity = 0;
		}

		var newCapacity = (capacity > 0) ? capacity : 4096;
		while (newCapacity < bytes)
			newCapacity *= 2;

		var desc = BufferDesc();
		desc.Size = newCapacity;
		desc.Usage = .Vertex;
		desc.Memory = .CpuToGpu;
		desc.Label = "debug.vtx";

		if (!(mDevice.CreateBuffer(desc) case .Ok(let created)))
		{
			capacity = 0;
			return false;
		}

		buffer = created;
		capacity = newCapacity;
		return true;
	}

	/// The index of the entry for a pair of formats, or negative when it cannot be built.
	private int EnsurePipelines(TextureFormat colorFormat, TextureFormat depthFormat)
	{
		// Hot reload rebuilds: either shader's change does.
		let shaderVersion = mShaders.Version("debug_geom") + mShaders.Version("debug_grid");

		var index = -1;
		for (int i < cMaxGeomFormats)
		{
			if ((mGeomPipelines[i].LineDepth.IsValid)
				&& (mGeomPipelines[i].ColorFormat == colorFormat)
				&& (mGeomPipelines[i].DepthFormat == depthFormat))
			{
				index = i;
				break;
			}
		}

		if ((index >= 0) && (mGeomPipelines[index].ShaderVersion == shaderVersion))
			return index;

		if (index < 0)
		{
			for (int i < cMaxGeomFormats)
			{
				if (!mGeomPipelines[i].LineDepth.IsValid)
				{
					index = i;
					break;
				}
			}
		}

		// More format pairs than the cache holds: the first is the one to evict.
		if (index < 0)
			index = 0;

		DestroyGeomPipelines(ref mGeomPipelines[index]);

		mGeomPipelines[index].LineDepth = MakeGeomPipeline(colorFormat, depthFormat, .LineList,
			Depth.NearerOrEqual);
		mGeomPipelines[index].LineOverlay = MakeGeomPipeline(colorFormat, depthFormat, .LineList,
			.Always);
		mGeomPipelines[index].TriangleDepth = MakeGeomPipeline(colorFormat, depthFormat,
			.TriangleList, Depth.NearerOrEqual);
		mGeomPipelines[index].TriangleOverlay = MakeGeomPipeline(colorFormat, depthFormat,
			.TriangleList, .Always);

		if ((!mGeomPipelines[index].LineDepth.IsValid) || (!mGeomPipelines[index].LineOverlay.IsValid)
			|| (!mGeomPipelines[index].TriangleDepth.IsValid)
			|| (!mGeomPipelines[index].TriangleOverlay.IsValid))
		{
			DestroyGeomPipelines(ref mGeomPipelines[index]);
			return -1;
		}

		// Optional: when it does not build (its shader missing from a pack), the lines still
		// draw and the grid is skipped.
		mGeomPipelines[index].Grid = MakeGridPipeline(colorFormat, depthFormat);

		mGeomPipelines[index].ColorFormat = colorFormat;
		mGeomPipelines[index].DepthFormat = depthFormat;
		mGeomPipelines[index].ShaderVersion = shaderVersion;
		return index;
	}

	/// The shader grid's pipeline: no vertex buffer, both faces, blended, depth tested but not
	/// written, so the scene hides it as it does the lines.
	private RenderPipelineHandle MakeGridPipeline(TextureFormat colorFormat, TextureFormat depthFormat)
	{
		let vertex = mShaders.GetVariant("debug_grid", .Vertex, .None);
		let fragment = mShaders.GetVariant("debug_grid", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid) || (!mGridLayout.IsValid))
			return .Invalid;

		var color = ColorTargetState();
		color.Format = colorFormat;
		color.Blend = BlendState.AlphaBlend;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var depthStencil = DepthStencilState();
		depthStencil.Format = depthFormat;
		depthStencil.DepthWriteEnabled = false;
		depthStencil.DepthCompare = Depth.NearerOrEqual;

		var desc = RenderPipelineDesc();
		desc.Layout = mGridLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None; // seen from above or below
		desc.DepthStencil = depthStencil;
		desc.Label = "debug.grid";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;
		return pipeline;
	}

	private RenderPipelineHandle MakeGeomPipeline(TextureFormat colorFormat, TextureFormat depthFormat,
		PrimitiveTopology topology, CompareFunction compare)
	{
		let vertex = mShaders.GetVariant("debug_geom", .Vertex, .None);
		let fragment = mShaders.GetVariant("debug_geom", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		var attributes = VertexAttribute[2](
			.(.Float32x3, 0, 0),
			.(.Unorm8x4, 12, 1));

		var bufferLayout = VertexBufferLayout();
		bufferLayout.Stride = sizeof(DebugVertex);
		bufferLayout.StepMode = .Vertex;
		bufferLayout.Attributes = .(&attributes[0], 2);

		var color = ColorTargetState();
		color.Format = colorFormat;
		color.Blend = BlendState.AlphaBlend;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var depthStencil = DepthStencilState();
		depthStencil.Format = depthFormat;
		depthStencil.DepthWriteEnabled = false;
		depthStencil.DepthCompare = compare;

		var desc = RenderPipelineDesc();
		desc.Layout = mGeomLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Vertex.Buffers = .(&bufferLayout, 1);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = topology;
		desc.Primitive.CullMode = .None;
		desc.DepthStencil = depthStencil;
		desc.Label = "debug.geom";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;
		return pipeline;
	}

	private RenderPipelineHandle EnsureScreenPipeline(TextureFormat colorFormat)
	{
		let shaderVersion = mShaders.Version("debug_screen");
		if ((mScreenPipeline.IsValid) && (mScreenFormat == colorFormat)
			&& (mScreenShaderVersion == shaderVersion))
			return mScreenPipeline;

		if (mScreenPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mScreenPipeline);

		let vertex = mShaders.GetVariant("debug_screen", .Vertex, .None);
		let fragment = mShaders.GetVariant("debug_screen", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return .Invalid;

		var attributes = VertexAttribute[3](
			.(.Float32x3, 0, 0),
			.(.Float32x2, 12, 1),
			.(.Unorm8x4, 20, 2));

		var bufferLayout = VertexBufferLayout();
		bufferLayout.Stride = sizeof(DebugTextVertex);
		bufferLayout.StepMode = .Vertex;
		bufferLayout.Attributes = .(&attributes[0], 3);

		var color = ColorTargetState();
		color.Format = colorFormat;
		color.Blend = BlendState.AlphaBlend;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var desc = RenderPipelineDesc();
		desc.Layout = mScreenLayout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Vertex.Buffers = .(&bufferLayout, 1);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = "debug.screen";

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;

		mScreenPipeline = pipeline;
		mScreenFormat = colorFormat;
		mScreenShaderVersion = shaderVersion;
		return mScreenPipeline;
	}

	private Result<void> CreateFontAtlas()
	{
		let pixels = scope List<uint8>();
		DebugFont.GenerateTextureData(pixels);

		let width = (uint32)DebugFont.cTextureWidth;
		let height = (uint32)DebugFont.cTextureHeight;

		var textureDesc = TextureDesc();
		textureDesc.Dimension = .Texture2D;
		textureDesc.Format = .R8Unorm;
		textureDesc.Width = width;
		textureDesc.Height = height;
		textureDesc.Depth = 1;
		textureDesc.ArrayLayerCount = 1;
		textureDesc.MipLevelCount = 1;
		textureDesc.Usage = .Sampled | .CopyDst;
		textureDesc.Label = "debug.font";
		if (!(mDevice.CreateTexture(textureDesc) case .Ok(let texture)))
			return .Err;
		mFontTexture = texture;

		var viewDesc = TextureViewDesc();
		viewDesc.Format = .R8Unorm;
		viewDesc.Dimension = .Texture2D;
		viewDesc.MipLevelCount = 1;
		viewDesc.ArrayLayerCount = 1;
		if (!(mDevice.CreateTextureView(texture, viewDesc) case .Ok(let view)))
			return .Err;
		mFontView = view;

		let queue = mDevice.GetQueue(.Graphics, 0);
		if (queue != null)
		{
			if (queue.CreateTransferBatch() case .Ok(var batch))
			{
				var layout = TextureDataLayout();
				layout.BytesPerRow = width;
				layout.RowsPerImage = height;
				batch.WriteTexture(texture, pixels, layout, .(width, height, 1));
				batch.Submit().IgnoreError();
				queue.DestroyTransferBatch(ref batch);
			}
		}

		var entries = BindGroupEntry[2](
			BindGroupEntry.TextureEntry(mFontView),
			BindGroupEntry.SamplerEntry(mSampler));

		var bindGroupDesc = BindGroupDesc();
		bindGroupDesc.Layout = mScreenBindGroupLayout;
		bindGroupDesc.Entries = .(&entries[0], 2);
		if (!(mDevice.CreateBindGroup(bindGroupDesc) case .Ok(let bindGroup)))
			return .Err;
		mFontBindGroup = bindGroup;

		return .Ok;
	}

	private void DestroyGeomPipelines(ref DebugGeomPipelines entry)
	{
		if (entry.LineDepth.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.LineDepth);
		if (entry.LineOverlay.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.LineOverlay);
		if (entry.TriangleDepth.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.TriangleDepth);
		if (entry.TriangleOverlay.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.TriangleOverlay);
		if (entry.Grid.IsValid)
			mDevice.DestroyRenderPipeline(ref entry.Grid);

		entry.ColorFormat = .Undefined;
		entry.DepthFormat = .Undefined;
	}

	private void Shutdown()
	{
		if (mDevice == null)
			return;

		for (var slot in ref mSlots.All)
		{
			if (slot.Geom.IsValid)
				mDevice.DestroyBuffer(ref slot.Geom);
			if (slot.Screen.IsValid)
				mDevice.DestroyBuffer(ref slot.Screen);
		}

		for (int i < cMaxGeomFormats)
			DestroyGeomPipelines(ref mGeomPipelines[i]);

		if (mScreenPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mScreenPipeline);
		if (mFontBindGroup.IsValid)
			mDevice.DestroyBindGroup(ref mFontBindGroup);
		if (mFontView.IsValid)
			mDevice.DestroyTextureView(ref mFontView);
		if (mFontTexture.IsValid)
			mDevice.DestroyTexture(ref mFontTexture);
		if (mSampler.IsValid)
			mDevice.DestroySampler(ref mSampler);
		if (mGeomLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mGeomLayout);
		if (mGridLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mGridLayout);
		if (mScreenLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mScreenLayout);
		if (mScreenBindGroupLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mScreenBindGroupLayout);
	}
}
