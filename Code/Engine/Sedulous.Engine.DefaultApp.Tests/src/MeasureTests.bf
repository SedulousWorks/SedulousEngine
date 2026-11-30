using System;
using System.IO;
using Sedulous.Engine.DefaultApp;
using Sedulous.Profiler;

namespace Sedulous.Engine.DefaultApp.Tests;

/// `--measure`: frames averaged from the profiler after a warm-up, a report printed and written,
/// and the application exits.
class MeasureTests
{
	[Test]
	public static void AMeasureAveragesItsFramesWritesTheReportAndExits()
	{
		let folder = "scratch_measure";
		if (Directory.Exists(folder))
			Directory.DelTree(folder).IgnoreError();
		Directory.CreateDirectory(folder).IgnoreError();
		let outPath = scope String()..AppendF("{}/measure.txt", folder);

		let host = scope StubHost();
		let app = scope DefaultApplication();
		let three = scope String("3");
		String[4] args = .(scope String("--measure"), three, scope String("--measure-out"), outPath);
		app.SetMeasureArguments(args);
		app.SetMeasureLabel("probe");
		Test.Assert(app.Measuring);

		app.Configure(host);
		host.Subsystems.Startup();
		app.OnStartup(host);
		let profiler = GlobalProfiler();
		Test.Assert(profiler != null);
		// A counter set every frame, and a GPU pass with pipeline statistics on every frame, as a
		// device that counts them reports one.
		let counter = profiler.RegisterCounter("measure.probe", .Count);
		let passName = profiler.InternName("measure.pass");
		int updates = 0;
		while ((updates < 400) && !host.ExitRequested)
		{
			profiler.BeginFrame();
			profiler.SetCounter(counter, 10.0);
			app.OnUpdate(host, 1.0f / 60.0f);
			profiler.EndFrame();
			var pass = GpuPassEvent(passName, 0, 0, 0, 2000);
			pass.HasCounts = true;
			pass.Counts.InputPrimitives = 30;
			pass.Counts.VertexInvocations = 90;
			pass.Counts.FragmentInvocations = 500;
			GpuPassEvent[1] passes = .(pass);
			profiler.SubmitGpuPasses(profiler.LatestRecordedFrame, passes);
			updates++;
		}
		host.Subsystems.Shutdown();
		app.OnShutdown(host);
		host.Subsystems.Dispose();

		Test.Assert(host.ExitRequested && (host.ExitCode == 0), "it exits once measured");
		Test.Assert(updates > 120, scope $"after the warm-up, not {updates} updates in");
		Test.Assert(!app.Measuring);
		let report = scope String();
		Test.Assert(File.ReadAllText(outPath, report) case .Ok, "the report is written");
		Test.Assert(report.StartsWith("=== measure: probe, 3 frames after 120 warm-up ==="), report);
		Test.Assert(report.Contains("cpu scopes, per frame") && report.Contains("gpu passes, per frame"));
		// Per frame: what the GPU counted in each pass, and each counter, averaged.
		Test.Assert(report.Contains("  measure.pass: 30 primitives, 90 vertex invocations, 500 fragment invocations\n"), report);
		Test.Assert(report.Contains("  measure.probe: 10\n"), report);
		Directory.DelTree(folder).IgnoreError();
	}

	[Test]
	public static void ACountThatIsNotAPositiveNumberMeasuresNothing()
	{
		let app = scope DefaultApplication();
		String[2] args = .(scope String("--measure"), scope String("zero"));
		app.SetMeasureArguments(args);
		Test.Assert(!app.Measuring);
		args[1].Set("-5");
		app.SetMeasureArguments(args);
		Test.Assert(!app.Measuring);
	}
}
