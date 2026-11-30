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
		int updates = 0;
		while ((updates < 400) && !host.ExitRequested)
		{
			profiler.BeginFrame();
			app.OnUpdate(host, 1.0f / 60.0f);
			profiler.EndFrame();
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
