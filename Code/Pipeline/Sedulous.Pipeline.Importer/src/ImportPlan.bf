using System;
using System.Collections;
using Sedulous.Core.Serialization;

namespace Sedulous.Pipeline.Importer;

/// Everything an import would create, in fan out order.
///
/// EMPTY means the importer offers no per resource review, so the dialog shows its toggles and
/// nothing else.
class ImportPlan : ISerializable
{
	public List<ImportPlanEntry> Entries = new .() ~ DeleteContainerAndItems!(_);

	public bool IsEmpty => Entries.IsEmpty;

	public ImportPlanEntry Find(ImportResourceKind kind, StringView sourceName)
	{
		for (let entry in Entries)
		{
			if ((entry.Kind == kind) && (entry.SourceName == sourceName))
				return entry;
		}
		return null;
	}

	/// Appends an entry and TAKES OWNERSHIP of it.
	public void Add(ImportPlanEntry entry) => Entries.Add(entry);

	/// Becomes a copy of `other`, letting go of what it had: each entry copied, a part's own settings
	/// shared (ImportPlanEntry.Settings).
	public void CopyFrom(ImportPlan other)
	{
		if (other === this)
			return;
		ClearAndDeleteItems!(Entries);
		for (let entry in other.Entries)
		{
			let copy = new ImportPlanEntry(entry.Kind, entry.SourceName, entry.TargetName);
			copy.Enabled = entry.Enabled;
			copy.SetSettings(entry.Settings);
			Entries.Add(copy);
		}
	}

	public void Serialize(ISerializer ar)
	{
		ar.Key("entries");
		SerializeList(ar, Entries);
		if (ar.Mode != .Read)
			return;
		// An entry of a kind not registered this run is left out.
		for (int i = Entries.Count - 1; i >= 0; i--)
		{
			if (!Entries[i].Known)
			{
				delete Entries[i];
				Entries.RemoveAt(i);
			}
		}
	}

	/// Re-import memory: overlays a PREVIOUS import's stored decisions onto a freshly described
	/// plan.
	///
	/// A matched entry, by kind and source name, takes the stored enabled state and rename;
	/// a resource that is NEW in the source keeps the defaults it was described with. So
	/// re-importing does not re-ask what was already settled, and does not silently settle
	/// what has not been.
	public void MergeStoredSelection(ImportPlan stored)
	{
		for (let entry in Entries)
		{
			if (let match = stored.Find(entry.Kind, entry.SourceName))
			{
				entry.Enabled = match.Enabled;
				if (!match.TargetName.IsEmpty)
					entry.TargetName.Set(match.TargetName);
				if (match.Settings != null)
					entry.SetSettings(match.Settings);
			}
		}
	}
}
