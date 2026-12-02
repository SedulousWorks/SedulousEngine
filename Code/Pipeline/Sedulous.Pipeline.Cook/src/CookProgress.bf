using System;

namespace Sedulous.Pipeline.Cook;

/// What one item's build came to.
enum CookItemOutcome : uint8
{
	Built,
	Failed,
	/// Its builder said what it needs is not here (ErrorCode.Unavailable).
	Skipped
}

/// Where a cook reports each finished item.
class CookProgress
{
	/// Called with how many are done, how many there are, the source's path, and what its build
	/// came to. BORROWED: the caller owns the delegate.
	public delegate void(int done, int total, StringView sourcePath, CookItemOutcome outcome) OnItem = null;
}
