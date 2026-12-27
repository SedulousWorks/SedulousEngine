using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using internal Sedulous.Core;

namespace Sedulous.Core.Tests;

// Bodies capture by reference with [&], since Beef captures by value otherwise. That is
// safe here because every case waits for its work before the captured locals leave
// scope; a job outliving them would be reading freed stack.

/// The job system: submission, dependencies, fan-out, caller participation, and the
/// isolation of two pools from each other.
class JobSystemTests
{
	[Test]
	public static void RunsEverySubmittedJob()
	{
		let jobs = scope JobSystem(4);
		var counter = 0;
		let lock = scope Monitor();

		let done = scope Counter(100);
		for (int i < 100)
		{
			jobs.Submit(new [&lock, &counter] () =>
				{
					using (lock.Enter())
						counter++;
				}, done);
		}
		jobs.Wait(done);

		Test.Assert(counter == 100);
	}

	/// A pool of zero workers is valid: the caller runs everything when it waits, which
	/// is the single-threaded fallback.
	[Test]
	public static void ZeroWorkersRunsInlineOnTheCaller()
	{
		let jobs = scope JobSystem(0);
		Test.Assert(jobs.WorkerCount == 0);

		var ran = 0;
		let done = scope Counter(10);
		for (int i < 10)
			jobs.Submit(new [&ran] () => { ran++; }, done);

		// Nothing has run yet: there is no worker to run it.
		jobs.Wait(done);
		Test.Assert(ran == 10);
	}

	/// Zero means zero, not auto. Without this the single-threaded path is unreachable
	/// through the API, and so untestable anywhere with cores to spare.
	[Test]
	public static void AutoIsDistinctFromAnExplicitZero()
	{
		let auto = scope JobSystem(JobSystem.Auto);
		let cores = JobSystem.LogicalCoreCount();
		Test.Assert(auto.WorkerCount == ((cores > 1) ? (cores - 1) : 0));

		// The default argument is auto, not zero.
		let byDefault = scope JobSystem();
		Test.Assert(byDefault.WorkerCount == auto.WorkerCount);

		let explicitZero = scope JobSystem(0);
		Test.Assert(explicitZero.WorkerCount == 0);
	}

	[Test]
	public static void WaitForAllDrainsEverything()
	{
		let jobs = scope JobSystem(3);
		var counter = 0;
		let lock = scope Monitor();

		for (int i < 50)
		{
			jobs.Submit(new [&lock, &counter] () =>
				{
					using (lock.Enter())
						counter++;
				});
		}
		jobs.WaitForAll();
		Test.Assert(counter == 50);
	}

	[Test]
	public static void ParallelForCoversTheRangeExactlyOnce()
	{
		let jobs = scope JobSystem(4);
		let count = 1000;
		let seen = scope int[count]*;
		Internal.MemSet(seen, 0, count * sizeof(int));

		jobs.ParallelFor(count, scope (i) => { seen[i]++; });

		for (int i < count)
			Test.Assert(seen[i] == 1, scope $"index {i} ran {seen[i]} times");
	}

	/// A grain size larger than the range still produces one chunk covering all of it,
	/// and a grain of one produces a chunk per item.
	[Test]
	public static void ParallelForHonoursGrainSize()
	{
		let jobs = scope JobSystem(2);
		let count = 64;

		for (let grain in int32[?](1, 7, 64, 1000))
		{
			let seen = scope:: int[count]*;
			Internal.MemSet(seen, 0, count * sizeof(int));
			jobs.ParallelFor(count, scope:: (i) => { seen[i]++; }, grain);
			for (int i < count)
				Test.Assert(seen[i] == 1, scope $"grain {grain}, index {i}");
		}
	}

	[Test]
	public static void ParallelForOverAnEmptyRangeDoesNothing()
	{
		let jobs = scope JobSystem(2);
		var ran = 0;
		jobs.ParallelFor(0, scope [&ran] (i) => { ran++; });
		Test.Assert(ran == 0);
	}

