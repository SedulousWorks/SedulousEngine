using System;
using Sedulous.Core.Serialization;

namespace Sedulous.Pipeline.Cook;

/// One source file's content hash, and the stat that says the hash is still good.
///
/// The memo is what keeps a plan cheap: hashing every source file of a large project on every
/// plan would cost more than the cook. A file whose size and time have not moved keeps its
/// hash unread.
[Serializable]
class CookFileMemo
{
	/// Relative to the sources mount.
	public String Path = new .() ~ delete _;
	public int64 Size = 0;
	public int64 ModifiedTicks = 0;
	public uint64 ContentHash = 0;
	/// When the hash was taken, in UTC ticks floored to the second. A file modified in that second
	/// or after may have changed after the hash with the same size and a time the stat rounds the
	/// same, so its memo is not trusted.
	public int64 HashedAt = 0;

	/// Becomes a copy of `other`.
	public void CopyFrom(CookFileMemo other)
	{
		Path.Set(other.Path);
		Size = other.Size;
		ModifiedTicks = other.ModifiedTicks;
		ContentHash = other.ContentHash;
		HashedAt = other.HashedAt;
	}

	/// Now, as HashedAt holds it: UTC ticks floored to the second.
	public static int64 SecondNow()
	{
		let now = DateTime.UtcNow.Ticks;
		return now - (now % TimeSpan.TicksPerSecond);
	}

	/// Whether this memo still answers for a file of `size` last written at `modifiedTicks`: the
	/// same size and time are proof only for a file last written before the second its hash was
	/// taken (one written in that second could have changed after the hash and kept both, on a
	/// file system whose times are in whole seconds).
	public bool Holds(int64 size, int64 modifiedTicks)
		=> (Size == size) && (ModifiedTicks == modifiedTicks) && (ModifiedTicks < HashedAt);
}
