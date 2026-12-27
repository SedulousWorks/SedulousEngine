using System;
using System.Threading;
using Sedulous.Core;
using Sedulous.Content;

namespace Sedulous.Resource.Tests;

/// An evicted resource reads unbound: its handle stays, Failed and empty, its product waits out
/// the frames in flight, and a reload of the identity revives the same handle. Every change of a
/// handle's product moves the manager's product generation, and nothing else does. A factory taken
/// out (its plugin unloading) takes what it made with it, parked products included, at once.
class EvictTests
{
	[Test]
	public static void AHeldReferenceReadsUnboundAndTheProductWaitsOutTheFrames()
	{
		let fixture = scope ResourceFixture("scratch_resource_evict");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);

		let id = fixture.Author("mesh", 3, 3);
		var held = Ref<TestProduct>(id);
		held.Bind(fixture.Manager);
		Test.Assert(held.Get.Area == 9);
		let handle = fixture.Manager.FindHandle(id);

		let destroyedBefore = TestProduct.Destroyed;
		fixture.Manager.Evict(id);
		Test.Assert(held.Get == null, "the held reference reads nothing");
		Test.Assert(held.State == .Failed);
		Test.Assert(fixture.Manager.FindHandle(id) === handle, "the handle stays registered");
		Test.Assert(fixture.Manager.HandleCount == 1);

