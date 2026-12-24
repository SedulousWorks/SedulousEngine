using System;
using System.Collections;
using Sedulous.Core;

namespace Sedulous.Pipeline.Core;

/// Cooks one source asset type into a runtime resource.
///
/// Tooling only. The player links no builder; it loads what one produced.
interface IAssetBuilder
{
	/// The source asset type this builder handles.
	Type AssetType { get; }

	/// The cooked resource type it writes. The driver stamps output instances with it.
	Type ProductType { get; }

	/// The cook logic's version. BUMP IT whenever Build's output changes for inputs that did
	/// not, because it is folded into the recipe hash and is what re-cooks exactly this
	/// builder's products. Forgetting the bump is the known failure mode, and rebuilding
	/// everything is the only hammer left once it happens.
	int32 Version => 1;

	/// A hash of what a build compiles against beyond its sources and the instances it reads (a
	/// script cook: the script surface its products were checked against), folded into the recipe
	/// so a change recooks. Nought, the default, folds nothing.
	uint64 EnvironmentHash => 0;

	/// Whether this builder's product varies per export target. Invariant by default.
	BuildVariance Variance => .PlatformInvariant;

	/// Whether ScanDependencies reads nothing but the asset it is given: no other instance, no
	/// folder listing, no file. The cook then keeps a scan with the asset's envelope and takes it
	/// again while the envelope is unchanged, without reading the asset; a project's every recook
	/// otherwise reads every asset in it. False, the default, scans every time: a builder whose
	/// scan looks anything up says nothing here.
	bool ScanReadsOnlyTheAsset => false;

	/// Whether what it builds is code: the cook builds it from the project's code records alone
	/// (CookDriver.SetCode), each named by its key, and a content record of its asset type (a
	/// project made when code was assets) cooks nothing.
	bool BuildsCode => false;

	/// What in `asset` is likely a mistake though it cooks (a sound cue with no clip), one line
	/// each, appended to `outWarnings` as strings the caller owns, for project_health to report.
	/// Never fails a cook. None by default.
	void Warnings(Asset asset, List<String> outWarnings)
	{
	}

	/// Declares what this build consumes beyond the asset's own file name. Nothing by default.
	void ScanDependencies(Asset asset, AssetBuildContext context, AssetDependencies outDeps)
	{
	}

	/// Cooks the asset into the context's output instance. ErrorCode.Unavailable says what it needs
	/// is not here, no fault of the asset (a script whose language's plugin is not loaded): the
	/// cook skips it. The asset is not cooked again until its recipe changes, so a builder
	/// answering Unavailable folds what it waits for into Version or EnvironmentHash.
	Result<void, ErrorCode> Build(Asset asset, AssetBuildContext context);
}
