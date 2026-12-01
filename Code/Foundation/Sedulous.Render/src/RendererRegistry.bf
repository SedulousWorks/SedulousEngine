using System;
using System.Collections;

namespace Sedulous.Render;

/// The registered renderers, in registration order.
///
/// Each renderer has a dispatch id, its slot here, which producers stamp onto their render
/// data: that is what routes a draw to the renderer that understands its concrete type, even
/// where two renderers share a category. A removed renderer's slot empties and the next
/// registration takes it, so the others keep their ids.
class RendererRegistry
{
	private List<Renderer> mUnique = new .() ~ delete _;
	/// By dispatch id; null where a renderer was removed.
	private List<Renderer> mById = new .() ~ delete _;

	/// BORROWED: the caller owns the renderer's lifetime.
	public void Register(Renderer renderer)
	{
		if (renderer == null)
			return;

		for (let existing in mUnique)
		{
			if (existing == renderer)
				return;
		}

		var id = mById.Count;
		for (int i < mById.Count)
		{
			if (mById[i] == null)
			{
				id = i;
				break;
			}
		}
		if (id == mById.Count)
			mById.Add(renderer);
		else
			mById[id] = renderer;
		renderer.RendererId = (uint16)id;
		mUnique.Add(renderer);
	}

	/// Removes `renderer` (a plugin's, as it unloads). The other renderers keep their ids, so
	/// render data already stamped with them still routes; data stamped with this one's id finds
	/// no renderer until the id is reused.
	public void Unregister(Renderer renderer)
	{
		let index = mUnique.IndexOf(renderer);
		if (index < 0)
			return;
		mUnique.RemoveAt(index);
		mById[renderer.RendererId] = null;
	}

	public Renderer ById(uint16 id) => (id < (uint16)mById.Count) ? mById[id] : null;

	public Span<Renderer> Unique => .(mUnique.Ptr, mUnique.Count);
	public int Count => mUnique.Count;
}
