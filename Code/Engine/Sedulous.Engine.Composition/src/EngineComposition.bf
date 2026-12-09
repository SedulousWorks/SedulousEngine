using System;
using System.Collections;
using Sedulous.Engine.Animation;
using Sedulous.Engine.Audio;
using Sedulous.Engine.Domain;
using Sedulous.Engine.GUI;
using Sedulous.Engine.Input;
using Sedulous.Engine.Net;
using Sedulous.Engine.Render;
using Sedulous.Engine.Behavior;
using Sedulous.Engine.Sequence;
using Sedulous.Engine.Spline;
using Sedulous.Heightfield.Resource;
using Sedulous.Resource;
using Sedulous.Scene.Resource;

namespace Sedulous.Engine.Composition;

/// THE engine composition root: the one list of domains in the tree, and every facet answered
/// from it. A domain is declared once, in its own library, with every facet it contributes
/// (DomainModule); the root never collects anything, it lists the domains and answers for a
/// facet, and a consumer asks for the facets it needs and only those:
///
/// - the scene content, EngineSceneComposition (the SceneComposition and AddAllSceneManagers);
/// - the resource modules, deduplicated, their factory descriptions, the type registration
///   and the factories a host's services allow (CreateFactories);
/// - the runtime script surface, EngineScriptSurface, the generated closure of this root.
///
/// Where a facet needs something a domain cannot know (a graphics device), the domain's
/// description names the need and the consumer supplies it through IResourceServices.
///
/// Plugins add domains of their own (AddPluginDomain), after the engine's, so factory creation
/// and the resource facets include a plugin's.
static class EngineComposition
{
	/// The prefabs module: Foundation's spawn system and the scene document types, which no
	/// engine library owns, so the root declares it.
	private static DomainModule sPrefabs ~ delete _;
	private static DomainModule sHeightfield ~ delete _;
	/// The engine's domains, then the plugins'.
	private static List<DomainModule> sModules ~ delete _;
	/// The engine's own count, at the front of sModules.
	private static int sEngineCount;
	/// The plugin domains, BORROWED (their plugins' own), and the tokens that remove them.
	private static List<DomainModule> sPluginModules ~ delete _;
	private static List<uint64> sPluginTokens ~ delete _;
	private static uint64 sNextToken = 1;

	/// Every domain: the engine's in scene construction order, then the ones plugins added. Built
	/// on first use.
	public static List<DomainModule> Modules
	{
		get
		{
			if (sModules == null)
			{
				sPrefabs = new .("prefabs", => PrefabSpawnScene.AddPrefabSpawnSceneManagers, new .(SceneResources.Module));
				// The heightfield: a resource with no system of its own, which terrain draws,
				// navigation bakes and physics collides with, so it loads whichever of them a
				// project enables.
				sHeightfield = new .("heightfield", null, new .(HeightfieldResources.Module));
				sModules = new .()
					{
						sPrefabs,
						sHeightfield,
						BehaviorDomain.Module,
						RenderDomain.Module,
						AnimationDomain.Module,
						AudioDomain.Module,
						NetDomain.Module,
						SplineDomain.Module,
						SequenceDomain.Module,
						InputDomain.Module,
						// The engine's GUI on Sedulous.GUI.
						GuiDomain.Module
					};
				sEngineCount = sModules.Count;
			}
			return sModules;
		}
	}

	/// Adds a plugin's domain after the engine's, and registers its resource modules' types at
	/// once (which factories then include), since a host may have done its startup registration
	/// before the plugin loaded. A plugin's scene managers do not come this way (they reach live
	/// scenes through SceneModuleContributions), so a module with scene content is refused: 0.
	/// Otherwise the token RemovePluginDomain takes. `module` is BORROWED and outlives its
	/// removal. Call with nothing else reading the composition (a host enables its plugins
	/// before it runs anything).
	public static uint64 AddPluginDomain(DomainModule module)
	{
		if ((module == null) || module.HasScene)
			return 0;
		if (sPluginModules == null)
		{
			sPluginModules = new .();
			sPluginTokens = new .();
		}
		let token = sNextToken++;
		sPluginModules.Add(module);
		sPluginTokens.Add(token);
		Rebuild();
		for (let resources in module.Resources)
			resources.RegisterTypes();
		return token;
	}

	/// Takes a plugin's domain back out. An unknown token does nothing.
	public static void RemovePluginDomain(uint64 token)
	{
		if (sPluginTokens == null)
			return;
		let index = sPluginTokens.IndexOf(token);
		if (index < 0)
			return;
		sPluginTokens.RemoveAt(index);
		sPluginModules.RemoveAt(index);
		Rebuild();
	}

	/// The list again: the engine's domains, then the plugins' in the order they were added.
	private static void Rebuild()
	{
		let modules = Modules;
		// RemoveRange asserts its start is inside the list, even for nothing to remove.
		if (modules.Count > sEngineCount)
			modules.RemoveRange(sEngineCount, modules.Count - sEngineCount);
		if (sPluginModules != null)
			modules.AddRange(sPluginModules);
	}

	/// Every domain's resource modules, each id once, in domain order.
	public static void ResourceModules(List<ResourceModule> outModules)
	{
		for (let domain in Modules)
		{
			for (let module in domain.Resources)
			{
				if (!outModules.Contains(module))
					outModules.Add(module);
			}
		}
	}

	/// Every factory description of every resource module, flattened: readable without
	/// constructing anything. Pointers into the modules, which live for the process.
	public static void FactoryDescriptions(List<ResourceFactoryDesc*> outDescriptions)
	{
		let modules = scope List<ResourceModule>();
		ResourceModules(modules);
		for (let module in modules)
		{
			for (var desc in ref module.Factories)
				outDescriptions.Add(&desc);
		}
	}

	/// Registers every resource module's types into the global serializable registry.
	public static void RegisterResourceTypes()
	{
		let modules = scope List<ResourceModule>();
		ResourceModules(modules);
		for (let module in modules)
			module.RegisterTypes();
	}

	/// Creates into `set` every factory the services allow; the rest are the set's Skipped.
	public static void CreateFactories(ResourceFactorySet set, IResourceServices services)
	{
		let modules = scope List<ResourceModule>();
		ResourceModules(modules);
		set.Create(modules, services);
	}
}
