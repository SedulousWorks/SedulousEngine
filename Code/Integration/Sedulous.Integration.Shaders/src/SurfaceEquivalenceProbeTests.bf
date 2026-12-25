using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Materials.PipelineCache;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.RHI.TestSupport;
using Sedulous.RHI.Vulkan;
using Sedulous.RHI.WebGPU;
#if BF_PLATFORM_WINDOWS
using Sedulous.RHI.DX12;
#endif
using Sedulous.Shaders;
using Sedulous.Shaders.Pipeline;
using Sedulous.Shaders.Resource;
using Sedulous.VFS;

namespace Sedulous.Integration.Shaders;

/// A surface shader renders as the engine's own does: the built-in PBR written as a lit surface
/// shader (Data/Tests/Shaders/surface_pbr), cooked by the shader pipeline into its forward, depth
/// and pick programs, draws a lit, windy sphere on a ground the same as `forward` draws them, on
/// REAL GPU backends. The test allows a rounding step, since the two programs compute the same
/// lighting in a different order (the surface samples every texture before the cut-out test) and
/// another driver may round the last bit differently, nothing more.
class SurfaceEquivalenceProbeTests
{
	private const uint32 cSize = 160;
	private const String cSurfaceName = "surface_pbr";

	private enum Backend { Vulkan, WebGpu, Dx12 }

	/// The surface PBR's programs, checked as the shader cook proves them: every variant.
	/// `timedAlpha`: the cut-out also reads Time() (the depth and pick views' clock), through a
	/// factor that is always one but that the compiler cannot fold, as a dissolve does; otherwise
	/// the depth pixel stage reads nothing of the view's buffer and its layout goes untested.
	/// `appended` goes at the end of the source.
	private static ShaderCheck CookSurfacePbr(String library, bool timedAlpha = false, StringView appended = default)
	{
		let dataRoot = FindDataRoot(.. scope String());
		Test.Assert(!dataRoot.IsEmpty);
		DataPath(dataRoot, "Engine/Shaders", library);
		let text = scope String();
		Test.Assert(System.IO.File.ReadAllText(DataPath(dataRoot, "Tests/Shaders/surface_pbr/surface_pbr.hlsl", .. scope .()), text) case .Ok);
		if (timedAlpha)
		{
			let alphaLine = "surface.alpha  = input.color.a * BaseColor.a * albedoTex.a;";
			Test.Assert(text.Contains(alphaLine));
			text.Replace(alphaLine, "surface.alpha  = input.color.a * BaseColor.a * albedoTex.a * step(-1.0, Time());");
		}
		text.Append(appended);
		var options = ShaderCheckOptions();
		options.ShaderLibrary = library;
		let check = new ShaderCheck();
		check.Run(text, "surface_pbr.hlsl", options);
		let errors = scope String();
		for (let error in check.Errors)
			error.Format(errors..Append('\n'));
		Test.Assert(check.IsOk, errors);
		// The engine's vertex stages sway every surface shader by its material's Wind group, so
		// its programs declare WIND.
		Test.Assert(!check.Programs.IsEmpty);
		Test.Assert(check.Programs[0].VertexMask.HasFlag(.Wind));
		return check;
	}

