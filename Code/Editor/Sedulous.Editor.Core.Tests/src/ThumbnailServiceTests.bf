using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Image;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.Core.Tests;

/// The thumbnail service: icon first then one ready signal, negatives, the content hash disk
/// cache, RAM only on an unknown hash, a corrupt file self healing; and the GPU lane's one in
/// flight queue, its negatives, its disk round trip, Reset, and routing by type.
static class ThumbnailServiceTests
{
	private static void Scratch(StringView name, String outPath)
	{
		PathJoin(Directory.GetCurrentDirectory(.. scope .()), name, outPath);
		RemoveDirectoryRecursive(outPath);
	}

	[Test]
	public static void IconFirstThenTheDrawableAndOneReadySignal()
	{
		Scratch("scratch_thumbs_happy", .. scope .());
		let f = scope ThumbnailFixture("scratch_thumbs_happy");
		int ready = 0;
		f.Service.OnThumbnailReady = new [&ready](id) => { ready++; };
		Test.Assert(f.Service.Get(f.Known) == null, "a miss schedules; the caller keeps its icon");
		f.PumpLight();
		let thumb = f.Service.Get(f.Known);
		Test.Assert(thumb != null);
		Test.Assert((ready == 1) && (f.Generates == 1));
		Test.Assert(f.Service.Get(f.Known) == thumb, "a stable instance, no rescheduling");
	}

	[Test]
	public static void NegativesNeverReschedule()
	{
		Scratch("scratch_thumbs_negative", .. scope .());
		Scratch("scratch_thumbs_fail", .. scope .());
		let f = scope ThumbnailFixture("scratch_thumbs_negative");
		let unknown = Guid.Parse("00000009-0000-0000-0000-000000000009").Get();
		Test.Assert(f.Service.Get(unknown) == null);
		Test.Assert(f.Service.Get(unknown) == null);
		Test.Assert((f.Service.CachedCount == 1) && (f.Prepares == 0), "an unknown id: a negative, no job");

		let g = scope ThumbnailFixture("scratch_thumbs_fail", 0x77, true);
		Test.Assert(g.Service.Get(g.Known) == null);
		g.PumpLight();
		Test.Assert(g.Service.Get(g.Known) == null);
		Test.Assert(g.Generates == 1);
		g.PumpLight();
		Test.Assert(g.Generates == 1, "the negative held");
		g.Service.Invalidate(g.Known);
		Test.Assert(g.Service.Get(g.Known) == null);
		g.PumpLight();
		Test.Assert(g.Generates == 2, "Invalidate re-arms");
	}

	[Test]
	public static void TheContentHashDiskCacheRoundTripsWithoutRegenerating()
	{
		Scratch("scratch_thumbs_disk", .. scope .());
		{
			let f = scope ThumbnailFixture("scratch_thumbs_disk", 0xabc);
			f.Service.Get(f.Known);
			f.PumpLight();
			Test.Assert((f.Service.Get(f.Known) != null) && (f.Generates == 1));
		}
		{
			// A fresh service, a new session: the file serves; neither Generate nor Prepare.
			let f = scope ThumbnailFixture("scratch_thumbs_disk", 0xabc);
			f.Service.Get(f.Known);
			f.PumpLight();
			Test.Assert((f.Service.Get(f.Known) != null) && (f.Generates == 0) && (f.Prepares == 0));
		}
		{
			// A DIFFERENT hash, the content changed: the old file mismatches; regenerate.
			let f = scope ThumbnailFixture("scratch_thumbs_disk", 0xdef);
			f.Service.Get(f.Known);
			f.PumpLight();
			Test.Assert((f.Service.Get(f.Known) != null) && (f.Generates == 1));
		}
	}

	[Test]
	public static void AnUnknownContentHashIsRamOnly()
	{
		Scratch("scratch_thumbs_ram", .. scope .());
		{
			let f = scope ThumbnailFixture("scratch_thumbs_ram", 0);
			f.Service.Get(f.Known);
			f.PumpLight();
			Test.Assert((f.Service.Get(f.Known) != null) && (f.Generates == 1));
		}
		{
			let f = scope ThumbnailFixture("scratch_thumbs_ram", 0);
			f.Service.Get(f.Known);
			f.PumpLight();
			Test.Assert(f.Generates == 1, "nothing persisted: a fresh session regenerates");
		}
	}

