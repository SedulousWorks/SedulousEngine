using System;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.Net.Replication;
using Sedulous.Engine.Animation;
using Sedulous.Engine.Audio;
using Sedulous.Engine.Render;
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Sequence;
using Sedulous.Engine.Spline;
using Sedulous.Engine.Terrain;
using Sedulous.Engine.GUI;
using Sedulous.Engine.Composition;

namespace Sedulous.Engine.Composition.Tests;

/// The scene surface composition root: one per domain module list whose install entries ARE
/// the domains' own Add<Domain>SceneManagers functions, so a manager added to a domain cannot
/// be forgotten from a parallel headless list. Guarded here: every domain is present, and
/// the managers a hand kept copy of the list has dropped in the past resolve by type.
static class EngineSceneCompositionTests
{
	[Test]
	public static void TheFullCompositionCoversEveryDomain()
	{
		let composition = EngineSceneComposition.Build();
		defer delete composition;
		Test.Assert(composition.ModuleCount == 13, scope $"{composition.ModuleCount} modules"); // particles: their plugin's

		let scratch = scope Scene("surface");
		EngineSceneComposition.AddAllSceneManagers(scratch);

		// Each of these is the kind that goes missing from a tool's private copy of the list.
		Test.Assert(scratch.HasSystem<PropertyAnimatorComponentManager>());
		Test.Assert(scratch.HasSystem<PostProcessSystem>());
		Test.Assert(scratch.HasSystem<BehaviorComponentManager>());
		Test.Assert(scratch.HasSystem<GuiCanvasComponentManager>());
		Test.Assert(scratch.HasSystem<AudioSourceComponentManager>());
		Test.Assert(scratch.HasSystem<NetworkComponentManager>());
		Test.Assert(scratch.HasSystem<TerrainComponentManager>());
		Test.Assert(scratch.HasSystem<SplineComponentManager>());
		Test.Assert(scratch.HasSystem<SequenceSystem>());
		// The runtime spawn rides the composition, so every composed scene can spawn by id.
		Test.Assert(scratch.HasSystem<PrefabSpawnSystem>());

		// Serialization routing: on disk type ids resolve to their managers.
		Test.Assert(scratch.FindManagerBySerializationId("net.Network") != null);
		Test.Assert(scratch.FindManagerBySerializationId("no.such.component") == null);
	}

	/// Every component says what it does for its entity, a sentence the Add Component picker
	/// shows under its list: a new component without one is caught here, not in the picker.
	[Test]
	public static void EveryComponentSaysWhatItDoes()
	{
		let scratch = scope Scene("descriptions");
		EngineSceneComposition.AddAllSceneManagers(scratch);
		let missing = scope String();
		var components = 0;
		scratch.ForEachManager(scope [&] (manager) =>
			{
				let type = manager.ComponentType;
				if (type == null)
					return;
				components++;
				if (!(type.GetCustomAttribute<Sedulous.Core.DescriptionAttribute>() case .Ok(let description)) || String.IsNullOrEmpty(description.Text))
					missing.AppendF("{} ", type.GetName(.. scope .()));
			});
		Test.Assert(components >= 30, scope $"{components} component types");
		Test.Assert(missing.IsEmpty, scope $"no description: {missing}");
	}
}