		// Parked, not freed: a frame in flight may still read it.
		Test.Assert(fixture.Manager.GraveyardCount == 1);
		Test.Assert(TestProduct.Destroyed == destroyedBefore);
		for (int frame < 7)
		{
			fixture.Manager.CollectGarbage();
			Test.Assert(TestProduct.Destroyed == destroyedBefore, scope $"freed after {frame + 1} frames");
		}
		fixture.Manager.CollectGarbage();
		Test.Assert(fixture.Manager.GraveyardCount == 0);
		Test.Assert(TestProduct.Destroyed == destroyedBefore + 1, "and then freed");
	}

	/// The record deleted, the resource evicted, the record back under the same identity: a reload
	/// rebuilds into the handle the held reference has watched all along.
	[Test]
	public static void AReloadRevivesTheSameHandle()
	{
		let fixture = scope ResourceFixture("scratch_resource_evict_revive");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);

		let id = fixture.Author("mesh", 2, 5);
		let proxy = fixture.Manager.Bind<TestProduct>(id);
		let handle = proxy.Handle;
		Test.Assert(proxy.Get.Area == 10);

		Test.Assert(fixture.Database.DeleteInstance(id) case .Ok);
		fixture.Manager.Evict(id);
		Test.Assert(proxy.Get == null);
		fixture.Manager.Reload(id);
		Test.Assert(proxy.State == .Failed, "nothing to rebuild from while the record is gone");

		let back = fixture.Database.RootGroup.CreateInstanceWithId(id, "mesh", "Sedulous.Resource.Tests.TestSource");
		let source = scope TestSource();
		source.Width = 4;
		source.Height = 5;
		Test.Assert(back.WriteObject(source) case .Ok);

		fixture.Manager.Reload(id);
		Test.Assert(proxy.State == .Ready);
		Test.Assert(proxy.Get.Area == 20, "the record that came back");
		Test.Assert(fixture.Manager.FindHandle(id) === handle, "into the same handle");
	}

	/// A load still decoding is finished before the eviction, so its product cannot land after it.
	[Test]
	public static void AnEvictionDuringALoadStays()
	{
		let fixture = scope ResourceFixture("scratch_resource_evict_pending");
		let factory = scope AsyncProductFactory();
		let tasks = scope TaskPool(2);
		let manager = scope ResourceManager(fixture.Database, tasks);
		factory.Gate = new WaitEvent();
		manager.AddFactory(factory);

		let id = fixture.Author("mesh", 4, 4);
		let proxy = manager.BindAsync<TestProduct>(id);
		Test.Assert(proxy.State == .Pending);

		factory.Gate.Set(true);
		manager.Evict(id);
		Test.Assert(proxy.State == .Failed, "finished, then evicted");
		manager.WaitAll();
		Test.Assert(proxy.State == .Failed);
		Test.Assert(proxy.Get == null);
		Test.Assert(manager.PendingCount == 0);
		Test.Assert(manager.GraveyardCount == 1, "the product the load made, parked");
	}

	[Test]
	public static void EvictingAnUnknownIdentityDoesNothing()
	{
		let fixture = scope ResourceFixture("scratch_resource_evict_unknown");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);

		let id = fixture.Author("mesh", 1, 1);
		let proxy = fixture.Manager.Bind<TestProduct>(id);

		fixture.Manager.Evict(Guid.Create());
		fixture.Manager.Evict(Guid.Empty);
		Test.Assert(fixture.Manager.HandleCount == 1, "no handle made for it");
		Test.Assert(fixture.Manager.GraveyardCount == 0);
		Test.Assert(proxy.State == .Ready);
		Test.Assert(proxy.Get.Area == 1);
	}

	[Test]
	public static void TheProductGenerationMovesWheneverAHandlesProductChangesAndOnlyThen()
	{
		let fixture = scope ResourceFixture("scratch_resource_product_generation");
		let factory = scope AsyncProductFactory();
		let tasks = scope TaskPool(2);
		let manager = scope ResourceManager(fixture.Database, tasks);
		manager.AddFactory(factory);
		factory.SupportsAsyncStage = false; // built where it is bound, until the late load
		let id = fixture.Author("plate", 2, 2);
		var generation = manager.ProductGeneration;
		bool Moved()
		{
			let changed = manager.ProductGeneration != generation;
			generation = manager.ProductGeneration;
			return changed;
		}

		let proxy = manager.Bind<TestProduct>(id);
		Test.Assert(proxy.Get != null);
		Test.Assert(Moved(), "built");
		manager.Bind<TestProduct>(id);
		manager.CollectGarbage();
		Test.Assert(!Moved(), "a bind of a built product, and a collection that releases nothing");

		manager.Reload(id);
		Test.Assert(Moved(), "rebuilt");
		manager.Flush(id);
		Test.Assert(Moved(), "dropped");
		manager.Reload(id);
		Test.Assert(Moved());
		manager.Evict(id);
		Test.Assert(Moved(), "evicted");

		// A late load: the product arrives when the decode is finalized.
		factory.SupportsAsyncStage = true;
		let late = fixture.Author("late", 3, 3);
		let pending = manager.BindAsync<TestProduct>(late);
		Test.Assert(pending.State == .Pending);
		Moved();
		manager.WaitAll();
		Test.Assert(pending.Get != null);
		Test.Assert(Moved(), "loaded");

		// A resource nothing holds, released by the collection.
		manager.SetUnusedFrames(1);
		manager.CollectGarbage();
		Test.Assert(pending.Get == null);
		Test.Assert(Moved(), "released");
	}

	[Test]
	public static void AFactoryTakenOutReleasesWhatItMadeAtOnceAndABindAfterItIsAddedAgainRebuilds()
	{
		let fixture = scope ResourceFixture("scratch_resource_remove_factory");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);
		let kept = fixture.Author("kept", 2, 3);
		let parked = fixture.Author("parked", 1, 4);
		var held = Ref<TestProduct>(kept);
		held.Bind(fixture.Manager);
		Test.Assert(held.Get != null);
		let handle = fixture.Manager.FindHandle(kept);
		let other = fixture.Manager.Bind<TestProduct>(parked);
		Test.Assert(other.Get != null);
		fixture.Manager.Evict(parked); // its product waits out the frames in the graveyard
		Test.Assert(fixture.Manager.GraveyardCount == 1);

		let destroyedBefore = TestProduct.Destroyed;
		let generation = fixture.Manager.ProductGeneration;
		fixture.Manager.RemoveFactory(typeof(TestProduct));
		Test.Assert(!fixture.Manager.HasFactory(ResourceManager.ProductTypeIdOf<TestProduct>()));
		// Both products gone now, the parked one too: the factory's code may go next.
		Test.Assert(TestProduct.Destroyed == destroyedBefore + 2);
		Test.Assert(fixture.Manager.GraveyardCount == 0);
		Test.Assert(fixture.Manager.ProductGeneration > generation);
		Test.Assert(held.Get == null, "the held reference reads nothing");
		Test.Assert(fixture.Manager.FindHandle(kept) === handle);
		Test.Assert(handle.State == .Unloaded);

		fixture.Manager.ReportsMissingFactories = false;
		Test.Assert(fixture.Manager.Bind<TestProduct>(kept).Get == null, "nothing builds it now");
		fixture.Manager.AddFactory(factory);
		let again = fixture.Manager.Bind<TestProduct>(kept);
		Test.Assert(again.Get != null);
		Test.Assert(again.Get.Area == 6);
		Test.Assert(again.Handle === handle, "into the handle the reference holds");
		Test.Assert(held.Get != null);
	}

	[Test]
	public static void AFactoryTakenOutDuringALoadFinishesTheLoadFirst()
	{
		let fixture = scope ResourceFixture("scratch_resource_remove_factory_pending");
		let factory = scope AsyncProductFactory();
		let tasks = scope TaskPool(2);
		let manager = scope ResourceManager(fixture.Database, tasks);
		factory.Gate = new WaitEvent();
		manager.AddFactory(factory);

		let id = fixture.Author("mesh", 4, 4);
		let proxy = manager.BindAsync<TestProduct>(id);
		Test.Assert(proxy.State == .Pending);

		let destroyedBefore = TestProduct.Destroyed;
		factory.Gate.Set(true);
		manager.RemoveFactory(typeof(TestProduct));
		Test.Assert(manager.PendingCount == 0, "the decode ran that factory: it finished before it went");
		Test.Assert(proxy.State == .Unloaded);
		Test.Assert(proxy.Get == null);
		Test.Assert(TestProduct.Destroyed == destroyedBefore + 1, "and what it made went with it");
		manager.WaitAll();
		Test.Assert(proxy.Get == null);
	}

	[Test]
	public static void TakingOutAFactoryTheManagerDoesNotHaveDoesNothing()
	{
		let fixture = scope ResourceFixture("scratch_resource_remove_factory_unknown");
		fixture.Manager.RemoveFactory(typeof(TestProduct));
		Test.Assert(fixture.Manager.FactoryCount == 0);
	}

	/// A game names content by the path the project shows: the path finds the product its factory
	/// makes, the same handle a bind by id gets, and a path that names nothing, or content of
	/// another kind, finds an empty proxy rather than a fault. (Beside the evictions for this
	/// file's fixture.)
	[Test]
	public static void APathFindsWhatItsContentMakes()
	{
		let fixture = scope ResourceFixture("scratch_resource_find_by_path");
		let factory = scope TestProductFactory();
		fixture.Manager.AddFactory(factory);
		let id = fixture.Author("plate", 4, 5);

		Test.Assert(fixture.Manager.IdAt("plate") == id);
		Test.Assert(fixture.Manager.IdAt("missing") == Guid.Empty);
		Test.Assert(fixture.Manager.Makes<TestProduct>("plate"));
		let found = fixture.Manager.Find<TestProduct>("plate");
		Test.Assert(found.Get != null);
		Test.Assert(found.Get.Area == 20);
		Test.Assert(found.Handle === fixture.Manager.Bind<TestProduct>(id).Handle);

		// Nothing there.
		Test.Assert(!fixture.Manager.Makes<TestProduct>("missing"));
		Test.Assert(fixture.Manager.Find<TestProduct>("missing").Get == null);

		// Something else is made there.
		Test.Assert(!fixture.Manager.Makes<CompositeProduct>("plate"));
		Test.Assert(fixture.Manager.Find<CompositeProduct>("plate").Get == null);
	}
}
