using System;
using System.Collections;
using System.Reflection;
using Sedulous.Core;
using Sedulous.Settings;
using Sedulous.Runtime;

namespace Sedulous.Engine.Project;

/// What a setting field holds, which decides how it is shown, read and checked.
enum SettingKind
{
	Text,
	/// A list of texts, set whole.
	TextList,
	/// An asset's guid; nil is unset.
	Asset,
	/// Assets' guids in order, set whole.
	AssetList,
	/// A uint32 within its Range.
	Count,
	Flag,
	/// An enum, by its cases' names.
	Choice,
	/// A float, within its Range when it has one.
	Number,
	/// A Float4 marked AsColor: red, green, blue and alpha, each 0 to 1.
	Color
}

/// The setting fields of a type, read from its reflection.
static class SettingFields
{
	/// The category of a setting that names none.
	public const String cDefaultCategory = "General";

	/// The fields of `type` that carry a Setting and are of a kind a settings editor handles,
	/// in declaration order.
	public static void Of(Type type, List<FieldInfo> outFields)
	{
		for (let field in type.GetFields())
		{
			if (!field.IsEnumCase && (Setting(field) != null) && KindOf(field, ?))
				outFields.Add(field);
		}
	}

	/// The field's Setting, or null.
	public static SettingAttribute? Setting(FieldInfo field)
	{
		if (field.GetCustomAttribute<SettingAttribute>() case .Ok(let setting))
			return setting;
		return null;
	}

	/// The short label the project's page sums the project up with this setting by; null when the
	/// page leaves it out.
	public static String Summary(FieldInfo field)
	{
		if (field.GetCustomAttribute<SettingSummaryAttribute>() case .Ok(let summary))
			return summary.Label;
		return null;
	}

	/// The group a setting shows in: its Category, or General when it names none.
	public static StringView Category(FieldInfo field)
	{
		let setting = Setting(field);
		return (setting.HasValue && (setting.Value.Category != null)) ? setting.Value.Category : cDefaultCategory;
	}

	/// What the field holds; false for a type no settings editor handles.
	public static bool KindOf(FieldInfo field, out SettingKind kind)
	{
		kind = .Text;
		let type = field.FieldType;
		let setting = Setting(field);
		let isAsset = setting.HasValue && (setting.Value.AssetType != null);
		if (type == typeof(String))
			kind = .Text;
		else if (type == typeof(List<String>))
			kind = .TextList;
		else if ((type == typeof(Guid)) && isAsset)
			kind = .Asset;
		else if ((type == typeof(List<Guid>)) && isAsset)
			kind = .AssetList;
		else if (type == typeof(uint32))
			kind = .Count;
		else if (type == typeof(bool))
			kind = .Flag;
		else if (type.IsEnum && (type.Size <= 8))
			kind = .Choice;
		else if (type == typeof(float))
			kind = .Number;
		else if ((type == typeof(Float4)) && (field.GetCustomAttribute<AsColorAttribute>() case .Ok))
			kind = .Color;
		else
			return false;
		return true;
	}

	/// The key a tool names the field by: its name with the first letter lowered
	/// ("DefaultSceneId" is "defaultSceneId").
	public static void Key(FieldInfo field, String outKey)
	{
		let start = outKey.Length;
		outKey.Append(field.Name);
		if (outKey.Length > start)
			outKey[start] = outKey[start].ToLower;
	}

	/// The field's storage in `record`.
	public static void* Address(Object record, FieldInfo field) =>
		(uint8*)Internal.UnsafeCastToPtr(record) + field.MemberOffset;

	/// A count's bounds: its Range, else every uint32.
	public static void CountRange(FieldInfo field, out uint32 least, out uint32 most)
	{
		least = 0;
		most = uint32.MaxValue;
		if (field.GetCustomAttribute<RangeAttribute>() case .Ok(let range))
		{
			least = (uint32)Math.Max(range.Min, 0.0f);
			most = (uint32)range.Max;
		}
	}

