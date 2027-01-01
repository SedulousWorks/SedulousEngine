using System;

namespace zstd_Beef;

/*
 * Zstandard - block compression.
 *
 * Source: https://github.com/facebook/zstd (release v1.6.0)
 * License: BSD, chosen of BSD OR GPL-2.0 (see zstd/LICENSE).
 *
 * Built with hidden symbols, so a library loaded beside the engine that carries a zstd of its own
 * cannot be confused with this one. The contexts are opaque, so only their pointers cross. The
 * surface grows with what the engine needs.
 */

/// A compression context, reused across calls.
struct ZSTD_CCtx;

/// A decompression context, reused across calls.
struct ZSTD_DCtx;

static class Zstd
{
	/// The most a compression of `srcSize` bytes can write.
	[CLink] public static extern uint ZSTD_compressBound(uint srcSize);

	/// Whether a size a call returned is an error code instead.
	[CLink] public static extern uint32 ZSTD_isError(uint code);

	[CLink] public static extern ZSTD_CCtx* ZSTD_createCCtx();
	[CLink] public static extern uint ZSTD_freeCCtx(ZSTD_CCtx* cctx);

	/// One whole frame: the bytes written, or an error code.
	[CLink] public static extern uint ZSTD_compressCCtx(ZSTD_CCtx* cctx, void* dst, uint dstCapacity,
		void* src, uint srcSize, int32 compressionLevel);

	[CLink] public static extern ZSTD_DCtx* ZSTD_createDCtx();
	[CLink] public static extern uint ZSTD_freeDCtx(ZSTD_DCtx* dctx);

	/// One or more whole frames: the bytes written, or an error code.
	[CLink] public static extern uint ZSTD_decompressDCtx(ZSTD_DCtx* dctx, void* dst, uint dstCapacity,
		void* src, uint srcSize);
}
