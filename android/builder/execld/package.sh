#!/bin/bash
# Package the bionic trampoline s2a_gldboot.c into a jniLibs layout for the app build (build.gradle gldbootJniLibs
# task calls this with OUT set):
#   $OUT/arm64-v8a/libs2a_gldboot.so
#
# Same route as the capprobe helper (native/capprobe/package.sh, #1482): AGP packages only shared libraries from
# CMake targets, so this executable borrows the lib*.so name in a jniLibs source directory and lands in the APK at
# lib/arm64-v8a/libs2a_gldboot.so, STORED and 16 KB page-aligned (useLegacyPackaging=false). The app runs it as
#   /system/bin/linker64 <sourceDir>!/lib/arm64-v8a/libs2a_gldboot.so <glibc ld.so> …
# (pack/GlibcProcess.java); nothing is extracted from the package.
set -eu
cd "$(dirname "$0")"
. ../../tools/ndk_toolchain.sh
ndk=$(s2a_ndk_resolve) || { echo '【红】gldboot package：找不到固定 NDK（ANDROID_NDK_HOME / $ANDROID_HOME/ndk/<固定版本>）' >&2; exit 1; }
api=${GLDBOOT_API:-34}   # App minSdk 34；与 vivo T9–T14 证过的跳板逐字节相同
cc=$(s2a_ndk_clang "$ndk" "$api") || { echo '【红】gldboot package：NDK clang 解析失败' >&2; exit 1; }
out=${OUT:-build/package}
mkdir -p "$out/arm64-v8a"
"$cc" -std=c11 -O2 -Wall -Wextra -Werror \
    -Wl,-z,max-page-size=16384 \
    s2a_gldboot.c -o "$out/arm64-v8a/libs2a_gldboot.so"
echo "packaged $out/arm64-v8a/libs2a_gldboot.so"