	[Test]
	public static void ACorruptCacheFileSelfHeals()
	{
		Scratch("scratch_thumbs_corrupt", .. scope .());
		let path = scope String();
		{
			let f = scope ThumbnailFixture("scratch_thumbs_corrupt", 0x55);
			f.Service.Get(f.Known);
			f.PumpLight();
			Test.Assert(f.Service.Get(f.Known) != null);
			path.AppendF("{}/{}-{}.png", f.CacheDir, f.Known, (uint64)0x55);
			Test.Assert(FileExists(path));
		}
		// Corrupted: the load fails, and since the file existed Prepare was skipped, which
		// once cached a silent PERMANENT negative.
		let junk = "junk";
		Test.Assert(WriteFile(path, .((uint8*)junk.Ptr, junk.Length)) case .Ok);
		{
			let f = scope ThumbnailFixture("scratch_thumbs_corrupt", 0x55);
			Test.Assert(f.Service.Get(f.Known) == null);
			f.PumpLight();
			Test.Assert(!FileExists(path), "the stale file was deleted");
			Test.Assert(f.Service.CachedCount == 0, "and NOTHING was cached");
			Test.Assert(f.Service.Get(f.Known) == null);
			f.PumpLight();
			Test.Assert((f.Service.Get(f.Known) != null) && (f.Generates == 1));
			Test.Assert(FileExists(path), "rewritten");
		}
	}

	private static Image SolidTile(uint8 red)
	{
		let image = new Image();
		StubThumbnailGenerator.SolidTile(red, image);
		return image;
	}

