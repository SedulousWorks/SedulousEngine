using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Cook;

namespace Sedulous.Pipeline.Cook.Tests;

/// What a plan decides needs cooking, and what a cook leaves behind.
class CookPlanTests
{
	[Test]
	public static void AFullCookThenACleanPlan()
	{
		let fixture = scope CookFixture("scratch_cook_full");
		fixture.WriteSourceFile("a.txt", "12345");
		let a = fixture.AddWidget("A", 10, "a.txt");
		let b = fixture.AddWidget("B", 20);

		let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
			fixture.SourcesFs, fixture.CacheFs);

		let plan = scope CookPlan();
		driver.Plan(plan);
		Test.Assert(plan.Dirty.Count == 2);
		Test.Assert(plan.UpToDate == 0);

		let stats = scope CookStats();
		driver.Execute(plan, stats);
		Test.Assert(stats.Cooked == 2);
		Test.Assert(stats.Failed == 0);

		// The hot reload handoff lists exactly what was rebuilt.
		Test.Assert(stats.CookedProducts.Count == 2);
		Test.Assert(stats.CookedProducts.Contains(a));
		Test.Assert(stats.CookedProducts.Contains(b));

		// A product carries its SOURCE's identity and the builder's product type, and its
		// content is what the bake produced.
		let productA = fixture.CookedDb.GetInstance(a);
		Test.Assert(productA != null);
		Test.Assert(productA.TypeName == "Sedulous.Pipeline.Cook.Tests.CookWidgetProduct");
		Test.Assert(fixture.CookedValue(a) == 15, "the setting of ten plus five file bytes");
		Test.Assert(fixture.CookedValue(b) == 20);