	/// Many dependencies fanning into one continuation: it must not run until the last of
	/// them has finished, and must see all of their work.
	[Test]
	public static void SubmitAfterRunsOnlyOnceItsCounterReachesZero()
	{
		let jobs = scope JobSystem(4);
		const int32 kWork = 200;

		var work = 0;
		var seenByFinalize = -1;
		var finalizeRan = false;
		let lock = scope Monitor();

		let gate = scope Counter(kWork);
		for (int32 i < kWork)
		{
			jobs.Submit(new [&lock, &work] () =>
				{
					using (lock.Enter())
						work++;
				}, gate);
		}

		jobs.SubmitAfter(gate, new [&lock, &seenByFinalize, &finalizeRan, &work] () =>
			{
				using (lock.Enter())
				{
					seenByFinalize = work;
					finalizeRan = true;
				}
			});

		jobs.WaitForAll();

		// WaitForAll did not return before the continuation, and the continuation ran
		// strictly after every one of its dependencies.
		Test.Assert(finalizeRan);
		Test.Assert(seenByFinalize == kWork, scope $"finalize saw {seenByFinalize} of {kWork}");
	}

	/// The ordering itself, in the small: a continuation parked behind a held gate runs
	/// only once the job that releases the gate has finished.
	[Test]
	public static void SubmitAfterOrdersTheContinuationAfterItsDependency()
	{
		let jobs = scope JobSystem(2);
		var order = scope String();
		let lock = scope Monitor();

		// One job will signal the gate, so it starts at one and B parks behind it.
		let gate = scope Counter(1);
		let finished = scope Counter(1);
		jobs.SubmitAfter(gate, new [&lock, &order] () =>
			{
				using (lock.Enter())
					order.Append('B');
			}, finished);

		// Nothing decrements the gate yet, so B must still be parked.
		Thread.Sleep(20);
		Test.Assert(order.IsEmpty);

		jobs.Submit(new [&lock, &order] () =>
			{
				using (lock.Enter())
					order.Append('A');
			}, gate);

		jobs.Wait(finished);
		Test.Assert(order == "AB", scope $"order was '{order}'");
	}

	/// A dependency that is already satisfied schedules immediately rather than waiting
	/// for a decrement that will never come.
	[Test]
	public static void SubmitAfterAnAlreadyZeroCounterRunsImmediately()
	{
		let jobs = scope JobSystem(2);
		let satisfied = scope Counter();
		Test.Assert(satisfied.Value == 0);

		var ran = false;
		let done = scope Counter(1);
		jobs.SubmitAfter(satisfied, new [&ran] () => { ran = true; }, done);
		jobs.Wait(done);
		Test.Assert(ran);
	}

	/// Waiting participates: the calling thread runs jobs rather than blocking. With no
	/// workers at all this is the only way the work can complete, which is what proves
	/// it rather than merely suggesting it.
	[Test]
	public static void WaitParticipatesRatherThanBlocking()
	{
		let jobs = scope JobSystem(0);
		let done = scope Counter(20);
		var ran = 0;

		for (int i < 20)
			jobs.Submit(new [&ran] () => { ran++; }, done);

		Test.Assert(ran == 0);
		jobs.Wait(done);
		Test.Assert(ran == 20);
	}

	/// Nested ParallelFor must not deadlock: the outer body is itself running as a job,
	/// and its inner wait participates rather than blocking a worker that the inner
	/// chunks need.
	[Test]
	public static void NestedParallelForDoesNotDeadlock()
	{
		let jobs = scope JobSystem(2);
		let outer = 8;
		let inner = 8;
		var total = 0;
		let lock = scope Monitor();

		jobs.ParallelFor(outer, scope [&] (i) =>
			{
				jobs.ParallelFor(inner, scope [&] (j) =>
					{
						using (lock.Enter())
							total++;
					});
			});

		Test.Assert(total == outer * inner);
	}

	[Test]
	public static void WorkerSlotsAreDistinctAndInRange()
	{
		let jobs = scope JobSystem(4);
		Test.Assert(jobs.SlotCount == jobs.WorkerCount + 1);

		let seen = scope bool[jobs.SlotCount]*;
		Internal.MemSet(seen, 0, jobs.SlotCount * sizeof(bool));
		let lock = scope Monitor();

		jobs.ParallelFor(200, scope [&] (i) =>
			{
				let slot = jobs.CurrentSlot;
				Test.Assert((slot >= 0) && (slot < jobs.SlotCount));
				using (lock.Enter())
					seen[slot] = true;
			});

		// The calling thread participates, so its own slot is reached too.
		Test.Assert(jobs.CurrentSlot == jobs.WorkerCount);
	}

