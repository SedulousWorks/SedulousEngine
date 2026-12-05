using System;
using System.Collections;
using Sedulous.Core.Serialization;

namespace Sedulous.Pipeline.Cook;

/// What a builder's scan found in an asset, kept with the envelope it was read from (its size,
/// last write and hash): a later plan takes it again while the envelope is unchanged, without
/// reading the asset (IAssetBuilder.ScanReadsOnlyTheAsset). The envelope's hash and the declared
/// streams' hashes are kept for every asset, the scan only where its builder allows.
[Serializable]
class CookScanMemo
{
	/// Its path empty: nothing kept (a mount that cannot stat).
	public CookFileMemo Envelope = new .() ~ delete _;
	/// The scan below may be taken again.
	public bool Kept = false;
	/// The asset's own source file.
	public String FileName = new .() ~ delete _;
	/// AssetDependencies.Files.
	public List<String> Files = new .() ~ DeleteContainerAndItems!(_);
	/// AssetDependencies.SourceStreams.
	public List<String> Streams = new .() ~ DeleteContainerAndItems!(_);
	public List<Guid> Reads = new .() ~ delete _;
	public List<Guid> References = new .() ~ delete _;
	/// Each declared stream's sidecar, its Path the stream's name.
	public List<CookFileMemo> StreamMemos = new .() ~ DeleteContainerAndItems!(_);

	/// Becomes a copy of `other`, sharing nothing with it.
	public void CopyFrom(CookScanMemo other)
	{
		Envelope.CopyFrom(other.Envelope);
		Kept = other.Kept;
		FileName.Set(other.FileName);
		ClearAndDeleteItems!(Files);
		for (let file in other.Files)
			Files.Add(new String(file));
		ClearAndDeleteItems!(Streams);
		for (let stream in other.Streams)
			Streams.Add(new String(stream));
		Reads.Clear();
		Reads.AddRange(other.Reads);
		References.Clear();
		References.AddRange(other.References);
		ClearAndDeleteItems!(StreamMemos);
		for (let memo in other.StreamMemos)
			StreamMemos.Add(new CookFileMemo()..CopyFrom(memo));
	}
}
