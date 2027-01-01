using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.VFS;

namespace Sedulous.Pipeline.Cook;

/// The recipe hash and the dependency depth, which is what decides whether anything cooks at
/// all.
extension CookDriver
{
	/// Every input folded into one number: the envelope, the source files, the declared
	/// streams, the builder's version, the target where it matters, and the recipes of what
	/// this reads.
	///
	/// Guarded against a read dependency CYCLE by depth rather than by a visited set, because
	/// the memo already collapses a diamond and only a real cycle can reach the limit.
	private uint64 ComputeRecipe(SourceRef source, IAssetBuilder builder, PlannedScan scan, int32 depth)
	{
		let id = source.Id;
		if (mRecipeMemo.TryGetValue(id, let memo))
			return memo;
		if (depth > cMaxDepth)
		{
			GlobalLog(.Warning, "Cook: a read dependency cycle reaches '{}'",
				source.GetPath(.. scope String()));
			return 0;
		}

		var h = HashBytes(null, 0);

		// The source envelope, which carries the import settings, the identity and the
		// directory of embedded streams.
		h = RecipeHash.Fold(h, (uint64)'E', scan.EnvelopeHash);
		// What the owner folds in for it (a plugin's version, for its content). A salt of 0 folds
		// nothing, so a driver given a salt and one given none agree on all it does not salt.
		let salt = ((mRecipeSalt != null) && (source.Instance != null)) ? mRecipeSalt(source.Instance) : 0;
		if (salt != 0)
			h = RecipeHash.Fold(h, (uint64)'P', salt);

		// The source files: the implicit one, then the declared extras in declaration order.
		let previous = mDb.Find(id);
		let memos = new List<CookFileMemo>();
		if (!scan.FileName.IsEmpty)
			h = RecipeHash.Fold(h, (uint64)'F', HashSourceFile(scan.FileName, previous, memos));
		for (let file in scan.Deps.Files)
			h = RecipeHash.Fold(h, (uint64)'F', HashSourceFile(file.Value, previous, memos));

		if (mPendingMemos.GetAndRemove(id) case .Ok(let stale))
			DeleteContainerAndItems!(stale.value);
		mPendingMemos[id] = memos;

		// The declared embedded streams, which are sidecar files the envelope's own hash does
		// not cover.
		for (let streamHash in scan.StreamHashes)
			h = RecipeHash.Fold(h, (uint64)'S', streamHash);

		// The builder's own version, which is how a cook logic change forces a re-cook.
		h = RecipeHash.Fold(h, (uint64)'V', (uint64)builder.Version);
		// And the data version of what it writes (the product type and its bases): a product
		// format that changes recooks even when the builder's own number is not bumped with it.
		for (var product = builder.ProductType; product != null; product = product.BaseType)
		{
			if (product.GetCustomAttribute<SerializableAttribute>() case .Ok(let serializable))
				h = RecipeHash.Fold(h, (uint64)'D', (uint64)serializable.DataVersion);
		}

		// What the build compiles against (the script surface), when the builder has one.
		let environment = builder.EnvironmentHash;
		if (environment != 0)
			h = RecipeHash.Fold(h, (uint64)'X', environment);

		// The platform salt, on a VARIANT builder ONLY, so the same source produces a distinct
		// product per target while an invariant one keeps a target independent recipe and can
		// copy forward untouched.
		if (builder.Variance == .PlatformVariant)
		{
			h = RecipeHash.Fold(h, (uint64)'T',
				HashBytes(mTarget.Id.Ptr, mTarget.Id.Length, HashBytes(null, 0)));
		}

		// The reads, SORTED so the fold is deterministic, each chained recursively.
		let reads = scope List<Guid>();
		reads.AddRange(scan.Deps.Reads);
		SortGuids(reads);
		for (var read in reads)
		{
			h = RecipeHash.Fold(h, (uint64)'R', RecipeOf(read, depth + 1));
			// The identity's own BYTES rather than its fields, which are private: what the
			// fold needs is that a different identity hashes differently, not which half of it
			// went in first.
			h = RecipeHash.Fold(h, (uint64)'G', HashBytes(&read, sizeof(Guid), HashBytes(null, 0)));
		}

		mRecipeMemo[id] = h;
		return h;
	}