	/// A worker slot keyed on a bare thread-local index would be shared by two pools: a
	/// worker of a four-worker pool submitting into a two-worker pool would index a deque
	/// that is not there. The slot is tagged with its owning pool, so a thread is only a
	/// worker of the pool it belongs to.
	[Test]
	public static void SlotsAreIsolatedBetweenPools()
	{
		let big = scope JobSystem(4);
		let small = scope JobSystem(1);

		let done = scope Counter(1);
		var observed = -1;

		// Run on one of big's workers, and ask small what slot we are.
		big.Submit(new [&observed, &small] () =>
			{
				// Inside a worker of `big`, but a stranger to `small`.
				observed = small.CurrentSlot;
			}, done);
		big.Wait(done);

		// A non-worker of `small` reports small's external slot, not big's index.
		Test.Assert(observed == small.WorkerCount, scope $"observed {observed}");
	}

	/// The count falls when the job COMPLETES, not when it is dequeued: a job that is
	/// running but held still reads as outstanding.
	[Test]
	public static void CounterTracksOutstandingWork()
	{
		let jobs = scope JobSystem(2);
		let done = scope Counter(1);
		Test.Assert(done.Value == 1);

		let gate = scope WaitEvent();
		jobs.Submit(new () => { gate.WaitFor(1000); }, done);

		Thread.Sleep(20);
		Test.Assert(done.Value == 1);

		gate.Set();
		jobs.Wait(done);
		Test.Assert(done.Value == 0);
	}

	/// A thread's name is its own, kept to 31 bytes: each thread starts unnamed and names only
	/// itself.
	[Test]
	public static void AThreadsNameIsItsOwnKeptTo31Bytes()
	{
		let seen = scope String();
		let thread = scope Thread(new [&]() =>
			{
				seen.Append(ThreadNames.Current);
				ThreadNames.SetCurrent("Loader");
				seen.Append("|");
				seen.Append(ThreadNames.Current);
			});
		thread.Start(false);
		thread.Join();
		Test.Assert(seen == "|Loader", seen);

		let before = scope String(ThreadNames.Current);
		ThreadNames.SetCurrent("A thread with a name far longer than thirty-one bytes");
		Test.Assert(ThreadNames.Current.Length == 31);
		Test.Assert(ThreadNames.Current == "A thread with a name far longer");
		ThreadNames.SetCurrent(before);
	}

	private static int32 sHookBegins;
	private static int32 sHookEnds;
	/// What Begin answers: true opened a scope, false did not.
	private static bool sHookAnswer = true;

	/// Job hooks bracket every job, and End runs only for what Begin opened: how the profiler
	/// shows a worker's jobs, on its thread.
	[Test]
	public static void JobHooksBracketEveryJobAndEndOnlyWhatBeginOpened()
	{
		sHookBegins = 0;
		sHookEnds = 0;
		sHookAnswer = true;
		let hooks = scope JobHooks(
			() => { Interlocked.Increment(ref sHookBegins); return sHookAnswer; },
			() => { Interlocked.Increment(ref sHookEnds); });
		JobHooks.Set(hooks);
		defer JobHooks.Set(null);
		{
			let jobs = scope JobSystem(3);
			for (int i < 200)
				jobs.Submit(new () => {});
			jobs.WaitForAll();
			Test.Assert(sHookBegins == 200);
			Test.Assert(sHookEnds == 200);

			// A Begin that opened nothing is not ended.
			sHookAnswer = false;
			for (int i < 50)
				jobs.Submit(new () => {});
			jobs.WaitForAll();
			Test.Assert(sHookBegins == 250);
			Test.Assert(sHookEnds == 200);
		}
		JobHooks.Set(null);
		Test.Assert(JobHooks.Current == null);
	}

	/// A JobSystem's workers are named by their slot, "Worker N".
	[Test]
	public static void AJobSystemsWorkersAreNamedByTheirSlot()
	{
		let jobs = scope JobSystem(3);
		let lock = scope Monitor();
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		jobs.ParallelFor(3000, scope [&](i) =>
			{
				let slot = jobs.CurrentSlot;
				if ((slot >= 0) && (slot < jobs.WorkerCount))
				{
					using (lock.Enter())
					{
						names.Add(new String(ThreadNames.Current));
						names.Add(new String()..AppendF("Worker {}", slot));
					}
				}
			});
		for (int i = 0; i + 1 < names.Count; i += 2)
			Test.Assert(names[i] == names[i + 1], names[i]);
	}

