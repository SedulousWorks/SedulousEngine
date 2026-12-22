using System;
using System.Collections;
using System.Reflection;
using Sedulous.Core;
using Sedulous.Core.Serialization;

namespace Sedulous.Pipeline.Importer;

/// One setting of an import's options: its field, and the object holding it (the options
/// themselves, or settings something else added to them, ImportOptions.AddSettings). Default: none.
struct ImportSetting
{
	public Object Owner;
	public FieldInfo Field;

	public this(Object owner, FieldInfo field)
	{
		Owner = owner;
		Field = field;
	}

	public bool IsValid => Owner != null;
	public void* Address => (uint8*)Internal.UnsafeCastToPtr(Owner) + Field.MemberOffset;
	public StringView Name => Field.Name;
}

/// Importer specific options, shown by the import window before the import runs.
///
/// A subclass declares its settings as reflected fields ([Reflect(.NonStaticFields)]), each
/// labelled by its [DisplayName] and explained by its [Description], as an asset's properties
/// are: the import window draws them with the inspector's property editors ([VisibleWhen] showing
/// one only while another holds), and an agent sets them by label (asset_import's `options`). The
/// base declares none: no settings and no plan means no window, and the import runs on the drop.
/// Others may add settings of their own beside the importer's (AddSettings: a plugin's part of a
/// model import), each a reflected object under an id; a setting's name is unique across them all.
[Reflect(.NonStaticFields)]
class ImportOptions : ISerializable
{
	/// Settings added beside the importer's, under the id of what added them.
	public class AddedSettings
	{
		public String Id = new .() ~ delete _;
		/// A reference of ours.
		public RefCounted Settings ~ _?.ReleaseRef();
	}

	private List<AddedSettings> mAdded = new .() ~ DeleteContainerAndItems!(_);
	/// Lines ReadSettingsText found no setting for, written back by SettingsText.
	private String mUnread = new .() ~ delete _;

	/// The review dialog's per resource decisions, being an edited copy of what DescribeImport
	/// returned.
	///
	/// Empty means import everything under its default name. An importer that supports review
	/// consults this at each creation site through the two accessors below; one that does not
	/// ignores it entirely.
	[Hidden]
	public ImportPlan Selection = new .() ~ delete _;

	/// Adds `settings` (a reflected object, shared) under `id`, replacing any added under it
	/// before.
	public void AddSettings(StringView id, RefCounted settings)
	{
		settings?.AddRef();
		for (let added in mAdded)
		{
			if (added.Id == id)
			{
				added.Settings?.ReleaseRef();
				added.Settings = settings;
				return;
			}
		}
		let added = new AddedSettings();
		added.Id.Set(id);
		added.Settings = settings;
		mAdded.Add(added);
	}

	/// The settings added under `id`, or null.
	public RefCounted Added(StringView id)
	{
		for (let added in mAdded)
		{
			if (added.Id == id)
				return added.Settings;
		}
		return null;
	}

	/// Every set of added settings, in the order they were added.
	public Span<AddedSettings> AllAdded => mAdded;

	/// The settings these options declare, then those added to them, appended: the shown fields
	/// (public, instance, not [Hidden]) of each object's type and its bases, a base's before its
	/// subclass's, each in declaration order.
	public void GetSettings(List<ImportSetting> outSettings)
	{
		AppendSettings(this, outSettings);
		for (let added in mAdded)
		{
			if (added.Settings != null)
				AppendSettings(added.Settings, outSettings);
		}
	}

	// The settings of `object`'s type and its bases, base first, appended.
	private static void AppendSettings(Object object, List<ImportSetting> outSettings)
	{
		let chain = scope List<Type>();
		for (Type t = object.GetType(); (t != null) && (t != typeof(Object)) && (t != typeof(RefCounted)); t = t.BaseType)
			chain.Insert(0, t);
		for (let t in chain)
		{
			for (let field in t.GetFields())
			{
				if (field.IsPublic && !field.IsStatic && !field.HasCustomAttribute<HiddenAttribute>())
					outSettings.Add(.(object, field));
			}
		}
	}

