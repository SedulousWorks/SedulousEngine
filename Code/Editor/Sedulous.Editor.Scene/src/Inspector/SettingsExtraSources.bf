using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization; // a block's values, as the scene serializes them
using Sedulous.Scene;
using Sedulous.Script.Resource;
using Sedulous.Engine.Behavior;
using Sedulous.GUI;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.Scene;

// Rows of a scene settings block that reflection does not show, a source under its block's
// section while the scene is selected, registered by the block's type as inspector extras: the
// scene behavior block's level properties, its Level class's properties by their kinds, as a
// behaviour's are (BehaviorPropertyRows), each an override on the block while it differs. Every
// edit is the edit context's MutateSceneSettings: one undo step.

class LevelScriptSource : IPropertySource
{
	private SceneEditContext mEdit;
	// Null in a host with no editor context: the Level class is then only what is bound.
	private EditorContext mContext;
	private uint64 mSignature = 0;

	/// The scene script block's values at the last look.
	private ShownState mShown = new .() ~ delete _;

	/// `edit` and `context` are borrowed and outlive it.
	public this(SceneEditContext edit, EditorContext context)
	{
		mEdit = edit;
		mContext = context;
		mSignature = Signature();
	}

	/// Tells the grid when the level's class or values changed outside it (an undo, a cook): its
	/// rows when the class did, its values when only a value did.
	public void Refresh()
	{
		// Called every frame while the scene is selected: the grid hears of it only when a value moved.
		let moved = mShown.Take(scope (ar) =>
			{
				if (let system = mEdit.FindSystemBySettingsType(typeof(SceneBehaviorSettings)))
					system.SerializeSettings(ar);
			});
		let signature = Signature();
		if (signature != mSignature)
		{
			mSignature = signature;
			NotifyPropertiesChanged();
		}
		else if (moved)
			NotifyValuesChanged();
	}

	// === IPropertySource ===

	public override int ObjectCount => 1;

	public override void GetProperties(StringView parent, List<PropertyInfo> outInfos)
	{
		let type = Class();
		if (type == null)
			return;
		if (parent.IsEmpty)
		{
			BehaviorPropertyRows.Describe(type, outInfos);
			return;
		}
		BehaviorPropertyRows.ParseRow(parent, let row, let part);
		let property = BehaviorPropertyRows.Find(type, row);
		if ((property != null) && (part < 0))
			BehaviorPropertyRows.Parts(property, outInfos);
	}

	public override Sedulous.GUI.Variant GetValue(StringView path, int object)
	{
		let type = Class();
		let settings = Settings();
		if ((type == null) || (settings == null))
			return .();
		BehaviorPropertyRows.ParseRow(path, let row, let part);
		let property = BehaviorPropertyRows.Find(type, row);
		if (property == null)
			return .();
		let over = settings.FindOverride(property.Hash);
		return BehaviorPropertyRows.ToGrid((over != null) ? over.Value : property.Default, property.Type, part);
	}

	public override void BeginEdit(StringView path) {}
	public override void PreviewEdit(StringView path, PropertyWrite write) {}
	public override void CancelEdit(StringView path) {}

	public override void CommitEdit(StringView path, PropertyWrite write)
	{
		let type = Class();
		if (type == null)
			return;
		BehaviorPropertyRows.ParseRow(path, let row, let part);
		let property = BehaviorPropertyRows.Find(type, row);
		if (property == null)
			return;
		let hash = property.Hash;
		let kind = property.Type;
		let fallback = property.Default;
		let value = write.Value;
		Mutate(scope (settings) =>
			{
				let over = settings.FindOverride(hash);
				settings.SetOverride(hash, BehaviorPropertyRows.FromGrid((over != null) ? over.Value : fallback, kind, part, value));
			});
	}

	public override bool EditList(StringView path, ListEdit edit) => false;

	public override Sedulous.GUI.Variant GetDefault(StringView path, int object)
	{
		let type = Class();
		if (type == null)
			return .();
		BehaviorPropertyRows.ParseRow(path, let row, let part);
		let property = BehaviorPropertyRows.Find(type, row);
		return (property != null) ? BehaviorPropertyRows.ToGrid(property.Default, property.Type, part) : .();
	}

	public override bool Revert(StringView path)
	{
		let type = Class();
		if (type == null)
			return false;
		BehaviorPropertyRows.ParseRow(path, let row, let part);
		let property = BehaviorPropertyRows.Find(type, row);
		if (property == null)
			return false;
		let hash = property.Hash;
		Mutate(scope (settings) => { settings.RemoveOverride(hash); });
		return true;
	}

	public override void GetRevertText(StringView path, String outText) => outText.Append("Revert to the script's default");
	public override void CopyValue(StringView path, String outText) {}

	public override bool PasteValue(StringView path, StringView text, String reason)
	{
		reason.Set("A level property does not paste");
		return false;
	}

	// === The level ===

	private SceneBehaviorSettings Settings()
	{
		let system = mEdit.FindSystemBySettingsType(typeof(SceneBehaviorSettings));
		let values = (system != null) ? system.SettingsInstance : null;
		return (values != null) ? (SceneBehaviorSettings)Internal.UnsafeCastToObject(values) : null;
	}

	// The Level class bound, through the editor's resources while the reference has not resolved.
	private BehaviorClass Class()
	{
		let settings = Settings();
		if (settings == null)
			return null;
		if (settings.BehaviorClass.Get != null)
			return settings.BehaviorClass.Get;
		if (settings.BehaviorClass.Id.IsNil || (mContext == null) || (mContext.Resources == null))
			return null;
		return mContext.Resources.Bind<BehaviorClass>(settings.BehaviorClass.Id).Get;
	}

	private uint64 Signature()
	{
		let settings = Settings();
		var hash = Mix(14695981039346656037UL, (settings != null) ? (uint64)settings.BehaviorClass.Id.GetHashCode() : 0);
		return Mix(hash, (Class() != null) ? 1 : 0);
	}

	private static uint64 Mix(uint64 hash, uint64 value) => (hash ^ value) &* 1099511628211UL;

	private void Mutate(delegate void(SceneBehaviorSettings settings) mutate)
	{
		mEdit.MutateSceneSettings(typeof(SceneBehaviorSettings), scope [&] (system) =>
			{
				let values = system.SettingsInstance;
				if (values != null)
					mutate((SceneBehaviorSettings)Internal.UnsafeCastToObject(values));
			});
		Refresh();
	}
}
