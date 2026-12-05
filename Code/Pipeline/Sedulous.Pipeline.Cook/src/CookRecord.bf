using System;
using System.Collections;
using Sedulous.Core.Serialization;

namespace Sedulous.Pipeline.Cook;

/// One source asset's last cook.
[Serializable]
class CookRecord
{
	public Guid Source = .Empty;
	public uint64 RecipeHash = 0;

	/// A FAILED record never satisfies a clean check, so a broken asset is retried on every
	/// cook rather than being remembered as done.
	public bool Failed = false;
	/// Not built, through no fault of its own: its builder said what it needs is not here (a
	/// script whose language's plugin is not loaded). Clean while its recipe holds, which carries
	/// what the builder waits for (IAssetBuilder.Build), so it builds once that is here; not a
	/// failure.
	public bool Skipped = false;

	public List<CookFileMemo> Files = new .() ~ DeleteContainerAndItems!(_);
	public List<Guid> Reads = new .() ~ delete _;
	public List<Guid> References = new .() ~ delete _;
	/// What planning last learnt from the asset's envelope.
	public CookScanMemo Scan = new .() ~ delete _;
}