	/// The forward PBR material the scene uses, or the same values on the surface PBR, laid out by
	/// its properties block (forward's, at forward's offsets); both sway by the same Wind group,
	/// through the engine's vertex stages, which both programs' WIND variants run. THE CALLER OWNS
	/// it.
	private static Material PbrMaterial(StringView name, Float4 color, float metallic, float roughness, bool surface,
		ShaderCheck cooked, ShaderEffect wind, float windStrength)
	{
		if (!surface)
		{
			let material = MaterialPresets.CreatePbr(name, color, metallic, roughness);
			material.AddEffectGroup(wind);
			material.SetDefaultFloat("Wind.Strength", windStrength);
			material.SetDefaultFloat("Wind.Speed", 1.0f);
			material.SetDefaultFloat("Wind.Height", 0.5f);
			return material;
		}
		let builder = scope MaterialBuilder(name);
		builder..Shader(cSurfaceName)..VertexLayout(.Mesh);
		for (let property in cooked.Block.Properties)
		{
			switch (property.Type)
			{
			case .Float: builder.Float(property.Name, property.Value.X);
			case .Color: builder.Color(property.Name, property.Value);
			case .ColorHdr: builder.ColorHdr(property.Name, property.Value);
			case .Texture: builder.Texture(property.Name);
			case .Sampler: builder.Sampler(property.Name);
			default: Test.FatalError("surface_pbr declares a property kind this test does not lay out");
			}
		}
		builder.Effect(wind);
		let material = builder.Build();
		material.SetDefaultColor("BaseColor", color);
		material.SetDefaultFloat("Metallic", metallic);
		material.SetDefaultFloat("Roughness", roughness);
		material.SetDefaultFloat("Wind.Strength", windStrength);
		material.SetDefaultFloat("Wind.Speed", 1.0f);
		material.SetDefaultFloat("Wind.Height", 0.5f);
		// Laid out as forward's: the values mean the same on both.
		Test.Assert(material.FindProperty("EmissiveColor", let emissive) && (emissive.Offset == 32));
		Test.Assert(material.FindProperty("AlphaCutoff", let cutoff) && (cutoff.Offset == 56));
		material.DepthShaderName..Set(cSurfaceName).Append(ShaderSource.cDepthProgramSuffix);
		material.PickShaderName..Set(cSurfaceName).Append(ShaderSource.cPickProgramSuffix);
		return material;
	}

