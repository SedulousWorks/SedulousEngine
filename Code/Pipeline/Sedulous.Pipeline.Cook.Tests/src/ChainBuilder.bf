using System;
using Sedulous.Core;
using Sedulous.Pipeline.Core;

namespace Sedulous.Pipeline.Cook.Tests;

/// Declares whichever dependencies its asset names and cooks a constant, since the VALUE is
/// not what a dependency case is about.
class ChainBuilder : IAssetBuilder
{
	public Type AssetType => typeof(ChainAsset);
	public Type ProductType => typeof(CookWidgetProduct);

	/// What ScanReadsOnlyTheAsset answers; the fixture sets it false.
	public static bool ReadsOnlyTheAsset = false;
	/// How many times ScanDependencies ran.
	public static int Scans = 0;

	public bool ScanReadsOnlyTheAsset => ReadsOnlyTheAsset;

	/// What BuildsCode answers: cooks only from code records. The fixture sets it false.
	public static bool CodeOnly = false;

	public bool BuildsCode => CodeOnly;

	public void ScanDependencies(Asset asset, AssetBuildContext context, AssetDependencies outDeps)
	{
		Scans++;
		let chain = (ChainAsset)asset;
		if (chain.ReadDep != Guid.Empty)
			outDeps.Reads.Add(chain.ReadDep);
		if (chain.RefDep != Guid.Empty)
			outDeps.References.Add(chain.RefDep);
		if (chain.Streamed)
			outDeps.AddSourceStream("payload");
	}

	public Result<void, ErrorCode> Build(Asset asset, AssetBuildContext context)
	{
		let product = scope CookWidgetProduct();
		product.CookedValue = 42;
		return context.Output.WriteObject(product);
	}
}
