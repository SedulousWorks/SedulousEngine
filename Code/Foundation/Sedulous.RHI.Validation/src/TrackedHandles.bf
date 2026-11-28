using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;

namespace Sedulous.RHI.Validation;

/// What the leak report reads of a kind of tracked handles.
interface ITrackedHandles
{
	StringView Name { get; }
	int Count { get; }
	/// The creation label of the live one at `index`, in creation order.
	StringView LabelAt(int index);
}

/// The live resources of one kind a device handed out, by handle, with the label each was created
/// with.
///
/// The labels of the last ones destroyed are kept a while too: a handle used after its resource is
/// gone is reported by the name it was created under, which is what a reader can chase.
class TrackedHandles<TTag> : ITrackedHandles
{
	/// How many destroyed resources' labels are remembered.
	public const int cDestroyedLabelCount = 1024;

	private String mName = new .() ~ delete _;
	private Dictionary<Handle<TTag>, String> mLive = new .() ~ DeleteDictionaryAndValues!(_);
	/// In creation order, for the leak report.
	private List<Handle<TTag>> mOrder = new .() ~ delete _;
	private (Handle<TTag> Handle, String Label)[] mDestroyed = new .[cDestroyedLabelCount] ~ { for (let entry in _) delete entry.Label; delete _; };
	private int mDestroyedCursor = 0;

	public this(StringView name) => mName.Set(name);

	public StringView Name => mName;
	public int Count => mOrder.Count;

	public StringView LabelAt(int index) => mLive[mOrder[index]];

	public void Add(Handle<TTag> handle, StringView label)
	{
		if (!handle.IsValid || mLive.ContainsKey(handle))
			return;
		mLive[handle] = new String(label.IsEmpty ? TrackedResources.cUnlabelled : label);
		mOrder.Add(handle);
	}

	/// Removes it, keeping its label among the recently destroyed. FALSE means a double destroy,
	/// or a handle from another device.
	public bool Remove(Handle<TTag> handle)
	{
		let removed = mLive.GetAndRemove(handle);
		if (removed case .Err)
			return false;
		mOrder.Remove(handle);
		var slot = ref mDestroyed[mDestroyedCursor];
		mDestroyedCursor = (mDestroyedCursor + 1) % cDestroyedLabelCount;
		delete slot.Label;
		slot = (handle, removed.Value.value);
		return true;
	}

	public bool Contains(Handle<TTag> handle) => mLive.ContainsKey(handle);

	/// The label `handle` was created with: live, or destroyed not long ago.
	public void LabelOf(Handle<TTag> handle, String outLabel)
	{
		if (mLive.TryGetValue(handle, let label))
		{
			outLabel.Set(label);
			return;
		}
		for (let destroyed in mDestroyed)
		{
			if ((destroyed.Label != null) && (destroyed.Handle == handle))
			{
				outLabel.Set(destroyed.Label);
				return;
			}
		}
		outLabel.Set("(destroyed long ago, or another device's)");
	}
}
