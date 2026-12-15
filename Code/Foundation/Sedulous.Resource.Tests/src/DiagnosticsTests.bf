using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Content;

namespace Sedulous.Resource.Tests;

/// What the cache can be asked about itself: what failed to resolve, what is resident, and
/// what is only resident because the cache is holding it.
///
/// Unresolved binds are enumerable and heal off the list; the live-product report counts
/// by type and flags cache-only handles.
class DiagnosticsTests
{
	/// A bind against an identity with no backing instance stays cached with no product.
	/// That is an editor page pointing at something not yet cooked, and the list of those
	/// IS the cook queue, so it has to be enumerable and it has to empty as they land.
	[Test]
	public static void UnresolvedBindsAreEnumerableAndHealOffTheList()
	{
		let fixture = scope ResourceFixture("scratch_resource_unresolved");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);

		let good = fixture.Author("steel", 8, 8);
		let resolved = fixture.Manager.Bind<TestProduct>(good);
		Test.Assert(resolved.Get != null);

		let missing = Guid(7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7);
		let pending = fixture.Manager.Bind<TestProduct>(missing);
		Test.Assert(pending.Get == null);

		let unresolved = scope List<Guid>();
		fixture.Manager.CollectUnresolved(unresolved);
		Test.Assert(unresolved.Count == 1, scope $"got {unresolved.Count}");
		Test.Assert(unresolved[0] == missing);
		Test.Assert(!unresolved.Contains(good), "what built is not on the list");

		// The instance appears, as though a cook had landed. After the reload the identity
		// resolves, drops off the list, and the ORIGINAL proxy heals through the handle
		// without being rebound.
		let late = fixture.Database.RootGroup.CreateInstanceWithId(missing, "late",
			"Sedulous.Resource.Tests.TestSource");
		Test.Assert(late != null);
		let source = scope TestSource();
		source.Width = 4;
		source.Height = 4;
		late.WriteObject(source).IgnoreError();

		fixture.Manager.Reload(missing);
		Test.Assert(pending.Get != null, "the proxy that was held all along");
		Test.Assert(pending.Get.Area == 16);

