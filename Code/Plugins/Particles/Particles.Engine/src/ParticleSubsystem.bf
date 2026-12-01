using System;
using System.Collections;
using Sedulous.Engine.Render;
using Sedulous.Engine.Scene;
using Sedulous.Runtime;
using Sedulous.Scene;

namespace Sedulous.Engine.Particles;

/// The application level particle broker.
///
/// It owns the ONE renderer, hands each scene's manager its dispatch id, and registers that
/// manager as the scene's render data provider. The simulation and the packing are the
/// manager's; this only wires them to the renderer.
class ParticleSubsystem : Subsystem, ISceneObserver
{
	/// BORROWED: the render subsystem outlives this one.
	private RenderSubsystem mRender = null;
	private ParticleRenderer mRenderer = null ~ delete _;
	private uint16 mBillboardRendererId = 0;
	/// Each scene's manager, registered with the renderer as its scene's provider.
	private List<ParticleEffectComponentManager> mProviders = new .() ~ delete _;

	public void OnSystemsReady(Scene scene)
	{
		EnsureRenderer();

		let manager = scene.GetSystem<ParticleEffectComponentManager>();
		if (manager == null)
			return;

		manager.SetBillboardRendererId(mBillboardRendererId);
		if (mRender != null)
		{
			manager.SetMeshRendererId(mRender.MeshRendererId);
			mRender.RegisterProvider(scene, manager);
			if (!mProviders.Contains(manager))
				mProviders.Add(manager);
		}
	}

	/// The scene's manager goes with it: no longer one to take back from the renderer.
	public void OnDestroying(Scene scene)
	{
		let manager = scene.GetSystem<ParticleEffectComponentManager>();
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
		// The GPU systems are up by now, the render subsystem having initialised first.
		EnsureRenderer();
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

		// The plugin unloading while the renderer goes on: what it registered there is taken
		// back (a provider whose scene went is simply not found), and the GPU finishes the frames
		// that drew with the renderer before it is freed.
		if (mRender != null)
		{
			for (let provider in mProviders)
				mRender.UnregisterProvider(provider);
			if (mRenderer != null)
			{
				mRender.UnregisterRenderer(mRenderer);
				if (mRender.Device != null)
					mRender.Device.WaitIdle();
			}
		}
		mProviders.Clear();
		DeleteAndNullify!(mRenderer);
		mRender = null;
	}

	/// Creates and registers the renderer once the render systems exist. IDEMPOTENT, because
	/// it is called both when this becomes ready and when each scene does, and which comes
	/// first depends on when the scene was created.
	private void EnsureRenderer()
	{
		if ((mRenderer != null) || (mRender == null))
			return;

		let device = mRender.Device;
		let shaders = mRender.Shaders;
		if ((device == null) || (shaders == null))
			return;

		let renderer = new ParticleRenderer(device, shaders, mRender.FramesInFlight);
		if (renderer.Initialize() case .Err)
		{
			delete renderer;
			return;
		}

		mRenderer = renderer;
		mBillboardRendererId = mRender.RegisterRenderer(mRenderer);
	}
}
