using System;
using System.Collections;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.RenderGraph;

namespace Sedulous.RenderGraph.Tests;

/// A colour target drawn through its sRGB or UNORM twin view: an imported one through the view
/// its owner gave, a transient made with an alternate format through a view made for the frame.
class RGAlternateViewTests
{
	[Test]
	public static void APassDrawsThroughATargetsTwinView()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		var device = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		var pool = device.CreateCommandPool(.Graphics).Value;
		defer device.DestroyCommandPool(ref pool);
		var inner = pool.CreateEncoder().Value;
		defer pool.DestroyEncoder(ref inner);

		var backDesc = TextureDesc.RenderTarget(.RGBA8Unorm, 64, 64);
		backDesc.AlternateViewFormat = .RGBA8UnormSrgb;
		backDesc.Label = "RGAlternateViewTests.Back";
		var back = device.CreateTexture(backDesc).Value;
		defer device.DestroyTexture(ref back);
		var backView = device.CreateTextureView(back, .() { Format = .RGBA8Unorm, Label = "RGAlternateViewTests.Own" }).Value;
		defer device.DestroyTextureView(ref backView);
		var twin = device.CreateTextureView(back, .() { Format = .RGBA8UnormSrgb, Label = "RGAlternateViewTests.Twin" }).Value;
		defer device.DestroyTextureView(ref twin);

		let graph = scope RenderGraph(device);
		graph.SetOutputSize(64, 64);
		graph.BeginFrame(0);
		let backbuffer = graph.ImportTarget("Backbuffer", back, backView, ResourceState.Present);
		Test.Assert(!graph.HasAlternateView(backbuffer));
		graph.SetAlternateView(backbuffer, twin);
		Test.Assert(graph.HasAlternateView(backbuffer));

		let plain = graph.CreateTransient("Plain", .(TextureFormat.RGBA8UnormSrgb, 64, 64));
		var twinned = RGTextureDesc(.RGBA8UnormSrgb, 64, 64);
		twinned.AlternateViewFormat = .RGBA8Unorm;
		let scene = graph.CreateTransient("Scene", twinned);
		Test.Assert(!graph.HasAlternateView(plain));
		Test.Assert(graph.HasAlternateView(scene));

		TextureViewHandle sceneOwn = .Invalid;
		TextureViewHandle sceneTwin = .Invalid;
		graph.AddRenderPass("Scene", scope [&graph, &scene, &sceneOwn, &sceneTwin] (builder) =>
			{
				builder.SetColorTarget(0, scene, .Clear, .Store, .Black, .(), true);
				builder.SetExecute(new [&graph, &scene, &sceneOwn, &sceneTwin] (encoder) =>
					{
						sceneOwn = graph.GetTextureView(scene);
						sceneTwin = graph.GetAlternateView(scene);
					});
			});
		graph.AddRenderPass("Present", scope [&scene, &backbuffer] (builder) =>
			{
				builder.ReadTexture(scene);
				builder.SetColorTarget(0, backbuffer, .Load, .Store, .Black, .(), true);
				builder.NeverCull();
				builder.SetExecute(new (encoder) => {});
			});

		let passViews = scope List<TextureViewHandle>();
		let encoder = scope RecordingEncoder();
		encoder.Inner = inner;
		encoder.PassViews = passViews;
		Test.Assert(graph.Execute(encoder) case .Ok);
		graph.EndFrame();

		Test.Assert(passViews.Count == 2);
		Test.Assert(sceneTwin.IsValid);
		Test.Assert(sceneOwn != sceneTwin);
		Test.Assert(passViews[0] == sceneTwin);
		Test.Assert(passViews[1] == twin);
	}
}