	/// The scene drawn twice at one time (the second frame's previous time equals its own) and
	/// read back. Empty when the frame could not be built. `cutOut` makes the ball a masked
	/// material whose alpha is under its cut-off everywhere, so its depth and shadow draws run the
	/// surface's own pixel stage and cut the whole ball away. `table` false takes MATERIAL_TABLE out
	/// of the surface programs' lattices: their materials' constants, and their wind, then come
	/// from buffers of their own. `ballWind` is the ball's sway. `beside` adds a second masked ball
	/// of the same mesh, over its cut-off and with a wind of its own. `retained` draws the same
	/// meshes from a mesh scene instead of as items. `glass` blends both balls, one behind the
	/// other with a third between them in the built-in shader, which reads the material table
	/// whether or not the surface does.
	private static void RenderScene(IDevice device, ShaderCheck cooked, bool surface, List<uint8> outPixels, bool cutOut = false,
		bool table = true, float ballWind = 0.15f, bool beside = false, bool retained = false, bool glass = false)
	{
		let dataMount = scope NativeFileSystem(FindDataRoot(.. scope String()));
		let host = scope ShaderSystemHost();
		if (host.Initialize(device, dataMount) case .Err)
			return;
		defer host.Shutdown();
		let shaders = host.System;
		for (let program in cooked.Programs)
		{
			let name = scope String(cSurfaceName)..Append(program.Suffix);
			let tableOff = table ? Sedulous.Shaders.ShaderFlags.None : Sedulous.Shaders.ShaderFlags.MaterialTable;
			shaders.RegisterSource(name, .Vertex, program.Text, program.VertexEntryPoint, program.VertexMask & ~tableOff);
			shaders.RegisterSource(name, .Fragment, program.Text, program.FragmentEntryPoint, program.FragmentMask & ~tableOff);
		}
		if (surface)
		{
			// The surface programs resolve: the draws below are the surface shader's, not a
			// fallback (a missing program would skip the draw, and the images would differ).
			Test.Assert(shaders.GetVariant(cSurfaceName, .Fragment, .GBuffer).IsValid);
			Test.Assert(shaders.GetVariant("surface_pbr.depth", .Vertex, .None).IsValid);
			// The cut-out's own depth pixel stage: what the shadow and the prepass run.
			if (cutOut)
				Test.Assert(shaders.GetVariant("surface_pbr.depth", .Fragment, .AlphaTest).IsValid);
		}

		let psoCache = scope PipelineStateCache(shaders, device);
		let materials = scope MaterialSystem();
		if (materials.Initialize(device) case .Err)
			return;
		let meshRenderer = scope MeshRenderer(device, shaders, psoCache, materials, 2);
		if (meshRenderer.Initialize() case .Err)
			return;
		let registry = scope RendererRegistry();
		registry.Register(meshRenderer);
		// The shadow maps: without them the frame records no shadow pass at all.
		let shadows = scope ShadowSystem(device, 2);
		if (shadows.Initialize() case .Err)
			return;
		let frame = scope RenderFrame(device, registry, 2, null, null, shadows);

		let sphere = Primitives.Sphere(1.0f, 48, 24);
		defer delete sphere;
		let ground = Primitives.Plane(8.0f, 8.0f);
		defer delete ground;
		let wind = shaders.EffectForFlag(.Wind);
		Test.Assert(wind != null);
		if (wind == null)
			return;
		let ball = PbrMaterial("ball", .(0.8f, 0.3f, 0.2f, 1.0f), 0.2f, 0.4f, surface, cooked, wind, ballWind);
		defer delete ball;
		let floor = PbrMaterial("floor", .(0.7f, 0.7f, 0.7f, 1.0f), 0.0f, 0.8f, surface, cooked, wind, 0.0f); // stays put
		defer delete floor;
		ball.SetDefaultFloat4("EmissiveColor", .(0.05f, 0.02f, 0.0f, 1.0f));
		if (cutOut)
		{
			ball.SetDefaultFloat4("BaseColor", .(0.8f, 0.3f, 0.2f, 0.1f));
			ball.Pipeline.BlendMode = .Masked;
		}
		if (glass)
		{
			ball.SetDefaultFloat4("BaseColor", .(0.8f, 0.3f, 0.2f, 0.5f));
			ball.Pipeline.BlendMode = .AlphaBlend;
		}

		let scene = scope ExtractedScene();
		scene.SetAmbient(.(0.15f, 0.15f, 0.18f));
		let b = scene.Add<MeshRenderData>();
		b.World = Float4x4.Translation(.(0.0f, 1.3f, -6.0f));
		b.Mesh = sphere;
		b.Material = ball;
		b.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(sphere), Internal.UnsafeCastToPtr(ball)); // as extraction sets it
		b.Category = glass ? RenderCategories.Transparent : (cutOut ? RenderCategories.Masked : RenderCategories.Opaque);
		let other = PbrMaterial("other", .(0.2f, 0.6f, 0.3f, 0.9f), 0.1f, 0.6f, surface, cooked, wind, 0.5f);
		defer delete other;
		other.Pipeline.BlendMode = glass ? .AlphaBlend : .Masked;
		let between = PbrMaterial("between", .(0.1f, 0.2f, 0.9f, 0.6f), 0.0f, 0.5f, false, cooked, wind, 0.0f);
		defer delete between;
		between.Pipeline.BlendMode = .AlphaBlend;
		if (beside)
		{
			let o = scene.Add<MeshRenderData>();
			o.World = Float4x4.Translation(.(1.8f, 1.3f, -6.5f));
			o.Mesh = sphere;
			o.Material = other;
			o.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(sphere), Internal.UnsafeCastToPtr(other));
			o.Category = glass ? RenderCategories.Transparent : RenderCategories.Masked;
			if (glass)
			{
				o.World = Float4x4.Translation(.(0.9f, 1.3f, -7.5f));
				let m = scene.Add<MeshRenderData>();
				m.World = Float4x4.Translation(.(0.5f, 1.3f, -6.8f));
				m.Mesh = sphere;
				m.Material = between;
				m.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(sphere), Internal.UnsafeCastToPtr(between));
				m.Category = RenderCategories.Transparent;
			}
		}
		let g = scene.Add<MeshRenderData>();
		g.World = Float4x4.Translation(.(0.0f, 0.0f, -6.0f));
		g.Mesh = ground;
		g.Material = floor;
		g.SortBatchKey = SortKeys.BatchKey(Internal.UnsafeCastToPtr(ground), Internal.UnsafeCastToPtr(floor));
		g.Category = RenderCategories.Opaque;
		// Their bounds as extraction gives them, which the shadow is fitted to.
		for (let item in scene.Items)
		{
			let mesh = (MeshRenderData)item;
			let local = mesh.Mesh.Bounds;
			mesh.WorldBounds = AABB(TransformPoint(local.Min, mesh.World), TransformPoint(local.Max, mesh.World));
			mesh.WorldCenter = TransformPoint(local.Center(), mesh.World);
			mesh.WorldRadius = 0.5f * Length(local.Max - local.Min);
		}
		let meshes = scope MeshScene();
		defer meshRenderer.ForgetMeshScene(meshes);
		if (retained)
		{
			uint64 entity = 1;
			Material[4] used = .();
			int n = 0;
			for (let item in scene.Items)
			{
				let mesh = (MeshRenderData)item;
				used[n] = mesh.Material;
				var description = MeshObjectDescription();
				description.Mesh = mesh.Mesh;
				description.Materials = .(&used[n], 1);
				description.Category = mesh.Category;
				description.EntityId = entity++;
				Test.Assert(meshes.Add(description, mesh.World, mesh.Mesh.Bounds).IsAssigned);
				n++;
			}
			scene.Reset();
			scene.SetAmbient(.(0.15f, 0.15f, 0.18f));
		}
		var sun = GpuLight();
		sun.Type = 0.0f;
		sun.DirectionWS = Normalized(Float3(0.4f, -1.0f, -0.3f));
		sun.Intensity = 3.0f;
		sun.ShadowIndex = 0.0f;
		sun.ShadowStrength = 1.0f;
		scene.AddLight(sun);
		var shadow = DirectionalShadow();
		shadow.Direction = sun.DirectionWS;
		shadow.Valid = true;
		scene.SetDirectionalShadow(shadow);

		var camera = ViewCamera();
		camera.View = Float4x4.LookAtRH(.(0, 2.5f, 0), .(0, 0.8f, -6), .(0, 1, 0));
		camera.Projection = Float4x4.PerspectiveFovRH(1.0472f, 1.0f, 0.1f, 100.0f);
		camera.Position = .(0, 2.5f, 0);
		camera.FarZ = 100.0f;

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8Unorm;
		textureDesc.Width = cSize;
		textureDesc.Height = cSize;
		textureDesc.Usage = .RenderTarget | .CopySrc;
		textureDesc.Label = "surface.target";
		if (!(device.CreateTexture(textureDesc) case .Ok(var target)))
			return;
		defer device.DestroyTexture(ref target);
		var viewDesc = TextureViewDesc();
		viewDesc.Format = .RGBA8Unorm;
		if (!(device.CreateTextureView(target, viewDesc) case .Ok(var targetView)))
			return;
		defer device.DestroyTextureView(ref targetView);
		if (!(device.CreateCommandPool(.Graphics) case .Ok(var pool)))
			return;
		defer device.DestroyCommandPool(ref pool);
		if (!(device.CreateFence(0) case .Ok(var fence)))
			return;
		defer device.DestroyFence(ref fence);
		let queue = device.GetQueue(.Graphics);
		if (queue == null)
			return;

		var settings = ViewSettings();
		settings.Clear = ClearColor.Black;
		settings.TargetTexture = target;
		settings.TargetFinalState = .CopySrc;
		settings.Post.TaaEnabled = false;
		settings.Post.BloomEnabled = false;
		for (uint32 i = 0; i < 2; i++)
		{
			if (!(pool.CreateEncoder() case .Ok(var encoder)))
				return;
			settings.TargetCurrentState = (i == 0) ? .Undefined : .CopySrc;
			frame.SetTime(1.25f); // mid-sway: the sphere's top has moved
			frame.Begin(encoder, i % 2);
			meshes.BeginFrame();
			let view = frame.AddView(scene, camera, settings, targetView, .RGBA8Unorm, cSize, cSize);
			Test.Assert(view != null);
			if (retained)
				view.SetMeshScene(meshes);
			frame.End();
			let commandBuffer = encoder.Finish();
			if (commandBuffer == null)
			{
				pool.DestroyEncoder(ref encoder);
				return;
			}
			var buffers = ICommandBuffer[1](commandBuffer);
			queue.Submit(.(&buffers[0], 1), fence, (uint64)i + 1);
			fence.Wait((uint64)i + 1);
			pool.DestroyEncoder(ref encoder);
		}

		if (surface && !glass) // the glass's middle ball is in it either way
		{
			// The constants are in the table exactly when the programs read them there.
			Test.Assert((meshRenderer.Materials.RowCount > 0) == table, "the material table holds the surface's constants");
		}
		let image = RhiTestSupport.Readback(device, target, cSize, cSize);
		defer delete image;
		device.WaitIdle();
		if ((image != null) && image.Valid)
			outPixels.AddRange(image.Rgba);
	}

	private static void Probe(IDevice device, ShaderCheck cooked, Backend kind)
	{
		let forward = scope List<uint8>();
		RenderScene(device, cooked, false, forward);
		let surface = scope List<uint8>();
		RenderScene(device, cooked, true, surface);
		Test.Assert(forward.Count == cSize * cSize * 4, scope $"{kind}: forward rendered");
		Test.Assert(surface.Count == forward.Count, scope $"{kind}: the surface rendered");

		uint32 lit = 0; // pixels the scene covers (not the black clear)
		uint32 worst = 0; // the largest channel difference
		uint32 differing = 0; // pixels off by more than rounding
		for (int i = 0; i < forward.Count; i += 4)
		{
			let luma = (uint32)forward[i] + forward[i + 1] + forward[i + 2];
			if (luma > 15)
				lit++;
			uint32 d = 0;
			for (int c < 3)
				d = Math.Max(d, (uint32)Math.Abs((int32)forward[i + c] - (int32)surface[i + c]));
			worst = Math.Max(worst, d);
			if (d > 2)
				differing++;
		}
		Console.WriteLine(scope $"{kind}: lit pixels {lit}, worst channel difference {worst}, pixels off by more than 2: {differing}");
		Test.Assert(lit > cSize * cSize / 4, scope $"{kind}: the scene fills the frame");
		Test.Assert(worst <= 3, scope $"{kind}: rounding, not a different picture ({worst})");
		Test.Assert(differing <= cSize * cSize / 200, scope $"{kind}: {differing} pixels differ");
	}

	/// The largest colour channel difference between two pictures.
	private static uint32 WorstDifference(List<uint8> a, List<uint8> b)
	{
		uint32 worst = 0;
		for (int i < a.Count)
		{
			if ((i % 4) != 3)
				worst = Math.Max(worst, (uint32)Math.Abs((int32)a[i] - (int32)b[i]));
		}
		return worst;
	}

	/// The surface programs reading their values from the material table against the same ones
	/// reading each material's own buffers: the same picture, in Surface(), in Vertex() and in the
	/// sway, which does move the ball.
	private static void TableProbe(IDevice device, ShaderCheck cooked, Backend kind)
	{
		let still = scope List<uint8>();
		let swaying = scope List<uint8>();
		for (let sways in bool[2](false, true))
		{
			let wind = sways ? 0.4f : 0.0f;
			let buffer = scope List<uint8>();
			RenderScene(device, cooked, true, buffer, false, false, wind);
			let table = sways ? swaying : still;
			RenderScene(device, cooked, true, table, false, true, wind);
			let name = sways ? "swaying" : "still";
			Test.Assert(buffer.Count == cSize * cSize * 4, scope $"{kind} {name}: the buffer form rendered");
			Test.Assert(table.Count == buffer.Count, scope $"{kind} {name}: the table form rendered");
			uint32 lit = 0;
			for (int i = 0; i < buffer.Count; i += 4)
			{
				if ((uint32)buffer[i] + buffer[i + 1] + buffer[i + 2] > 15)
					lit++;
			}
			let worst = WorstDifference(buffer, table);
			Console.WriteLine(scope $"{kind} {name}: lit pixels {lit}, worst channel difference {worst}");
			Test.Assert(lit > cSize * cSize / 4, scope $"{kind} {name}: the scene fills the frame");
			Test.Assert(worst <= 1, scope $"{kind} {name}: the table draws what the buffers draw ({worst})");
		}
		Test.Assert(WorstDifference(still, swaying) > 8, scope $"{kind}: the sway moves the ball");
	}

	/// Two cut-outs of one mesh, one under its cut-off everywhere and one over it, which the shadow
	/// draws together from the material table: each keeps its own threshold and its own sway, in
	/// the surface's depth program and in the built-in one, as from buffers of their own.
	private static void CutOutTableProbe(IDevice device, ShaderCheck cooked, Backend kind)
	{
		let wind = 0.15f;
		let buffer = scope List<uint8>();
		RenderScene(device, cooked, true, buffer, true, false, wind, true);
		let table = scope List<uint8>();
		RenderScene(device, cooked, true, table, true, true, wind, true);
		let builtIn = scope List<uint8>();
		RenderScene(device, cooked, false, builtIn, true, true, wind, true);
		let alone = scope List<uint8>();
		RenderScene(device, cooked, true, alone, true, true, wind, false);
		Test.Assert(buffer.Count == cSize * cSize * 4, scope $"{kind}: the buffer form rendered");
		Test.Assert((table.Count == buffer.Count) && (builtIn.Count == buffer.Count) && (alone.Count == buffer.Count),
			scope $"{kind}: every form rendered");
		let worst = WorstDifference(buffer, table);
		let worstBuiltIn = WorstDifference(builtIn, table);
		// From a mesh scene the second ball takes the first's draws, with its own material's
		// values; from buffers of their own each ball is resolved by itself.
		let retainedBuffer = scope List<uint8>();
		RenderScene(device, cooked, true, retainedBuffer, true, false, wind, true, true);
		let retained = scope List<uint8>();
		RenderScene(device, cooked, true, retained, true, true, wind, true, true);
		let retainedBuiltIn = scope List<uint8>();
		RenderScene(device, cooked, false, retainedBuiltIn, true, true, wind, true, true);
		Test.Assert((retainedBuffer.Count == buffer.Count) && (retained.Count == buffer.Count)
			&& (retainedBuiltIn.Count == buffer.Count), scope $"{kind}: every mesh scene form rendered");
		let worstRetained = WorstDifference(retained, retainedBuffer);
		let worstRetainedBuiltIn = WorstDifference(retainedBuiltIn, retainedBuffer);
		let fromItems = WorstDifference(retainedBuffer, buffer);
		Console.WriteLine(scope $"{kind} cut-outs: worst channel difference {worst}, from the built-in {worstBuiltIn}, in a mesh scene {worstRetained}, its built-in {worstRetainedBuiltIn}, a mesh scene from items {fromItems}");
		Test.Assert(fromItems <= 1, scope $"{kind}: the mesh scene draws what the items draw ({fromItems})");
		Test.Assert(worstRetained <= 1, scope $"{kind}: the mesh scene's table shadow is its buffers' ({worstRetained})");
		Test.Assert(worstRetainedBuiltIn <= 1, scope $"{kind}: the mesh scene's built-in shadow is its buffers' ({worstRetainedBuiltIn})");
		Test.Assert(worst <= 1, scope $"{kind}: the table's shadow is the buffers' ({worst})");
		Test.Assert(worstBuiltIn <= 3, scope $"{kind}: the built-in program's shadow is the surface's ({worstBuiltIn})");
		Test.Assert(WorstDifference(alone, table) > 8, scope $"{kind}: the second ball does draw");
	}

	/// Glass balls one behind another, the middle one from the material table and the others from
	/// buffers of their own, then all from the table: blended farthest first either way.
	private static void GlassTableProbe(IDevice device, ShaderCheck cooked, Backend kind)
	{
		let buffer = scope List<uint8>();
		RenderScene(device, cooked, true, buffer, false, false, 0.15f, true, false, true);
		let table = scope List<uint8>();
		RenderScene(device, cooked, true, table, false, true, 0.15f, true, false, true);
		let alone = scope List<uint8>();
		RenderScene(device, cooked, true, alone, false, true, 0.15f, false, false, true);
		Test.Assert(buffer.Count == cSize * cSize * 4, scope $"{kind}: the buffer form rendered");
		Test.Assert((table.Count == buffer.Count) && (alone.Count == buffer.Count), scope $"{kind}: every form rendered");
		let worst = WorstDifference(buffer, table);
		Console.WriteLine(scope $"{kind} glass: worst channel difference {worst}");
		Test.Assert(worst <= 1, scope $"{kind}: the table's glass is the buffers' ({worst})");
		Test.Assert(WorstDifference(alone, table) > 8, scope $"{kind}: the balls behind do show through");
	}

	/// Runs `probe` on each backend this machine has.
	private static void ForEachBackend(ShaderCheck cooked, function void(IDevice device, ShaderCheck cooked, Backend kind) probe)
	{
		for (let kind in scope Backend[](.Vulkan, .WebGpu, .Dx12))
		{
			IBackend backend = null;
			switch (kind)
			{
			case .Vulkan:
				if (VulkanRhi.CreateBackend(false) case .Ok(let created))
					backend = created;
			case .WebGpu:
				if (WebGpuRhi.CreateBackend() case .Ok(let created))
					backend = created;
			case .Dx12:
#if BF_PLATFORM_WINDOWS
				if (DxRhi.CreateBackend() case .Ok(let created))
					backend = created;
#endif
			}
			if (backend == null)
				continue;
			let device = RhiTestSupport.MakeTestDevice(backend);
			if (device != null)
			{
				probe(device, cooked, kind);
				device.Destroy();
			}
			else
			{
				Console.WriteLine(scope $"{kind} unavailable: skipped");
			}
			backend.Destroy();
			delete backend;
		}
	}

	[Test]
	public static void TheBuiltInPbrAsASurfaceRendersAsForwardDoesWindAndShadowIncluded()
	{
		{
			let compiler = scope ShaderCompiler();
			if (compiler.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let cooked = CookSurfacePbr(scope .());
		defer delete cooked;
		ForEachBackend(cooked, => Probe);
	}

	/// A surface's properties from the material table draw what its own buffer draws. A Vertex()
	/// that reads properties: the ball, less rough than the floor, is raised by a different
	/// amount, so constants missing from the vertex stage would move it.
	[Test]
	public static void ASurfacesPropertiesFromTheMaterialTableDrawWhatItsOwnBufferDraws()
	{
		{
			let compiler = scope ShaderCompiler();
			if (compiler.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let cooked = CookSurfacePbr(scope .(), false,
			"\nvoid Vertex(inout VertexInput v) {\n    v.position.y += Roughness * 0.5 + BaseColor.r * 0.25;\n}\n");
		defer delete cooked;
		ForEachBackend(cooked, => TableProbe);
	}

	/// Cut-outs drawn together in a shadow each keep their own threshold and sway.
	[Test]
	public static void CutOutsDrawnTogetherInAShadowEachKeepTheirOwnThresholdAndSway()
	{
		{
			let compiler = scope ShaderCompiler();
			if (compiler.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let cooked = CookSurfacePbr(scope .());
		defer delete cooked;
		ForEachBackend(cooked, => CutOutTableProbe);
	}

	/// Glass blends in depth order, from the material table and beside it.
	[Test]
	public static void GlassBlendsInDepthOrderFromTheMaterialTableAndBesideIt()
	{
		{
			let compiler = scope ShaderCompiler();
			if (compiler.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let cooked = CookSurfacePbr(scope .());
		defer delete cooked;
		ForEachBackend(cooked, => GlassTableProbe);
	}

	/// A masked surface's depth and pick pixel stages run its Surface() at the view's camera and
	/// time, read from the shadow view's buffer: the layout must give that buffer to the pixel
	/// stage too. Vulkan with validation on, as a dissolve found it (a validation error the driver
	/// tolerates; WebGPU refuses such a pipeline). The cut ball is gone, and so is its shadow.
	[Test]
	public static void AMaskedSurfacesShadowRunsItsCutOutUnderValidation()
	{
		{
			let compiler = scope ShaderCompiler();
			if (compiler.Initialize() case .Err) { Console.WriteLine("SKIP: no DXC runtime"); return; }
		}
		let cooked = CookSurfacePbr(scope .(), true);
		defer delete cooked;
		if (!(VulkanRhi.CreateBackend(true) case .Ok(let backend)))
		{
			Console.WriteLine("SKIP: no Vulkan");
			return;
		}
		defer { backend.Destroy(); delete backend; }
		let device = RhiTestSupport.MakeTestDevice(backend);
		if (device == null)
		{
			Console.WriteLine("SKIP: no Vulkan device");
			return;
		}
		let errorsBefore = VulkanRhi.ValidationErrorCount;
		let whole = scope List<uint8>();
		RenderScene(device, cooked, true, whole);
		let cut = scope List<uint8>();
		RenderScene(device, cooked, true, cut, true);
		device.Destroy();
		Test.Assert(VulkanRhi.ValidationErrorCount == errorsBefore, scope $"{VulkanRhi.ValidationErrorCount - errorsBefore} validation errors");
		Test.Assert(whole.Count == cSize * cSize * 4);
		Test.Assert(cut.Count == whole.Count);
		// The ball covers a good part of the frame; cut away, the ground shows there instead.
		uint32 changed = 0;
		for (int i = 0; i < whole.Count; i += 4)
		{
			int32 d = 0;
			for (int c < 3)
				d = Math.Max(d, Math.Abs((int32)whole[i + c] - (int32)cut[i + c]));
			if (d > 8)
				changed++;
		}
		Console.WriteLine(scope $"pixels the cut changes: {changed}");
		Test.Assert(changed > cSize * cSize / 20, scope $"{changed} pixels changed");
	}
}
