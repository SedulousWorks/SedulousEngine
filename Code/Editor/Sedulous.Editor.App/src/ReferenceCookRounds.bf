using System;
using System.Collections;

namespace Sedulous.Editor.App;

/// The references the cook reaches one round at a time. A reference held inside a product is
/// known only once that product is built and loaded, so each cook can reveal references no
/// earlier one could see (a terrain's splat weights, held by its product). After each cook's
/// reload, Next takes the references still unresolved and answers those that wait for the cook
/// and no round has asked for yet: they cook next. The rounds end when one adds nothing new, and
/// then they start over, so a later cook may ask again. An id asked for that still has no product
/// after its cook is not asked for again in the same rounds.
class ReferenceCookRounds
{
	private HashSet<Guid> mAsked = new .() ~ delete _;

	/// Appends to `outFresh` the ids of `unresolved` that wait for the cook and no round has
	/// asked for yet; none ends the rounds.
	public void Next(Span<Guid> unresolved, delegate bool(Guid id) waitsForCook, List<Guid> outFresh)
	{
		let start = outFresh.Count;
		for (let id in unresolved)
		{
			if (mAsked.Contains(id) || !waitsForCook(id))
				continue;
			mAsked.Add(id);
			outFresh.Add(id);
		}
		if (outFresh.Count == start)
			mAsked.Clear();
	}
}
