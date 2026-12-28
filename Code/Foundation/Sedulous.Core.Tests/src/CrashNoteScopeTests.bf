using System;
using Sedulous.Core;
using internal Sedulous.Core;

namespace Sedulous.Core.Tests;

/// A crash note names what the thread is doing while its scope lives: nested scopes restore the
/// outer note, a long note is cut to fit, and none is left after the last scope.
class CrashNoteScopeTests
{
	[Test]
	public static void ACrashNoteNamesWhatTheThreadIsDoingNestedCutToFitAndGoneAfter()
	{
		Test.Assert(CrashNoteScope.Current == null);
		{
			scope CrashNoteScope("Orb", ".", "onUpdate", " on 'orb'");
			Test.Assert(StringView(CrashNoteScope.Current) == "Orb.onUpdate on 'orb'");
			{
				scope CrashNoteScope("Gate.onOpen");
				Test.Assert(StringView(CrashNoteScope.Current) == "Gate.onOpen");
			}
			Test.Assert(StringView(CrashNoteScope.Current) == "Orb.onUpdate on 'orb'");
		}
		Test.Assert(CrashNoteScope.Current == null);

		let longer = scope String();
		for (int i = 0; i < 40; i++)
			longer.Append("abcdefgh");
		{
			scope CrashNoteScope(longer);
			let current = StringView(CrashNoteScope.Current);
			Test.Assert(current.Length == CrashNoteScope.cCapacity); // cut to its buffer, still terminated
			Test.Assert(longer.StartsWith(current));
		}
		Test.Assert(CrashNoteScope.Current == null);
	}

	private static String sWritten = new .() ~ delete _;

	private static void Collect(char8* str, int32 len)
	{
		sWritten.Append(str, len);
	}

	/// The note reaches the crash report: what the crash info function writes on this thread names
	/// it, and nothing once the scope is gone.
	[Test]
	public static void ACrashReportOnThisThreadPrintsItsNote()
	{
		{
			scope CrashNoteScope("Orb", ".", "onUpdate");
			sWritten.Clear();
			CrashNoteScope.WriteNote(=> Collect, null);
			Test.Assert(sWritten.Contains("In: Orb.onUpdate\n"), sWritten);
		}
		sWritten.Clear();
		CrashNoteScope.WriteNote(=> Collect, null);
		Test.Assert(!sWritten.Contains("In: "), sWritten);
	}
}
