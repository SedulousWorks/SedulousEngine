# zstd-Beef

Beef bindings for [Zstandard](https://facebook.github.io/zstd/) 1.6.0: block compression, for the
engine's content paks (`Sedulous.VFS.Pak`).

- **License:** BSD, chosen of BSD OR GPL-2.0: see `zstd/LICENSE`. What is vendored (release
  1.6.0, the archive's SHA-256
  `2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8`), and how to update it, is
  `zstd/README.vendored.md`.

## No wrapper

zstd's interface is plain C over opaque contexts, so `src/Zstd.bf` binds it directly (unlike
`mbedtls-Beef`). Its symbols are hidden in the archive's objects, so they never leave the binary
that links it. The surface grows with what the engine needs.

## Building the native library

```
./build-native.sh make RELEASE
./build-native.sh build RELEASE
./build-native.sh wasm
./build-native.sh android
```

Each drops `libzstd-c.a` in `dist/`, which is what `BeefProj.toml` points `LibPaths` at. On
Windows, `build-native.ps1` does the same with Visual Studio's CMake generator, dropping
`zstd-c.lib` in `dist/Debug-Win64` and `dist/Release-Win64`:

```
./build-native.ps1 make
./build-native.ps1 build ALL
```
