using System.Collections;
using Sedulous.Engine.Render;
using Sedulous.Engine.Scene;
using Sedulous.Runtime;
using Sedulous.Scene;

namespace Sedulous.Engine.Vegetation;

/// The application level vegetation broker: it registers each scene's layer manager as that
/// scene's render data provider.
///
/// The manager itself is injected by scene composition rather than here, and it owns no GPU
/// state of its own: the instanced sets live in the mesh renderer's pool, which evicts them
/// once they stop being extracted.
class VegetationSubsystem : Subsystem, ISceneObserver
{
	/// BORROWED: the render subsystem outlives this one.
	private RenderSubsystem mRender = null;
	/// Each scene's manager, registered with the renderer as its scene's provider.
	private List<TerrainVegetationComponentManager> mProviders = new .() ~ delete _;

	public void OnSystemsReady(Scene scene)
	{
		let manager = scene.GetSystem<TerrainVegetationComponentManager>();
		if ((manager == null) || (mRender == null))
			return;

		mRender.RegisterProvider(scene, manager);
		if (!mProviders.Contains(manager))
			mProviders.Add(manager);
	}

	/// The scene's manager goes with it: no longer one to take back from the renderer.
	public void OnDestroying(Scene scene)
	{
		let manager = scene.GetSystem<TerrainVegetationComponentManager>();
		if (manager != null)
			mProviders.Remove(manager);
	}

	protected override void OnReady()
	{
		if (Manager == null)
			return;

		if (let scenes = Manager.GetSubsystem<SceneSubsystem>())
		{
			scenes.RegisterObserver(this, .SystemsReady);
			scenes.RegisterObserver(this, .Destroying);
		}

		mRender = Manager.GetSubsystem<RenderSubsystem>();
		// Joined while scenes already live (its plugin loaded after they were made): each is
		// wired as a scene made now would be.
		if (let scenes = Manager.GetSubsystem<SceneSubsystem>())
			scenes.ForEachScene(scope (scene) => OnSystemsReady(scene));
	}

	protected override void OnShutdown()
	{
		if (Manager == null)
			return;

		if (let scenes = Manager.GetSubsystem<SceneSubsystem>())
			scenes.UnregisterObserver(this);
		// The plugin unloading while the renderer goes on: each scene's manager is taken back.
		if (mRender != null)
		{
			for (let provider in mProviders)
				mRender.UnregisterProvider(provider);
		}
		mProviders.Clear();
		mRender = null;
	}
}
