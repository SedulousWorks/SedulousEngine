using System.Collections;

namespace Sedulous.Editor.ViewportTools;

/// The global provider registry. Pages call CreateAll after adding their default tool, so
/// provider tools can never become the default.
static class ViewportToolProviderRegistry
{
	/// Borrowed, static lifetime.
	private static List<IViewportToolProvider> sProviders = new .() ~ delete _;

	public static int Count => sProviders.Count;

	/// Duplicates are ignored, so a re-run registrar stays idempotent.
	public static void Register(IViewportToolProvider provider)
	{
		if (provider == null)
			return;
		for (let existing in sProviders)
		{
			if (existing === provider)
				return;
		}
		sProviders.Add(provider);
	}

	/// Removes a provider (a plugin's, as it unloads): pages built after it offer none of its
	/// tools. A page already open keeps the tools it made.
	public static void Unregister(IViewportToolProvider provider)
	{
		for (int i < sProviders.Count)
		{
			if (sProviders[i] === provider)
			{
				sProviders.RemoveAt(i);
				return;
			}
		}
	}

	public static void CreateAll(ViewportToolManager manager, in ViewportToolHostContext context)
	{
		for (let provider in sProviders)
			provider.CreateTools(manager, context);
	}
}