	/// The recipe of a read dependency, or nought when it is not something this build cooks.
	private uint64 RecipeOf(Guid read, int32 depth)
	{
		let dep = FindSource(read);
		if (!dep.IsSet)
			return 0;

		let typeName = scope String();
		dep.TypeName(typeName);
		let depBuilder = mBuilders.FindByTypeName(typeName);
		if (depBuilder == null)
			return 0;

		let depScan = ScanOf(dep, depBuilder);
		if (!depScan.Readable)
			return 0;
		return ComputeRecipe(dep, depBuilder, depScan, depth);
	}

	/// One source file's content hash, MEMOIZED against the previous record by size and
	/// modification time where the mount can answer for them.
	///
	/// A missing file hashes as nought, which still changes the recipe when it appears.
	private uint64 HashSourceFile(StringView path, CookRecord previous, List<CookFileMemo> outMemos)
	{
		let stat = mSources as IStatFileSystem;
		FileStatInfo info = default;
		let hasStat = (stat != null) && stat.Stat(path, out info);

		if (hasStat && (previous != null))
		{
			for (let old in previous.Files)
			{
				// The same size and time are proof only for a file last modified before the second
				// its hash was taken: one written in that second could have changed after the hash
				// and kept both, on a file system whose times are in whole seconds.
				if ((old.Path == path) && old.Holds(info.Size, info.ModifiedTicks))
				{
					// Untouched since the last cook, so its hash stands and the file is never
					// read.
					let memo = new CookFileMemo()..CopyFrom(old);
					outMemos.Add(memo);
					return memo.ContentHash;
				}
			}
		}

		uint64 hash = 0;
		if (mSources != null)
		{
			let stream = mSources.Open(path, .Read);
			if (stream != null)
			{
				hash = RecipeHash.HashStream(stream);
				delete stream;
			}
		}

		let memo = new CookFileMemo();
		memo.Path.Set(path);
		memo.ContentHash = hash;
		memo.HashedAt = CookFileMemo.SecondNow();
		if (hasStat)
		{
			memo.Size = info.Size;
			memo.ModifiedTicks = info.ModifiedTicks;
		}
		outMemos.Add(memo);
		return hash;
	}

	/// How deep an item's read chain runs, which is the level it cooks at: nought reads first.
	private int32 ReadDepth(Guid source, AssetDependencies deps, Dictionary<Guid, int32> levels,
		int32 depth)
	{
		if (levels.TryGetValue(source, let known))
			return known;
		if (depth > cMaxDepth)
			return depth; // a cycle, already warned about while hashing

		int32 level = 0;
		for (let read in deps.Reads)
		{
			let dep = FindSource(read);
			if (!dep.IsSet)
				continue;

			let typeName = scope String();
			dep.TypeName(typeName);
			let depBuilder = mBuilders.FindByTypeName(typeName);
			if (depBuilder == null)
				continue;

			let depScan = ScanOf(dep, depBuilder);
			if (!depScan.Readable)
				continue;

			let depLevel = ReadDepth(read, depScan.Deps, levels, depth + 1);
			if ((depLevel + 1) > level)
				level = depLevel + 1;
		}

		levels[source] = level;
		return level;
	}

	/// Sorted by their BYTES, which is all determinism needs: the fold must see the same order
	/// every time, and which order that is does not matter.
	private static void SortGuids(List<Guid> guids)
	{
		guids.Sort(scope (a, b) =>
			{
				var left = a;
				var right = b;
				return Internal.MemCmp(&left, &right, sizeof(Guid));
			});
	}
}
