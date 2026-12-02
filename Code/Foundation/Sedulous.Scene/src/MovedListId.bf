namespace Sedulous.Scene;

/// A scene's moved list (Scene.AddMovedList); the invalid id names none.
struct MovedListId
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

	public static bool operator==(MovedListId a, MovedListId b) => a.Value == b.Value;
}
