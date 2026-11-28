using System;
using System.Collections;
using Sedulous.RHI;

namespace Sedulous.RHI.Validation;

/// The live buffers a device handed out, by handle, with the label each was created with.
///
/// The labels of the last buffers destroyed are kept a while too: a handle used after its
/// buffer is gone is reported by the name it was created under, which is what a reader can
/// chase.
class TrackedBuffers
{
	/// How many destroyed buffers' labels are remembered.
	public const int cDestroyedLabelCount = 1024;

	private Dictionary<BufferHandle, String> mLive = new .() ~ DeleteDictionaryAndValues!(_);
	/// In creation order, for the leak report.
	private List<BufferHandle> mOrder = new .() ~ delete _;
	private (BufferHandle Handle, String Label)[] mDestroyed = new .[cDestroyedLabelCount] ~ { for (let entry in _) delete entry.Label; delete _; };
	private int mDestroyedCursor = 0;

	public int Count => mOrder.Count;

	/// The creation label of the live buffer at `index`, in creation order.
	public StringView LabelAt(int index) => mLive[mOrder[index]];

	public void Add(BufferHandle buffer, StringView label)
	{
		if (!buffer.IsValid || mLive.ContainsKey(buffer))
			return;
		mLive[buffer] = new String(label.IsEmpty ? TrackedResources.cUnlabelled : label);
		mOrder.Add(buffer);
	}

	/// Removes it, keeping its label among the recently destroyed. FALSE means a double destroy,
	/// or a handle from another device.
	public bool Remove(BufferHandle buffer)
	{
		let removed = mLive.GetAndRemove(buffer);
		if (removed case .Err)
			return false;
		mOrder.Remove(buffer);
		var slot = ref mDestroyed[mDestroyedCursor];
		mDestroyedCursor = (mDestroyedCursor + 1) % cDestroyedLabelCount;
		delete slot.Label;
		slot = (buffer, removed.Value.value);
		return true;
	}

	public bool Contains(BufferHandle buffer) => mLive.ContainsKey(buffer);

	/// The label `buffer` was created with: live, or destroyed not long ago.
	public void LabelOf(BufferHandle buffer, String outLabel)
	{
		if (mLive.TryGetValue(buffer, let label))
		{
			outLabel.Set(label);
			return;
		}
		for (let destroyed in mDestroyed)
		{
			if ((destroyed.Label != null) && (destroyed.Handle == buffer))
			{
				outLabel.Set(destroyed.Label);
				return;
			}
		}
		outLabel.Set("(destroyed long ago, or another device's)");
	}
}
