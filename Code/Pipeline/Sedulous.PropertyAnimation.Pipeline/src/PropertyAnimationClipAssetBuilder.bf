using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.PropertyAnimation.Resource;

namespace Sedulous.PropertyAnimation.Pipeline;

/// Cooks the authored clip into its product, written verbatim: the runtime factory is what
/// rebuilds the evaluate ready clip from it.
class PropertyAnimationClipAssetBuilder : IAssetBuilder
{
	public Type AssetType => typeof(PropertyAnimationClipAsset);
	public Type ProductType => typeof(PropertyAnimationClipSource);
	/// Its scan reads only the asset, so the cook keeps it while the asset is unchanged.
	public bool ScanReadsOnlyTheAsset => true;

	/// Two, since the dead loop field went: looping is the animator component's business.
	/// Three, since each key keeps its tangent mode (KeyTangentMode). Four, since a track's target
	/// has a source (TrackSource and TrackTarget).
	public int32 Version => 4;

	public Result<void, ErrorCode> Build(Asset asset, AssetBuildContext context)
	{
		if (context.Output == null)
			return .Err(.InvalidArgument);

		let clip = (PropertyAnimationClipAsset)asset;
		return context.Output.WriteObject(clip.Source);
	}
}
