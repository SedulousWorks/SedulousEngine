using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Scene.Resource;

namespace Sedulous.Scene.Resource.Tests;

/// TransientComponent: an entity that goes away once nothing under it plays any more, or after its
/// time; only while the scene simulates.
class TransientTests
{
	/// Stands in for a system with playing components (particles, audio): the entities it names
	/// play until they are taken out.
	class Player : SceneSystem, IScenePlayback
	{
		public List<EntityHandle> Playing = new .() ~ delete _;

		public override IScenePlayback AsPlayback => this;

		public bool IsPlaying(EntityHandle entity) => Playing.Contains(entity);

		public void Stop(EntityHandle entity) => Playing.Remove(entity);
	}

	class Running
	{
		public Scene Scene = new .("transient") ~ delete _;
		/// BORROWED from the scene.
		public Player Player;
		public TransientComponentManager Transients;

		public this()
		{
			Player = Scene.AddSystem<Player>();
			Transients = Scene.AddSystem<TransientComponentManager>();
			Scene.SetSimulationEnabled(true);
		}
	}

	[Test]
	public static void ItStaysWhileSomethingUnderItPlaysAndGoesWithItsChildrenOnceNothingDoes()
	{
		let r = scope Running();
		let root = r.Scene.CreateEntity("hit");
		let sparks = r.Scene.CreateEntity("sparks");
		let smoke = r.Scene.CreateEntity("smoke");
		r.Scene.SetParent(sparks, root);
		r.Scene.SetParent(smoke, root);
		r.Transients.Add(root);
		r.Player.Playing.Add(sparks);
		r.Player.Playing.Add(smoke);

		r.Scene.Update(0.016f);
		Test.Assert(r.Scene.IsValid(root));

		r.Player.Stop(sparks);
		r.Scene.Update(0.016f);
		Test.Assert(r.Scene.IsValid(root), "the smoke still plays");

		r.Player.Stop(smoke);
		r.Scene.Update(0.016f);
		Test.Assert(!r.Scene.IsValid(root));
		Test.Assert(!r.Scene.IsValid(smoke));
	}

	[Test]
	public static void WithATimeItLastsThatLongWhateverPlaysUnderIt()
	{
		let r = scope Running();
		let root = r.Scene.CreateEntity("glow");
		r.Transients.Add(root).Seconds = 0.5f;
		r.Player.Playing.Add(root);

		r.Scene.Update(0.25f);
		Test.Assert(r.Scene.IsValid(root));
		r.Scene.Update(0.25f);
		Test.Assert(!r.Scene.IsValid(root));
	}

	[Test]
	public static void AnEditorsSceneKeepsWhatWasPlaced()
	{
		let r = scope Running();
		r.Scene.SetSimulationEnabled(false);
		let root = r.Scene.CreateEntity("placed");
		r.Transients.Add(root);

		r.Scene.Update(0.016f);
		Test.Assert(r.Scene.IsValid(root));
	}

	[Test]
	public static void TheSpawnModuleBringsIt()
	{
		let scene = scope Scene("spawned");
		PrefabSpawnScene.AddPrefabSpawnSceneManagers(scene);
		Test.Assert(scene.GetSystem<TransientComponentManager>() != null);
	}
}