	/// Whether these options declare any setting (a window shows them).
	public bool HasSettings => !GetSettings(.. scope .()).IsEmpty;

	/// What a setting is called, appended: its [DisplayName], else its name.
	public static void SettingLabel(FieldInfo setting, String outLabel)
	{
		if (setting.GetCustomAttribute<DisplayNameAttribute>() case .Ok(let named))
			outLabel.Append(named.Name);
		else
			outLabel.Append(setting.Name);
	}

	/// The setting labelled `label`, case and spaces ignored ("generate collision" finds "Generate
	/// collision"); false when there is none.
	public bool FindSetting(StringView label, out ImportSetting outSetting)
	{
		return FindLabelled(GetSettings(.. scope .()), label, out outSetting);
	}

	/// The settings of a part's own settings object (IFileImporter.PartSettings), as the import
	/// window draws them, appended.
	public static void SettingsOf(Object settings, List<ImportSetting> outSettings)
	{
		AppendSettings(settings, outSettings);
	}

	/// The one of `settings` labelled `label`, case and spaces ignored; false when there is none.
	public static bool FindLabelled(List<ImportSetting> settings, StringView label, out ImportSetting outSetting)
	{
		outSetting = default;
		let wanted = Squeeze(label, .. scope .());
		let name = scope String();
		for (let setting in settings)
		{
			name.Clear();
			SettingLabel(setting.Field, name);
			if (Squeeze(name, .. scope .()) == wanted)
			{
				outSetting = setting;
				return true;
			}
		}
		return false;
	}

	/// The setting named `name` (its field's name, as SettingsText writes it); false when there is
	/// none.
	public bool FindSettingNamed(StringView name, out ImportSetting outSetting)
	{
		outSetting = default;
		for (let setting in GetSettings(.. scope .()))
		{
			if (setting.Name == name)
			{
				outSetting = setting;
				return true;
			}
		}
		return false;
	}

	/// The bool setting named `name` (its field's name), for a caller that reads or flips it (the
	/// import window's kind rows); null when the options have no bool setting of that name.
	public bool* FindBoolSetting(StringView name)
	{
		if (!FindSettingNamed(name, let setting) || (setting.Field.FieldType != typeof(bool)))
			return null;
		return (bool*)setting.Address;
	}

	/// The settings as text, a line each, "Name=value", appended: a flag true or false, a number, a
	/// choice by its case's name. An import records them beside what it made
	/// (ImportPaths.RecordImportSettings), so a reimport starts from them. Lines read that named no
	/// setting here (one added by a plugin the project has turned off) are written back as they
	/// were, so they apply again when it is on.
	public void SettingsText(String outText)
	{
		let value = scope String();
		for (let setting in GetSettings(.. scope .()))
		{
			let address = setting.Address;
			let type = setting.Field.FieldType;
			value.Clear();
			if (type == typeof(bool))
				value.Append(*(bool*)address ? "true" : "false");
			else if (type == typeof(float))
				(*(float*)address).ToString(value);
			else if (type.IsEnum)
			{
				let raw = ReadInteger(address, type.Size);
				for (var (caseName, data) in Enum.GetEnumerator(type))
				{
					if (data == raw)
					{
						value.Append(caseName);
						break;
					}
				}
				if (value.IsEmpty)
					continue; // a value no case names
			}
			else
				continue; // not a kind a setting is yet
			outText.AppendF("{}={}\n", setting.Name, value);
		}
		outText.Append(mUnread);
	}