	[Test]
	public static void ASceneGeneratedTypeQueuesOneGpuJobOnMiss()
	{
		Scratch("scratch_thumbs_gpu_queue", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_queue", 0x99, false, true);
		Test.Assert(fx.Service.SceneGeneratorCount == 1);
		Test.Assert(fx.Service.Get(fx.Known) == null, "a miss: queued for the stage");
		Test.Assert(fx.Service.QueuedSceneJobs == 1);
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1, "a re-query does not duplicate");
		let job = fx.Service.TakeSceneJob();
		Test.Assert((job.Id == fx.Known) && (job.Generator != null));
		Test.Assert(fx.Service.TakeSceneJob().IsEmpty, "one job in flight at a time");
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1, "the taken job still counts, no re-queue");
		int ready = 0;
		fx.Service.OnThumbnailReady = new [&ready](id) => { ready++; };
		fx.Service.AcceptSceneResult(fx.Known, SolidTile(180), true);
		Test.Assert(ready == 1);
		Test.Assert(fx.Service.Get(fx.Known) != null, "published immediately");
		Test.Assert(fx.Service.QueuedSceneJobs == 0);
		fx.PumpLight();
		bool fileExists = false;
		ListDirectory(fx.CacheDir, scope [&](name, isDirectory) => { if (name.EndsWith(".png")) fileExists = true; });
		Test.Assert(fileExists, "the PNG persisted on the light lane");
	}

	/// A new project's first open: its meshes are not cooked yet (no content hash), so a scene
	/// thumbnail would bind a missing product and fail, warning twice per asset. It waits quietly
	/// instead, and the cook finishing (InvalidateAll) lets the next Get queue it.
	[Test]
	public static void ASceneGeneratedTypeWaitsForItsCookRatherThanFailing()
	{
		Scratch("scratch_thumbs_gpu_uncooked", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_uncooked", 0, false, true);
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 0, "nothing to stage yet");
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 0, "and no retry every frame");
		fx.Hash = 0x77; // the cook finished
		fx.Service.InvalidateAll();
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1, "now it renders");
	}

	/// The cook keeps no record of a scene or a prefab, so its recipe hash is always nought;
	/// waiting for one left them with their icons for good. The generator's own hash names them.
	[Test]
	public static void ADocumentTheCookKeepsNoRecordOfIsNamedByItsGeneratorsHash()
	{
		Scratch("scratch_thumbs_gpu_document", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_document", 0, false, true, 85);
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1, "queued, not left waiting for a cook");
		let job = fx.Service.TakeSceneJob();
		Test.Assert(job.Id == fx.Known);
		fx.Service.AcceptSceneResult(fx.Known, SolidTile(90), true);
		Test.Assert(fx.Service.Get(fx.Known) != null);
		fx.PumpLight();
		Test.Assert(FileExists(scope $"{fx.CacheDir}/{fx.Known}-85.png"), "saved under its own hash");
	}

	/// How many thumbnail files the cache folder holds.
	private static int CachedFiles(StringView dir)
	{
		int files = 0;
		ListDirectory(dir, scope [&](name, isDirectory) => { if (!isDirectory) files++; });
		return files;
	}

	/// A document's thumbnail is named by what it shows as cooked: one drawn before its mesh was
	/// cooked (or before a cook remade it) is never served again, the new name missing on disk;
	/// and while a cook runs, when those recipe hashes read nought, it waits rather than file
	/// under a passing name.
	[Test]
	public static void ADocumentsFileFollowsTheCookedStateOfWhatItShowsARunningCookWaits()
	{
		Scratch("scratch_thumbs_gpu_dependent", .. scope .());
		bool cooking = false;
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_dependent", 0, false, true, 85);
		fx.Shown = Guid(0x8888, 0, 0, 0, 0, 0, 0, 0, 0, 0x99, 0x99);
		fx.ShownHash = 0; // not cooked yet
		fx.SceneGenerator.Shown.Add(fx.Shown);
		fx.Service.SetCookBusy(new [&cooking]() => cooking);

		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1);
		Test.Assert(fx.Service.TakeSceneJob().Id == fx.Known);
		fx.Service.AcceptSceneResult(fx.Known, SolidTile(90), true);
		fx.PumpLight();
		Test.Assert(CachedFiles(fx.CacheDir) == 1);

		// The cook runs: the thumbnail waits, nothing queued.
		cooking = true;
		fx.Service.InvalidateAll();
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 0, "a running cook: it waits");

		// It made the mesh: a new name, missing on disk, so the thumbnail is drawn again.
		cooking = false;
		fx.ShownHash = 0x1234;
		fx.Service.InvalidateAll();
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1, "what it shows was cooked: drawn again");
		Test.Assert(fx.Service.TakeSceneJob().Id == fx.Known);
		fx.Service.AcceptSceneResult(fx.Known, SolidTile(120), true);
		fx.PumpLight();
		Test.Assert(CachedFiles(fx.CacheDir) == 2);

		// Unchanged since: the same name, served from disk with no new drawing.
		fx.Service.InvalidateAll();
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 0, "served from its file");
		fx.PumpLight();
		Test.Assert(fx.Service.Get(fx.Known) != null);
		fx.Service.Reset();
	}

	/// A job whose assets wait for the cook (its generator asked for them) draws and caches
	/// nothing; it does not come back each frame, and the cook's InvalidateAll lets it run again.
	[Test]
	public static void AJobWaitingForItsCookCachesNothingAndRunsAgainAfterTheCook()
	{
		Scratch("scratch_thumbs_gpu_deferred", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_deferred", 0x99, false, true);
		fx.Service.Get(fx.Known);
		Test.Assert(fx.Service.TakeSceneJob().Id == fx.Known);
		fx.Service.DeferSceneJob(fx.Known);
		Test.Assert(fx.Service.QueuedSceneJobs == 0);
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 0, "waits: no retry every frame");
		fx.PumpLight();
		Test.Assert(CachedFiles(fx.CacheDir) == 0, "nothing written");
		fx.Service.InvalidateAll(); // the cook finished
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1);
		fx.Service.Reset();
	}

	[Test]
	public static void AFailedStageResultCachesANegativeAndNeverRequeues()
	{
		Scratch("scratch_thumbs_gpu_fail", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_fail", 0x99, false, true);
		fx.Service.Get(fx.Known);
		let job = fx.Service.TakeSceneJob();
		Test.Assert(job.Id == fx.Known);
		fx.Service.AcceptSceneResult(fx.Known, new Image(), false);
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 0, "the negative stopped rescheduling");
	}

	[Test]
	public static void TheSceneGeneratedDiskCacheRoundTripsThroughTheLightLane()
	{
		Scratch("scratch_thumbs_gpu_disk", .. scope .());
		{
			let fx = scope ThumbnailFixture("scratch_thumbs_gpu_disk", 0x99, false, true);
			fx.Service.Get(fx.Known);
			fx.Service.TakeSceneJob();
			fx.Service.AcceptSceneResult(fx.Known, SolidTile(90), true);
			fx.PumpLight();
		}
		// A fresh service, the same cache and hash: the file serves on the LIGHT lane and
		// the GPU queue is never touched.
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_disk", 0x99, false, true);
		Test.Assert(fx.Service.Get(fx.Known) == null, "scheduled, not yet loaded");
		Test.Assert(fx.Service.QueuedSceneJobs == 0);
		fx.PumpLight();
		Test.Assert(fx.Service.Get(fx.Known) != null);
		Test.Assert(fx.Service.QueuedSceneJobs == 0);
	}

	[Test]
	public static void ResetClearsTheGpuQueueAndDropsATakenJobsResult()
	{
		Scratch("scratch_thumbs_gpu_reset", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_reset", 0x99, false, true);
		fx.Service.Get(fx.Known);
		let job = fx.Service.TakeSceneJob();
		Test.Assert(job.Id == fx.Known);
		fx.Service.Reset();
		Test.Assert(fx.Service.QueuedSceneJobs == 0);
		fx.Service.AcceptSceneResult(job.Id, SolidTile(50), true);
		Test.Assert(fx.Service.CachedCount == 0, "dropped, not published");
	}

	[Test]
	public static void JobsRouteToTheGeneratorCoveringTheAssetsType()
	{
		Scratch("scratch_thumbs_gpu_route", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_route", 0x99, false, true);
		fx.Service.RegisterSceneGenerator(new StubSceneThumbnailGenerator("OtherGpuAsset", true));
		Test.Assert(fx.Service.SceneGeneratorCount == 2);
		Test.Assert(fx.Service.Get(fx.Known) == null);
		let job = fx.Service.TakeSceneJob();
		Test.Assert(job.Generator != null);
		let names = scope List<StringView>();
		job.Generator.AssetTypeNames(names);
		Test.Assert((names[0] == "StubGpuAsset") && !job.Generator.NeedsPrivateScene, "the stub, not the other");
		let framing = ThumbnailFraming();
		// The stage frames the bounds unless the generator has a view.
		Test.Assert((framing.Radius == 1.0f) && !framing.HasView && (framing.PrewarmSteps == 0));
		fx.Service.Reset();
	}

	/// A plugin's generator removed as it unloads, with a load of its type on the worker: the
	/// load finishes with it, publishes nothing, and then the generator goes.
	[Test]
	public static void ARemovedGeneratorFinishesTheLoadItStartedPublishesNothingThenGoes()
	{
		Scratch("scratch_thumbs_removed", .. scope .());
		let f = scope ThumbnailFixture("scratch_thumbs_removed");
		int ready = 0;
		f.Service.OnThumbnailReady = new [&ready](id) => { ready++; };
		Test.Assert(f.Service.Get(f.Known) == null); // scheduled
		f.Service.RemoveGenerator(f.Generator);
		Test.Assert(f.Service.GeneratorCount == 0);
		Test.Assert(!f.GeneratorDestroyed, "the worker may be using it");
		f.PumpLight();
		Test.Assert(f.GeneratorDestroyed, "freed once its load completed");
		Test.Assert(ready == 0, "what it drew is not published");
		Test.Assert(f.Service.Get(f.Known) == null, "its type has no generator now: the icon stays");
		f.PumpLight();
		Test.Assert(f.Prepares == 1);
	}

	/// A removed GPU generator's queued jobs go, and a job the stage took drops its result; the
	/// generator lives until then.
	[Test]
	public static void ARemovedGpuGeneratorsQueuedJobsGoAndATakenJobsResultIsDropped()
	{
		Scratch("scratch_thumbs_gpu_removed", .. scope .());
		let fx = scope ThumbnailFixture("scratch_thumbs_gpu_removed", 0x99, false, true);
		let other = new StubSceneThumbnailGenerator("OtherGpuAsset", true);
		fx.Service.RegisterSceneGenerator(other);
		fx.Service.RemoveSceneGenerator(other);
		Test.Assert(fx.Service.SceneGeneratorCount == 1);

		Test.Assert(fx.Service.Get(fx.Known) == null); // queued for the stub
		let job = fx.Service.TakeSceneJob();
		Test.Assert(job.Generator != null);
		fx.Service.RemoveSceneGenerator(job.Generator);
		Test.Assert(fx.Service.SceneGeneratorCount == 0);
		let names = scope List<StringView>();
		job.Generator.AssetTypeNames(names); // still alive while its job is out
		Test.Assert(names[0] == "StubGpuAsset");
		fx.Service.AcceptSceneResult(job.Id, SolidTile(50), true);
		Test.Assert(fx.Service.CachedCount == 0, "dropped, not published");
		Test.Assert(fx.Service.QueuedSceneJobs == 0);

		// Queued but not taken: the job goes with its generator.
		let again = new StubSceneThumbnailGenerator("StubGpuAsset", false);
		fx.Service.RegisterSceneGenerator(again);
		Test.Assert(fx.Service.Get(fx.Known) == null);
		Test.Assert(fx.Service.QueuedSceneJobs == 1);
		fx.Service.RemoveSceneGenerator(again);
		Test.Assert(fx.Service.QueuedSceneJobs == 0);
		fx.Service.Reset();
	}
}