	/// A number's bounds: its Range; false when it has none.
	public static bool NumberRange(FieldInfo field, out float least, out float most)
	{
		least = 0.0f;
		most = 0.0f;
		if (field.GetCustomAttribute<RangeAttribute>() case .Ok(let range))
		{
			least = range.Min;
			most = range.Max;
			return true;
		}
		return false;
	}

	/// A choice field's value.
	public static int64 ReadChoice(Object record, FieldInfo field)
	{
		let address = Address(record, field);
		switch (field.FieldType.Size)
		{
		case 1: return *(int8*)address;
		case 2: return *(int16*)address;
		case 4: return *(int32*)address;
		default: return *(int64*)address;
		}
	}

	public static void WriteChoice(Object record, FieldInfo field, int64 value)
	{
		let address = Address(record, field);
		switch (field.FieldType.Size)
		{
		case 1: *(int8*)address = (int8)value;
		case 2: *(int16*)address = (int16)value;
		case 4: *(int32*)address = (int32)value;
		default: *(int64*)address = value;
		}
	}

	/// Every asset `record`'s settings name, with the setting's key: an asset setting's guid
	/// (nil when unset) and each of an asset list's.
	public static void ForEachAsset(Object record, delegate void(StringView key, Guid id) visit)
	{
		let fields = scope List<FieldInfo>();
		Of(record.GetType(), fields);
		let key = scope String();
		for (let field in fields)
		{
			KindOf(field, let kind);
			Key(field, key..Clear());
			if (kind == .Asset)
				visit(key, *(Guid*)Address(record, field));
			else if (kind == .AssetList)
			{
				for (let id in *(List<Guid>*)Address(record, field))
					visit(key, id);
			}
		}
	}

	/// Every behavior `record`'s settings name: a text setting with the SettingBehavior attribute
	/// holds the behavior's key, and the text setting that attribute names its language (empty when
	/// the settings have no such setting), each with the setting's key. Unset ones are skipped.
	public static void ForEachBehavior(Object record, delegate void(StringView key, StringView language, StringView behaviorKey) visit)
	{
		let fields = scope List<FieldInfo>();
		Of(record.GetType(), fields);
		let key = scope String();
		for (let field in fields)
		{
			KindOf(field, let kind);
			if (kind != .Text)
				continue;
			SettingBehaviorAttribute behavior;
			if (!(field.GetCustomAttribute<SettingBehaviorAttribute>() case .Ok(out behavior)))
				continue;
			let named = *(String*)Address(record, field);
			if (named.IsEmpty)
				continue;
			StringView language = default;
			for (let other in fields)
			{
				KindOf(other, let otherKind);
				if ((otherKind == .Text) && (Key(other, .. scope .()) == behavior.LanguageSetting))
					language = *(String*)Address(record, other);
			}
			Key(field, key..Clear());
			visit(key, language, named);
		}
	}

	/// Every asset the settings of the plugins `host` loaded name, each with its plugin's id and
	/// the setting's key; unset (nil) ones are skipped. A plugin that is not loaded is skipped: its
	/// settings are bytes no type here reads. Export roots, asset_uses and project_health walk this
	/// beside the project's own, so an asset a plugin's setting names reaches all three.
	public static void ForEachPluginAsset(PluginHost host, delegate void(StringView pluginId, StringView key, Guid id) visit)
	{
		if (host == null)
			return;
		for (let id in host.Loaded)
		{
			let settings = host.Settings(id);
			if (settings == null)
				continue;
			ForEachAsset(settings, scope [&] (key, named) =>
				{
					if (named.IsSet)
						visit(id, key, named);
				});
		}
	}

	/// A choice field's case names, comma separated: what a refusal lists.
	public static void ChoiceNames(Type type, String outNames)
	{
		for (let name in Enum.GetNames(type))
		{
			if (!outNames.IsEmpty)
				outNames.Append(", ");
			outNames.Append(name);
		}
	}
}
