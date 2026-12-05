using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.Sequence.Resource;

namespace Sedulous.Sequence.Pipeline;

/// The authored sequence.
///
/// The source IS the cooked form, edited in place by the editor, so the builder writes it through
/// unchanged: the asset carries nothing only the editor needs yet.
///
/// Describes ITSELF rather than carrying [Serializable], for its legacy reader: version 0, stored
/// before a property track's target had a source, keeps each target under `component` as a
/// component's name, which a keyed backend (the source assets' text) can tell by the missing
/// envelope.
[DisplayName("Sequence")]
class SequenceAsset : Asset, ISerializable
{
	public static readonly uint64 TypeId = TypeIdOf("Sedulous.Sequence.Pipeline.SequenceAsset");
	/// One (2026-11-30): a property track's target has a source (`source`, `target`).
	public const uint32 DataVersion = 1;

	public SequenceSource Source = new .() ~ delete _;

	public void Serialize(ISerializer ar)
	{
		ar.BeginObject();
		BeginVersionedPayload(ar, TypeId, DataVersion, 0, true);
		if (ar.IsPayloadOk)
		{
			ar.Key("fileName");
			FileName.Serialize(ar);
			ar.Key("source");
			Source.Sequence.Serialize(ar, (ar.Mode == .Read) && (ar.Version < 1));
		}
		EndVersionedPayload(ar);
		ar.EndObject();
	}
}

/// Cooks the authored sequence into its product, written verbatim: the runtime factory reads it
/// back into the sequence every play shares.
class SequenceAssetBuilder : IAssetBuilder
{
	public Type AssetType => typeof(SequenceAsset);
	public Type ProductType => typeof(SequenceSource);
	/// Its scan reads only the asset, so the cook keeps it while the asset is unchanged.
	public bool ScanReadsOnlyTheAsset => true;
	/// Two, since a property track's target has a source.
	public int32 Version => 2;

	public Result<void, ErrorCode> Build(Asset asset, AssetBuildContext context)
	{
		if (context.Output == null)
			return .Err(.InvalidArgument);
		let authored = (SequenceAsset)asset;
		return context.Output.WriteObject(authored.Source);
	}
}

/// The sequence domain's New Asset creator: an empty sequence, in the picked group or the root.
static class SequenceCreators
{
	public static void Register(AssetCreatorRegistry registry)
	{
		registry.Register(new AssetCreator("Sequence", "Animation", typeof(SequenceAsset), new (context) =>
			CreateSequence(context.Target, context.Name)));
	}

	/// An empty sequence in `target`, named `requestedName` made unique ("Sequence" when empty).
	public static Instance CreateSequence(Group target, StringView requestedName)
	{
		if (target == null)
			return null;
		return AssetCreator.CreateWritten(target, requestedName.IsEmpty ? "Sequence" : requestedName,
			typeof(SequenceAsset), scope SequenceAsset());
	}
}

/// Registration for the sequence authoring types.
///
/// Without it an instance writes its asset fine and reads it back as null, which looks like a
/// missing file rather than a missing call.
static class SequencePipeline
{
	/// Hand written rather than generated: the asset describes ITSELF (its legacy reader), so a
	/// field walk would never see it.
	public static void RegisterAll(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(SequenceAsset.TypeId, () => new SequenceAsset());
	}
}
