using System;
using System.Threading;

namespace Sedulous.Core;

/// Called around every job any JobSystem runs, and every task a TaskPool runs, on the thread
/// running it: how a profiler shows a worker's work without Core knowing the profiler, which sits
/// above it. A job has Begin, a task BeginTask with its name; each answers whether it opened
/// anything, and End runs only when it did. Installed once by whoever wants them; none installed,
/// or a null begin, calls nothing.
class JobHooks
{
	public function bool() Begin;
	public function void() End;
	public function bool(StringView name) BeginTask;

	public this(function bool() begin, function void() end, function bool(StringView name) beginTask = null)
	{
		Begin = begin;
		End = end;
		BeginTask = beginTask;
	}

	private static JobHooks sCurrent;

	/// Installs `hooks` for every JobSystem, or none with null. BORROWED: they must outlive
	/// every JobSystem that may run a job while they are installed.
	public static void Set(JobHooks hooks)
	{
		Interlocked.Exchange(ref sCurrent, hooks);
	}

	public static JobHooks Current => Volatile.Read(ref sCurrent);
}
