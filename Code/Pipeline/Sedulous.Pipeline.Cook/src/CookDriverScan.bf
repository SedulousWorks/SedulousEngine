using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.VFS;

namespace Sedulous.Pipeline.Cook;

/// What planning knows of one asset: its scan, its envelope's hash and its declared streams'
/// hashes, from its record while its envelope is unchanged, else read. No object is kept, so a
/// plan's memory does not grow with the project: a dirty item reads its object again.
class PlannedScan
{
	/// False: the asset did not read (an unknown type, another version).
	public bool Readable = true;
	/// It read, as something that is not an asset.
	public bool NotAsset = false;
	public String FileName = new .() ~ delete _;
	public AssetDependencies Deps = new .() ~ delete _;
	public uint64 EnvelopeHash = 0;
	/// Deps.SourceStreams', in order.
	public List<uint64> StreamHashes = new .() ~ delete _;
	/// What to keep in the record.
	public CookScanMemo Memo = new .() ~ delete _;
}

extension CookDriver
{
	/// Every asset's scan for this plan, worked out once (ScanOf).
	private Dictionary<Guid, PlannedScan> mScans = new .() ~ DeleteDictionaryAndValues!(_);

	private void ClearScans()
	{
		for (let scan in mScans.Values)
			delete scan;
		mScans.Clear();
	}

	/// The asset's scan for this plan, worked out once per plan.
	///
	/// The record's scan is taken again, without reading the asset, while the envelope is unchanged
	/// and the builder says its scan reads only the asset; otherwise the asset is read and scanned,
	/// and only an envelope that changed is hashed again. Each declared stream is kept the same way.
	private PlannedScan ScanOf(Instance instance, IAssetBuilder builder)
	{
		if (mScans.TryGetValue(instance.Id, let known))
			return known;
		let scan = new PlannedScan();
		mScans[instance.Id] = scan;

		let record = mDb.Find(instance.Id);
		let previous = (record != null) ? record.Scan : null;

		// The envelope is unchanged when its size and last write are as kept, and it was last
		// written before the second its hash was taken.
		let hasStat = instance.StatEnvelope(var stat);
		let unchanged = hasStat && (previous != null) && !previous.Envelope.Path.IsEmpty
			&& previous.Envelope.Holds(stat.Size, stat.ModifiedTicks);
		if (unchanged && previous.Kept && builder.ScanReadsOnlyTheAsset)
		{
			scan.FileName.Set(previous.FileName);
			for (let file in previous.Files)
				scan.Deps.AddFile(file);
			for (let stream in previous.Streams)
				scan.Deps.AddSourceStream(stream);
			scan.Deps.Reads.AddRange(previous.Reads);
			scan.Deps.References.AddRange(previous.References);
			scan.EnvelopeHash = previous.Envelope.ContentHash;
			scan.Memo.Envelope.CopyFrom(previous.Envelope);
		}
		else
		{
			let object = instance.ReadObject();
			defer { if (object != null) delete object; }
			let asset = (object != null) ? Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(object)) as Asset : null;
			if (asset == null)
			{
				scan.Readable = false;
				scan.NotAsset = object != null;
				return scan;
			}
			let scanContext = scope AssetBuildContext();
			scanContext.Sources = mSources;
			scanContext.Database = mSourceDb;
			builder.ScanDependencies(asset, scanContext, scan.Deps);
			scan.FileName.Set(asset.FileName.Value);
			if (unchanged)
			{
				scan.EnvelopeHash = previous.Envelope.ContentHash;
				scan.Memo.Envelope.CopyFrom(previous.Envelope);
			}
			else
			{
				let envelope = instance.OpenEnvelope();
				scan.EnvelopeHash = (envelope != null) ? RecipeHash.HashStream(envelope) : 0;
				if (envelope != null)
					delete envelope;
				if (hasStat)
				{
					instance.GetPath(scan.Memo.Envelope.Path);
					scan.Memo.Envelope.Size = stat.Size;
					scan.Memo.Envelope.ModifiedTicks = stat.ModifiedTicks;
					scan.Memo.Envelope.ContentHash = scan.EnvelopeHash;
					scan.Memo.Envelope.HashedAt = CookFileMemo.SecondNow();
				}
			}
		}
		scan.Memo.Kept = !scan.Memo.Envelope.Path.IsEmpty && builder.ScanReadsOnlyTheAsset;
		scan.Memo.FileName.Set(scan.FileName);
		for (let file in scan.Deps.Files)
			scan.Memo.Files.Add(new String(file.Value));
		for (let stream in scan.Deps.SourceStreams)
			scan.Memo.Streams.Add(new String(stream));
		scan.Memo.Reads.AddRange(scan.Deps.Reads);
		scan.Memo.References.AddRange(scan.Deps.References);

		// The declared streams (sidecar files the envelope's hash does not cover), each kept by its
		// size and last write as the envelope is.
		for (let streamName in scan.Deps.SourceStreams)
		{
			let streamHasStat = instance.StatData(streamName, var streamStat);
			CookFileMemo old = null;
			if (streamHasStat && (previous != null))
			{
				for (let memo in previous.StreamMemos)
				{
					if ((memo.Path == streamName) && memo.Holds(streamStat.Size, streamStat.ModifiedTicks))
					{
						old = memo;
						break;
					}
				}
			}
			if (old != null)
			{
				scan.StreamHashes.Add(old.ContentHash);
				scan.Memo.StreamMemos.Add(new CookFileMemo()..CopyFrom(old));
				continue;
			}
			let stream = instance.ReadData(streamName);
			let hash = (stream != null) ? RecipeHash.HashStream(stream) : 0;
			if (stream != null)
				delete stream;
			scan.StreamHashes.Add(hash);
			if (streamHasStat)
			{
				let memo = new CookFileMemo();
				memo.Path.Set(streamName);
				memo.Size = streamStat.Size;
				memo.ModifiedTicks = streamStat.ModifiedTicks;
				memo.ContentHash = hash;
				memo.HashedAt = CookFileMemo.SecondNow();
				scan.Memo.StreamMemos.Add(memo);
			}
		}
		return scan;
	}

	/// Appends a copy of every dependency in `from` to `to`.
	private static void CopyDeps(AssetDependencies from, AssetDependencies to)
	{
		for (let file in from.Files)
			to.AddFile(file.Value);
		for (let stream in from.SourceStreams)
			to.AddSourceStream(stream);
		to.Reads.AddRange(from.Reads);
		to.References.AddRange(from.References);
	}
}
