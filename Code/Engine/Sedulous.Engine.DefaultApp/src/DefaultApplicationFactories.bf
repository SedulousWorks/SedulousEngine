using System;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Domain;
using Sedulous.Engine.Render;
using Sedulous.Resource;
using Sedulous.RHI;
using Sedulous.Runtime.Client;
using Sedulous.Scene.Resource;
using Sedulous.Shaders;

namespace Sedulous.Engine.DefaultApp;

/// The batteries: every cooked product type the engine understands, and a factory for each,
/// composed from the engine composition root rather than listed here.
extension DefaultApplication
{
	/// Every scene manager of the composition, plugins' included, for a factory that reads scene
	/// data it does not own: the prefab factory turns a text prefab into the binary wire with it.
	/// The factories borrow it, so it is declared BEFORE them and goes after them.
	private SceneComposer mSceneComposer = new .(new (scene) => EngineSceneComposition.AddAllSceneManagers(scene)) ~ delete _;

	/// The factories this application owns, destroyed at shutdown while the device they hold
	/// is alive. They are handed to a manager which only BORROWS them, so their lifetime is this
	/// application's rather than any manager's, and a manager attached later gets the same set.
	private ResourceFactorySet mFactories = new .() ~ delete _;

	/// The product TYPES: a factory constructs a cooked product by the type name stored with
	/// it, so a reader that meets an unregistered name cannot build anything at all. Every
	/// resource module of the composition, into the GLOBAL registry, which is what a content
	/// database falls back to when it was given none.
	private void RegisterProductTypes() => EngineComposition.RegisterResourceTypes();

	/// Registers the standard set on a manager: every factory the composition describes that
	/// this host's services allow. The texture factory needs the graphics device and the shader
	/// factory the render subsystem's shader system, so a headless application loads everything
	/// else and the set reports those two as skipped.
	///
	/// IDEMPOTENT per manager, and safe to run again for a manager attached after startup, which
	/// is how an editor hands one over late: a second composition creates only what the first
	/// could not.
	private void RegisterStandardFactories(ResourceManager resources, IApplicationHost host)
	{
		let services = scope ResourceServiceTable();
		AddFactoryServices(services, host);
		EngineComposition.CreateFactories(mFactories, services);
		mFactories.Register(resources);
	}

	/// What this host offers a factory beyond itself: the graphics device, the shader system, the
	/// scene composer.
	private void AddFactoryServices(ResourceServiceTable services, IApplicationHost host)
	{
		let graphics = host.Graphics;
		if (graphics != null)
			services.Add(typeof(IDevice), graphics.Raw);
		if (let render = host.Subsystems.GetSubsystem<RenderSubsystem>())
			services.Add(typeof(ShaderSystem), render.Shaders);
		services.Add(typeof(SceneComposer), mSceneComposer);
	}

	/// IPluginDomainObserver: a plugin's resource factories follow its domain. One that loads
	/// after the manager exists (the player's, loaded after its startup; the editor's, on a reload)
	/// has its factories created and registered as it loads; one that unloads has them taken out
	/// of the manager, with what they made, before its code could go.
	public void OnDomainAdded(DomainModule module)
	{
		// No manager yet: the domain is in the composition when one is attached, and its
		// factories come with the rest.
		let resources = Resources;
		if ((resources == null) || (mHost == null))
			return;
		let services = scope ResourceServiceTable();
		AddFactoryServices(services, mHost);
		mFactories.Create(module.Resources, services);
		mFactories.Register(resources); // the set's others are there already: AddFactory replaces by product
	}

	public void OnDomainRemoved(DomainModule module)
	{
		let resources = Resources;
		for (let resourceModule in module.Resources)
		{
			if (resources != null)
			{
				for (let desc in resourceModule.Factories)
				{
					if (desc.Product != null)
						resources.RemoveFactory(desc.Product);
				}
			}
			mFactories.Remove(resourceModule);
		}
	}

	/// The factory set: what this application created, and what it skipped for want of a
	/// service.
	public ResourceFactorySet Factories => mFactories;
}
