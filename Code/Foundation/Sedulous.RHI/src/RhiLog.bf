using System;

namespace Sedulous.RHI;

/// Where the device tables report a misuse they find (a stale handle used). Standard error by
/// default; a sink takes the lines instead, which is how a test reads them.
static class RhiLog
{
	public typealias Sink = delegate void(StringView line);

	private static Sink sSink;

	/// Routes lines to `sink`, which the caller owns and keeps alive while it is set; null goes
	/// back to standard error.
	public static void SetSink(Sink sink) => sSink = sink;

	public static void Error(StringView line)
	{
		let sink = sSink;
		if (sink != null)
			sink(line);
		else
			Console.Error.WriteLine(line);
	}
}
