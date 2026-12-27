using System;
using System.Collections;
using Sedulous.RHI;

namespace Sedulous.Render;

/// What a bind group was built from: each view it binds that can change between frames, with
/// its texture's generation, and the one buffer it binds that can (a scene's sky lighting, with
/// its context's generation; none by default).
///
/// A group is only still right while EVERY view it binds is the same view of the same texture:
/// the render graph's pool hands transients out per frame, and a pooled view can come back over
/// another texture (its generation tells). A destroyed view's handle never names another, so the
/// handle alone tells a new view from an old one. A cache that checked only some of its inputs kept another
/// frame's bound: TAA kept frame 0's motion vectors behind one of its two history textures,
/// and the player's edges flickered every other frame.
struct BindGroupInputs<TCount> where TCount : const int
{
	public TextureViewHandle[TCount] Views = default;
	public uint64[TCount] Generations = default;
	public BufferHandle Buffer = .Invalid;
	public uint64 BufferGeneration = 0;

	public this()
	{
	}

	public void Set(int slot, TextureViewHandle view, uint64 generation) mut
	{
		Views[slot] = view;
		Generations[slot] = generation;
	}

	/// The buffer a group binds that can change between frames. Two views of different scenes
	/// take turns on one history texture, so a group built with another scene's sky must miss.
	public void SetBuffer(BufferHandle buffer, uint64 generation) mut
	{
		Buffer = buffer;
		BufferGeneration = generation;
	}

	/// No group can be built while an input is missing.
	public bool Complete
	{
		get
		{
			for (int i < TCount)
			{
				if (!Views[i].IsValid)
					return false;
			}
			return true;
		}
	}

	public bool Matches(Self other)
	{
		if ((Buffer != other.Buffer) || (BufferGeneration != other.BufferGeneration))
			return false;
		for (int i < TCount)
		{
			if ((Views[i] != other.Views[i]) || (Generations[i] != other.Generations[i]))
				return false;
		}
		return true;
	}
}

/// Bind groups kept per view.
static class BindGroups
{
	/// Destroys the groups of `groups` whose view its owner has destroyed, and drops their
	/// entries. A group binds its view for good, so once the view goes, nothing can ask for the
	/// group again.
	public static void DropGroupsOfDestroyedViews(IDevice device, Dictionary<TextureViewHandle, BindGroupHandle> groups)
		=> DropGroupsOfDestroyedViews(device, groups, (view) => view);

	/// As above, for groups keyed by more than their view (a view and a sampler): `viewOf` names
	/// the view a key binds.
	public static void DropGroupsOfDestroyedViews<TKey>(IDevice device, Dictionary<TKey, BindGroupHandle> groups,
		function TextureViewHandle(TKey key) viewOf) where TKey : IHashable
	{
		for (let entry in groups)
		{
			if (device.IsLive(viewOf(entry.key)))
				continue;
			var group = entry.value;
			if (group.IsValid)
				device.DestroyBindGroup(ref group);
			@entry.Remove();
		}
	}
}

/// Bind groups keyed by the view that selects one (a history texture, an input stable per
/// size), each remembering the inputs it was built from. A hit needs the key to be the same
/// view (a handle never repeats) and every input to match.
class BindGroupCache<TCount> where TCount : const int
{
	private struct Entry
	{
		public BindGroupHandle BindGroup;
		public BindGroupInputs<TCount> Inputs;
	}

	private Dictionary<TextureViewHandle, Entry> mEntries = new .() ~ delete _;

	/// The group built for `key` from exactly `inputs`, or invalid. A group built for `key` from
	/// anything else is forgotten and handed back in `stale` for the caller to destroy (the
	/// device keeps it while a frame in flight uses it).
	public BindGroupHandle Find(TextureViewHandle key, BindGroupInputs<TCount> inputs, out BindGroupHandle stale)
	{
		stale = .Invalid;
		if (!key.IsValid)
			return .Invalid;
		if (!mEntries.TryGetValue(key, let entry))
			return .Invalid;
		if ((entry.BindGroup.IsValid) && entry.Inputs.Matches(inputs))
			return entry.BindGroup;
		stale = entry.BindGroup;
		mEntries.Remove(key);
		return .Invalid;
	}

	public void Store(TextureViewHandle key, BindGroupInputs<TCount> inputs, BindGroupHandle bindGroup)
	{
		var entry = Entry();
		entry.BindGroup = bindGroup;
		entry.Inputs = inputs;
		mEntries[key] = entry;
	}

	/// Every group still held, handed to `destroy`, and the cache emptied.
	public void Release(delegate void(BindGroupHandle) destroy)
	{
		for (let entry in mEntries.Values)
		{
			if (entry.BindGroup.IsValid)
				destroy(entry.BindGroup);
		}
		mEntries.Clear();
	}

	public int Count => mEntries.Count;
}
