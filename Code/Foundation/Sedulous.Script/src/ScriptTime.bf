using System;
using Sedulous.Core;

namespace Sedulous.Script;

/// The wall clock and dates, as globals beside Print: what a Load menu needs to show when each slot
/// was saved, which a save keeps in Unix seconds.
static
{
	/// The holder of FormatDate's text: valid until the next call, which is as long as a script's
	/// VM needs it (it copies).
	private static String sFormatted = new .() ~ delete _;

	/// The wall clock: seconds since 1970-01-01 UTC.
	[Scriptable]
	public static double UnixNow() => (double)GetUnixTime();

	/// `pattern` with YYYY, MM, DD, hh, mm and ss filled from the local date and time of `seconds`
	/// (Unix seconds): `FormatDate(SlotTime, "YYYY-MM-DD hh:mm")`. Any other text is kept as it is.
	[Scriptable]
	public static StringView FormatDate(double seconds, StringView pattern)
	{
		let unix = (int64)seconds;
		let local = CivilTimeOf(unix + GetLocalTimeOffset(unix));
		(StringView name, int value, int digits)[6] tokens = .(("YYYY", local.Year, 4), ("MM", (int)local.Month, 2),
			("DD", (int)local.Day, 2), ("hh", (int)local.Hour, 2), ("mm", (int)local.Minute, 2), ("ss", (int)local.Second, 2));
		sFormatted.Clear();
		var i = 0;
		while (i < pattern.Length)
		{
			var replaced = false;
			for (let token in tokens)
			{
				if (pattern.Substring(i).StartsWith(token.name))
				{
					let number = scope String()..AppendF("{}", token.value);
					for (var pad = number.Length; pad < token.digits; pad++)
						sFormatted.Append('0');
					sFormatted.Append(number);
					i += token.name.Length;
					replaced = true;
					break;
				}
			}
			if (!replaced)
			{
				sFormatted.Append(pattern[i]);
				i++;
			}
		}
		return sFormatted;
	}
}
