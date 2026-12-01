using System;
using System.Collections;

namespace Sedulous.Editor.Scene;

/// Gizmos a module outside the scene editor adds for its components (a plugin's): every scene
/// page asks each provider for its renderers as it opens, after the built-in ones.
static class GizmoRendererProviders
{
	public typealias Provider = function void(GizmoRendererRegistry registry);

	private static List<Provider> sProviders = new .() ~ delete _;

	public static int Count => sProviders.Count;

	/// Adds a provider; the same one again changes nothing.
	public static void Register(Provider provider)
	{
		if ((provider == null) || sProviders.Contains(provider))
			return;
		sProviders.Add(provider);
	}

	/// Removes a provider (its plugin unloading): pages opened after draw none of its gizmos.
	public static void Unregister(Provider provider)
	{
		sProviders.Remove(provider);
	}

	/// Every provider's renderers, into a page's registry.
	public static void AddTo(GizmoRendererRegistry registry)
	{
		for (let provider in sProviders)
			provider(registry);
	}
}
