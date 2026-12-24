using System;

namespace Sedulous.Script.Resource;

/// A behavior is named where it is used by its language and a key that says what it is: a
/// script's path within Code/ ("Scripts/Coin.as"), a native class's reflected name. Its cooked
/// class is stored under the id made from the two, so the resources, the content pak and hot
/// reload find it by that id, while the text says which behavior it is; a renamed file is another
/// behavior.
static class BehaviorKeys
{
	/// The space behavior class ids are made in.
	public static readonly Guid cBehaviorClassSpace = .(0xa3aa98c0, 0xf2fd, 0x48bd, 0xa6, 0x2b, 0x44, 0x60, 0x3e, 0xae, 0xf0, 0x91);
	/// The space project assembly ids are made in.
	public static readonly Guid cScriptAssemblySpace = .(0x041cd815, 0x6878, 0x4f8e, 0xaf, 0xa6, 0x4e, 0xee, 0x15, 0x08, 0xeb, 0x1a);

	/// The id the cooked class of the behavior `key` of `language` is stored under.
	public static Guid BehaviorClassId(StringView language, StringView key) => IdInSpace(cBehaviorClassSpace, language, key);

	/// The id a project assembly of `language` is stored under: one per project folder, `folder` its
	/// path within Code/ (empty for a project at the root of Code/).
	public static Guid ScriptAssemblyId(StringView language, StringView folder) => IdInSpace(cScriptAssemblySpace, language, folder);

	// A language id has no ':' (it is an identifier), so the first one parts it from the key.
	private static Guid IdInSpace(Guid space, StringView language, StringView key)
	{
		let name = scope String(language);
		name.Append(':');
		name.Append(key);
		return Guid.FromName(space, name);
	}
}

/// What a scene, a prefab, a scene's behavior or the run behavior stores to name a behavior: its
/// language and its key (BehaviorKeys). Empty names none.
class BehaviorClassKey
{
	public String Language = new .() ~ delete _;
	public String Key = new .() ~ delete _;

	public this()
	{
	}

	public this(StringView language, StringView key)
	{
		Language.Set(language);
		Key.Set(key);
	}

	public bool IsEmpty => Key.IsEmpty;

	/// The id its cooked class is stored under; empty when it names none.
	public Guid Id => IsEmpty ? Guid.Empty : BehaviorKeys.BehaviorClassId(Language, Key);

	public void Set(StringView language, StringView key)
	{
		Language.Set(language);
		Key.Set(key);
	}

	public void CopyFrom(BehaviorClassKey other) => Set(other.Language, other.Key);

	public void Clear()
	{
		Language.Clear();
		Key.Clear();
	}

	public static bool operator==(BehaviorClassKey lhs, BehaviorClassKey rhs)
	{
		if (((Object)lhs == null) || ((Object)rhs == null))
			return (Object)lhs == (Object)rhs;
		return (lhs.Language == rhs.Language) && (lhs.Key == rhs.Key);
	}

	public static bool operator!=(BehaviorClassKey lhs, BehaviorClassKey rhs) => !(lhs == rhs);
}

/// A behavior a scene or prefab names: its language and key, and the entity it is set on, by name
/// (empty: the scene's own behavior).
class BehaviorUse
{
	public BehaviorClassKey Key = new .() ~ delete _;
	public String Entity = new .() ~ delete _;

	public this()
	{
	}

	public this(BehaviorClassKey key, StringView entity)
	{
		Key.CopyFrom(key);
		Entity.Set(entity);
	}
}