		unresolved.Clear();
		fixture.Manager.CollectUnresolved(unresolved);
		Test.Assert(unresolved.IsEmpty);
	}

	private class MissingFactoryLog : BaseLogger
	{
		public int Lines = 0;
		public this() : base(.Warning, "Test") {}
		protected override void LogMessage(LogLevel level, StringView message)
		{
			if (message.Contains("no factory registered"))
				Lines++;
		}
	}

	/// A bind of a type no factory builds is a host wiring error, logged; a manager that only
	/// collects references (a scene's reference scan, factory less by design) says nothing,
	/// the bind landing unresolved all the same. The scan of an imported model's prefab logged
	/// a line per reference.
	[Test]
	public static void AMissingFactoryIsLoggedUnlessTheManagerOnlyCollects()
	{
		let log = new MissingFactoryLog();
		InitGlobalLogger(log, true);
		defer ShutdownGlobalLogger();

		let fixture = scope ResourceFixture("scratch_resource_missing_factory");
		let authored = fixture.Author("steel", 8, 8);
		Test.Assert(fixture.Manager.Bind<TestProduct>(authored).Get == null);
		Test.Assert(log.Lines == 1, "a host with no factory for it: logged");

		let collector = scope ResourceManager(fixture.Database);
		collector.ReportsMissingFactories = false;
		Test.Assert(collector.Bind<TestProduct>(authored).Get == null);
		let unresolved = scope System.Collections.List<Guid>();
		collector.CollectUnresolved(unresolved);
		Test.Assert((unresolved.Count == 1) && (unresolved[0] == authored), "still unresolved");
		Test.Assert(log.Lines == 1, "a collector: nothing more logged");
	}

	private class MissingInstanceLog : BaseLogger
	{
		public int Lines = 0;
		public this() : base(.Warning, "Test") {}
		protected override void LogMessage(LogLevel level, StringView message)
		{
			if (message.Contains("bind failed, no content instance"))
				Lines++;
		}
	}

	/// An id the database lacks is a broken reference, named in a warning, and Failed; one the host
	/// says only waits to be built (an editor's first cook) binds unresolved without one, the host
	/// reporting the wait once instead, and Unbuilt, so a holder can tell it from a fault.
	[Test]
	public static void AnIdWaitingToBeBuiltBindsQuietlyAndUnbuiltABrokenReferenceWarnsAndIsFailed()
	{
		let log = new MissingInstanceLog();
		InitGlobalLogger(log, true);
		defer ShutdownGlobalLogger();

		let fixture = scope ResourceFixture("scratch_resource_awaits_build");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);
		let waiting = Guid(3, 1, 3, 1, 3, 1, 3, 1, 3, 1, 3);
		let broken = Guid(4, 1, 4, 1, 4, 1, 4, 1, 4, 1, 4);
		bool stillWaits = true;
		fixture.Manager.SetAwaitsBuild(new [=waiting, &stillWaits](id) => stillWaits && (id == waiting));

		let waited = fixture.Manager.Bind<TestProduct>(waiting);
		Test.Assert(waited.Get == null);
		Test.Assert(waited.State == .Unbuilt);
		Test.Assert(log.Lines == 0, "waiting for its build: no warning");
		let unresolved = scope List<Guid>();
		fixture.Manager.CollectUnresolved(unresolved);
		Test.Assert((unresolved.Count == 1) && (unresolved[0] == waiting), "still unresolved, so the host can ask for its build");

		let brokenProxy = fixture.Manager.Bind<TestProduct>(broken);
		Test.Assert(brokenProxy.Get == null);
		Test.Assert(log.Lines == 1, "not one the host named: a broken reference, warned");
		Test.Assert(brokenProxy.State == .Failed);

		// A reload while it still waits keeps it Unbuilt; once the host no longer says it waits
		// (its source went), the rebuild that finds nothing is Failed.
		fixture.Manager.Reload(waiting);
		Test.Assert(waited.State == .Unbuilt);
		stillWaits = false;
		fixture.Manager.Reload(waiting);
		Test.Assert(waited.State == .Failed);
	}

	/// Unreferenced is the column that matters: a product nothing outside the cache holds
	/// is exactly what a purge would release, which is what an eviction policy has to be
	/// designed against rather than guessed at.
	[Test]
	public static void TheLiveProductReportFlagsCacheOnlyHandles()
	{
		let fixture = scope ResourceFixture("scratch_resource_report");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);
		let id = fixture.Author("steel", 8, 8);

		let rows = scope List<LiveProductRow>();
		fixture.Manager.ReportLiveProducts(rows);
		Test.Assert(rows.IsEmpty, "nothing bound yet");

		{
			var proxy = fixture.Manager.Bind<TestProduct>(id);
			proxy.Retain();
			defer proxy.Forget();
			Test.Assert(proxy.Get != null);

			fixture.Manager.ReportLiveProducts(rows);
			Test.Assert(rows.Count == 1, scope $"got {rows.Count} rows");
			Test.Assert(rows[0].Live == 1);
			Test.Assert(rows[0].Pending == 0 && rows[0].Failed == 0);
			Test.Assert(rows[0].Unreferenced == 0, "something outside the cache holds it");
		}

		fixture.Manager.ReportLiveProducts(rows);
		Test.Assert(rows.Count == 1);
		Test.Assert(rows[0].Live == 1);
		Test.Assert(rows[0].Unreferenced == 1, "the cache is now the only owner");
	}

	/// A handle whose product never built counts as failed rather than live, so the report
	/// does not make a broken reference look resident.
	[Test]
	public static void AFailedHandleIsCountedSeparately()
	{
		let fixture = scope ResourceFixture("scratch_resource_report_failed");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);

		fixture.Manager.Bind<TestProduct>(Guid(9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9));

		let rows = scope List<LiveProductRow>();
		fixture.Manager.ReportLiveProducts(rows);
		Test.Assert(rows.Count == 1);
		Test.Assert(rows[0].Failed == 1);
		Test.Assert(rows[0].Live == 0);
	}

	[Test]
	public static void FactoriesAreCountedAndQueryable()
	{
		let fixture = scope ResourceFixture("scratch_resource_factories");
		Test.Assert(fixture.Manager.FactoryCount == 0);
		Test.Assert(!fixture.Manager.HasFactory(ResourceManager.ProductTypeIdOf<TestProduct>()));

		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);

		Test.Assert(fixture.Manager.FactoryCount == 1);
		Test.Assert(fixture.Manager.HasFactory(ResourceManager.ProductTypeIdOf<TestProduct>()));
		Test.Assert(!fixture.Manager.HasFactory(0), "and nothing else");
	}
}
