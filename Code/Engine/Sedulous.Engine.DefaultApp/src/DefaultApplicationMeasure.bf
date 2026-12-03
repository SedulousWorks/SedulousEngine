using System;
using System.Collections;
using System.IO;
using Sedulous.Profiler;
using Sedulous.Runtime.Client;

namespace Sedulous.Engine.DefaultApp;

/// `--measure <frames>`: after a warm-up, the average of that many frames from the profiler (every
/// CPU scope and GPU pass, per frame), printed, written to `--measure-out <file>` if given, and the
/// application exits. For numbers that compare across builds: measure a Release build.
extension DefaultApplication
{
	private const uint64 cMeasureWarmupFrames = 120;
	/// A frame's GPU passes arrive a few frames late.
	private const uint64 cMeasureGpuLagFrames = 4;

	private uint64 mMeasureFrames = 0;
	/// The render subsystem's MeshScenes from the start: on by default, `--no-mesh-scene` turns it
	/// off (plain meshes extracted every frame), `--mesh-scene` names the default for runs compared
	/// under `--measure`.
	private bool mMeshScenesAtStart = true;
	private String mMeasureOut = new .() ~ delete _;
	private String mMeasureLabel = new .() ~ delete _;
	private uint64 mMeasureUpdates = 0;
	/// The first profiler frame measured.
	private uint64 mMeasureFirst = 0;
	private uint64 mMeasured = 0;
	private double mMeasureFrameMs = 0.0;
	private double mMeasureGpuFrameMs = 0.0;
	private uint64 mMeasureGpuFrames = 0;
	/// By scope or pass name, the milliseconds summed over the frames measured.
	private Dictionary<uint32, double> mMeasureCpuMs = new .() ~ delete _;
	private Dictionary<uint32, double> mMeasureGpuMs = new .() ~ delete _;
	/// What the GPU counted per pass (where the device counts pipeline statistics), summed.
	private struct MeasuredPassCounts
	{
		public double Primitives;
		public double Vertices;
		public double Fragments;
		public uint64 Frames;
	}
	private Dictionary<uint32, MeasuredPassCounts> mMeasurePassCounts = new .() ~ delete _;
	/// The profiler's counters, summed.
	private Dictionary<uint32, double> mMeasureCounters = new .() ~ delete _;

	/// Takes `--measure <frames>`, `--measure-out <file>`, `--mesh-scene` and `--no-mesh-scene` from
	/// the command line.
	public void SetMeasureArguments(Span<String> args)
	{
		for (int i = 0; i < args.Length; i++)
		{
			if ((args[i] == "--measure") && (i + 1 < args.Length))
			{
				let frames = int64.Parse(args[++i]);
				mMeasureFrames = ((frames case .Ok(let count)) && (count > 0)) ? (uint64)count : 0;
			}
			else if ((args[i] == "--measure-out") && (i + 1 < args.Length))
				mMeasureOut.Set(args[++i]);
			else if (args[i] == "--mesh-scene")
				mMeshScenesAtStart = true; // the default, named for runs compared under --measure
			else if (args[i] == "--no-mesh-scene")
				mMeshScenesAtStart = false; // plain meshes extracted every frame, as before mesh scenes
		}
#if SHIPPING
		if (mMeasureFrames > 0)
		{
			Console.Error.WriteLine("--measure needs a build with the profiler (not ShippingRelease); ignored");
			mMeasureFrames = 0;
		}
#endif
	}

	public bool Measuring => mMeasureFrames > 0;

	/// What the measurement's report names as what was measured (the player its project and scene).
	public void SetMeasureLabel(StringView label) => mMeasureLabel.Set(label);

