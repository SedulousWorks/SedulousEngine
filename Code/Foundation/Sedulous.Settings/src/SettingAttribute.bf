using System;

namespace Sedulous.Settings;

/// A field a settings editor offers: its label and, for an asset setting (a guid or a list of
/// them), the asset type it takes and what unset means. The Project Settings dialog builds its
/// rows from these and the MCP tools their arguments, so a field added with one is offered by
/// both rather than by whichever hand list remembered it. A count's or a number's bounds are its
/// `Range`; a colour is a Float4 marked `AsColor`; a
/// choice's enum reflects its cases (`[Reflect(.StaticFields)]`), the names it is offered by.
/// The category names the group it shows in (the dialog's tab); none is General.
[AttributeUsage(.Field, .ReflectAttribute, ReflectUser = .Type | .NonStaticFields)]
struct SettingAttribute : Attribute
{
	public String Label;
	/// The asset type a guid takes ("SceneDocument"), as the asset picker filters by; null for
	/// a setting that is not an asset.
	public String AssetType;
	/// What an unset asset setting means: "(none)", "(built-in)".
	public String EmptyText;
	/// The group it shows in ("Display"); null is the default category (General).
	public String Category;

	public this(String label)
	{
		Label = label;
		AssetType = null;
		EmptyText = null;
		Category = null;
	}

	public this(String label, String category)
	{
		Label = label;
		AssetType = null;
		EmptyText = null;
		Category = category;
	}

	public this(String label, String assetType, String emptyText, String category = null)
	{
		Label = label;
		AssetType = assetType;
		EmptyText = emptyText;
		Category = category;
	}
}

/// A setting the project's page sums the project up with: the short label it shows there ("Input
/// map" for the default input map). Which settings the page shows is the settings' own to say, as
/// their label and category are for the settings dialog.
[AttributeUsage(.Field, .ReflectAttribute, ReflectUser = .Type | .NonStaticFields)]
struct SettingSummaryAttribute : Attribute
{
	public String Label;

	public this(String label)
	{
		Label = label;
	}
}

/// A text setting naming a behavior by its key: the kind it takes, by its base type
/// ("RunBehavior"), and the String setting beside it that holds the behavior's language, by its
/// wire key ("runBehaviorLanguage"). The dialog picks both as one.
[AttributeUsage(.Field, .ReflectAttribute, ReflectUser = .Type | .NonStaticFields)]
struct SettingBehaviorAttribute : Attribute
{
	public String Kind;
	public String LanguageSetting;

	public this(String kind, String languageSetting)
	{
		Kind = kind;
		LanguageSetting = languageSetting;
	}
}
