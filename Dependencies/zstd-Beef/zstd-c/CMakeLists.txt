cmake_minimum_required(VERSION 3.15)
project(zstd-c VERSION 1.6.0 LANGUAGES C)

# Static CRT on Windows, as the other bindings do: avoids needing ucrt.lib at link time.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)

set(ZSTD_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../zstd/lib)

# The common, compress and decompress sources (zstd/README.vendored.md), single threaded. No
# wrapper: zstd's interface is plain C over opaque contexts, so src/Zstd.bf binds it directly.
file(GLOB zstd_sources ${ZSTD_DIR}/common/*.c ${ZSTD_DIR}/compress/*.c ${ZSTD_DIR}/decompress/*.c)

# The Huffman decoder's x86-64 assembly builds where GNU assembly does; elsewhere
# ZSTD_DISABLE_ASM takes the C loop.
set(zstd_assembly OFF)
if(NOT MSVC AND NOT EMSCRIPTEN AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    enable_language(ASM)
    list(APPEND zstd_sources ${ZSTD_DIR}/decompress/huf_decompress_amd64.S)
    set(zstd_assembly ON)
endif()

add_library(zstd-c STATIC ${zstd_sources})
target_include_directories(zstd-c PUBLIC ${ZSTD_DIR})

# Hidden symbols, so another zstd in the process (a graphics driver, a browser's runtime) is never
# confused with this one. zstd.h and zstd_errors.h mark their API visibility("default"), which
# would win over the preset.
target_compile_definitions(zstd-c PUBLIC ZSTDLIB_VISIBLE= ZSTDERRORLIB_VISIBLE=)
if(NOT zstd_assembly)
    target_compile_definitions(zstd-c PRIVATE ZSTD_DISABLE_ASM)
endif()

# Position independent, since a consumer may end up in a shared object.
set_target_properties(zstd-c PROPERTIES POSITION_INDEPENDENT_CODE ON
                                        C_VISIBILITY_PRESET hidden
                                        OUTPUT_NAME zstd-c)
