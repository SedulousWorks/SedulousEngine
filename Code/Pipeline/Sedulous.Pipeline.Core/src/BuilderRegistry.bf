using System;
using System.Collections;

namespace Sedulous.Pipeline.Core;

/// Asset type to builder routing for the cook driver.
///
/// A module registers its builders here and the executable assembles the set, which is the same
/// shape the resource factories and the editor's page creators use.
class BuilderRegistry
{
	/// OWNED: registering hands the builder over.
	private List<IAssetBuilder> mBuilders = new .() ~ DeleteContainerAndItems!(_);
	/// Beside mBuilders: each one's key.
	private List<uint64> mKeys = new .() ~ delete _;
	private uint64 mNextKey = 1;
	/// The full names of the source types staged as they are (RegisterStaged).
	private List<String> mStaged = new .() ~ DeleteContainerAndItems!(_);

	/// Takes ownership of the builder; its key for Unregister (0, nothing added, for null).
	public uint64 Register(IAssetBuilder builder)
	{
		if (builder == null)
			return 0;
		mBuilders.Add(builder);
		mKeys.Add(mNextKey);
		return mNextKey++;
	}

	/// Removes (and deletes) the builder Register gave `key` for; false when there is none
	/// (removed already). A plugin's builders leave with it this way.
	public bool Unregister(uint64 key)
	{
		let index = mKeys.IndexOf(key);
		if (index < 0)
			return false;
		delete mBuilders[index];
		mBuilders.RemoveAt(index);
		mKeys.RemoveAt(index);
		return true;
	}

	public IAssetBuilder Find(Type assetType)
	{
		for (let builder in mBuilders)
		{
			if (builder.AssetType == assetType)
				return builder;
		}
		return null;
	}

	/// By type NAME, which is what a cooked envelope stores rather than a type pointer.
	public IAssetBuilder FindByTypeName(StringView typeName)
	{
		let name = scope String();
		for (let builder in mBuilders)
		{
			let type = builder.AssetType;
			if (type == null)
				continue;
			name.Clear();
			type.GetFullName(name);
			if (name == typeName)
				return builder;
		}
		return null;
	}

	public int Count => mBuilders.Count;

	/// Names a source type that ships as its source holds it rather than through a builder (a scene
	/// or prefab document, whose stream an export stages as it is): the cook counts its instances
	/// as staged, not as sources nothing can build.
	public void RegisterStaged(Type type)
	{
		if (type == null)
			return;
		let name = type.GetFullName(.. scope .());
		if (!IsStaged(name))
			mStaged.Add(new .(name));
	}

	/// Whether the source type named `typeName` is staged as it is (RegisterStaged).
	public bool IsStaged(StringView typeName)
	{
		for (let staged in mStaged)
		{
			if (staged == typeName)
				return true;
		}
		return false;
	}

	/// Every registered builder, in registration order. The registration tripwires audit the
	/// whole set through this, asking things like whether every product type is a registered
	/// serializable.
	public void ForEach(delegate void(IAssetBuilder) action)
	{
		for (let builder in mBuilders)
			action(builder);
	}
}
