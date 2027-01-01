# Zstandard (zstd) - vendored

Source: https://github.com/facebook/zstd (https://facebook.github.io/zstd/)
Pinned release: **1.6.0** (release `v1.6.0`, the archive `zstd-1.6.0.tar.gz`, SHA-256
`2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8`, the same as the release's
`.sha256` file lists).
License: BSD, chosen of BSD OR GPL-2.0 (see `LICENSE`).

For content compression: `Sedulous.VFS.Pak` packs entries in independently compressed blocks with
it, and reads them back. Vendored BY COPY (no submodule), from the release archive. Only the
library is taken: `lib/zstd.h`, `lib/zstd_errors.h` and the `lib/common`, `lib/compress` and
`lib/decompress` sources, with `LICENSE` and `README.md`. Not vendored: `COPYING` (the GPL, which
is not the licence used), the dictionary builder (`lib/dictBuilder`, `zdict.h`), the legacy format
readers (`lib/legacy`), the deprecated API (`lib/deprecated`), `lib/dll`, the command line
programs, the build files, `contrib/`, `doc/`, `examples/`, `tests/` and `zlibWrapper/`.

## Configuration

Upstream's sources, unedited. `zstd-c/CMakeLists.txt` compiles them with hidden visibility, and
defines `ZSTDLIB_VISIBLE` and `ZSTDERRORLIB_VISIBLE` empty so the headers do not mark the API
default again: a graphics driver or a browser runtime loaded beside the engine may carry a zstd of
its own, and the two cannot bind to each other. It builds single threaded (no `ZSTD_MULTITHREAD`),
and the Huffman decoder's x86-64 assembly (`huf_decompress_amd64.S`) is assembled where the
compiler takes GNU assembly; elsewhere `ZSTD_DISABLE_ASM` uses the C loop.

## Updating

Download the release archive, check its SHA-256 against the release's `.sha256` file, and copy the
files listed above over these. Keep this note's version and hash current, and rebuild `dist/`
(`build-native.sh`).