	/// After the warm-up, one profiler frame per update, read once its GPU passes are in.
	private void MeasureStep(IApplicationHost host)
	{
		if (!HasGlobalProfiler())
			return;
		let profiler = GlobalProfiler();
		if (++mMeasureUpdates == 1)
		{
			profiler.Arm();
			return;
		}
		if ((mMeasureUpdates < cMeasureWarmupFrames) || (profiler.LatestRecordedFrame < cMeasureGpuLagFrames))
			return;
		let number = profiler.LatestRecordedFrame - cMeasureGpuLagFrames;
		if (mMeasureFirst == 0)
			mMeasureFirst = number;
		if (number < mMeasureFirst + mMeasured)
			return; // read already

		let frame = profiler.Frame(mMeasureFirst + mMeasured);
		mMeasured++;
		if (frame != null)
		{
			mMeasureFrameMs += frame.Ms;
			for (let thread in frame.Threads)
			{
				for (let span in thread.Scopes)
					AddMeasuredMs(mMeasureCpuMs, span.Name, ProfileClock.ToMilliseconds(span.EndTick - span.BeginTick));
			}
			if (frame.GpuValid && !frame.Gpu.IsEmpty)
			{
				int64 begin = int64.MaxValue;
				int64 end = int64.MinValue;
				for (let pass in frame.Gpu)
				{
					AddMeasuredMs(mMeasureGpuMs, pass.Name, ProfileClock.ToMilliseconds(pass.EndTick - pass.BeginTick));
					if (pass.HasCounts)
					{
						if (mMeasurePassCounts.TryAdd(pass.Name, ?, let counts))
							*counts = .();
						counts.Primitives += (double)pass.Counts.InputPrimitives;
						counts.Vertices += (double)pass.Counts.VertexInvocations;
						counts.Fragments += (double)pass.Counts.FragmentInvocations;
						counts.Frames++;
					}
					begin = Math.Min(begin, pass.BeginTick);
					end = Math.Max(end, pass.EndTick);
				}
				mMeasureGpuFrameMs += ProfileClock.ToMilliseconds(end - begin);
				mMeasureGpuFrames++;
			}
			for (let counter in frame.Counters)
				AddMeasuredMs(mMeasureCounters, counter.Counter, counter.Value);
		}
		if (mMeasured >= mMeasureFrames)
		{
			let report = scope String();
			BuildMeasurement(profiler, report);
			Console.Write(report);
			if (!mMeasureOut.IsEmpty && (File.WriteAllText(mMeasureOut, report) case .Err))
				Console.Error.WriteLine(scope $"--measure-out: could not write {mMeasureOut}");
			host.RequestExit(0);
			mMeasureFrames = 0;
		}
	}

	private static void AddMeasuredMs(Dictionary<uint32, double> sums, uint32 name, double ms)
	{
		if (sums.TryAdd(name, let key, let value))
			*value = ms;
		else
			*value += ms;
	}

	/// Milliseconds to the microsecond, for a report that reads and compares.
	private static double Micro(double ms) => Math.Round(ms * 1000.0) / 1000.0;

	private void BuildMeasurement(Profiler profiler, String outText)
	{
		let label = mMeasureLabel.IsEmpty ? "(unlabelled)" : (StringView)mMeasureLabel;
		let gpuFrameMs = (mMeasureGpuFrames > 0) ? mMeasureGpuFrameMs / (double)mMeasureGpuFrames : 0.0;
		outText.AppendF("=== measure: {}, {} frames after {} warm-up ===\n", label, mMeasured, cMeasureWarmupFrames);
		outText.AppendF("frame {} ms  gpu frame {} ms ({} frames with GPU passes)\n",
			Micro(mMeasureFrameMs / (double)mMeasured), Micro(gpuFrameMs), mMeasureGpuFrames);
		outText.Append("cpu scopes, per frame (summed over threads and calls):\n");
		AppendMeasuredSums(outText, profiler, mMeasureCpuMs, mMeasured);
		outText.Append("gpu passes, per frame:\n");
		AppendMeasuredSums(outText, profiler, mMeasureGpuMs, mMeasured);

		if (!mMeasurePassCounts.IsEmpty)
		{
			outText.Append("gpu pass counts, per frame (pipeline statistics):\n");
			let passes = scope List<(StringView name, MeasuredPassCounts counts)>();
			for (let (name, counts) in mMeasurePassCounts)
				passes.Add((profiler.NameOf(name), counts));
			passes.Sort(scope (a, b) => a.name.CompareTo(b.name));
			for (let pass in passes)
			{
				let frames = (double)pass.counts.Frames;
				outText.AppendF("  {}: {} primitives, {} vertex invocations, {} fragment invocations\n", pass.name,
					Math.Round(pass.counts.Primitives / frames), Math.Round(pass.counts.Vertices / frames),
					Math.Round(pass.counts.Fragments / frames));
			}
		}
		if (!mMeasureCounters.IsEmpty)
		{
			// The engine's counters (the device's draws and binds, memory, the renderer's bytes), by
			// name, so two reports read line against line.
			outText.Append("counters, per frame:\n");
			let infos = profiler.Counters;
			let rows = scope List<(StringView name, double value)>();
			for (let (counter, sum) in mMeasureCounters)
				rows.Add(((counter < (uint32)infos.Length) ? (StringView)infos[(int)counter].Name : "?", sum / (double)mMeasured));
			rows.Sort(scope (a, b) => a.name.CompareTo(b.name));
			for (let row in rows)
				outText.AppendF("  {}: {}\n", row.name, Micro(row.value));
		}
	}

	private static void AppendMeasuredSums(String outText, Profiler profiler, Dictionary<uint32, double> sums,
		uint64 frames)
	{
		let rows = scope List<(uint32 name, double ms)>();
		for (let (name, ms) in sums)
			rows.Add((name, ms / (double)frames));
		rows.Sort(scope (a, b) => b.ms <=> a.ms);
		for (let row in rows)
			outText.AppendF("  {} ms  {}\n", Micro(row.ms), profiler.NameOf(row.name));
	}
}
