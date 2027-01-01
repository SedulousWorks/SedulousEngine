#!/usr/bin/env bash
# Builds zstd (zstd-c/, over the vendored sources in zstd/) into one archive and copies it into
# dist/ so the BeefProj's Linux64 and wasm32 LibPaths find it, and the Android player's link
# (dist/Release-Android64: the player reads its paks through it). build-native.ps1 builds the
# Windows ones.
set -euo pipefail
cd "$(dirname "$0")"

SRC="zstd-c"
LIBS=("libzstd-c.a")

option="${1:-help}"; target="${2:-ALL}"
configure() { echo "Configuring $1..."; cmake -S "$SRC" -B "$2" -G Ninja -DCMAKE_BUILD_TYPE="$1"; }
build() {
  local cfg="$1" dir="$2" distdir="$3"
  [ -d "$dir" ] || { echo "$cfg build dir missing. Run 'make $cfg' first."; return; }
  echo "Building $cfg..."; cmake --build "$dir"
  mkdir -p "$distdir"
  for l in "${LIBS[@]}"; do cp -f "$(find "$dir" -name "$l" | head -1)" "$distdir/$l"; echo "Copied $l -> $distdir"; done
}

# ---- wasm32 (Emscripten) ----
#
# emcmake puts the emscripten toolchain in front of cmake; everything after is the same as a
# native build. Needs emcc on PATH: source the emsdk's emsdk_env.sh first. The result lands in
# dist/Release-wasm32, which is where the BeefProj's wasm32 LibPaths look.
wasm() {
  command -v emcmake >/dev/null || { echo "emcmake not on PATH. Source the emsdk's emsdk_env.sh."; exit 1; }
  echo "Configuring wasm32..."
  emcmake cmake -S "$SRC" -B build-wasm -G Ninja -DCMAKE_BUILD_TYPE=Release
  echo "Building wasm32..."
  cmake --build build-wasm
  mkdir -p dist/Release-wasm32
  for l in "${LIBS[@]}"; do cp -f "$(find build-wasm -name "$l" | head -1)" "dist/Release-wasm32/$l"; echo "Copied $l -> dist/Release-wasm32"; done
}

# ---- Android (arm64-v8a, API 33) ----
#
# The NDK's toolchain file in front of cmake; everything after is the same as the wasm32 build. Needs
# ANDROID_NDK_HOME (or ANDROID_NDK_ROOT). The result lands in dist/Release-Android64, which the
# Android player's link takes it from.
android() {
  local ndk="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
  [ -f "$ndk/build/cmake/android.toolchain.cmake" ] || { echo "Set ANDROID_NDK_HOME to the Android NDK."; exit 1; }
  echo "Configuring Android64..."
  cmake -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-33 -S "${SRC:-.}" -B build-android -G Ninja -DCMAKE_BUILD_TYPE=Release
  echo "Building Android64..."
  cmake --build build-android
  mkdir -p dist/Release-Android64
  for l in "${LIBS[@]}"; do cp -f "$(find build-android -name "$l" | head -1)" "dist/Release-Android64/$l"; echo "Copied $l -> dist/Release-Android64"; done
  # Without debug information: the NDK's toolchain file compiles with it even in Release, which
  # made these several times the size of the Linux archives.
  "$ndk"/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip --strip-debug dist/Release-Android64/*.a
}

case "$option" in
  make)  { [ "$target" = DEBUG ] || [ "$target" = ALL ]; } && configure Debug build-linux-debug
         { [ "$target" = RELEASE ] || [ "$target" = ALL ]; } && configure Release build-linux-release; ;;
  build) { [ "$target" = DEBUG ] || [ "$target" = ALL ]; } && build Debug build-linux-debug dist/Debug-Linux64
         { [ "$target" = RELEASE ] || [ "$target" = ALL ]; } && build Release build-linux-release dist/Release-Linux64; ;;
  wasm)  wasm; ;;
  android) android; ;;
  clean) rm -rf build-linux-debug build-linux-release; echo "Clean complete."; ;;
  *) echo "Usage: build-native.sh [make|build|wasm|android|clean] [DEBUG|RELEASE|ALL]"; ;;
esac
