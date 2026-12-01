using System;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Profiler;
using Sedulous.Render;
using Sedulous.RHI;

namespace Sedulous.Render.Tests;

/// The bytes a frame writes for the GPU: the rings are mapped memory the device's counters never
/// see, so the mesh renderer publishes them as profiler counters for a measurement to read.
class FrameBytesTests
{
	[Test]
	public static void AFramePublishesTheBytesItWroteForTheGpuWhileTheProfilerRecords()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;
		let renderer = scope MeshRenderer(fixture.Device, fixture.Shaders, fixture.PsoCache,
			fixture.Materials, 2);
		if (renderer.Initialize() case .Err)
			return;

		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let material = MaterialPresets.CreatePbr("lit", .(1, 1, 1, 1), 0.0f, 0.5f);
		defer delete material;
		let scene = scope ExtractedScene();
		let rd = scene.Add<MeshRenderData>();
		rd.WorldRadius = 1.0f;
		rd.Mesh = cube;
		rd.Material = material;
		rd.RendererId = renderer.RendererId;
		rd.Category = RenderCategories.Opaque;
		var item = DrawItem(0, rd);
		ExtractedScene[1] scenes = .(scene);

		let installed = !HasGlobalProfiler();
		if (installed)
			InitGlobalProfiler(new Profiler(), true);
		defer { if (installed) ShutdownGlobalProfiler(); }
		let profiler = GlobalProfiler();
		profiler.Arm();
		defer profiler.Disarm();

		profiler.BeginFrame();
		renderer.PrepareFrame(1, 0);
		renderer.UploadSkinning(scenes, fixture.Encoder);
		let draws = scope System.Collections.List<ResolvedDraw>();
		renderer.Resolve(RenderRecordContext(), .(&item, 1), draws);
		renderer.FinishFrame();
		profiler.EndFrame();

		let frame = profiler.LatestFrame;
		Test.Assert(frame != null);
		double Counter(StringView name)
		{
			for (let value in frame.Counters)
			{
				if (profiler.Counters[(int)value.Counter].Name == name)
					return value.Value;
			}
			return -1.0;
		}
		// One lone mesh: one instance record (copied into the table) and its draw offsets, and
		// no bones.
		Test.Assert(Counter("mesh.instances bytes") == (double)sizeof(MeshInstanceData));
		Test.Assert(Counter("mesh.offsets bytes") == (double)sizeof(MeshDrawOffsets));
		Test.Assert(Counter("mesh.bones bytes") == 0.0);
		Test.Assert(Counter("mesh.views bytes") > 0.0, "the view's block");

		// The instance upload is named, each of its parts inside it, so a measurement can weigh
		// them.
		int32 Depth(StringView name)
		{
			for (let thread in frame.Threads)
			{
				for (let scopeEvent in thread.Scopes)
				{
					if (profiler.NameOf(scopeEvent.Name) == name)
						return (int32)scopeEvent.Depth;
				}
			}
			return -1;
		}
		let outer = Depth("mesh.instances");
		Test.Assert(outer >= 0);
		Test.Assert(Depth("mesh.instances.claim") == outer + 1);
		Test.Assert(Depth("mesh.instances.refresh") == outer + 1);
		Test.Assert(Depth("mesh.instances.mark") == outer + 1);
		Test.Assert(Depth("mesh.instances.end") == outer + 1);
		Test.Assert(Depth("mesh.instances.upload") == outer + 1);
	}
}
