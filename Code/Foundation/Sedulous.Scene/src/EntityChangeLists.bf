using System;
using System.Collections;

namespace Sedulous.Scene;

/// The registered lists of one kind of entity change (moved, activity): each list holds every
/// entity that changed since its consumer last cleared it, once, as a handle of the entity that
/// changed.
class EntityChangeLists
{
	/// One consumer's list: the entities in order, and per entity index whether it is listed.
	private class ChangeList
	{
		public List<EntityHandle> Entities = new .() ~ delete _;
		public List<bool> Listed = new .() ~ delete _;
		public bool InUse = false;
	}

	/// By ChangeListId; a removed one is reused.
	private List<ChangeList> mLists = new .() ~ DeleteContainerAndItems!(_);
	private int mInUse = 0;

	/// Whether any list is registered, so a scene with none skips them.
	public bool Any => mInUse > 0;

	public ChangeListId Add()
	{
		int slot = 0;
		while ((slot < mLists.Count) && mLists[slot].InUse)
			slot++;
		if (slot == mLists.Count)
			mLists.Add(new ChangeList());
		mLists[slot].InUse = true;
		mInUse++;
		return .((uint32)slot);
	}

	public void Remove(ChangeListId list)
	{
		let found = Find(list);
		if (found == null)
			return;
		found.Entities.Clear();
		found.Listed.Clear();
		found.InUse = false;
		mInUse--;
	}

	/// Empty for an unknown list. BORROWED until the next change or clear.
	public Span<EntityHandle> Entries(ChangeListId list)
	{
		let found = Find(list);
		return (found != null) ? (Span<EntityHandle>)found.Entities : .();
	}

	public void Clear(ChangeListId list)
	{
		let found = Find(list);
		if (found == null)
			return;
		for (let entity in found.Entities)
		{
			if (entity.Index < (uint32)found.Listed.Count)
				found.Listed[(int)entity.Index] = false;
		}
		found.Entities.Clear();
	}

	/// Appends `entity` to every list that does not hold its index yet.
	public void Note(EntityHandle entity)
	{
		for (let list in mLists)
		{
			if (!list.InUse)
				continue;
			while (list.Listed.Count <= (int)entity.Index)
				list.Listed.Add(false);
			if (!list.Listed[(int)entity.Index])
			{
				list.Listed[(int)entity.Index] = true;
				list.Entities.Add(entity);
			}
		}
	}

	/// The index's next entity is a different one: it is listed afresh when it changes. A handle
	/// already listed stays, and reads as invalid.
	public void Unlist(uint32 index)
	{
		for (let list in mLists)
		{
			if (index < (uint32)list.Listed.Count)
				list.Listed[(int)index] = false;
		}
	}

	private ChangeList Find(ChangeListId list)
	{
		if (!list.IsValid || (list.Value >= (uint32)mLists.Count) || !mLists[(int)list.Value].InUse)
			return null;
		return mLists[(int)list.Value];
	}
}
