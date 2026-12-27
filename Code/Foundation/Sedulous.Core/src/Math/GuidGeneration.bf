using System;

namespace System;

/// Generating a Guid from a CALLER OWNED random source, or from the OS.
///
/// A scene owns its generator so a run that starts from the same seed produces the same ids,
/// which is what makes a generated world reproducible and a test repeatable. A secret (a
/// token) is the opposite case: nobody may predict or replay it, so it comes from the OS.
extension Guid
{
	/// An RFC 4122 version 4 Guid drawn from `rng`.
	public static Guid Generate(ref Sedulous.Core.Random rng)
	{
		return Tagged(rng.NextU64(), rng.NextU64());
	}

	/// An RFC 4122 version 4 Guid from OS entropy: one nobody can predict or replay (a
	/// secret, a token), never for an id that must reproduce from a seed. False when the OS
	/// refused entropy; `outGuid` is untouched then.
	public static bool TryGenerateFromSystemEntropy(out Guid outGuid)
	{
		outGuid = default;
		uint64[2] words = default;
		if (!Sedulous.Core.SystemEntropy.Fill(.((uint8*)&words, sizeof(uint64[2]))))
			return false;
		outGuid = Tagged(words[0], words[1]);
		return true;
	}

	/// A name's Guid within `space` (RFC 9562's name-based form over SHA-256, version 8): the
	/// space's bytes then the name's, hashed, the first sixteen bytes kept with the version and
	/// variant set. The same space and name give the same id on every machine and in every build,
	/// so a thing named by text (a behavior's key) has an id without anyone storing one.
	public static Guid FromName(Guid space, StringView name)
	{
		return FromName(space, Span<uint8>((uint8*)name.Ptr, name.Length));
	}

	/// A Guid named by another Guid within `space`: the name is its sixteen bytes, high word
	/// first, so an id derived from two ids (a prefab member's from its instance's and its
	/// source's) is the same on every load.
	public static Guid FromName(Guid space, Guid name)
	{
		var bytes = BigEndianBytes(name);
		return FromName(space, Span<uint8>(&bytes, 16));
	}

	/// FromName over raw bytes as the name.
	public static Guid FromName(Guid space, Span<uint8> name)
	{
		var prefix = BigEndianBytes(space);
		let hash = scope Sedulous.Core.Sha256();
		hash.Update(.(&prefix, 16));
		hash.Update(name);
		let digest = hash.Finish();
		uint64 high = 0;
		uint64 low = 0;
		for (int i < 8)
		{
			high = (high << 8) | digest.Bytes[i];
			low = (low << 8) | digest.Bytes[8 + i];
		}
		high = (high & 0xFFFFFFFFFFFF0FFFUL) | 0x0000000000008000UL;
		low = (low & 0x3FFFFFFFFFFFFFFFUL) | 0x8000000000000000UL;
		return Split(high, low);
	}

	/// The sixteen bytes of `id`, high word first: the RFC's byte order, as the text reads.
	private static uint8[16] BigEndianBytes(Guid id)
	{
		return .(
			(uint8)(id.mA >> 24), (uint8)(id.mA >> 16), (uint8)(id.mA >> 8), (uint8)id.mA,
			(uint8)(id.mB >> 8), (uint8)id.mB, (uint8)(id.mC >> 8), (uint8)id.mC,
			id.mD, id.mE, id.mF, id.mG, id.mH, id.mI, id.mJ, id.mK);
	}

	/// The version (4) and variant (RFC 4122, 10xx) bits over 128 random bits.
	private static Guid Tagged(uint64 highBits, uint64 lowBits)
	{
		let high = (highBits & 0xFFFFFFFFFFFF0FFFUL) | 0x0000000000004000UL;
		let low = (lowBits & 0x3FFFFFFFFFFFFFFFUL) | 0x8000000000000000UL;
		return Split(high, low);
	}

	/// A Guid from its 128 bits, the high word first as the text reads.
	private static Guid Split(uint64 high, uint64 low)
	{
		return .((uint32)(high >> 32), (uint16)(high >> 16), (uint16)high,
			(uint8)(low >> 56), (uint8)(low >> 48), (uint8)(low >> 40), (uint8)(low >> 32),
			(uint8)(low >> 24), (uint8)(low >> 16), (uint8)(low >> 8), (uint8)low);
	}
}
