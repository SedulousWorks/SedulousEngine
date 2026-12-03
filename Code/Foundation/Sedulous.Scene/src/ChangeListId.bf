namespace Sedulous.Scene;

/// A scene's registered change list (Scene.AddMovedList, Scene.AddActivityList); the invalid id
/// names none.
struct ChangeListId
{
	public const uint32 cInvalid = uint32.MaxValue;
	public uint32 Value = cInvalid;

	public this()
	{
	}

	public this(uint32 value)
	{
		Value = value;
	}

	public bool IsValid => Value != cInvalid;

	public static bool operator==(ChangeListId a, ChangeListId b) => a.Value == b.Value;
}
