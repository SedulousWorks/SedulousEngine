using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Pipeline.Core;
using Sedulous.GUI;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.App;

/// A row that picks a behavior: the behaviors of one kind the project's code provides, each by its
/// language and key (a script by its path within Code/, a native class by its name), after None. A
/// class not cooked yet is offered, since its kind is not known until it is; one that is cooked as
/// another kind, or as no behavior, is not. A key the row holds that the code no longer provides
/// stays a choice, marked missing, so the row shows it. The scene inspector's class rows and the
/// project settings' run behavior pick through it.
class BehaviorClassChoices
{
	/// Choice i + 1's key; choice 0 is None.
	public List<BehaviorClassKey> Keys = new .() ~ DeleteContainerAndItems!(_);
	/// What each key's choice says.
	private List<String> mNames = new .() ~ DeleteContainerAndItems!(_);

	public void Gather(EditorContext context, BehaviorKind kind, BehaviorClassKey held)
	{
		ClearAndDeleteItems!(Keys);
		ClearAndDeleteItems!(mNames);
		let project = (context != null) ? context.Project : null;
		let resources = (context != null) ? context.Resources : null;
		if (project != null)
		{
			let records = project.ListCode(.. scope .());
			defer { ClearAndDeleteItems!(records); }
			for (let record in records)
			{
				if (record.Key.IsEmpty)
					continue; // an assembly: nothing names it
				if (resources != null)
				{
					let cooked = resources.Bind<BehaviorClass>(BehaviorKeys.BehaviorClassId(record.Language, record.Key)).Get;
					if ((cooked != null) && (cooked.ClassName.IsEmpty || (cooked.Kind != kind)))
						continue;
				}
				Keys.Add(new BehaviorClassKey(record.Language, record.Key));
			}
		}
		bool heldListed = (held == null) || held.IsEmpty;
		for (let key in Keys)
			heldListed = heldListed || (key == held);
		if (!heldListed)
			Keys.Add(new BehaviorClassKey(held.Language, held.Key));
		// A key two languages share says which language each is.
		for (let key in Keys)
		{
			bool shared = false;
			for (let other in Keys)
				shared = shared || ((other.Key == key.Key) && (other.Language != key.Language));
			let name = shared ? new $"{key.Key} ({key.Language})" : new String(key.Key);
			if (!heldListed && (key == held))
				name.Append(" (missing)");
			mNames.Add(name);
		}
	}

	/// The row, an enum of the choices, named `name`, appended to `outInfos`; returned to fill in.
	public PropertyInfo Row(StringView name, StringView displayName, List<PropertyInfo> outInfos)
	{
		let row = new PropertyInfo();
		row.Name.Set(name);
		row.DisplayName.Set(displayName);
		row.Kind = .Enum;
		row.AddChoice("None", 0);
		for (int i < mNames.Count)
			row.AddChoice(mNames[i], i + 1);
		outInfos.Add(row);
		return row;
	}

	/// The choice that names `key`, 0 for an empty key.
	public int64 ValueOf(BehaviorClassKey key)
	{
		for (int i < Keys.Count)
		{
			if (Keys[i] == key)
				return i + 1;
		}
		return 0;
	}

	/// The key choice `value` names into `outKey`, empty for None or a value out of range.
	public void KeyAt(int64 value, BehaviorClassKey outKey)
	{
		if ((value >= 1) && (value <= Keys.Count))
			outKey.CopyFrom(Keys[(int)value - 1]);
		else
			outKey.Clear();
	}
}
