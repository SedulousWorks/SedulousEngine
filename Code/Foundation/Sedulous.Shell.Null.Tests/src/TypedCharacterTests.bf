using System;
using Sedulous.Shell;

namespace Sedulous.Shell.Null.Tests;

/// Which key presses type a character, from the DOM's `key` for them: what a browser shell sends a
/// text field as text input. A character types; a key's name, a control character and a shortcut
/// do not; Ctrl with Alt is AltGr and types.
class TypedCharacterTests
{
	[Test]
	public static void AKeysOneCharacterIsTypedItsNameAndAShortcutAreNot()
	{
		Test.Assert(InputEvent.TypedCharacterLength("a", .None) == 1);
		Test.Assert(InputEvent.TypedCharacterLength("A", .Shift) == 1);
		Test.Assert(InputEvent.TypedCharacterLength("\u{00e9}", .None) == 2);
		Test.Assert(InputEvent.TypedCharacterLength("\u{20ac}", .None) == 3);
		Test.Assert(InputEvent.TypedCharacterLength("\u{1F600}", .None) == 4);
		Test.Assert(InputEvent.TypedCharacterLength("@", .Ctrl | .Alt) == 1, "AltGr");
		Test.Assert(InputEvent.TypedCharacterLength("@", .RightAlt | .LeftCtrl) == 1, "either side's");

		Test.Assert(InputEvent.TypedCharacterLength("Backspace", .None) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("Dead", .None) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("\t", .None) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("\u{007F}", .None) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("\u{0085}", .None) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("", .None) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("c", .Ctrl) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("c", .LeftCtrl) == 0);
		Test.Assert(InputEvent.TypedCharacterLength("v", .Gui) == 0);
		char8[1] malformed = .((char8)0xC3);
		Test.Assert(InputEvent.TypedCharacterLength(StringView(&malformed[0], 1), .None) == 0);
		char8[2] notContinued = .((char8)0xC3, 'a');
		Test.Assert(InputEvent.TypedCharacterLength(StringView(&notContinued[0], 2), .None) == 0);
		char8[1] continuation = .((char8)0x80);
		Test.Assert(InputEvent.TypedCharacterLength(StringView(&continuation[0], 1), .None) == 0);
	}
}
