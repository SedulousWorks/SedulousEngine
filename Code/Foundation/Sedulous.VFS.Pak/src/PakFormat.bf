namespace Sedulous.VFS.Pak;

/// The .pak archive format.
///
/// Little-endian as stored, everywhere:
///
///     [Header, 32 bytes]
///       uint32 magic
///       uint32 version   2 (1 is read too: it is version 2 with every entry stored)
///       uint64 entryCount
///       uint64 tocOffset   bytes from the start of the file
///       uint64 tocSize     bytes
///     [Data heap]          entry bytes back to back, in stored form
///     [TOC at tocOffset]   per entry:
///       uint16 locatorLength, then that many UTF-8 bytes
///       uint64 offset, uint64 storedSize, uint64 originalSize, uint16 compression
///
/// Compression 0 stores an entry as it is. Compression 1 (zstd blocks) stores it as independent
/// blocks, so a read or a seek unpacks only the blocks it touches:
///
///     uint32 blockSize, uint32 blockCount, uint32 storedBlockSize[blockCount], the blocks back
///     to back
///
/// Every block holds blockSize bytes of the entry but the last, which holds the rest. A block whose
/// stored size equals its size did not shrink and is stored as it is; every other block is one zstd
/// frame. An entry whose blocks would not shrink it is stored with compression 0.
///
/// The archive lives in its own project so a compression codec never pulls into the core
/// VFS, which every consumer links.
static
{
	/// 'RPAK', little-endian.
	public const uint32 cPakMagic = 0x4B415052;
	public const uint32 cPakVersion = 2;
	public const uint16 cCompressionNone = 0;
	public const uint16 cCompressionZstdBlocks = 1;
	public const uint32 cPakBlockSize = 64 * 1024;
	/// zstd's level: building is slower as it rises and reading is not, and a pak is built once.
	public const int32 cPakDefaultCompressionLevel = 9;

	/// Header size, which is also the smallest a valid archive can be.
	public const int64 cPakHeaderSize = 32;
}
