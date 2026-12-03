using System;
using System.Threading;

namespace Sedulous.Core;

/// Names what this thread is doing while the scope lives, so a crash report prints it beside the
/// backtrace ("In: Orb.onUpdate on 'orb'"), and restores what was named before as it goes, so
/// scopes nest. The text is copied (cut to fit) into the scope itself, which the crash writer
/// reads as it is: made with `scope`, it allocates nothing on the heap.
///
/// The note is this thread's own pointer; the runtime prints it through a crash writer
/// (Runtime.AddCrashWriter), added the first time a scope is made, which reads it on the crashing
/// thread with no allocation.
class CrashNoteScope
{
	/// The longest note kept, its terminator not counted; a longer one is cut.
	public const int cCapacity = 159;

	[ThreadStatic]
	private static char8* sCurrent;
	private static int32 sWriterAdded = 0;

	private char8[cCapacity + 1] mText;
	private char8* mPrevious;

	/// The note is the parts in order, so a caller names a call with no allocation (a prefix it
	/// keeps, and the call's own name).
	public this(StringView first, StringView second = default, StringView third = default, StringView fourth = default)
	{
		AddWriterOnce();
		mPrevious = sCurrent;
		int length = 0;
		Append(first, ref length);
		Append(second, ref length);
		Append(third, ref length);
		Append(fourth, ref length);
		mText[length] = '\0';
		sCurrent = &mText[0];
	}

	public ~this()
	{
		sCurrent = mPrevious;
	}

	/// What a crash on this thread would print now; null for nothing.
	public static char8* Current => sCurrent;

	/// The crash writer, once for the process.
	private static void AddWriterOnce()
	{
		if (Interlocked.CompareExchange(ref sWriterAdded, 0, 1) == 0)
			Runtime.AddCrashWriter(=> WriteNote);
	}

	/// Runs on the crashing thread while its report is written: its note, if it has one. Allocates
	/// nothing, as a crash writer must.
	[CallingConvention(.Stdcall)]
	private static void WriteNote(Platform.BfpCrashWriteFunc write, void* userData)
	{
		let note = sCurrent;
		if ((note == null) || (note[0] == '\0'))
			return;
		write("In: ", 4);
		write(note, (int32)String.StrLen(note));
		write("\n", 1);
	}

	private void Append(StringView part, ref int length)
	{
		for (let c in part.RawChars)
		{
			if (length >= cCapacity)
				return;
			mText[length++] = c;
		}
	}
}