		// And the next plan finds nothing to do.
		let again = scope CookPlan();
		driver.Plan(again);
		Test.Assert(again.Dirty.IsEmpty);
		Test.Assert(again.UpToDate == 2);
	}

	[Test]
	public static void AnEditDirtiesExactlyItsConsumer()
	{
		let fixture = scope CookFixture("scratch_cook_edit");
		fixture.WriteSourceFile("a.txt", "12345");
		let a = fixture.AddWidget("A", 10, "a.txt");
		fixture.AddWidget("B", 20);

		let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
			fixture.SourcesFs, fixture.CacheFs);
		{
			let plan = scope CookPlan();
			driver.Plan(plan);
			driver.Execute(plan, scope CookStats());
		}
		Test.Assert(CookFixture.PlanDirty(driver) == 0);

		// The FILE changes. A different size, so the stat memo cannot answer for it.
		fixture.WriteSourceFile("a.txt", "1234567");
		{
			let plan = scope CookPlan();
			driver.Plan(plan);
			Test.Assert(plan.Dirty.Count == 1);
			Test.Assert(plan.Dirty[0].Source == a);
			driver.Execute(plan, scope CookStats());
		}
		Test.Assert(fixture.CookedValue(a) == 17);

		// The SETTINGS change, which moves the envelope's hash rather than a file's.
		{
			let instance = fixture.SourceDb.GetInstance(a);
			let asset = scope CookWidgetAsset();
			asset.Quality = 11;
			asset.FileName.Set("a.txt");
			Test.Assert(instance.WriteObject(asset) case .Ok);
		}
		{
			let plan = scope CookPlan();
			driver.Plan(plan);
			Test.Assert(plan.Dirty.Count == 1);
			driver.Execute(plan, scope CookStats());
		}
		Test.Assert(fixture.CookedValue(a) == 18);

		// And a BUILDER version bump re-cooks every product of that builder, which is what
		// makes a cook logic change safe to ship.
		CookWidgetBuilder.CurrentVersion = 2;
		defer { CookWidgetBuilder.CurrentVersion = 1; }
		{
			let plan = scope CookPlan();
			driver.Plan(plan);
			Test.Assert(plan.Dirty.Count == 2);
			driver.Execute(plan, scope CookStats());
		}

		// So does a change of what the builder compiles against (a script cook's surface).
		CookWidgetBuilder.CurrentEnvironment = 0x5EED;
		defer { CookWidgetBuilder.CurrentEnvironment = 0; }
		{
			let plan = scope CookPlan();
			driver.Plan(plan);
			Test.Assert(plan.Dirty.Count == 2);
			driver.Execute(plan, scope CookStats());
		}
		{
			let plan = scope CookPlan();
			driver.Plan(plan);
			Test.Assert(plan.Dirty.IsEmpty, "cooked against it, clean again");
		}
	}

	[Test]
	public static void AReadChainsAndAReferenceDoesNot()
	{
		let fixture = scope CookFixture("scratch_cook_chain");
		fixture.WriteSourceFile("tex.bin", "xx");
		let texture = fixture.AddWidget("Texture", 1, "tex.bin");

		// One asset READS the texture and another only REFERENCES it.
		let material = fixture.AddChain("Material", texture);
		let scene = fixture.AddChain("Scene", .Empty, texture);

		let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
			fixture.SourcesFs, fixture.CacheFs);

		let plan = scope CookPlan();
		driver.Plan(plan);
		Test.Assert(plan.Dirty.Count == 3);

		// Dependency ORDER: what is read cooks before what reads it.
		var textureIndex = -1;
		var materialIndex = -1;
		for (int i < plan.Dirty.Count)
		{
			if (plan.Dirty[i].Source == texture)
				textureIndex = i;
			if (plan.Dirty[i].Source == material)
				materialIndex = i;
		}
		Test.Assert((textureIndex >= 0) && (materialIndex >= 0));
		Test.Assert(textureIndex < materialIndex);

		driver.Execute(plan, scope CookStats());
		Test.Assert(CookFixture.PlanDirty(driver) == 0);

		// Editing the texture's file dirties the texture and what READS it, and leaves what
		// only refers to it alone: a reference orders the cook and says nothing about content.
		fixture.WriteSourceFile("tex.bin", "xxxx");
		let after = scope CookPlan();
		driver.Plan(after);
		Test.Assert(after.Dirty.Count == 2);
		for (let item in after.Dirty)
			Test.Assert(item.Source != scene);
	}

	/// A source no builder takes is unbuildable; one with a builder that does not read is
	/// unreadable, and would never cook. A type staged as it is (scenes and prefabs) is counted
	/// apart from one nothing can build.
	[Test]
	public static void ASourceWithNoBuilderIsUnbuildableOneThatDoesNotReadIsUnreadable()
	{
		let fixture = scope CookFixture("scratch_cook_unreadable");
		fixture.AddWidget("good", 1);
		fixture.AddWidget("bad", 1);
		let junk = "this is no widget";
		Test.Assert(fixture.ContentFs.Save("bad.xasset", .((uint8*)junk.Ptr, junk.Length)) case .Ok);
		let loose = fixture.SourceDb.RootGroup.CreateInstance("loose", typeof(CookWidgetProduct).GetFullName(.. scope .()));
		Test.Assert(loose != null);
		Test.Assert(loose.WriteObject(scope CookWidgetProduct()) case .Ok);

		let driver = scope CookDriver(fixture.SourceDb, fixture.CookedDb, fixture.Builders,
			fixture.SourcesFs, fixture.CacheFs);
		let plan = scope CookPlan();
		driver.Plan(plan);
		Test.Assert(plan.Dirty.Count == 1, "good");
		Test.Assert(plan.Unreadable == 1, "bad: it has a builder, and would never cook");
		Test.Assert(plan.Unbuildable == 1, "loose: nothing builds its type");
		Test.Assert(plan.Staged == 0);

		// Its type staged as it is: no longer unbuildable.
		fixture.Builders.RegisterStaged(typeof(CookWidgetProduct));
		let stagedPlan = scope CookPlan();
		driver.Plan(stagedPlan);
		Test.Assert(stagedPlan.Unbuildable == 0);
		Test.Assert(stagedPlan.Staged == 1);
	}

	private static bool Planned(CookPlan plan, Guid id)
	{
		for (let item in plan.Dirty)
			if (item.Source == id)
				return true;
		return false;
	}

	/// A salt of 0 folds nothing: the editor's cook, whose salt answers 0 for the project's own
	/// records, and a tool's, given no salt, compute one recipe, so neither cooks the project again
	/// after the other.
	[Test]
	public static void ASaltOfZeroFoldsNothingSoACookWithASaltAndOneWithoutAgree()
	{
		let fixture = scope CookFixture("scratch_cook_zero_salt");
		fixture.AddWidget("lamp", 1);

		{
			let editor = fixture.MakeDriver();
			defer delete editor;
			editor.SetRecipeSalt(new (instance) => 0);
			let first = scope CookPlan();
			editor.Plan(first);
			Test.Assert(first.Dirty.Count == 1);
			editor.Execute(first, scope CookStats());
		}
		{
			let tool = fixture.MakeDriver();
			defer delete tool;
			Test.Assert(CookFixture.PlanDirty(tool) == 0, "a tool's cook after the editor's");
		}
		{
			let editor = fixture.MakeDriver();
			defer delete editor;
			editor.SetRecipeSalt(new (instance) => 0);
			Test.Assert(CookFixture.PlanDirty(editor) == 0, "the editor's cook after a tool's");
		}

		// A salt that is not 0 still cooks again.
		let salted = fixture.MakeDriver();
		defer delete salted;
		salted.SetRecipeSalt(new (instance) => 7);
		Test.Assert(CookFixture.PlanDirty(salted) == 1);
	}

	/// A plugin's content in the editor's cook: held back until what is planned reaches it, cooked
	/// when shown (a scoped plan asks for it) and kept fresh after, cooked again when its salt (its
	/// plugin's version) changes, and swept when it goes (the plugin turned off).
	[Test]
	public static void AHeldBackRecordCooksWhenReachedOrOnceShownAgainOnANewSaltAndIsSweptWhenGone()
	{
		let fixture = scope CookFixture("scratch_cook_held_back");
		let glass = fixture.AddWidget("heldGlass", 1);
		var lonely = fixture.AddWidget("heldLonely", 1);
		let named = fixture.AddWidget("heldNamed", 1); // nothing refers to it; a setting names it
		let lamp = fixture.AddChain("lamp", .Empty, glass); // the project's own, referring to the plugin's glass

		let driver = fixture.MakeDriver();
		defer delete driver;
		driver.SetHeldBack(new (instance) => instance.Name.StartsWith("held"));
		uint64 salt = 1;
		driver.SetRecipeSalt(new [&salt] (instance) => instance.Name.StartsWith("held") ? salt : 0);
		var namedRoot = named;
		driver.SetHeldBackRoots(.(&namedRoot, 1));

		let first = scope CookPlan();
		driver.Plan(first);
		Test.Assert(Planned(first, lamp));
		Test.Assert(Planned(first, glass), "reached through the lamp's reference");
		Test.Assert(!Planned(first, lonely));
		Test.Assert(Planned(first, named), "a root of the held-back plan");
		Test.Assert(first.HeldBack == 1);
		driver.Execute(first, scope CookStats());
		Test.Assert(fixture.CookedValue(glass) == 1);
		Test.Assert(fixture.CookedValue(lonely) == -1);

		// Shown: a scoped plan cooks it, and from then on the whole plan keeps it fresh.
		let shown = scope CookPlan();
		driver.PlanFor(.(&lonely, 1), shown);
		Test.Assert(Planned(shown, lonely));
		driver.Execute(shown, scope CookStats());
		let settled = scope CookPlan();
		driver.Plan(settled);
		Test.Assert(settled.Dirty.IsEmpty);
		Test.Assert(settled.HeldBack == 0);
		Test.Assert(settled.UpToDate == 4);

		// A new plugin version cooks its content again, and nothing of the project's.
		salt = 2;
		let updated = scope CookPlan();
		driver.Plan(updated);
		Test.Assert(Planned(updated, glass));
		Test.Assert(Planned(updated, lonely));
		Test.Assert(!Planned(updated, lamp));
		driver.Execute(updated, scope CookStats());

		// The plugin turned off: its records leave the sources, and their products are swept.
		Test.Assert(fixture.SourceDb.DeleteInstance(glass) case .Ok);
		Test.Assert(fixture.SourceDb.DeleteInstance(lonely) case .Ok);
		Test.Assert(fixture.SourceDb.DeleteInstance(named) case .Ok);
		let off = scope CookPlan();
		driver.Plan(off);
		Test.Assert(off.Orphans.Count == 3);
	}

	/// The project's code records (SetCode, which takes them), one reading `reads` and referring
	/// to `refers`.
	private static void Code(CookDriver driver, Guid id, Guid reads, Guid refers = .Empty)
	{
		let record = new CodeRecord();
		record.Id = id;
		record.Path.Set("Code/Pickups/Coin.as");
		record.Language.Set("angelscript");
		record.Key.Set("Pickups/Coin.as");
		let chain = new ChainAsset();
		chain.ReadDep = reads; // a code record reading a content record
		chain.RefDep = refers;
		record.Asset = chain;
		let records = scope List<CodeRecord>() { record };
		driver.SetCode(records);
		Test.Assert(records.IsEmpty, "taken");
	}

	/// A code record plans, cooks, reads a content record and is swept when it goes, as content's
	/// records do.
	[Test]
	public static void ACodeRecordPlansCooksReadsAContentRecordAndIsSweptWhenItGoes()
	{
		let fixture = scope CookFixture("scratch_cook_code");
		let widget = fixture.AddWidget("Widget", 7);
		let coin = Guid(0x1234, 0, 0, 0, 0, 0, 0, 0, 0, 0x56, 0x78);
		let driver = fixture.MakeDriver();
		defer delete driver;
		Code(driver, coin, widget);
		let plan = scope CookPlan();
		driver.Plan(plan);
		Test.Assert(plan.Dirty.Count == 2);
		Test.Assert(plan.Dirty[0].Source == widget, "what it reads cooks first");
		Test.Assert(plan.Dirty[1].Source == coin);
		let stats = scope CookStats();
		driver.Execute(plan, stats);
		Test.Assert(stats.Cooked == 2);
		Test.Assert(fixture.CookedValue(coin) == 42);
		let product = fixture.CookedDb.GetInstance(coin);
		Test.Assert(product != null);
		Test.Assert(product.GetPath(.. scope .()) == "Code/Pickups/Coin.as", "where its path says");
		Test.Assert(CookFixture.PlanDirty(driver) == 0);

		// A change only its own bytes show (what it refers to folds into no recipe): it cooks again.
		Code(driver, coin, widget, widget);
		Test.Assert(CookFixture.PlanDirty(driver) == 1);
		let referred = scope CookPlan();
		driver.Plan(referred);
		driver.Execute(referred, scope CookStats());

		// The record itself changes (it reads nothing now): it cooks again.
		Code(driver, coin, .Empty);
		Test.Assert(CookFixture.PlanDirty(driver) == 1);
		let changed = scope CookPlan();
		driver.Plan(changed);
		driver.Execute(changed, scope CookStats());

		// A content record it reads changes: it cooks again.
		Code(driver, coin, widget);
		let reread = scope CookPlan();
		driver.Plan(reread);
		driver.Execute(reread, scope CookStats());
		let edited = scope CookWidgetAsset();
		edited.Quality = 8;
		Test.Assert(fixture.SourceDb.GetInstance(widget).WriteObject(edited) case .Ok);
		Test.Assert(CookFixture.PlanDirty(driver) == 2);
		let again = scope CookPlan();
		driver.Plan(again);
		driver.Execute(again, scope CookStats());

		// Gone from the code: swept as any source that goes.
		driver.SetCode(scope List<CodeRecord>());
		let sweep = scope CookPlan();
		driver.Plan(sweep);
		Test.Assert(sweep.Orphans.Count == 1);
		Test.Assert(sweep.Orphans[0] == coin);
		driver.Execute(sweep, scope CookStats());
		Test.Assert(fixture.CookedDb.GetInstance(coin) == null);
	}
}