	/// Takes settings from SettingsText's text. A value that does not read is skipped: what an
	/// older import recorded still applies as far as it goes. A line naming no setting is kept for
	/// SettingsText to write back.
	public void ReadSettingsText(StringView text)
	{
		mUnread.Clear();
		let settings = GetSettings(.. scope .());
		for (let line in text.Split('\n'))
		{
			let eq = line.IndexOf('=');
			if (eq <= 0)
				continue;
			let name = line.Substring(0, eq);
			let value = line.Substring(eq + 1);
			ImportSetting setting = default;
			for (let candidate in settings)
			{
				if (candidate.Name == name)
				{
					setting = candidate;
					break;
				}
			}
			if (!setting.IsValid)
			{
				mUnread.Append(line);
				mUnread.Append('\n');
				continue;
			}
			let address = setting.Address;
			let type = setting.Field.FieldType;
			if (type == typeof(bool))
			{
				if ((value == "true") || (value == "false"))
					*(bool*)address = value == "true";
			}
			else if (type == typeof(float))
			{
				if (float.Parse(value) case .Ok(let number))
					*(float*)address = number;
			}
			else if (type.IsEnum)
			{
				for (var (caseName, data) in Enum.GetEnumerator(type))
				{
					if (caseName == value)
					{
						WriteInteger(address, type.Size, data);
						break;
					}
				}
			}
		}
	}

	/// The integer stored at `address`, sized by its type (an enum's).
	private static int64 ReadInteger(void* address, int size)
	{
		switch (size)
		{
		case 1: return *(uint8*)address;
		case 2: return *(uint16*)address;
		case 8: return *(int64*)address;
		default: return *(int32*)address;
		}
	}

	private static void WriteInteger(void* address, int size, int64 value)
	{
		switch (size)
		{
		case 1: *(uint8*)address = (uint8)value;
		case 2: *(uint16*)address = (uint16)value;
		case 8: *(int64*)address = value;
		default: *(int32*)address = (int32)value;
		}
	}

	/// Takes `other`'s settings when it is the same type of options (the import window's "Use these
	/// for every ..."), with those added to both under one id; false, changing nothing, when it is
	/// not. The plan's choices stay. A setting is a value (a bool, a number, a choice) copied as it
	/// is; one held by reference is left alone.
	public bool CopySettingsFrom(ImportOptions other)
	{
		if (other === this)
			return true;
		if ((other == null) || (other.GetType() != GetType()))
			return false;
		CopyValues(other, this);
		for (let added in mAdded)
		{
			let from = other.Added(added.Id);
			if ((from != null) && (added.Settings != null) && (from.GetType() == added.Settings.GetType()))
				CopyValues(from, added.Settings);
		}
		mUnread.Set(other.mUnread);
		return true;
	}

	// Every setting of `from` that is a value into `to`, an object of the same type.
	private static void CopyValues(Object from, Object to)
	{
		let read = (uint8*)Internal.UnsafeCastToPtr(from);
		let write = (uint8*)Internal.UnsafeCastToPtr(to);
		let settings = scope List<ImportSetting>();
		AppendSettings(to, settings);
		for (let setting in settings)
		{
			let type = setting.Field.FieldType;
			if (!type.IsObject)
				Internal.MemCpy(write + setting.Field.MemberOffset, read + setting.Field.MemberOffset, type.Size);
		}
	}

	/// `text` lower cased without its spaces, appended.
	private static void Squeeze(StringView text, String outText)
	{
		for (let c in text.RawChars)
		{
			if (c != ' ')
				outText.Append(c.ToLower);
		}
	}

	public virtual void Serialize(ISerializer ar)
	{
	}

	/// Whether the resource is checked. An UNMENTIONED resource is enabled: a selection that
	/// does not name something has no opinion about it, which is not the same as excluding it.
	public bool SelectionEnabled(ImportResourceKind kind, StringView sourceName)
	{
		let entry = Selection.Find(kind, sourceName);
		return (entry == null) || entry.Enabled;
	}

	/// The part's own settings when the review set them (ImportPlanEntry.Settings), else null.
	public RefCounted SelectionSettings(ImportResourceKind kind, StringView sourceName)
	{
		let entry = Selection.Find(kind, sourceName);
		return (entry != null) ? entry.Settings : null;
	}

	/// The user's target name for the resource, falling back to the importer's base name.
	public StringView SelectionName(ImportResourceKind kind, StringView sourceName)
	{
		let entry = Selection.Find(kind, sourceName);
		return ((entry != null) && !entry.TargetName.IsEmpty) ? entry.TargetName : sourceName;
	}
}
