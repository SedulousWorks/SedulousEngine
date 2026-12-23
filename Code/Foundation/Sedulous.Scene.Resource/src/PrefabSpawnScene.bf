using Sedulous.Scene;

namespace Sedulous.Scene.Resource;

/// The scene module of what is spawned at runtime: the spawn system, inert until a host gives it
/// a source, and the transient entities that remove themselves once they have played out.
static class PrefabSpawnScene
{
	public static void AddPrefabSpawnSceneManagers(Scene scene)
	{
		scene.AddSystem<PrefabSpawnSystem>();
		scene.AddSystem<TransientComponentManager>();
	}
}
