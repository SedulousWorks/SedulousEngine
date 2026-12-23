using System;

namespace Sedulous.Shell;

/// One input state change, tagged with the window it came from.
///
/// The event stream is the SOURCE OF TRUTH: the polled device snapshots are a fold over a
/// frame's events. That is what keeps polling and event handling from disagreeing, which
/// they do the moment each is maintained separately.
///
/// One struct for every kind rather than a variant per kind, because a backend queues
/// these by the thousand and the fields are read by whoever knows the kind.
struct InputEvent
{
	public InputEventKind Kind;
	/// The source window, or 0 for unknown or global.
	public uint32 Window;

	public KeyCode Key;
	/// A key's, or for a mouse event those held (a Shift+click, a Ctrl+wheel).
	public KeyModifiers Modifiers;
	public MouseButton Button;
	public GamepadButton PadButton;
	public GamepadAxis PadAxis;
	/// The gamepad's device index.
	public int32 Gamepad;

	/// Window space position for a move or a touch, or the wheel delta.
	public float X;
	public float Y;
	/// Relative movement, for a move.
	public float DX;
	public float DY;
	/// An axis value, or a touch pressure.
	public float Value;
	public uint64 TouchId;
	/// UTF-8, null terminated and in whole characters, for TextInput and TextEditing.
	public char8[64] Text;
	/// TextEditing: the caret within the composition, in characters.
	public int32 EditCursor;
	/// TextEditing: the characters selected from the caret, nought for none.
	public int32 EditLength;

	/// The length in bytes of the one character a key typed, given the DOM's `key` for it (a
	/// browser shell's text input), or nought when it types none: a key's name ("Backspace",
	/// "Dead"), a control character, malformed UTF-8, or a chord (Ctrl or the command key held, a
	/// shortcut). Ctrl with Alt is AltGr on Windows, which types ('@' on a German keyboard).
	public static int TypedCharacterLength(StringView key, KeyModifiers modifiers)
	{
		let ctrl = modifiers.HasAny(.Ctrl);
		let alt = modifiers.HasAny(.Alt);
		let gui = modifiers.HasAny(.Gui);
		if (key.IsEmpty || gui || (ctrl && !alt))
			return 0;
		let lead = (uint8)key[0];
		int length;
		uint32 codepoint;
		if (lead < 0x80)
		{
			length = 1;
			codepoint = lead;
		}
		else if ((lead & 0xE0) == 0xC0)
		{
			length = 2;
			codepoint = lead & 0x1F;
		}
		else if ((lead & 0xF0) == 0xE0)
		{
			length = 3;
			codepoint = lead & 0x0F;
		}
		else if ((lead & 0xF8) == 0xF0)
		{
			length = 4;
			codepoint = lead & 0x07;
		}
		else
			return 0; // a continuation byte, or no lead at all
		if (length != key.Length)
			return 0; // more than one character (a key's name), or a character cut short
		for (int i = 1; i < length; i++)
		{
			let next = (uint8)key[i];
			if ((next & 0xC0) != 0x80)
				return 0;
			codepoint = (codepoint << 6) | (uint32)(next & 0x3F);
		}
		let control = (codepoint < 0x20) || ((codepoint >= 0x7F) && (codepoint <= 0x9F));
		return control ? 0 : length;
	}

	/// Copies null terminated UTF-8 into an event's text, as much as fits in whole characters.
	public static void CopyEventText(ref char8[64] outText, char8* source)
	{
		int n = 0;
		if (source != null)
		{
			while (((n + 1) < outText.Count) && (source[n] != 0))
				n++;
			// Back off a character the buffer would cut in two.
			if (source[n] != 0)
			{
				while ((n > 0) && (((uint8)source[n] & 0xC0) == 0x80))
					n--;
			}
			for (int i < n)
				outText[i] = source[i];
		}
		outText[n] = 0;
	}
}
