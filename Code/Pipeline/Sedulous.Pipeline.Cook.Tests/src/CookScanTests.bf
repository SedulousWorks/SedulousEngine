using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Pipeline.Cook;

namespace Sedulous.Pipeline.Cook.Tests;

/// A plan reads only the assets that changed: a record keeps an asset's scan with its envelope,
/// and a builder whose scan reads only the asset has it taken again while the envelope holds.
class CookScanTests
{
	/// Every recook read and scanned every asset, so one import in a project of thousands of
	/// assets waited tens of seconds for the cook.
	[Test]
	public static void AScanItsBuilderKeepsIsTakenAgainWhileTheAssetsEnvelopeIsUnchanged()
	{
		let fixture = scope CookFixture("scratch_cook_kept_scan");
		ChainBuilder.ReadsOnlyTheAsset = true;
		let w = fixture.AddWidget("W", 1);
		let c = fixture.AddChain("C", w);
		CookFixture.NextSecond();
		{
			let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
				fixture.SourcesFs, fixture.CacheFs);
			let plan = scope CookPlan();
			driver.Plan(plan);
			Test.Assert(plan.Dirty.Count == 2);
			driver.Execute(plan, scope CookStats());

			ChainBuilder.Scans = 0;
			Test.Assert(CookFixture.PlanDirty(driver) == 0);
			Test.Assert(ChainBuilder.Scans == 0, "taken again, not scanned");
		}

		// A new session takes it from the cook db.
		fixture.Reopen();
		let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
			fixture.SourcesFs, fixture.CacheFs);
		Test.Assert(CookFixture.PlanDirty(driver) == 0);
		Test.Assert(ChainBuilder.Scans == 0, "kept in the cook db");

		// What it reads changing still recooks it: the read's recipe is chained as before.
		let widget = fixture.SourceDb.GetInstance(w);
		Test.Assert(widget != null);
		let changed = scope CookWidgetAsset();
		changed.Quality = 2;
		Test.Assert(widget.WriteObject(changed) case .Ok);
		{
			let reread = scope CookPlan();
			driver.Plan(reread);
			Test.Assert(reread.Dirty.Count == 2);
			Test.Assert(ChainBuilder.Scans == 0);
			driver.Execute(reread, scope CookStats());
		}

		// Its own envelope changing reads and scans it again.
		let chain = fixture.SourceDb.GetInstance(c);
		Test.Assert(chain != null);
		let moved = scope ChainAsset();
		moved.ReadDep = w;
		moved.RefDep = w;
		Test.Assert(chain.WriteObject(moved) case .Ok);
		let rescanned = scope CookPlan();
		driver.Plan(rescanned);
		Test.Assert(ChainBuilder.Scans == 1);
		Test.Assert(rescanned.Dirty.Count == 1);
		Test.Assert(rescanned.Dirty[0].Source == c);
		Test.Assert(rescanned.Dirty[0].Deps.References.Count == 1, "the new scan's reference");
		Test.Assert(rescanned.Dirty[0].AssetObject != null, "a dirty item reads its object for the build");
	}

	/// A builder that does not say its scan reads only the asset is scanned every plan, and one
	/// whose answer changes is taken at its word on the next plan: a clean plan keeps the scan it
	/// made, and nothing kept is taken once the builder stops saying so.
	[Test]
	public static void ABuilderThatDoesNotKeepItsScanScansEveryPlan()
	{
		let fixture = scope CookFixture("scratch_cook_rescan");
		let w = fixture.AddWidget("W", 1);
		fixture.AddChain("C", w);
		CookFixture.NextSecond();
		let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
			fixture.SourcesFs, fixture.CacheFs);
		let plan = scope CookPlan();
		driver.Plan(plan);
		driver.Execute(plan, scope CookStats());
		ChainBuilder.Scans = 0;
		Test.Assert(CookFixture.PlanDirty(driver) == 0);
		Test.Assert(ChainBuilder.Scans == 1);

		// Now it says so: the clean plan scans once more and keeps that scan, the next takes it.
		ChainBuilder.ReadsOnlyTheAsset = true;
		Test.Assert(CookFixture.PlanDirty(driver) == 0);
		Test.Assert(ChainBuilder.Scans == 2);
		Test.Assert(CookFixture.PlanDirty(driver) == 0);
		Test.Assert(ChainBuilder.Scans == 2, "kept by the clean plan before");

		// And no longer: what was kept is not taken.
		ChainBuilder.ReadsOnlyTheAsset = false;
		Test.Assert(CookFixture.PlanDirty(driver) == 0);
		Test.Assert(ChainBuilder.Scans == 3);
	}

	/// A declared stream's sidecar is kept by its size and last write as the envelope is: an
	/// unchanged one is not hashed again, and a rewrite of it recooks the asset while its scan is
	/// still taken from the record.
	[Test]
	public static void ADeclaredStreamIsKeptByItsSidecarAndARewriteRecooks()
	{
		let fixture = scope CookFixture("scratch_cook_kept_stream");
		ChainBuilder.ReadsOnlyTheAsset = true;
		let instance = fixture.SourceDb.RootGroup.CreateInstance("S", "Sedulous.Pipeline.Cook.Tests.ChainAsset");
		Test.Assert(instance != null);
		let asset = scope ChainAsset();
		asset.Streamed = true;
		Test.Assert(instance.WriteObject(asset) case .Ok);
		uint8[3] first = .(1, 2, 3);
		Test.Assert(instance.WriteData("payload", .(&first[0], 3)) case .Ok);
		CookFixture.NextSecond();
		let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
			fixture.SourcesFs, fixture.CacheFs);
		let plan = scope CookPlan();
		driver.Plan(plan);
		Test.Assert(plan.Dirty.Count == 1);
		driver.Execute(plan, scope CookStats());
		Test.Assert(driver.Db.Find(instance.Id).Scan.StreamMemos.Count == 1, "the sidecar is kept");
		ChainBuilder.Scans = 0;
		Test.Assert(CookFixture.PlanDirty(driver) == 0);

		uint8[3] second = .(4, 5, 6); // the same size, a later write
		Test.Assert(instance.WriteData("payload", .(&second[0], 3)) case .Ok);
		Test.Assert(CookFixture.PlanDirty(driver) == 1, "the sidecar's new bytes recook it");
		Test.Assert(ChainBuilder.Scans == 0, "its envelope is unchanged, so its scan is kept");
	}
}
