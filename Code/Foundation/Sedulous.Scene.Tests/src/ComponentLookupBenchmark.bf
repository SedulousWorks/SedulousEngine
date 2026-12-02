using System;
using System.Collections;
using System.Diagnostics;
using Sedulous.Core;
using Sedulous.Scene;

namespace Sedulous.Scene.Tests;

/// What a component lookup by entity costs: ComponentManager<T>.Get over 100,000 entities, with
/// 10%, 50% and every one of them holding the component, asked for every entity (holders and the
/// rest) in index order and in a shuffled order. Prints `[bench] scene get <percent>% <order> <ns>
/// ns` lines, the median of the timed passes per Get. Ignored in a test run; run it on purpose,
/// from an optimised build.
class ComponentLookupBenchmark
{
	private struct Payload
	{
		public float Value = 1.0f;
		public uint32[3] Pad = default;

		public this()
		{
		}
	}

	private class PayloadManager : ComponentManager<Payload>
	{
	}

	private const int cEntities = 100000;
	private const int cPasses = 21;

	/// The median nanoseconds per Get of cPasses passes asking `manager` for each of `order`.
	private static double TimeGets(PayloadManager manager, List<EntityHandle> order, ref float sink)
	{
		let perGet = scope List<double>();
		for (int pass < cPasses)
		{
			let watch = scope Stopwatch(true);
			float sum = 0.0f;
			for (let entity in order)
			{
				if (let payload = manager.Get(entity))
					sum += payload.Value;
			}
			let nanos = (double)watch.Elapsed.Ticks * 100.0; // a tick is 100 ns
			sink += sum;
			perGet.Add(nanos / (double)order.Count);
		}
		perGet.Sort();
		return perGet[perGet.Count / 2];
	}

	[Test(Ignore=true)]
	public static void AComponentLookupByEntityOver100000Entities()
	{
		float sink = 0.0f;
		uint32[3] percents = .(10, 50, 100);
		for (let percent in percents)
		{
			let manager = scope PayloadManager();
			var random = Random();
			for (uint32 index < (uint32)cEntities)
			{
				if (random.NextU32() % 100 < percent)
					manager.Add(EntityHandle(index, 1));
			}

			let inOrder = scope List<EntityHandle>();
			for (uint32 index < (uint32)cEntities)
				inOrder.Add(EntityHandle(index, 1));
			let shuffled = scope List<EntityHandle>(inOrder.GetEnumerator());
			for (int i = shuffled.Count - 1; i > 0; i--)
			{
				let j = (int)(random.NextU32() % (uint32)(i + 1));
				Swap!(shuffled[i], shuffled[j]);
			}

			Console.WriteLine("[bench] scene get {}% index-order {:F2} ns", percent, TimeGets(manager, inOrder, ref sink));
			Console.WriteLine("[bench] scene get {}% shuffled {:F2} ns", percent, TimeGets(manager, shuffled, ref sink));
		}
		Test.Assert(sink >= 0.0f); // keeps the sums alive
	}
}