	/// A worker whose last look for work came up empty returned on the stop without looking again:
	/// a job submitted in between was never run. The window is small, so the shutdown is repeated,
	/// with one worker (a second would drain what the first left).
	[Test]
	public static void RunsEveryJobSubmittedBeforeItIsDestroyed()
	{
		for (int round < 2000)
		{
			int32 ran = 0;
			let jobs = new JobSystem(1);
			if ((round % 4) == 1)
				Thread.Sleep(1); // the worker asleep; otherwise still starting, or looking
			for (int i < 4)
				jobs.Submit(new [&ran] () => { Interlocked.Increment(ref ran); });
			delete jobs; // destroyed at once: no Wait
			Test.Assert(ran == 4, scope $"round {round}: {ran} of 4 ran");
		}
	}

	/// An idle pool sleeps until there is work: none of its threads wakes on a timer. A pool that
	/// polled woke every worker a thousand times a second, and two idle editor pools held two and
	/// a half cores.
	[Test]
	public static void AnIdlePoolDoesNotWake()
	{
		let jobs = scope JobSystem(4);
		let warm = scope Counter(1);
		jobs.Submit(new () => {}, warm);
		jobs.Wait(warm);
		Thread.Sleep(100); // every worker asleep

		let before = jobs.WakeCount;
		Thread.Sleep(300);
		Test.Assert(jobs.WakeCount == before, scope $"{jobs.WakeCount - before} wakes while idle");

		let done = scope Counter(1);
		jobs.Submit(new () => {}, done);
		jobs.Wait(done);

		// The caller may have run the job itself; the workers still wake to look, a moment later.
		let watch = scope System.Diagnostics.Stopwatch(true);
		while ((jobs.WakeCount == before) && (watch.ElapsedMilliseconds < 5000))
			Thread.Sleep(1);
		Test.Assert(jobs.WakeCount > before);
	}

	/// A caller whose remaining jobs run on the workers sleeps, and wakes when its counter reaches
	/// zero. A waiter with nothing left to run that spun held a core the workers it waited on
	/// needed.
	[Test]
	public static void AWaitWhoseJobsRunElsewhereReturnsWhenTheyEnd()
	{
		let jobs = scope JobSystem(2);
		let started = scope WaitEvent();
		let done = scope Counter(1);
		int32 ran = 0;
		jobs.Submit(new [&started, &ran] () =>
			{
				started.Set(true);
				Thread.Sleep(200);
				Interlocked.Increment(ref ran);
			}, done);
		Test.Assert(started.WaitFor(5000));

		let before = jobs.WaitSleepCount;
		jobs.Wait(done);
		Test.Assert(ran == 1);
		let sleeps = jobs.WaitSleepCount - before;
		Test.Assert(sleeps >= 1, "the waiter slept");
		Test.Assert(sleeps <= 8, scope $"{sleeps} sleeps: woken by the job's end, not on a timer");
	}

	/// A wait on one pool for a counter that another pool's jobs bring to zero returns: the
	/// counter wakes the pool that waits on it, not only the pool that ran its last job.
	[Test]
	public static void AWaitReturnsWhenAnotherPoolEndsItsCounter()
	{
		let runner = scope JobSystem(1);
		let waiter = scope JobSystem(1);
		let done = scope Counter(1);
		runner.Submit(new () => { Thread.Sleep(200); }, done);

		let watch = scope System.Diagnostics.Stopwatch(true);
		waiter.Wait(done);
		Test.Assert(done.Value == 0);
		Test.Assert(watch.ElapsedMilliseconds < 5000);
	}

	/// WaitForAll sleeps while the last jobs run on the workers, and returns when they end.
	[Test]
	public static void WaitForAllReturnsWhenTheLastJobEnds()
	{
		let jobs = scope JobSystem(2);
		int32 ran = 0;
		for (int i < 4)
		{
			jobs.Submit(new [&ran] () =>
				{
					Thread.Sleep(50);
					Interlocked.Increment(ref ran);
				});
		}
		jobs.WaitForAll();
		Test.Assert(ran == 4);
	}
}
