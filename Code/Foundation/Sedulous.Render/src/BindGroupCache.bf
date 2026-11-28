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

/// Disposing of a bind group its owner has replaced.
static class BindGroups
{
	/// Disposes of `group`, which its owner has replaced (one a cache handed back as stale, say). A
	/// frame still in flight may have recorded it, so it is retired into `retire` and freed once
	/// every such frame has aged out; with no queue wired (a pass used on its own, as the backend
	/// probes do), the GPU is idled first, as the queue's other consumers do.
	public static void Retire(IDevice device, GpuRetireQueue retire, ref IBindGroup group)
	{
		if (group == null)
			return;
		if (retire != null)
		{
			retire.Retire(group);
			group = null;
			return;
		}
		device.WaitIdle();
		device.DestroyBindGroup(ref group);
	}
}

/// Bind groups keyed by the view that selects one (a history texture, an input stable per
/// size), each remembering the inputs it was built from. A hit needs the key to be the same
/// view (a handle never repeats) and every input to match.
class BindGroupCache<TCount> where TCount : const int
{
	private struct Entry
	{
		public IBindGroup BindGroup;
		public BindGroupInputs<TCount> Inputs;
	}

	private Dictionary<TextureViewHandle, Entry> mEntries = new .() ~ delete _;

	/// The group built for `key` from exactly `inputs`, or null. A group built for `key` from
	/// anything else is forgotten and handed back in `stale` for the caller to retire
	/// (BindGroups.Retire: a frame in flight may still use it).
	public IBindGroup Find(TextureViewHandle key, BindGroupInputs<TCount> inputs, out IBindGroup stale)
	{
		stale = null;
		if (!key.IsValid)
			return null;
		if (!mEntries.TryGetValue(key, let entry))
			return null;
		if ((entry.BindGroup != null) && entry.Inputs.Matches(inputs))
			return entry.BindGroup;
		stale = entry.BindGroup;
		mEntries.Remove(key);
		return null;
	}

	public void Store(TextureViewHandle key, BindGroupInputs<TCount> inputs, IBindGroup bindGroup)
	{
		var entry = Entry();
		entry.BindGroup = bindGroup;
		entry.Inputs = inputs;
		mEntries[key] = entry;
	}

	/// Every group still held, handed to `destroy`, and the cache emptied.
	public void Release(delegate void(IBindGroup) destroy)
	{
		for (let entry in mEntries.Values)
		{
			if (entry.BindGroup != null)
				destroy(entry.BindGroup);
		}
		mEntries.Clear();
	}

	public int Count => mEntries.Count;
}
